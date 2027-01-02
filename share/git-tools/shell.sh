# shellcheck shell=bash
# Sourceable interactive Git workflows for Bash and zsh.
#
# This file deliberately contains functions only. It must be safe to cache by
# content, source more than once, and load into a long-lived interactive shell
# without changing the caller's options, traps, IFS, umask, or working
# directory. Consumers choose their own shorthand; git-tools exports only
# namespaced behavior.

# Public marker for loaders that need to verify that the cached integration ran.
# shellcheck disable=SC2034 # Read by the sourcing consumer, not this file.
GIT_TOOLS_SHELL_LOADED=1

# ---------------------------------------------------------------------------
# Consumer hooks
# ---------------------------------------------------------------------------
# Define any of these functions before sourcing this file to keep local policy:
#
#   git_tools_fzf_preview ARGS...  fzf used for preview-oriented pickers
#   git_tools_fzf_pick ARGS...     fzf used for compact path pickers
#   git_tools_edit_file PATH       editor used by the changed-file picker
#
# Defaults make a standalone checkout immediately useful. The conditional
# definitions matter for shell reloads: re-sourcing a provider must never erase
# presentation or editor choices installed by the consumer.
if ! typeset -f git_tools_fzf_preview >/dev/null 2>&1; then
  git_tools_fzf_preview() {
    command fzf "$@"
  }
fi

if ! typeset -f git_tools_fzf_pick >/dev/null 2>&1; then
  git_tools_fzf_pick() {
    command fzf "$@"
  }
fi

if ! typeset -f git_tools_edit_file >/dev/null 2>&1; then
  git_tools_edit_file() {
    local file="$1"

    if [[ -z "$file" ]]; then
      printf 'error: missing file path\n' >&2
      return 1
    fi
    "${EDITOR:-vi}" "$file"
  }
fi

_git_tools_require_repo() {
  if ! git rev-parse --git-dir >/dev/null 2>&1; then
    printf 'error: not in a git repo\n' >&2
    return 1
  fi
}

# Print the main worktree without ending the producer side of a pipeline early.
# `git worktree list | head -1` looks equivalent, but with `pipefail` enabled
# Git can receive SIGPIPE as soon as a linked worktree adds a second output
# line. Reading the complete porcelain stream makes this safe in caller shells
# and also preserves spaces in the main worktree path.
_git_tools_main_worktree() {
  git worktree list --porcelain |
    awk 'NR == 1 { sub(/^worktree /, ""); main = $0 } END { print main }'
}

# ---------------------------------------------------------------------------
# fzf-backed Git inspection
# ---------------------------------------------------------------------------

# Select a recent local or remote branch, deduplicating origin/foo and foo.
git_tools_fzf_branch() {
  _git_tools_require_repo || return

  # A name from a remote may look like an option, such as `-f` or `--output=x`.
  local branch
  branch=$(
    git branch -a --sort=-committerdate --format='%(refname:short)' |
      sed 's|^origin/||' | awk '!seen[$0]++' |
      git_tools_fzf_preview \
        --prompt="branch> " \
        --preview="git log --oneline --graph --color=always -20 --end-of-options {} --"
  ) || return

  [[ -n "$branch" ]] || return
  if [[ "$branch" == -* ]]; then
    # Only `switch` can take such a name, and only when the branch is local. It
    # takes a single `-` for the previous branch.
    [[ "$branch" != - ]] && git switch -- "$branch" && return
    printf 'error: could not switch to %s; Git creates no local branch whose name starts with "-"\n' \
      "$branch" >&2
    return 1
  fi
  # `checkout` retains compatibility with older Git versions that predate
  # `switch`; suppress only switch's expected unsupported/fallback diagnostic.
  # Without the `--`, it could restore a file of that name and lose its changes.
  git switch -- "$branch" 2>/dev/null || git checkout "$branch" --
}

# Select one recent commit and render its full show output.
git_tools_fzf_log() {
  _git_tools_require_repo || return

  # The first hexadecimal word is the commit: Git never shortens one below four
  # digits, and a color code has at most three in a row.
  # `head -1` would end early, and with `pipefail` the stopped `grep` would fail
  # the pick when the message holds another such word.
  local commit
  commit=$(
    git log --no-show-signature --oneline --graph --color=always --decorate -200 |
      git_tools_fzf_preview --ansi \
        --prompt="commit> " \
        --preview="echo {} | grep -oE '[0-9a-f]{4,}' | head -1 | xargs git show --color=always --stat -p" |
      grep -oE '[0-9a-f]{4,}' | sed -n 1p
  ) || return

  [[ -n "$commit" ]] || return
  git show "$commit"
}

