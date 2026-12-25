#!/usr/bin/env bash
# Shared helpers for GitHub pull-request workflow commands.

# Every `git` this library runs is Git's own binary, not a PATH wrapper.
_gt_lib_dir=${BASH_SOURCE[0]%/*}
[[ "$_gt_lib_dir" != "${BASH_SOURCE[0]}" ]] || _gt_lib_dir=.
# shellcheck source=lib/git-tools-git.sh
. "$_gt_lib_dir/git-tools-git.sh" || return 1
# gt_pr_checks_status loads the snapshot library from here when it needs it.
_gt_pr_lib_dir=$_gt_lib_dir
unset _gt_lib_dir

gt_command=${gt_command:-git-tools}

# Never trust inherited values for destructive-operation safety checks.
GT_CURRENT_REPO_IDENTITY=""
GT_CURRENT_REPO_HOST=""
GT_CURRENT_REPO_SPEC=""
GT_CURRENT_REPO_DEFAULT_BRANCH=""

gt_usage_error() {
  printf '%s: %s\n' "$gt_command" "$*" >&2
  exit 2
}

gt_die() {
  printf '%s: %s\n' "$gt_command" "$*" >&2
  exit 1
}

gt_say() {
  printf '%s: %s\n' "$gt_command" "$*" >&2
}

gt_require_repo() {
  git rev-parse --git-dir >/dev/null 2>&1 ||
    gt_usage_error "not inside a git repository"
  [[ "$(git rev-parse --is-bare-repository)" == "false" ]] ||
    gt_usage_error "bare repositories are not supported"
}

gt_require_clean_worktree() {
  local status

  status=$(git status --porcelain) || gt_die "could not inspect worktree status"
  if [[ -n "$status" ]]; then
    gt_die "worktree must be clean"
  fi
}

# @brief Refuse to land from a checkout that Git reaches only through
# GIT_DIR/GIT_WORK_TREE or `core.worktree`, such as a dotfiles checkout of
# $HOME.
# Landing syncs the base into the current checkout and a stack restack checks
# out every child there, behind the back of the tooling that owns it; a Git
# launcher can also route any directory into such a checkout, so landing there
# is rarely deliberate. Refusing before the irreversible merge is safer than
# merging and then skipping the sync. Requires lib/git-tools-base.sh.
# @param $1 1 for a dry run, which reports the refusal it would make.
gt_refuse_external_checkout() {
  local lead=refusing status=0

  [[ "${1:-0}" != 1 ]] || lead="would refuse"
  gt_current_checkout_is_external || status=$?
  case "$status" in
    0)
      gt_die "$lead to land from $GT_WORKTREE_PATH: Git reaches this" \
        "checkout only through GIT_DIR, GIT_WORK_TREE, or core.worktree," \
        "so its own tooling updates it; land from a linked worktree" \
        "(git worktree add) instead"
      ;;
    1) ;;
    *) gt_die "could not inspect current checkout" ;;
  esac
}

# @brief Refuse to land a stack from a checkout that gitTools.managedCheckout
# names. Unlike a single landing, a stack cannot leave the checkout alone: it
# restacks each child there. Requires lib/git-tools-base.sh.
# @param $1 1 for a dry run, which reports the refusal it would make.
gt_refuse_managed_checkout() {
  local lead=refusing status=0

  [[ "${1:-0}" != 1 ]] || lead="would refuse"
  gt_current_checkout_is_managed || status=$?
  case "$status" in
    0)
      gt_die "$lead to land a stack from $GT_WORKTREE_PATH:" \
        "gitTools.managedCheckout leaves this checkout to its own tooling;" \
        "land from a linked worktree (git worktree add) instead"
      ;;
    1) ;;
    *) gt_die "could not inspect current checkout" ;;
  esac
}

# @brief Test whether gh can sign in to the loaded repository's host.
#
# Ask about the account gh would use. The plain check also fails for a stale
# stored login that a valid token variable overrides. gh before 2.57 has no
# --active and rejects it, so ask those versions the plain question.
gt_gh_authenticated() {
  local -x GH_REPO="$GT_CURRENT_REPO_SPEC" GH_HOST="$GT_CURRENT_REPO_HOST"
  gh auth status --active --hostname "$GH_HOST" >/dev/null 2>&1 ||
    gh auth status --hostname "$GH_HOST" >/dev/null 2>&1
}

gt_require_gh() {
  command -v gh >/dev/null 2>&1 ||
    gt_usage_error "gh is not installed or not on PATH"
  gt_load_current_repo_identity ||
    gt_die "could not resolve the current GitHub repository"
  gt_gh_authenticated || gt_die "gh is not authenticated"
}

# @brief Run a gh PR operation pinned to the verified checkout repository.
gt_gh_pr() {
  gt_load_current_repo_identity || return 2
  GH_REPO="$GT_CURRENT_REPO_SPEC" GH_HOST="$GT_CURRENT_REPO_HOST" \
    gh pr "$@" --repo "$GT_CURRENT_REPO_SPEC"
}

# @brief Join hard-wrapped Markdown lines of the text on stdin.
#
# GitHub shows a single newline in a pull request as a line break, so a commit
# body wrapped at 72 columns looks broken there. A line is joined to the one
# above when both are text of one paragraph or list item, the line above has at
# most 100 columns, and the first word would have made it longer than 50: other
# lines end on purpose. In doubt a line stays as it is, for a missing join only
# looks odd while a wrong one can change what a command or a table says.
gt_join_wrapped_lines() {
  # Bytes, so that no awk rejects a text. Some always read UTF-8 characters, so
  # the program must not name single bytes.
  LC_ALL=C awk '
    function indent(s) {
      match(s, /^[ \t]*/)
      s = substr(s, 1, RLENGTH)
      gsub(/\t/, "    ", s)
      return length(s)
    }
    function first_word(s) {
      sub(/^[ \t]+/, "", s)
      sub(/[ \t].*/, "", s)
      return s
    }
    # Without the markers of the list items that start on this line.
    function content(s) {
      while (s ~ /^[ \t]*([-*+]|[0-9]+[.)])[ \t]/)
        sub(/^[ \t]*([-*+]|[0-9]+[.)])[ \t]/, "", s)
      sub(/^[ \t]+/, "", s)
      return s
    }
    function item(s) {
      return s ~ /^[ \t]*([-*+]|[0-9]+[.)])([ \t]|$)/
    }
    # Headings, their underlines, rules, quotes, table rows, link definitions.
    function special(s) {
      return s ~ /^[ \t]*(#+([ \t]|$)|>|[|]|\[[^]]*\]:)/ ||
        s ~ /^[ \t]*(=+|-+|[-*_][ \t]*[-*_][ \t]*[-*_][-*_ \t]*)[ \t]*$/
    }
    # Starts with a sign from U+2010 to U+2FFF, or with an emoji. As strings, the
    # bytes and the characters of UTF-8 have the same order.
    function symbol(s) {
      return s >= "‐" && s < "⿿" || s >= "🀀"
    }
    function opens_fence(s) {
      return s ~ /^(```+[^`]*|~~~+.*)$/
    }
    function table_rule(s) {
      return s ~ /[|]/ && s ~ /-/ && s !~ /[^-|: \t]/
    }
    # One of several lines that each stand for themselves.
    function row(s) {
      s = content(s)
      return s ~ /^[*_]*[A-Z][A-Za-z0-9 _-]*[*_]*:[*_]*([ \t]|$)/ || s ~ /[|]/ ||
        s ~ /^[A-Z][a-z]+ [^ \t]*#[0-9]+[.]?$/
    }
    # A block of HTML: any of these names, or a line that is nothing but one tag.
    # Text that only starts with a tag, such as <b>, is a paragraph.
    function html(s) {
      s = tolower(s)
      return s ~ /^[ \t]*<[!?]/ ||
        s ~ /^[ \t]*<\/?(address|blockquote|center|dd|details|div|dl|dt|h[1-6]|hr|li|ol|p|picture|pre|script|style|summary|table|tbody|td|textarea|tfoot|th|thead|tr|ul)([ \t\/>]|$)/ ||
        (!held && s ~ /^[ \t]*<\/?[a-z][a-z0-9-]*([ \t][^<>]*)?\/?>[ \t]*$/)
    }
    # HTML that goes on over blank lines, up to its own end.
    function html_end(s,   i, n, open, close_mark) {
      s = tolower(s)
      n = split("<!--|<pre|<script|<style|<textarea", open, "|")
      split("-->|</pre>|</script>|</style>|</textarea>", close_mark, "|")
      for (i = 1; i <= n; i++)
        if (index(s, open[i]) && !index(substr(s, index(s, open[i])), close_mark[i]))
          return close_mark[i]
      return ""
    }
    function wrapped(above, below) {
      if (above ~ /(  |\\|<br ?\/?>)$/) return 0
      if (row(above) && row(below)) return 0
      # Tags on lines of their own, such as images below each other.
      if (above ~ />$/ && below ~ /^[ \t]*</) return 0
      # Perhaps the head of a table, which text above it would become part of.
      if (below ~ /[|]/) return 0
      # A commit trailer, or a mark that is no list to Markdown but one to people:
      # "(1)", "a)", a bullet or another symbol.
      if (below ~ /^[ \t]*([A-Z][A-Za-z]*(-[A-Za-z]+)+:[ \t]|[(]?[0-9A-Za-z][)])/ ||
        symbol(first_word(below)))
        return 0
      above = content(above)
      # A bold line is a title of what follows.
      if (above ~ /^[*][*].*[*][*]$/) return 0
      return above ~ /[ \t]/ && length(last) <= 100 &&
        length(last) - indent(last) + 1 + length(first_word(below)) > 50
    }
    function flush() {
      if (held) print text
      held = 0
    }
    # Print a line as it is; the next one does not continue it.
    function keep() {
      flush()
      print $0
    }
    {
      line = $0
      sub(/\r$/, "", line)
      if (fence != "") {
        keep()
        mark = line
        gsub(/[ \t]/, "", mark)
        if (index(mark, fence) == 1 && indent(line) < fence_indent + 4) {
          gsub(substr(fence, 1, 1), "", mark)
          if (mark == "") fence = ""
        }
        next
      }
      if (until != "") {
        keep()
        if (index(tolower(line), until)) until = ""
        next
      }
      if (line ~ /^[ \t]*$/) {
        keep()
        verbatim = table = 0
        next
      }
      # A table, unlike HTML, also ends where a block of code starts.
      if (table && opens_fence(content(line))) verbatim = table = 0
      if (verbatim) {
        keep()
        until = html_end(line)
        next
      }
      # Without text above that it could continue, a line four columns further in
      # than the text around it is code.
      if (!held && indent(line) >= base + 4) {
        keep()
        next
      }
      if (!held && indent(line) < base) base = indent(line)
      mark = content(line)
      if (opens_fence(mark)) {
        match(mark, /^(`+|~+)/)
        fence = substr(mark, 1, RLENGTH)
        fence_indent = indent(line)
        if (item(line)) base = fence_indent + 2
        keep()
        next
      }
      # Text that starts with a tag, but opens a <pre> or a comment further on.
      if (mark ~ /^</ && !html(mark) && html_end(mark) != "") {
        keep()
        until = html_end(mark)
        next
      }
      if (html(mark)) {
        # A comment or <pre> ends with its own mark, other HTML at a blank line.
        verbatim = tolower(mark) !~ /^<(!--|pre|script|style|textarea)/
        keep()
        until = html_end(line)
        next
      }
      if (table_rule(line)) {
        verbatim = table = 1
        keep()
        next
      }
      if (special(line)) {
        if (indent(line) < base) base = indent(line)
        keep()
        next
      }
      if (item(line)) {
        flush()
        base = indent(line) + length(first_word(line)) + 1
        # "-     text": the marker, then code.
        if (line ~ /^[ \t]*([-*+]|[0-9]+[.)])(     |\t\t)/) {
          keep()
          next
        }
      } else if (held && wrapped(last, line)) {
        last = line
        sub(/[ \t\f\r]+$/, "", text)
        line = $0
        sub(/^[ \t]+/, "", line)
        text = text " " line
        next
      } else {
        flush()
      }
      held = 1
      last = line
      text = $0
    }
    END { flush() }
  '
}

# @brief Set REPLY to the pull request text TEXT without hard-wrapped lines.
#
# Falls back to the text itself: how it looks is no reason to fail.
gt_pr_body() {
  REPLY=$(printf '%s\n' "$1" | gt_join_wrapped_lines) && [[ -n "$REPLY" ]] ||
    REPLY=$1
}

gt_current_branch() {
  git symbolic-ref -q --short HEAD 2>/dev/null ||
    gt_usage_error "detached HEAD is not supported"
}

# @brief Print one pull request as a tab-separated record: the target's, or
# the current branch's for an empty target. gh finds the current branch itself
# only without --repo, which gt_gh_pr always passes.
gt_pr_view_tsv() {
  local target="$1" output expected_number="" expected_head=""
  local record_number record_head
  local -a args=(view) record_fields=()
  gt_validate_pr_target_repository "$target" || return 1
  [[ -n "$target" ]] || target=$(git symbolic-ref -q --short HEAD 2>/dev/null) || {
    printf '%s: a detached HEAD has no pull request\n' "$gt_command" >&2
    return 1
  }
  args+=("$target")
  # gh reads a branch named 141 as pull request 141, so the answer for the
  # current branch must name it.
  [[ -n "$1" ]] || {
    expected_head=$target
    target=""
  }

  # Keep field extraction in gh's structured output path. Human PR titles can
  # contain punctuation freely; using tab-separated fields avoids scraping the
  # default presentation output.
  output=$(gt_gh_pr "${args[@]}" \
    --json number,state,isDraft,mergeStateStatus,headRefName,headRefOid,baseRefName,headRepository,isCrossRepository,url,title \
    --jq '[.number,.state,.isDraft,.mergeStateStatus,.headRefName,.headRefOid,.baseRefName,(.headRepository.nameWithOwner // ""),.isCrossRepository,.url,.title] | @tsv') || return 1
  gt_validate_pr_record_tsv "$output" || return 1
  IFS=$'\t' read -r -a record_fields <<<"$output"
  record_number=${record_fields[0]}
  record_head=${record_fields[4]}
  case "$target" in
    http://* | https://*)
      gt_parse_pr_url "$target" || return 1
      expected_number=$GT_PR_URL_NUMBER
      ;;
    *)
      if [[ "$target" =~ ^[1-9][0-9]*$ ]]; then
        expected_number=$target
      elif [[ -n "$target" ]]; then
        gt_valid_branch_name "$target" || return 1
        expected_head=$target
      fi
      ;;
  esac
  [[ -z "$expected_number" || "$record_number" == "$expected_number" ]] || return 1
  [[ -z "$expected_head" || "$record_head" == "$expected_head" ]] || return 1
  printf '%s\n' "$output"
}

gt_pr_list_open_tsv() {
  local output record count=0

  output=$(gt_gh_pr list --state open --limit 201 \
    --json number,state,isDraft,mergeStateStatus,headRefName,headRefOid,baseRefName,headRepository,isCrossRepository,url,title \
    --jq '.[] | [.number,.state,.isDraft,.mergeStateStatus,.headRefName,.headRefOid,.baseRefName,(.headRepository.nameWithOwner // ""),.isCrossRepository,.url,.title] | @tsv') || return 1
  while IFS= read -r record; do
    [[ -n "$record" ]] || continue
    gt_validate_pr_record_tsv "$record" || return 1
    count=$((count + 1))
  done <<<"$output"
  if ((count > 200)); then
    printf 'git-tools: open pull request inventory exceeds 200 entries\n' >&2
    return 1
  fi
  [[ -z "$output" ]] || printf '%s\n' "$output"
}

# @brief Normalize an HTTPS, SSH, or scp-style GitHub repository URL.
# Prints a case-folded host/owner/repository identity.
gt_github_repo_identity_from_url() {
  local url="$1" rest authority host path owner repo userinfo="" normalized

  case "$url" in
    *$'\n'* | *$'\r'* | *$'\t'* | *' '* | *'='* | *'?'* | *'#'*) return 1 ;;
  esac

  case "$url" in
    http://* | https://*)
      rest=${url#*://}
      authority=${rest%%/*}
      [[ "$authority" != "$rest" ]] || return 1
      path=${rest#*/}
      [[ "$authority" != *@* ]] || return 1
      host=$authority
      ;;
    ssh://*)
      rest=${url#ssh://}
      authority=${rest%%/*}
      [[ "$authority" != "$rest" ]] || return 1
      path=${rest#*/}
      host=${authority##*@}
      if [[ "$authority" == *@* ]]; then
        userinfo=${authority%@*}
        [[ "$userinfo" =~ ^[A-Za-z0-9._-]+$ ]] || return 1
      fi
      ;;
    *@*:*)
      authority=${url%%:*}
      path=${url#*:}
      userinfo=${authority%@*}
      host=${authority##*@}
      [[ "$userinfo" =~ ^[A-Za-z0-9._-]+$ ]] || return 1
      ;;
    *) return 1 ;;
  esac
  [[ "$host" =~ ^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$ ]] || return 1
  [[ "$host" != *..* && "$host" != *:* ]] || return 1
  path=${path#/}
  path=${path%/}
  path=${path%.git}
  # owner/repository: a single path segment names no owner, and splitting it
  # would invent one (host/repo/repo).
  [[ "$path" == */* ]] || return 1
  owner=${path%%/*}
  repo=${path#*/}
  [[ -n "$host" && -n "$owner" && -n "$repo" && "$repo" != */* ]] || return 1
  normalized=$(gt_github_name_with_owner "$owner/$repo") || return 1
  gt_lowercase "$host/$normalized"
}

# @brief Normalize the repository identity reached by one Git transport URL.
# HTTPS hosts are already explicit. SSH URLs may name a Host alias, so consult
# OpenSSH's effective configuration and compare the hostname the transport will
# actually use without hard-coding any machine-specific alias names.
gt_github_repo_transport_identity_from_url() {
  local url="$1" identity rest authority ssh_target output key value extra
  local config_status
  local effective_host="" effective_identity hostname_count=0

  identity=$(gt_github_repo_identity_from_url "$url") || return 1
  case "$url" in
    http://* | https://*)
      printf '%s\n' "$identity"
      return 0
      ;;
    ssh://*)
      rest=${url#ssh://}
      authority=${rest%%/*}
      ssh_target=$authority
      ;;
    *@*:*)
      authority=${url%%:*}
      ssh_target=$authority
      ;;
    *) return 1 ;;
  esac

  # Git can replace OpenSSH, or change the argument contract Git uses to invoke
  # it, through either environment or repository configuration. In those cases
  # a plain `ssh -G` probe does not prove where the later push will go. Detect
  # presence rather than non-empty values because even an explicitly empty
  # override changes Git's configuration inputs and should fail closed.
  [[ "${GIT_SSH_COMMAND+x}" != x ]] || return 1
  [[ "${GIT_SSH+x}" != x ]] || return 1
  [[ "${GIT_SSH_VARIANT+x}" != x ]] || return 1
  config_status=0
  git config --get core.sshCommand >/dev/null 2>&1 || config_status=$?
  [[ "$config_status" == 1 ]] || return 1
  config_status=0
  git config --get ssh.variant >/dev/null 2>&1 || config_status=$?
  [[ "$config_status" == 1 ]] || return 1

  # `ssh -G` is a local configuration expansion; it makes no network
  # connection. Preserve the URL username because OpenSSH `Match user` rules can
  # select a different effective hostname. Require exactly one simple hostname
  # so malformed output fails closed rather than weakening routing checks.
  output=$(ssh -G -- "$ssh_target" 2>/dev/null) || return 1
  while IFS=$' \t' read -r key value extra; do
    [[ "$key" == hostname ]] || continue
    [[ -n "$value" && -z "$extra" ]] || return 1
    hostname_count=$((hostname_count + 1))
    effective_host=$value
  done <<<"$output"
  [[ "$hostname_count" == 1 ]] || return 1

  effective_identity=$(gt_github_repo_identity_from_url \
    "https://$effective_host/${identity#*/}.git") || return 1
  printf '%s\n' "$effective_identity"
}

# @brief Print text and a newline, with ASCII capitals in lower case.
# One run normalizes the same few identities dozens of times, nearly always in
# lower case already, and starting a program is slow on macOS. So start `tr` only
# when there is a capital (Bash 3.2 has no `${text,,}`). The letters are spelled
# out because a range such as [A-Z] depends on the locale.
gt_lowercase() {
  case "$1" in
    *[ABCDEFGHIJKLMNOPQRSTUVWXYZ]*)
      printf '%s\n' "$1" | LC_ALL=C tr '[:upper:]' '[:lower:]'
      ;;
    *) printf '%s\n' "$1" ;;
  esac
}

# @brief Succeed when refs/heads/<name> is a well-formed ref.
# Git forbids certain characters, dots in certain places, and empty path
# components. A name of ASCII letters, digits, `-` and `_` in non-empty
# components has none of these, so it is valid without starting Git; Git decides
# about every other name. This is a rule, not a remembered answer.
gt_valid_branch_name() {
  case "$1" in
    "" | /* | */ | *//* | \
      *[!ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_/-]*)
      git check-ref-format "refs/heads/$1" >/dev/null 2>&1
      ;;
    *) return 0 ;;
  esac
}

# @brief Normalize a structured GitHub nameWithOwner value.
gt_github_name_with_owner() {
  local name="$1" owner repo

  [[ "$name" == */* && "$name" != */*/* ]] || return 1
  owner=${name%%/*}
  repo=${name#*/}
  [[ "$owner" =~ ^[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?$ ]] || return 1
  [[ "$repo" =~ ^[A-Za-z0-9._-]+$ && "$repo" != . && "$repo" != .. ]] || return 1
  gt_lowercase "$owner/$repo"
}

# @brief Derive the exact GitHub head-repository identity from structured PR data.
gt_pr_head_repo_identity() {
  local head_repo="$1" pr_url="$2" rest authority host normalized

  normalized=$(gt_github_name_with_owner "$head_repo") || return 1
  case "$pr_url" in
    http://* | https://*)
      rest=${pr_url#*://}
      authority=${rest%%/*}
      [[ "$authority" != "$rest" ]] || return 1
      host=${authority##*@}
      [[ "$authority" != *@* && "$host" != *:* ]] || return 1
      ;;
    *) return 1 ;;
  esac
  gt_lowercase "$host/$normalized"
}

# @brief Parse a GitHub pull request URL without conflating its repository and
# pull request identities. Sets GT_PR_URL_IDENTITY, GT_PR_URL_NUMBER, and whether
# a path follows the number. A suffix is accepted for user-supplied URLs, while
# structured gh output is required to be canonical by the record validator.
gt_parse_pr_url() {
  local url="$1" rest authority host path owner repo marker number suffix=""

  GT_PR_URL_IDENTITY=""
  GT_PR_URL_NUMBER=""
  GT_PR_URL_HAS_SUFFIX=0

  case "$url" in
    http://* | https://*)
      rest=${url#*://}
      authority=${rest%%/*}
      [[ "$authority" != "$rest" ]] || return 1
      host=${authority##*@}
      [[ "$authority" != *@* && "$host" != *:* ]] || return 1
      path=${rest#*/}
      ;;
    *) return 1 ;;
  esac
  owner=${path%%/*}
  path=${path#*/}
  repo=${path%%/*}
  path=${path#*/}
  marker=${path%%/*}
  path=${path#*/}
  if [[ "$path" == */* ]]; then
    number=${path%%/*}
    suffix=${path#*/}
    GT_PR_URL_HAS_SUFFIX=1
  else
    number=$path
  fi
  [[ -n "$owner" && -n "$repo" && "$marker" == pull ]] || return 1
  [[ "$number" =~ ^[1-9][0-9]*$ ]] || return 1
  GT_PR_URL_IDENTITY=$(gt_lowercase "$host/$owner/$repo")
  GT_PR_URL_NUMBER=$number
  # Keep the local referenced so set -u and older ShellCheck versions agree the
  # suffix split is intentional even though callers only need its presence.
  : "$suffix"
}

# @brief Derive a repository identity from a GitHub pull request URL.
gt_pr_repo_identity_from_url() {
  gt_parse_pr_url "$1" || return 1
  printf '%s\n' "$GT_PR_URL_IDENTITY"
}

# @brief Capture the raw gh-resolved repository identity into a caller variable.
# An optional capture function runs in the caller so it can supervise gh
# jobs and handle signals while waiting for them.
_gt_fetch_repo_identity() {
  local destination="$1" capture="${2:-}" identity_tsv
  local -a args=(repo view --json 'nameWithOwner,url' --jq '[.nameWithOwner,.url] | @tsv')

  if [[ -n "$capture" ]]; then
    "$capture" "$destination" "${args[@]}"
    return
  fi
  identity_tsv=$(
    unset GH_REPO GH_HOST
    gh "${args[@]}"
  ) || return 1
  printf -v "$destination" '%s' "$identity_tsv"
}

# @brief Validate one raw identity TSV record and publish the globals.
_gt_apply_repo_identity_tsv() {
  local output="$1" name url extra identity normalized_name identity_name

  IFS=$'\t' read -r name url extra <<<"$output"
  [[ -n "$name" && -n "$url" && -z "$extra" ]] || return 1
  [[ "$output" != *$'\n'* ]] || return 1
  [[ "$name" == */* && "$name" != */*/* ]] || return 1
  identity=$(gt_github_repo_identity_from_url "$url") || return 1
  normalized_name=$(gt_lowercase "$name")
  identity_name=${identity#*/}
  [[ "$identity_name" == "$normalized_name" ]] || return 1
  GT_CURRENT_REPO_IDENTITY=$identity
  GT_CURRENT_REPO_HOST=${identity%%/*}
  GT_CURRENT_REPO_SPEC=$identity
}

# @brief Load the repository selected by gh for the current checkout.
gt_load_current_repo_identity() {
  local output

  [[ -z "${GT_CURRENT_REPO_IDENTITY:-}" ]] || return 0
  _gt_fetch_repo_identity output "${1:-}" || return 1
  _gt_apply_repo_identity_tsv "$output"
}

# Identity cache entry lifetime in seconds. A GitHub-side rename serves the
# previous name until the entry expires; the TTL bounds that staleness while
# local renames and remote edits miss immediately via the cache key.
GT_REPO_IDENTITY_CACHE_TTL=3600

# @brief Load the gh-resolved repository identity with an XDG file cache.
# @param repo_root Absolute worktree root identifying this checkout.
# Read-only callers (repo-state, pr-watch) only. Mutation paths keep resolving
# live so a stale rename can never redirect a push or a PR operation.
# The cache key binds the absolute repo root plus the normalized `git remote
# -v` output, so editing remotes or renaming the checkout misses; the key
# material is stored in the entry and re-verified on read, so even a cksum
# filename collision cannot poison another repository. Only successful
# resolutions are cached; every cache failure falls back to live resolution.
gt_load_current_repo_identity_cached() {
  local repo_root="$1" capture="${2:-}"
  local cache_base cache_dir remotes key_material key_hash cache_file now
  local output

  [[ -z "${GT_CURRENT_REPO_IDENTITY:-}" ]] || return 0
  cache_base="${XDG_CACHE_HOME:-}"
  if [[ -z "$cache_base" && -n "${HOME:-}" ]]; then
    cache_base="$HOME/.cache"
  fi
  if [[ -z "$cache_base" || "$repo_root" == *$'\n'* ]]; then
    gt_load_current_repo_identity "$capture"
    return "$?"
  fi
  remotes=$(git remote -v 2>/dev/null | LC_ALL=C sort -u) || {
    gt_load_current_repo_identity "$capture"
    return "$?"
  }
  key_material="$repo_root"$'\n'"$remotes"
  key_hash=$(printf '%s' "$key_material" | cksum) || key_hash=""
  key_hash=${key_hash%% *}
  [[ "$key_hash" =~ ^[0-9]+$ ]] || {
    gt_load_current_repo_identity "$capture"
    return "$?"
  }
  cache_dir="$cache_base/git-tools/repo-identity"
  cache_file="$cache_dir/$key_hash"
  now=$(date +%s 2>/dev/null) || now=""
  if [[ "$now" =~ ^[0-9]+$ && -f "$cache_file" ]] &&
    output=$(_gt_read_repo_identity_cache "$cache_file" "$key_material" "$now") &&
    [[ -n "$output" ]]; then
    _gt_apply_repo_identity_tsv "$output"
    return "$?"
  fi
  _gt_fetch_repo_identity output "$capture" || return 1
  _gt_apply_repo_identity_tsv "$output" || return 1
  if [[ "$now" =~ ^[0-9]+$ ]] &&
    { [[ -d "$cache_dir" ]] || mkdir -p "$cache_dir" 2>/dev/null; }; then
    _gt_write_repo_identity_cache "$cache_file" "$key_material" "$now" "$output" ||
      true
  fi
  return 0
}

# @brief Print the cached identity TSV when the entry is fresh and keyed.
# Entry layout: write epoch, key-material line count, key-material lines,
# identity TSV. Prints nothing and returns 1 on any mismatch or expiry.
_gt_read_repo_identity_cache() {
  local cache_file="$1" key_material="$2" now="$3"
  local line written count stored_material identity index

  written=""
  count=""
  stored_material=""
  identity=""
  index=0
  while IFS= read -r line || [[ -n "$line" ]]; do
    if [[ "$index" == 0 ]]; then
      written=$line
    elif [[ "$index" == 1 ]]; then
      count=$line
    elif [[ "$count" =~ ^[0-9]+$ ]] && ((index - 2 < count)); then
      if [[ -z "$stored_material" && "$index" == 2 ]]; then
        stored_material=$line
      else
        stored_material="$stored_material"$'\n'"$line"
      fi
    elif [[ -z "$identity" ]]; then
      identity=$line
    else
      return 1
    fi
    index=$((index + 1))
  done <"$cache_file"
  [[ "$written" =~ ^[0-9]+$ ]] || return 1
  [[ "$count" =~ ^[0-9]+$ ]] || return 1
  ((index == count + 3)) || return 1
  [[ -n "$identity" ]] || return 1
  ((now - written >= 0 && now - written < GT_REPO_IDENTITY_CACHE_TTL)) ||
    return 1
  [[ "$stored_material" == "$key_material" ]] || return 1
  printf '%s\n' "$identity"
}

# @brief Persist one cache entry atomically. Best-effort; callers ignore failure.
_gt_write_repo_identity_cache() {
  local cache_file="$1" key_material="$2" now="$3" output="$4"
  local tmp_file line_count

  line_count=$(printf '%s\n' "$key_material" | wc -l)
  line_count=${line_count//[[:space:]]/}
  [[ "$line_count" =~ ^[0-9]+$ && "$line_count" -ge 1 ]] || return 1
  tmp_file=$(mktemp "${cache_file}.tmp.XXXXXX") || return 1
  {
    printf '%s\n' "$now"
    printf '%s\n' "$line_count"
    printf '%s\n' "$key_material"
    printf '%s\n' "$output"
  } >"$tmp_file" || {
    rm -f -- "$tmp_file"
    return 1
  }
  mv -f -- "$tmp_file" "$cache_file"
}

# @brief Load the structured default branch for the already-validated checkout
# repository. The explicit route prevents a foreign remote or ambient gh
# configuration from selecting another repository's default.
gt_load_current_repo_default_branch() {
  local output

  [[ -z "${GT_CURRENT_REPO_DEFAULT_BRANCH:-}" ]] || return 0
  gt_load_current_repo_identity || return 1
  # `gh repo view` accepts its repository as a positional argument. Keep the
  # explicit verified identity instead of relying on cwd inference, while using
  # the real CLI contract rather than a test-only `--repo` spelling.
  output=$(GH_REPO="$GT_CURRENT_REPO_SPEC" GH_HOST="$GT_CURRENT_REPO_HOST" \
    gh repo view "$GT_CURRENT_REPO_SPEC" \
    --json defaultBranchRef \
    --jq '.defaultBranchRef.name // ""') || return 1
  [[ -n "$output" && "$output" != *$'\n'* ]] || return 1
  gt_valid_branch_name "$output" || return 1
  # shellcheck disable=SC2034 # consumed by git-pr-open after dynamic source
  GT_CURRENT_REPO_DEFAULT_BRANCH=$output
}

# @brief Validate a URL target before asking gh to resolve a pull request.
# Returns 1 for a foreign or malformed URL and 2 when current identity fails.
gt_validate_pr_target_repository() {
  local target="$1" identity

  case "$target" in
    http://* | https://*) ;;
    *) return 0 ;;
  esac
  identity=$(gt_pr_repo_identity_from_url "$target") || return 1
  gt_load_current_repo_identity || return 2
  [[ "$identity" == "$GT_CURRENT_REPO_IDENTITY" ]]
}

# @brief Validate the canonical URL returned in structured PR data.
gt_validate_pr_url_repository() {
  local url="$1" identity

  identity=$(gt_pr_repo_identity_from_url "$url") || return 1
  gt_load_current_repo_identity || return 2
  [[ "$identity" == "$GT_CURRENT_REPO_IDENTITY" ]]
}

# @brief Validate that one structured PR record belongs to this checkout.
gt_validate_pr_record_tsv() {
  local record="$1" rest field current_name head_name
  local number state draft merge_state head head_oid base head_repo cross url title
  local -a fields=()

  [[ -n "$record" && "$record" != *$'\n'* ]] || return 1
  rest=$record
  while [[ "$rest" == *$'\t'* ]]; do
    field=${rest%%$'\t'*}
    fields+=("$field")
    rest=${rest#*$'\t'}
  done
  fields+=("$rest")
  ((${#fields[@]} == 11)) || return 1
  number=${fields[0]}
  state=${fields[1]}
  draft=${fields[2]}
  merge_state=${fields[3]}
  head=${fields[4]}
  head_oid=${fields[5]}
  base=${fields[6]}
  head_repo=${fields[7]}
  cross=${fields[8]}
  url=${fields[9]}
  title=${fields[10]}

  [[ "$number" =~ ^[1-9][0-9]*$ ]] || return 1
  [[ "$head_oid" =~ ^([0-9a-f]{40}|[0-9a-f]{64})$ ]] || return 1
  [[ -n "$state" && -n "$merge_state" && -n "$head" && -n "$base" ]] || return 1
  case "$draft" in true | false) ;; *) return 1 ;; esac
  case "$cross" in true | false) ;; *) return 1 ;; esac
  gt_valid_branch_name "$head" || return 1
  gt_valid_branch_name "$base" || return 1

  gt_load_current_repo_identity || return 1
  current_name=${GT_CURRENT_REPO_IDENTITY#*/}
  head_name=$(gt_github_name_with_owner "$head_repo") || return 1
  case "$cross" in
    false)
      [[ "$head_name" == "$current_name" && "$head" != "$base" ]] || return 1
      ;;
    true)
      [[ "$head_name" != "$current_name" ]] || return 1
      ;;
  esac

  gt_parse_pr_url "$url" || return 1
  [[ "$GT_PR_URL_HAS_SUFFIX" == 0 ]] || return 1
  [[ "$GT_PR_URL_IDENTITY" == "$GT_CURRENT_REPO_IDENTITY" ]] || return 1
  [[ "$GT_PR_URL_NUMBER" == "$number" ]] || return 1
  : "$title"
}

# @brief Print the mutation-relevant identity and topology of one validated PR
# record: number, head, head OID, base, normalized head repository,
# cross-repository flag, and canonical URL.
gt_pr_record_topology_tsv() {
  local record="$1" number state draft merge_state head head_oid base head_repo cross url title
  local normalized_head_repo

  gt_validate_pr_record_tsv "$record" || return 1
  IFS=$'\t' read -r number state draft merge_state head head_oid base head_repo \
    cross url title <<<"$record"
  normalized_head_repo=$(gt_github_name_with_owner "$head_repo") || return 1
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
    "$number" "$head" "$head_oid" "$base" "$normalized_head_repo" "$cross" "$url"
  : "$state" "$draft" "$merge_state" "$title"
}

# @brief Build a canonical topology record from fields already carried by a
# stack handoff. Validation is shared with ordinary gh records.
gt_pr_topology_tsv() {
  local number="$1" head="$2" head_oid="$3" base="$4" head_repo="$5"
  local cross="$6" url="$7"
  local record

  record=$(printf '%s\tOPEN\tfalse\tCLEAN\t%s\t%s\t%s\t%s\t%s\t%s\texpected' \
    "$number" "$head" "$head_oid" "$base" "$head_repo" "$cross" "$url")
  gt_pr_record_topology_tsv "$record"
}

# @brief Require a live validated PR record to match an expected canonical
# topology string exactly.
gt_pr_record_matches_topology() {
  local record="$1" expected="$2" actual
  local number head head_oid base head_repo cross url extra canonical_expected

  [[ -n "$expected" && "$expected" != *$'\n'* ]] || return 1
  IFS=$'\t' read -r number head head_oid base head_repo cross url extra <<<"$expected"
  [[ -n "$number" && -n "$head" && -n "$head_oid" && -n "$base" && -n "$head_repo" &&
    -n "$cross" && -n "$url" && -z "$extra" ]] || return 1
  canonical_expected=$(gt_pr_topology_tsv \
    "$number" "$head" "$head_oid" "$base" "$head_repo" "$cross" "$url") || return 1
  actual=$(gt_pr_record_topology_tsv "$record") || return 1
  [[ "$actual" == "$canonical_expected" ]]
}

# @brief Require two independently read PR records to describe the same
# mutation-relevant identity and topology.
gt_pr_records_match_topology() {
  local first second

  first=$(gt_pr_record_topology_tsv "$1") || return 1
  second=$(gt_pr_record_topology_tsv "$2") || return 1
  [[ "$first" == "$second" ]]
}

# @brief Resolve one configured fetch remote whose sole effective URL maps to
# the current checkout repository. Sets GT_REPO_FETCH_REMOTE and
# GT_REPO_FETCH_REMOTE_URL. Returns 1 when no unique mapping exists and 2 when
# Git cannot inspect remote configuration.
gt_find_current_repo_fetch_remote() {
  local records remote urls identity match="" match_url="" matches=0
  local urls_rc

  GT_REPO_FETCH_REMOTE=""
  GT_REPO_FETCH_REMOTE_URL=""
  gt_load_current_repo_identity || return 2
  records=$(git remote) || return 2
  while IFS= read -r remote; do
    [[ -n "$remote" && "$remote" != "." ]] || continue
    urls_rc=0
    urls=$(git remote get-url --all "$remote" 2>/dev/null) || urls_rc=$?
    [[ "$urls_rc" == 0 ]] || return 2
    [[ -n "$urls" && "$urls" != *$'\n'* ]] || continue
    identity=$(gt_github_repo_transport_identity_from_url "$urls") || continue
    [[ "$identity" == "$GT_CURRENT_REPO_IDENTITY" ]] || continue
    matches=$((matches + 1))
    match=$remote
    match_url=$urls
  done <<<"$records"

  [[ "$matches" == 1 && -n "$match" ]] || return 1
  # Consumed by PR command scripts after this sourced helper returns.
  # shellcheck disable=SC2034
  GT_REPO_FETCH_REMOTE=$match
  # shellcheck disable=SC2034
  GT_REPO_FETCH_REMOTE_URL=$match_url
}

# @brief Resolve the feature branch's push target independently of the base
# branch. Prefer explicit push configuration; with no preference, accept only a
# single configured remote. Sets the named remote, its captured expanded URL,
# and normalized GitHub repository identity.
gt_find_branch_push_remote() {
  local branch="$1" preferred="" status=0 records remote candidate=""
  local candidate_url="" configured expanded configured_identity expanded_identity matches=0

  GT_BRANCH_PUSH_REMOTE=""
  GT_BRANCH_PUSH_REPO_IDENTITY=""
  GT_BRANCH_PUSH_REMOTE_URL=""
  preferred=$(git config "branch.$branch.pushRemote" 2>/dev/null) || status=$?
  [[ "$status" == 0 || "$status" == 1 ]] || return 2
  if [[ -z "$preferred" ]]; then
    status=0
    preferred=$(git config remote.pushDefault 2>/dev/null) || status=$?
    [[ "$status" == 0 || "$status" == 1 ]] || return 2
  fi
  if [[ -z "$preferred" ]]; then
    status=0
    preferred=$(git config "branch.$branch.remote" 2>/dev/null) || status=$?
    [[ "$status" == 0 || "$status" == 1 ]] || return 2
  fi
  [[ "$preferred" != . ]] || return 1

  records=$(git remote) || return 2
  while IFS= read -r remote; do
    [[ -n "$remote" && "$remote" != "." ]] || continue
    [[ -z "$preferred" || "$remote" == "$preferred" ]] || continue
    status=0
    configured=$(git config --get-all "remote.$remote.pushurl" 2>/dev/null) || status=$?
    if [[ "$status" == 1 ]]; then
      status=0
      configured=$(git config --get-all "remote.$remote.url" 2>/dev/null) || status=$?
    fi
    [[ "$status" == 0 ]] || return 2
    [[ -n "$configured" && "$configured" != *$'\n'* ]] || continue
    configured_identity=$(gt_github_repo_transport_identity_from_url \
      "$configured") || continue
    expanded=$(git remote get-url --push --all "$remote" 2>/dev/null) || return 2
    [[ -n "$expanded" && "$expanded" != *$'\n'* ]] || continue
    expanded_identity=$(gt_github_repo_transport_identity_from_url \
      "$expanded") || continue
    [[ "$configured_identity" == "$expanded_identity" ]] || continue
    matches=$((matches + 1))
    candidate=$remote
    candidate_url=$expanded
    # shellcheck disable=SC2034 # consumed by git-pr-open after dynamic source
    GT_BRANCH_PUSH_REPO_IDENTITY=$expanded_identity
  done <<<"$records"

  [[ "$matches" == 1 && -n "$candidate" ]] || return 1
  # shellcheck disable=SC2034 # consumed by git-pr-open after dynamic source
  GT_BRANCH_PUSH_REMOTE=$candidate
  # shellcheck disable=SC2034 # consumed by git-pr-open after dynamic source
  GT_BRANCH_PUSH_REMOTE_URL=$candidate_url
}

# @brief Resolve one configured remote only when its sole push target maps to
# the structured PR head repository. Sets GT_PR_HEAD_REMOTE and the validated,
# once-expanded GT_PR_HEAD_REMOTE_URL; returns 1 when no exact mapping exists
# and 2 when Git cannot inspect remote configuration.
gt_find_pr_head_remote() {
  local head="$1" head_repo="$2" pr_url="$3"
  local expected preferred preferred_rc=0 records remote match="" match_url="" matches=0
  local configured configured_rc expanded expanded_rc identity

  GT_PR_HEAD_REMOTE=""
  GT_PR_HEAD_REMOTE_URL=""
  expected=$(gt_pr_head_repo_identity "$head_repo" "$pr_url") || return 1
  preferred=$(git config "branch.$head.remote" 2>/dev/null) || preferred_rc=$?
  [[ "$preferred_rc" == 0 || "$preferred_rc" == 1 ]] || return 2
  records=$(git remote) || return 2

  while IFS= read -r remote; do
    [[ -n "$remote" && "$remote" != "." ]] || continue
    configured_rc=0
    configured=$(git config --get-all "remote.$remote.pushurl" 2>/dev/null) ||
      configured_rc=$?
    if [[ "$configured_rc" == 1 ]]; then
      configured_rc=0
      configured=$(git config --get-all "remote.$remote.url" 2>/dev/null) ||
        configured_rc=$?
    fi
    [[ "$configured_rc" == 0 ]] || {
      [[ "$configured_rc" == 1 ]] && continue
      return 2
    }
    [[ -n "$configured" && "$configured" != *$'\n'* ]] || continue
    identity=$(gt_github_repo_transport_identity_from_url "$configured") ||
      continue
    [[ "$identity" == "$expected" ]] || continue

    expanded_rc=0
    expanded=$(git remote get-url --push --all "$remote" 2>/dev/null) ||
      expanded_rc=$?
    [[ "$expanded_rc" == 0 ]] || return 2
    [[ -n "$expanded" && "$expanded" != *$'\n'* ]] || continue
    identity=$(gt_github_repo_transport_identity_from_url "$expanded") ||
      continue
    [[ "$identity" == "$expected" ]] || continue
    matches=$((matches + 1))
    if [[ -z "$match" || "$remote" == "$preferred" ]]; then
      match=$remote
      match_url=$expanded
    fi
  done <<<"$records"

  [[ "$matches" == 1 && -n "$match" ]] || return 1
  # Consumed by PR command scripts after this sourced helper returns.
  # shellcheck disable=SC2034
  GT_PR_HEAD_REMOTE=$match
  # shellcheck disable=SC2034
  GT_PR_HEAD_REMOTE_URL=$match_url
}

# @brief Print a pull request's checks as none, no-ci, fail, pending, or pass.
# @param $1 Pull request target. @param $2 Optional head commit OID the caller
# will act on.
# When this token may not read the checks, judges them through the Actions API
# instead (see _gt_pr_checks_actions_status). `no-ci` replaces `none` only when
# a head OID is given, GitHub itself answered (never after the Actions API
# fallback, which cannot see every check), and the repository runs no CI for
# that head (see _gt_pr_checks_no_ci).
gt_pr_checks_status() {
  local target="$1" head="${2:-}"
  local output status fallback
  local -a args=(checks)
  # shellcheck disable=SC2016 # `$buckets` is jq state inside gh's --jq filter.
  local check_state_filter='[.[].bucket] as $buckets | if any($buckets[]; . != "pass" and . != "skipping" and . != "fail" and . != "cancel" and . != "pending") then error("unknown check bucket") elif ($buckets | length) == 0 then "none" elif any($buckets[]; . == "fail" or . == "cancel") then "fail" elif any($buckets[]; . == "pending") then "pending" else "pass" end'
  gt_validate_pr_target_repository "$target" || return 1
  [[ -z "$target" ]] || args+=("$target")

  set +e
  output=$(
    gt_gh_pr "${args[@]}" \
      --json bucket \
      --jq "$check_state_filter" 2>&1
  )
  status=$?
  set -e

  # gh answers "no checks" either as an empty list or, on some versions, as an
  # error naming them; both are GitHub's own answer, so both may become no-ci.
  case "$status:$output" in
    [08]:* | *:*"no checks reported"*)
      [[ "$status" == [08] ]] || output=none
      if [[ "$output" == none && -n "$head" ]] && _gt_pr_checks_no_ci "$target" "$head"; then
        output=no-ci
      fi
      printf '%s\n' "$output"
      return 0
      ;;
  esac
  fallback=0
  _gt_pr_checks_actions_status "$target" || fallback=$?
  [[ "$fallback" != 0 ]] || return 0
  printf '%s\n' "$output" >&2
  [[ "$fallback" != 1 ]] || return 1
  return "$status"
}

# @brief Judge one pull request's checks through the Actions API when GitHub
# refuses this token its checks.
# Only the snapshot query's structured `checks-forbidden` class turns this
# on, never gh's error text. Prints none, fail, pending, or pass and returns
# 0. Returns 1 when the checks are forbidden but the Actions read failed (a
# rate limit or a refusal included: never a guess), 2 when the checks are not
# forbidden or that could not be told, so the caller keeps its own failure.
#
# The mapping is stateless: a failure is final at once, and anything still
# running is pending. Check runs from other apps are invisible here, so `pass`
# under an UNSTABLE merge state is reported as pending; callers that land
# also require a CLEAN merge state, which counts every check.
#
# Runs in a subshell: the snapshot library, its temporary directory, and the
# traps that remove that directory on exit and on signals stay out of the
# caller.
_gt_pr_checks_actions_status() (
  target="$1"
  trap '[[ -z "${GT_PR_SNAPSHOT_TMP:-}" ]] || rm -rf -- "$GT_PR_SNAPSHOT_TMP"' EXIT
  trap 'exit 129' HUP
  trap 'exit 130' INT
  trap 'exit 143' TERM

  case "$target" in
    http://* | https://*)
      gt_parse_pr_url "$target" || exit 2
      number=$GT_PR_URL_NUMBER
      ;;
    *)
      [[ "$target" =~ ^[1-9][0-9]{0,9}$ ]] || exit 2
      number=$target
      ;;
  esac
  gt_load_current_repo_identity >/dev/null 2>&1 || exit 2
  if ! declare -F gt_pr_actions_commit >/dev/null; then
    # shellcheck source=lib/git-tools-pr-snapshot.sh
    . "$_gt_pr_lib_dir/git-tools-pr-snapshot.sh" || exit 2
  fi
  # shellcheck disable=SC2034 # read by the snapshot library
  GT_PR_CALL_TIMEOUT=0
  GT_PR_SNAPSHOT_CHECKS=1
  gt_pr_snapshot tojson "$number" || exit 2
  [[ "$GT_PR_RESPONSE_CLASS" == checks-forbidden ]] || exit 2
  if ! command -v jq >/dev/null 2>&1; then
    gt_say "checks unreadable with this token; install jq to read them through the Actions API"
    exit 1
  fi
  gt_say "checks unreadable with this token; reading them through the Actions API"
  # The refusal still carries the pull request's own fields; only when it
  # lacks one this needs are they read again, without the checks.
  response=$GT_PR_RESPONSE_BODY
  if ! printf '%s\n' "$response" | jq -e '.data.repository.p00
    | (.state | type == "string") and (.headRefOid | type == "string")
      and (.mergeStateStatus | type == "string")' >/dev/null 2>&1; then
    # shellcheck disable=SC2034 # read by the library's query builder
    GT_PR_SNAPSHOT_CHECKS=0
    gt_pr_snapshot tojson "$number" || exit 1
    if [[ "$GT_PR_RESPONSE_CLASS" != ok ]]; then
      gt_say "could not read pull request #$number ($GT_PR_RESPONSE_CLASS)"
      exit 1
    fi
    response=$GT_PR_RESPONSE_BODY
  fi
  heads=$(gt_pr_actions_heads "$response") || exit 1
  pairs=()
  if [[ -n "$heads" ]]; then
    read -r alias sha <<<"$heads"
    if ! gt_pr_actions_commit "$sha"; then
      gt_say "could not read checks through the Actions API ($GT_PR_RESPONSE_CLASS${GT_PR_RESPONSE_MESSAGE:+: $GT_PR_RESPONSE_MESSAGE})"
      exit 1
    fi
    pairs=("$alias" "$GT_PR_ACTIONS_COMMIT")
  fi
  records=$(gt_pr_actions_classify "$response" ${pairs[@]+"${pairs[@]}"}) || exit 1
  record=${records%%$'\n'*}
  [[ "$record" == "pr p00 "* && " $record " == *" num=$number "* ]] || exit 1
  checks="" zero="" mss=""
  read -r -a tokens <<<"$record"
  for token in "${tokens[@]}"; do
    case "$token" in
      checks=*) checks=${token#checks=} ;;
      zero=*) zero=${token#zero=} ;;
      mss=*) mss=${token#mss=} ;;
    esac
  done
  case "$checks:$zero" in
    fail-running:* | fail-completed:* | too-many:* | *:fail) state=fail ;;
    pending:* | *:pending | *:approval) state=pending ;;
    pass:-) state=pass ;;
    none:-) state=none ;;
    *) exit 1 ;;
  esac
  [[ "$state:$mss" != pass:UNSTABLE ]] || state=pending
  printf '%s\n' "$state"
)

