#!/usr/bin/env bash
# Setup, assertions, and fixtures shared by the parts of test/git-cleanup-repo-test.
#
# Each part is its own program: it sources this file first, builds every
# repository it uses, and ends with `gt_test_part_finish`. Parts run side
# by side, so nothing here may touch a path outside `_suite_tmp_root`.
# shellcheck disable=SC2034 # the parts read what this file sets.

set -uo pipefail

# Bash can neither trap nor reset a signal that was ignored when it started,
# and the signal-interruption cases need TERM to reach their handlers (a
# parent process can start the suite with TERM ignored). Re-exec once with the default action where env supports that (GNU
# coreutils 8.31 or newer); elsewhere those cases are skipped below.
if [[ -n "$(trap -p TERM)" && -z "${GIT_TOOLS_TEST_SIGNAL_RESET:-}" ]] &&
  env --default-signal=TERM true 2>/dev/null; then
  export GIT_TOOLS_TEST_SIGNAL_RESET=1
  # The new shell would source the startup file again.
  unset BASH_ENV ENV
  exec env --default-signal=TERM "$BASH" "$0" "$@"
fi
_term_ignored=0
[[ -z "$(trap -p TERM)" ]] || _term_ignored=1

ROOT=$(CDPATH='' cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
PATH="$ROOT/bin:$PATH"
export NO_COLOR=1
GIT_TOOLS_TEST_REAL_GIT=${GIT_TOOLS_TEST_REAL_GIT:-$(type -a -p git | tail -n 1)}
GIT_TOOLS_TEST_REAL_GREP=$(type -a -p grep | tail -n 1)
export GIT_TOOLS_TEST_REAL_GIT GIT_TOOLS_TEST_REAL_GREP

_failures=0
# shellcheck source=test/lib/suite-parts.sh
. "$ROOT/test/lib/suite-parts.sh" || exit 1
_suite_tmp_root=$(mktemp -d "${TMPDIR:-/tmp}/git-cleanup-repo-test.XXXXXX") ||
  exit 1

_tmpdir() {
  local path

  path=$(mktemp -d "$_suite_tmp_root/fixture.XXXXXX") || return 1
  (cd -P -- "$path" && pwd -P)
}

_bg_pids=()
_cleanup() {
  local status=$? pid # On its own line, `local` would set $? to 0.

  status=$(gt_test_part_exit_status "$status")
  trap - EXIT HUP INT TERM
  # Parked processes from the in-use cases must not outlive an interrupted run.
  for pid in ${_bg_pids[@]+"${_bg_pids[@]}"}; do
    kill "$pid" 2>/dev/null
  done
  rm -rf -- "$_suite_tmp_root" || status=1
  exit "$status"
}
trap _cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

# Run every case against the real Git with private configuration. A Git
# launcher earlier on PATH, or the caller's global, system, or XDG settings
# (hooks, ignore rules, default branch), must not influence fixtures or the tool.
# shellcheck source=test/lib/hermetic-git.sh
. "$ROOT/test/lib/hermetic-git.sh" || exit 1
mkdir "$_suite_tmp_root/bin" "$_suite_tmp_root/home" || exit 1
_hermetic_bin=$(gt_test_git_bin "$_suite_tmp_root/bin") || exit 1
# Inherited Git variables (repository-local ones from a hook or alias,
# command-scope configuration, templates, ref namespaces) and a BASH_ENV that
# every child bash sources would retarget or reconfigure fixtures and tools.
# GIT_TOOLS_TEST_* are the suites' own settings.
while IFS= read -r _name; do
  case "$_name" in
    GIT_TOOLS_TEST_*) ;;
    GIT_*) unset "$_name" ;;
  esac
done < <(compgen -e)
unset BASH_ENV _name
gt_test_start_dir "$_suite_tmp_root" || exit 1
# Fake `git` programs on PATH inject failures below, so the tools must use PATH
# Git instead of Git's own binary; the cases that test that lookup unset this.
export GIT_TOOLS_TEST_PATH_GIT=1
export HOME="$_suite_tmp_root/home"
export XDG_CONFIG_HOME="$HOME/.config"
export GIT_CONFIG_NOSYSTEM=1
export GIT_CONFIG_GLOBAL="$HOME/.gitconfig"
PATH="$_hermetic_bin:$ROOT/bin:$PATH"

_pass() {
  printf 'ok - %s\n' "$1"
}

_fail() {
  printf 'not ok - %s\n' "$1" >&2
  _failures=$((_failures + 1))
}

_assert_eq() {
  local name="$1"
  local expected="$2"
  local actual="$3"

  if [[ "$actual" == "$expected" ]]; then
    _pass "$name"
  else
    _fail "$name"
    printf '  expected: %q\n' "$expected" >&2
    printf '  actual:   %q\n' "$actual" >&2
  fi
}