# Put the path of each `git status --short` line, and a tab, in front of it.
#
# The line itself stays as Git wrote it. Cutting the path out of it is safe
# because Git documents how it writes one: as it is, or in double quotes with C
# escapes when it holds a space or anything unusual. A second `git status -z`
# would need no unquoting, but its records could only be matched by position,
# and a file that changes between the two runs would then open another one.
#
# The path is written as a `printf` format between two dots. They keep spaces
# at its ends, which fzf trims from a field, and a newline at its end, which
# `$(...)` drops.
_git_tools_status_fields() {
  local esc=$'\033' tab=$'\t'

  # Bytes, not characters: BSD sed stops at a name that is not valid UTF-8.
  # In order: keep the line; drop colors, a branch header, the old name of a
  # rename or copy, and the two status letters; unquote; write the format.
  LC_ALL=C sed -E \
    -e h \
    -e "s/$esc\[[0-9;]*m//g" \
    -e 's/^## .*//' \
    -e 's/^([RC].|.[RC]) ("([^"\\]|\\.)*"|[^ ]*) -> /\1 /' \
    -e 's/^...//' \
    -e 's/^"(.*)"$/\1/' \
    -e 's/\\"/"/g' \
    -e 's/%/%%/g' \
    -e 's/.*/.&./' \
    -e G \
    -e "s/\n/$tab/"
}