# @brief Judge, in a subshell, whether a pull request whose checks GitHub
# reported as none is in a repository that runs no CI for this head.
# Succeeds only when one snapshot of the pull request and one CI probe agree
# (gt_pr_no_ci): open, no checks for exactly that head, and no workflow files
# at the head, base branch tip, or default branch tip. Any failure (a read,
# the classifier, a head that moved) is silent and fails, leaving `none`.
# Like _gt_pr_checks_actions_status, the snapshot library, its temporary
# directory, and the traps that remove it stay out of the caller.
_gt_pr_checks_no_ci() (
  target="$1"
  head="$2"
  # The snapshot library sets GT_PR_SNAPSHOT_TMP in this same subshell.
  # shellcheck disable=SC2031
  trap '[[ -z "${GT_PR_SNAPSHOT_TMP:-}" ]] || rm -rf -- "$GT_PR_SNAPSHOT_TMP"' EXIT
  trap 'exit 129' HUP
  trap 'exit 130' INT
  trap 'exit 143' TERM

  case "$target" in
    http://* | https://*)
      gt_parse_pr_url "$target" || exit 1
      number=$GT_PR_URL_NUMBER
      ;;
    *)
      [[ "$target" =~ ^[1-9][0-9]{0,9}$ ]] || exit 1
      number=$target
      ;;
  esac
  gt_load_current_repo_identity >/dev/null 2>&1 || exit 1
  if ! declare -F gt_pr_no_ci >/dev/null; then
    # shellcheck source=lib/git-tools-pr-snapshot.sh
    . "$_gt_pr_lib_dir/git-tools-pr-snapshot.sh" || exit 1
  fi
  # shellcheck disable=SC2034 # read by the snapshot library
  GT_PR_CALL_TIMEOUT=0
  # shellcheck disable=SC2034 # read by the snapshot library
  GT_PR_SNAPSHOT_CHECKS=1
  gt_pr_snapshot "$GT_PR_CHECKS_JQ" "$number" >/dev/null 2>&1 || exit 1
  [[ "$GT_PR_RESPONSE_CLASS" == ok ]] || exit 1
  record=${GT_PR_RESPONSE_BODY%%$'\n'*}
  [[ "$record" == "pr p00 "* && " $record " == *" num=$number "* ]] || exit 1
  # Spend no probe on a pull request that cannot be no-ci (merged, closed,
  # with checks, or judged for another head); gt_pr_no_ci decides it anyway.
  # Each token on its own: the record's field order is the classifier's.
  for token in state=OPEN "head=$head" headmatch=yes checks=none zero=-; do
    [[ " $record " == *" $token "* ]] || exit 1
  done
  base=""
  read -r -a tokens <<<"$record"
  for token in "${tokens[@]}"; do
    [[ "$token" != base=* ]] || base=${token#base=}
  done
  gt_pr_ci_probe "$head" "$base" >/dev/null 2>&1 || exit 1
  [[ "$GT_PR_RESPONSE_CLASS" == ok ]] || exit 1
  gt_pr_no_ci "$record" "${GT_PR_RESPONSE_BODY%%$'\n'*}" "$head"
)

