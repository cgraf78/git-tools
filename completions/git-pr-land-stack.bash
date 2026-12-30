# Bash completion for git-pr-land-stack
# shellcheck shell=bash disable=SC2207,SC2016

_git_pr_land_stack_refs() {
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

_git_pr_land_stack() {
  local cur prev
  COMPREPLY=()
  cur="${COMP_WORDS[COMP_CWORD]}"
  prev="${COMP_WORDS[COMP_CWORD - 1]}"

  case "$prev" in
    -m | --method)
      COMPREPLY=($(compgen -W "squash merge rebase" -- "$cur"))
      return
      ;;
    --check-timeout | --check-interval)
      return
      ;;
  esac

  if [[ "$cur" == -* ]]; then
    COMPREPLY=($(compgen -W "-m --method --keep-branch --check-timeout --check-interval -n --dry-run -h --help" -- "$cur"))
    return
  fi

  _git_tools_complete_names "$cur" _git_pr_land_stack_refs
}

complete -F _git_pr_land_stack git-pr-land-stack