# Select a changed path and open it through the consumer editor hook.
git_tools_fzf_status() {
  _git_tools_require_repo || return

  local file up="" magic=literal tab=$'\t'
  # Git shows paths from the current directory, unless this setting is off or
  # the directory is outside the work tree.
  if [[ "$(git config --bool status.relativePaths)" == false ||
    "$(git rev-parse --is-inside-work-tree)" == false ]]; then
    up=$(git rev-parse --show-cdup) || return
    [[ -z "$up" || "$up" == */ ]] || up="$up/"
    magic=top,literal
  fi

  # fzf quotes `{1}` for the shell that runs the preview. `--nth=..` keeps the
  # whole line searchable when the user's own options name single fields.
  file=$(
    git -c color.status=always status --short |
      _git_tools_status_fields |
      git_tools_fzf_preview --ansi --delimiter="$tab" --with-nth=2.. --nth=.. \
        --prompt="changed> " \
        --preview="
          f=\$(printf {1})
          f=\${f#.}
          f=\${f%.}
          [ -n \"\$f\" ] || exit 0
          git diff --color=always -- \":($magic)\$f\" 2>/dev/null
          git diff --cached --color=always -- \":($magic)\$f\" 2>/dev/null
        "
  ) || return

  [[ -n "$file" ]] || return
  # shellcheck disable=SC2059 # The field is a format by design.
  file=$(printf "${file%%"$tab"*}")
  file=${file#.}
  file=${file%.}
  [[ -n "$file" ]] || return
  file="$up$file"
  # An editor takes `-name` for an option and `+name` for a command.
  [[ "$file" != [-+]* ]] || file="./$file"
  git_tools_edit_file "$file"
}

# Select one stash and pop it only after an explicit confirmation.
git_tools_fzf_stash() {
  _git_tools_require_repo || return

  # The ID starts the line; the message after it may name another stash.
  local entry stash_id reply
  entry=$(
    git stash list --color=always |
      git_tools_fzf_preview --ansi \
        --prompt="stash> " \
        --preview="printf '%s\n' {} | grep -oE '^stash@\{[0-9]+\}' | xargs git stash show -p --color=always"
  ) || return

  stash_id=$(printf '%s\n' "$entry" | grep -oE '^stash@\{[0-9]+\}')
  [[ -n "$stash_id" ]] || return

  printf 'Apply %s? [y/N] ' "$stash_id"
  read -r reply
  [[ "$reply" =~ ^[Yy] ]] && git stash pop "$stash_id"
}

# ---------------------------------------------------------------------------
# Parallel worktree lifecycle
# ---------------------------------------------------------------------------

# Print the repository-specific worktree root. Consumers may set
# GIT_TOOLS_WORKTREE_PARENT before invocation; the default preserves the common
# ~/worktrees/<repository> layout without freezing a consumer's HOME at source
# time. Deriving the repository name from Git's first worktree keeps linked
# worktree invocations anchored to the same main checkout.
git_tools_worktree_root() {
  _git_tools_require_repo || return

  local main_path parent

  main_path=$(_git_tools_main_worktree) || return 1
  if [[ -n "${GIT_TOOLS_WORKTREE_PARENT:-}" ]]; then
    parent="$GIT_TOOLS_WORKTREE_PARENT"
  elif [[ -n "${HOME:-}" ]]; then
    parent="$HOME/worktrees"
  else
    printf 'error: HOME is not set and GIT_TOOLS_WORKTREE_PARENT is empty\n' >&2
    return 1
  fi
  printf '%s/%s\n' "${parent%/}" "$(basename "$main_path")"
}

# Create a branch worktree, enter an existing one, or delegate an argument-free
# invocation to the interactive worktree picker.
git_tools_worktree() {
  _git_tools_require_repo || return

  if [[ $# -eq 0 ]]; then
    git_tools_worktree_list
    return
  fi

  local branch="$1"
  local base="${2:-HEAD}"
  local worktree_root worktree_path
  worktree_root=$(git_tools_worktree_root) || return 1
  worktree_path="$worktree_root/${branch//\//__}"

  if [[ -d "$worktree_path" ]]; then
    cd "$worktree_path" || return
    printf 'switched to existing worktree: %s\n' "$worktree_path"
    return
  fi

  mkdir -p "$worktree_root"

  if git show-ref --verify --quiet "refs/heads/$branch" 2>/dev/null; then
    git worktree add "$worktree_path" "$branch"
  else
    git worktree add -b "$branch" "$worktree_path" "$base"
  fi || return

  cd "$worktree_path" || return
  printf 'created worktree: %s\n' "$worktree_path"
}

# Select an existing worktree and change the caller's working directory to it.
git_tools_worktree_list() {
  _git_tools_require_repo || return

  local entry worktree
  entry=$(
    git -c core.quotePath=false worktree list |
      git_tools_fzf_pick --prompt="worktree> "
  ) || return 1

  [[ -n "$entry" ]] || return
  # The list does not mark where a path ends, and a path may hold spaces. Take
  # the longest registered path that the chosen line starts with. Newer Git
  # quotes a path with a double quote or a backslash in the list.
  worktree=$(
    {
      printf '%s\n' "$entry"
      git worktree list --porcelain
    } | LC_ALL=C awk '
      NR == 1 { entry = $0 " "; next }
      sub(/^worktree /, "") {
        quoted = $0
        gsub(/["\\]/, "\\\\&", quoted)
        if ((index(entry, $0 " ") == 1 ||
          index(entry, "\"" quoted "\" ") == 1) &&
          length($0) > length(best)) best = $0
      }
      END { print best }
    '
  ) || return

  if [[ -z "$worktree" ]]; then
    printf 'error: cannot read the worktree path in: %s\n' "$entry" >&2
    return 1
  fi
  cd "$worktree" || return
}

# Remove a named branch worktree or, with no argument, the current worktree.
git_tools_worktree_remove() {
  _git_tools_require_repo || return

  local worktree_root worktree_path main_path
  worktree_root=$(git_tools_worktree_root) || return 1
  main_path=$(_git_tools_main_worktree) || return 1

  if [[ $# -gt 0 ]]; then
    worktree_path="$worktree_root/${1//\//__}"
  else
    worktree_path="$PWD"
  fi

  # Git reports a physical worktree path while an interactive shell may retain
  # an equivalent logical spelling (notably `/var` versus `/private/var` on
  # macOS). Compare filesystem identity so aliases cannot bypass the guard.
  if [[ "$worktree_path" -ef "$main_path" ]]; then
    printf 'error: cannot remove the main worktree\n' >&2
    return 1
  fi

  if [[ "$PWD" == "$worktree_path" || "$PWD" == "$worktree_path/"* ]]; then
    cd "$main_path" || return
  fi

  git worktree remove "$worktree_path" &&
    printf 'removed worktree: %s\n' "$worktree_path"
}

# Prune Git's stale registrations and consumer-root directories that are empty.
git_tools_worktree_prune() {
  _git_tools_require_repo || return
  git worktree prune -v

  local worktree_root
  worktree_root=$(git_tools_worktree_root) 2>/dev/null || return 0
  [[ -d "$worktree_root" ]] &&
    find "$worktree_root" -maxdepth 1 -type d -empty -delete 2>/dev/null
}