_assert_contains() {
  local name="$1"
  local needle="$2"
  local haystack="$3"

  if [[ "$haystack" == *"$needle"* ]]; then
    _pass "$name"
  else
    _fail "$name"
    printf '  expected output to contain: %s\n' "$needle" >&2
    printf '  actual output:\n%s\n' "$haystack" >&2
  fi
}

_assert_not_contains() {
  local name="$1"
  local needle="$2"
  local haystack="$3"

  if [[ "$haystack" != *"$needle"* ]]; then
    _pass "$name"
  else
    _fail "$name"
    printf '  expected output NOT to contain: %s\n' "$needle" >&2
    printf '  actual output:\n%s\n' "$haystack" >&2
  fi
}

_assert_occurrences() {
  local name="$1" expected="$2" needle="$3" haystack="$4"
  local count=0 remainder="$haystack"

  while [[ "$remainder" == *"$needle"* ]]; do
    remainder=${remainder#*"$needle"}
    count=$((count + 1))
  done
  _assert_eq "$name" "$expected" "$count"
}

_mode() {
  stat -c '%a' "$1" 2>/dev/null || stat -f '%Lp' "$1"
}

_file_fingerprint() {
  local path="$1" metadata

  if [[ ! -e "$path" && ! -L "$path" ]]; then
    printf 'absent\n'
    return 0
  fi
  metadata=$(stat -c '%f %s %y' "$path" 2>/dev/null ||
    stat -f '%p %z %m' "$path") || return 1
  printf '%s ' "$metadata"
  cksum <"$path"
}

_file_bytes() {
  local path="$1"

  if [[ ! -e "$path" && ! -L "$path" ]]; then
    printf 'absent\n'
    return 0
  fi
  cksum <"$path"
}

_refs_snapshot() {
  local git_dir="$1" path

  while IFS= read -r path; do
    printf '%s ' "${path#"$git_dir"/}"
    _file_fingerprint "$path"
  done < <(find "$git_dir/refs" -type f -print | LC_ALL=C sort)
  printf 'HEAD '
  _file_fingerprint "$git_dir/HEAD"
  printf 'packed-refs '
  _file_fingerprint "$git_dir/packed-refs"
  if [[ -d "$git_dir/worktrees" ]]; then
    while IFS= read -r path; do
      printf '%s ' "${path#"$git_dir"/}"
      _file_fingerprint "$path"
    done < <(find "$git_dir/worktrees" -type f -print | LC_ALL=C sort)
  fi
}

_worktree_snapshot() {
  local repo="$1" path

  while IFS= read -r path; do
    printf '%s ' "${path#"$repo"/}"
    _file_fingerprint "$path"
  done < <(find "$repo" -path "$repo/.git" -prune -o -type f -print |
    LC_ALL=C sort)
}

_refs_bytes_snapshot() {
  local git_dir="$1" path

  while IFS= read -r path; do
    printf '%s ' "${path#"$git_dir"/}"
    _file_bytes "$path"
  done < <(find "$git_dir/refs" -type f -print | LC_ALL=C sort)
  printf 'HEAD '
  _file_bytes "$git_dir/HEAD"
  printf 'packed-refs '
  _file_bytes "$git_dir/packed-refs"
}

_worktree_bytes_snapshot() {
  local repo="$1" path

  while IFS= read -r path; do
    printf '%s ' "${path#"$repo"/}"
    _file_bytes "$path"
  done < <(find "$repo" -path "$repo/.git" -prune -o -type f -print |
    LC_ALL=C sort)
}

_git_init() {
  local repo="$1"
  git init -q --initial-branch=main "$repo"
  git -C "$repo" config user.email "test@test.com"
  git -C "$repo" config user.name "Test"
  git -C "$repo" config core.hooksPath /dev/null
}

_commit_file() {
  local repo="$1"
  local path="$2"
  local content="$3"
  local message="$4"

  mkdir -p "$(dirname "$repo/$path")"
  printf '%s\n' "$content" >"$repo/$path"
  git -C "$repo" add "$path"
  git -C "$repo" commit -m "$message" >/dev/null
}

_clone_remote() {
  local remote repo

  remote=$(_tmpdir)
  repo=$(_tmpdir)
  git init --bare --initial-branch=main "$remote" >/dev/null
  _git_init "$repo"
  _commit_file "$repo" README.md base base
  git -C "$repo" remote add origin "$remote"
  git -C "$repo" push -u origin main >/dev/null 2>&1
  printf '%s\n' "$repo"
}

_write_partial_ref_enumeration_failure_git() {
  cat >"$1/git" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
if [[ "${1:-}" == for-each-ref && "$*" == *"%(objectname)"* &&
  "$*" == *"refs/heads"* ]]; then
  "$GIT_PARTIAL_REF_REAL" "$@" | sed -n '1p'
  exit 88
fi
exec "$GIT_PARTIAL_REF_REAL" "$@"
EOF
  chmod +x "$1/git"
}

_write_diff_tree_failure_git() {
  cat >"$1/git" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
if [[ "${1:-}" == "-c" && "${3:-}" == "diff-tree" ]]; then
  for arg; do
    if [[ "$arg" == "$GIT_DIFF_TREE_FAIL_TARGET" ]]; then
      echo "injected diff-tree failure" >&2
      exit 88
    fi
  done
fi
exec "$GIT_DIFF_TREE_REAL" "$@"
EOF
  chmod +x "$1/git"
}

_branches() {
  local repo="$1"
  git -C "$repo" branch --format='%(refname:lstrip=2)' | sort
}

_object_ids() {
  git -C "$1" cat-file --batch-all-objects --batch-check='%(objectname)' |
    LC_ALL=C sort
}

_tool_artifacts() {
  local artifact
  for artifact in \
    "$1"/git-tools-patch.* \
    "$1"/git-cleanup-repo-dry.* \
    "$1"/git-cleanup-repo-lookup.*; do
    [[ -e "$artifact" ]] || continue
    printf '%s\n' "$artifact"
  done
}

printf '=== git cleanup-repo: %s ===\n' "$(basename "$0" -test)"

# Build a clone whose remote base has merged `feat` while local main is still
# behind. Prints the main checkout path.
_merged_feature_repo() {
  local repo

  repo=$(_clone_remote) || return 1
  git -C "$repo" switch --quiet -c feat
  _commit_file "$repo" feat.txt feat "add feat"
  git -C "$repo" switch --quiet --detach main
  git -C "$repo" merge --quiet --no-ff feat -m "merge feat"
  git -C "$repo" push --quiet origin HEAD:main
  git -C "$repo" switch --quiet main
  printf '%s\n' "$repo"
}

# A repository with one merged branch, one unproven local branch, and a remote
# base that is one commit ahead of the local base.
_porcelain_repo() {
  local repo other remote

  repo=$(_clone_remote) || return 1
  git -C "$repo" switch --quiet -c merged
  _commit_file "$repo" merged.txt merged "add merged"
  git -C "$repo" switch --quiet main
  git -C "$repo" merge --quiet --no-ff merged -m "merge merged"
  git -C "$repo" push --quiet origin main
  git -C "$repo" switch --quiet -c local-only
  _commit_file "$repo" local.txt local "add local-only"
  git -C "$repo" switch --quiet main
  remote=$(git -C "$repo" remote get-url origin)
  other=$(_tmpdir) || return 1
  git clone --quiet "$remote" "$other" 2>/dev/null
  git -C "$other" config user.email test@test.com
  git -C "$other" config user.name Test
  _commit_file "$other" remote.txt remote "remote-only commit"
  git -C "$other" push --quiet origin main
  printf '%s\n' "$repo"
}

# A fake gh answers the three GitHub endpoints cleanup reads from per-test
# files and logs every call. --slurp output is an array of pages.
# Sets gh_bin to its directory and gh_dir to an empty data directory.
_fake_github() {
  gh_bin=$(_tmpdir)
  cat >"$gh_bin/gh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$FAKE_GH_DIR/calls"
# `auth token` answers locally whether gh has a credential for a host; only
# ghe.test (besides github.com, which cleanup never asks about) has one.
if [[ "${1:-} ${2:-}" == "auth token" ]]; then
  [[ " $* " == *" --hostname ghe.test "* ]] || exit 1
  printf 'token\n'
  exit 0
fi
[[ -z "${FAKE_GH_FAIL:-}" ]] || exit 1
endpoint="" head=""
for arg; do
  case "$arg" in
    repos/*) endpoint=$arg ;;
    head=*) head=${arg#head=} ;;
  esac
done
case "$endpoint" in
  repos/acme/widgets/commits/*/pulls)
    oid=${endpoint#repos/acme/widgets/commits/}
    file=$FAKE_GH_DIR/commits-${oid%/pulls}.json
    ;;
  repos/acme/widgets/pulls) file=$FAKE_GH_DIR/named-${head#acme:}.json ;;
  repos/acme/widgets/pulls/*/commits)
    number=${endpoint#repos/acme/widgets/pulls/}
    file=$FAKE_GH_DIR/members-${number%/commits}.json
    ;;
  *) exit 1 ;;
esac
# A <file>.fail stands for an HTTP error: gh prints its body and exits 1.
if [[ -f "$file.fail" ]]; then
  cat "$file.fail"
  exit 1
fi
if [[ -f "$file" ]]; then cat "$file"; else printf '[[]]\n'; fi
EOF
  chmod +x "$gh_bin/gh"
  gh_dir=$(_tmpdir)
}

# A clone whose origin is spelled as a GitHub URL but resolves to a local bare
# repository, so pull request evidence is pinned to acme/widgets offline.
_github_clone() {
  local repo remote

  repo=$(_clone_remote) || return 1
  remote=$(git -C "$repo" remote get-url origin)
  git -C "$repo" config "url.$remote.insteadOf" https://github.com/acme/widgets.git
  git -C "$repo" remote set-url origin https://github.com/acme/widgets.git
  printf '%s\n' "$repo"
}
