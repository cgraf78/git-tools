# Bash completion for git-pr-open
# shellcheck shell=bash disable=SC2207,SC2016

_git_pr_open_refs() {
  git for-each-ref --format='%(refname:short)' refs/heads refs/remotes 2>/dev/null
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

_git_pr_open() {
  local cur
  COMPREPLY=()
  cur="${COMP_WORDS[COMP_CWORD]}"

  case "${COMP_WORDS[$((COMP_CWORD - 1))]}" in
    --base | -B | --head | -H)
      _git_tools_complete_names "$cur" _git_pr_open_refs
      return
      ;;
    --expect-head | --expect-repo)
      # These lease values come from orchestration rather than branch-name
      # completion, so avoid offering unrelated refs or flags as their value.
      return
      ;;
  esac

  COMPREPLY=($(compgen -W "-t --title -b --body -F --body-file -B --base -H --head --expect-head --expect-repo -d --draft --fill --fill-first --fill-verbose --no-maintainer-edit -n --dry-run -h --help" -- "$cur"))
}

complete -F _git_pr_open git-pr-open