gt_checks_ready_state() {
  local state="$1"

  # Keep merge/readiness control flow on a small internal enum generated by
  # `gh --jq`, not on a best-effort parse of rendered JSON. Unknown states fail
  # closed so a GitHub schema/filter change cannot silently approve a PR.
  case "$state" in
    none | no-ci | fail | pending | pass)
      printf '%s\n' "$state"
      ;;
    *)
      gt_die "could not parse pull request check status"
      ;;
  esac
}

# @brief Succeed when a checks state lets a pull request land: its checks
# passed, or its repository runs no CI. Every readiness gate (pr-land,
# pr-land-stack, pr-ready, pr-stack) asks this one question.
gt_checks_landable() {
  case "$1" in
    pass | no-ci) return 0 ;;
    *) return 1 ;;
  esac
}

gt_bool() {
  case "$1" in
    true | TRUE | 1) return 0 ;;
    *) return 1 ;;
  esac
}

# @brief Load open PRs once for repeated by-branch lookups.
# Best-effort: GitHub data is optional, so a missing or unauthenticated gh
# leaves GT_PR_AVAILABLE=false and callers fall back to local-only output.
# Sets GT_PR_AVAILABLE and caches records in GT_PR_RECORDS.
gt_pr_load() {
  GT_PR_AVAILABLE=false
  GT_PR_RECORDS=""

  command -v gh >/dev/null 2>&1 || return 0
  gt_load_current_repo_identity >/dev/null 2>&1 || return 0
  gt_gh_authenticated || return 0

  # A listing that failed says nothing about which branches have a PR.
  if ! GT_PR_RECORDS=$(gt_pr_list_open_tsv 2>/dev/null); then
    GT_PR_RECORDS=""
    gt_say "could not list pull requests; the report leaves them out"
    return 0
  fi
  GT_PR_AVAILABLE=true
}

# @brief Print the open PR number whose head ref is the given branch.
# Requires a prior gt_pr_load. Returns 1 when no PR matches or PR data is
# unavailable.
gt_pr_number_for_branch() {
  local branch="$1" number head

  [[ "${GT_PR_AVAILABLE:-false}" == true ]] || return 1
  [[ -n "${GT_PR_RECORDS:-}" ]] || return 1

  # gt_pr_list_open_tsv fields: number, state, isDraft, mergeStateStatus,
  # headRefName, headRefOid, base, head repository, cross-repository flag, URL,
  # and title.
  while IFS=$'\t' read -r number _ _ _ head _; do
    [[ "$head" == "$branch" ]] || continue
    printf '%s\n' "$number"
    return 0
  done <<<"$GT_PR_RECORDS"

  return 1
}
