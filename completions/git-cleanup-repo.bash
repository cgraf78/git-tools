# Bash completion for git-cleanup-repo
# shellcheck shell=bash disable=SC2207,SC2016

# --base names a branch on the remote; local branch names are the useful
# candidates (a remote-tracking name such as origin/main is not one).
_git_cleanup_repo_refs() {
  git for-each-ref --format='%(refname:short)' refs/heads 2>/dev/null
}

_git_cleanup_repo_remotes() {
  git remote 2>/dev/null
}

# Completes the word $1 from the names that the function $2 prints. `compgen`
# expands its word list itself, so it gets the call and not the names. Bash puts
# a name on the command line as it is, so it is escaped for the quote that is
# open there, if any.
_git_tools_complete_names() {
  local escape
  case "$1" in
    \"*) escape='s/[$`"]/\\&/g' ;;
    \'*) escape="s/'/'\\\\''/g" ;;
    *) escape='s/[$`"&;|<>(){}!'\'']/\\&/g; s/^#/\\&/' ;;
  esac
  COMPREPLY=($(compgen -W '$($2)' -- "$1" | LC_ALL=C command sed -e "$escape"))
}

_git_cleanup_repo() {
  local cur prev
  COMPREPLY=()
  cur="${COMP_WORDS[COMP_CWORD]}"
  prev="${COMP_WORDS[COMP_CWORD - 1]}"

  case "$prev" in
    -b | --base)
      _git_tools_complete_names "$cur" _git_cleanup_repo_refs
      return
      ;;
    -r | --remote)
      _git_tools_complete_names "$cur" _git_cleanup_repo_remotes
      return
      ;;
    --worktree | --retire-worktree)
      COMPREPLY=($(compgen -d -- "$cur"))
      return
      ;;
    --min-age)
      return
      ;;
  esac

  COMPREPLY=($(compgen -W "-b --base -r --remote --gone -a --all --remove-worktrees --worktree --no-update-base --no-fetch --porcelain --min-age --retire-worktree --include-closed -n --dry-run --interface-version -h --help" -- "$cur"))
}

complete -F _git_cleanup_repo git-cleanup-repo
