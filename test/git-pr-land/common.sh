#!/usr/bin/env bash
# Setup, assertions, and fixtures shared by the parts of test/git-pr-land-test.
# Parts run side by side: each sources this file and builds its own fixtures.
# shellcheck disable=SC2034 # the parts read what this file sets.

set -uo pipefail

ROOT=$(CDPATH='' cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
PATH="$ROOT/bin:$PATH"
export NO_COLOR=1
# The fake gh's answers for a pull request with no checks (GH_CI_CASE).
export GH_CI_FAKE="$ROOT/test/lib/fake-gh-no-ci.sh"
GT_TEST_SYSTEM_PATH=$(printf '%s:%s' \
  "$(dirname "$(type -a -p bash | tail -n 1)")" \
  "$(dirname "$(command -v dirname)")")

_failures=0
# shellcheck source=test/lib/suite-parts.sh
. "$ROOT/test/lib/suite-parts.sh" || exit 1
# shellcheck source=test/lib/test-temp.sh
. "$ROOT/test/lib/test-temp.sh" || exit 1
gt_test_temp_init || exit 1
_on_exit() {
  local status=$? # On its own line, `local` would set $? to 0.

  status=$(gt_test_part_exit_status "$status")
  (exit "$status")
  _gt_test_temp_on_exit
}
trap _on_exit EXIT
_tmpdir() { gt_test_temp_dir; }

# Run fixtures and the tool against the real Git with private configuration.
# A Git launcher earlier on PATH, the caller's global, system, or XDG settings,
# and repository variables inherited from a Git hook or alias must not
# influence fixtures or the tool.
# shellcheck source=test/lib/hermetic-git.sh
. "$ROOT/test/lib/hermetic-git.sh" || exit 1
# The Git under test: a caller can name a build, and test/run names the binary
# behind macOS's /usr/bin/git.
GIT_TOOLS_TEST_REAL_GIT=${GIT_TOOLS_TEST_REAL_GIT:-$(type -a -p git | tail -n 1)}
export GIT_TOOLS_TEST_REAL_GIT
_hermetic_bin=$(gt_test_git_bin "$(_tmpdir)") || exit 1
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
gt_test_start_dir "$GT_TEST_TEMP_ROOT" || exit 1
# Fake `git` programs on PATH inject failures below, so the tools must use PATH
# Git instead of Git's own binary; the cases that test that lookup unset this.
export GIT_TOOLS_TEST_PATH_GIT=1
HOME=$(_tmpdir) || exit 1
export HOME
export XDG_CONFIG_HOME="$HOME/.config"
export GIT_CONFIG_NOSYSTEM=1
export GIT_CONFIG_GLOBAL="$HOME/.gitconfig"
PATH="$_hermetic_bin:$PATH"

_canonical_path() {
  (cd -P -- "$1" && pwd)
}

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

_pr_land() {
  local repo="$1"
  local head_oid
  shift
  head_oid=${GH_PR_HEAD_OID:-}
  if [[ -z "$head_oid" ]]; then
    head_oid=$(git -C "$repo" rev-parse refs/remotes/origin/feature)
  fi
  (cd "$repo" && GH_TEST_REPO="$repo" GH_PR_HEAD_OID="$head_oid" \
    "$ROOT/bin/git-pr-land" "$@")
}

_init_repo() {
  local repo="$1"
  local remote="$2"

  git init --bare --initial-branch=main "$remote" >/dev/null
  git init -q --initial-branch=main "$repo"
  git -C "$repo" config user.email "test@test.com"
  git -C "$repo" config user.name "Test"
  git -C "$repo" config core.hooksPath /dev/null
  _commit_file "$repo" README.md base base
  git -C "$repo" config "url.$remote.insteadOf" \
    https://github.test/example/repo.git
  git -C "$repo" remote add origin https://github.test/example/repo.git
  git -C "$repo" push -u origin main >/dev/null 2>&1
  git -C "$repo" switch --quiet -c feature
  _commit_file "$repo" feature.txt feature feature
  git -C "$repo" push -u origin feature >/dev/null 2>&1
  git -C "$repo" switch --quiet feature
}

_write_gh_stub() {
  local dir="$1"
  local bin="$dir/gh"
  cat >"$bin" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

log="${GH_LOG:?}"
state_file="${GH_STATE:-$log.state}"
GH_PR_HEAD_OID=${GH_PR_HEAD_OID:-$(git rev-parse \
  refs/remotes/origin/feature 2>/dev/null || git rev-parse refs/heads/feature)}

if [[ "$1 $2" == "auth status" ]]; then
  exit 0
fi

if [[ "$1 $2" == "repo view" ]]; then
  printf 'example/repo\thttps://github.test/example/repo\n'
  exit 0
fi

if [[ "$1 $2" == "pr list" ]]; then
  case "${GH_DELETE_INVENTORY:-empty}" in
    empty)
      ;;
    dependent)
      printf '5\tOPEN\tfalse\tCLEAN\tdependent\t2222222222222222222222222222222222222222\tfeature\texample/repo\tfalse\thttps://github.test/example/repo/pull/5\tNew dependent PR\n'
      ;;
    shared-head)
      printf '5\tOPEN\tfalse\tCLEAN\tfeature\t2222222222222222222222222222222222222222\trelease\texample/repo\tfalse\thttps://github.test/example/repo/pull/5\tShared head PR\n'
      ;;
    unrelated)
      printf '5\tOPEN\tfalse\tCLEAN\tsibling\t2222222222222222222222222222222222222222\tmain\texample/repo\tfalse\thttps://github.test/example/repo/pull/5\tUnrelated sibling PR\n'
      ;;
    failure)
      printf 'partial inventory\n'
      exit 88
      ;;
    overflow)
      index=1
      while ((index <= 201)); do
        printf '%s\tOPEN\tfalse\tCLEAN\tconsumer/%s\t2222222222222222222222222222222222222222\tmain\texample/repo\tfalse\thttps://github.test/example/repo/pull/%s\tInventory PR\n' \
          "$index" "$index" "$index"
        index=$((index + 1))
      done
      ;;
  esac
  exit 0
fi

if [[ "$1 $2" == "pr view" ]]; then
  case "${GH_PR_CASE:-ready}" in
    ready)
      if [[ -f "$state_file" ]]; then
        printf '4\tMERGED\tfalse\tUNKNOWN\tfeature\t%s\tmain\texample/repo\tfalse\thttps://github.test/example/repo/pull/4\tFeature PR\n' "$GH_PR_HEAD_OID"
      else
        printf '4\tOPEN\tfalse\tCLEAN\tfeature\t%s\tmain\texample/repo\tfalse\thttps://github.test/example/repo/pull/4\tFeature PR\n' "$GH_PR_HEAD_OID"
      fi
      ;;
    option-base)
      if [[ -f "$state_file" ]]; then
        printf '4\tMERGED\tfalse\tUNKNOWN\tfeature\t%s\t%s\texample/repo\tfalse\thttps://github.test/example/repo/pull/4\tFeature PR\n' "$GH_PR_HEAD_OID" "${GH_PR_BASE:?}"
      else
        printf '4\tOPEN\tfalse\tCLEAN\tfeature\t%s\t%s\texample/repo\tfalse\thttps://github.test/example/repo/pull/4\tFeature PR\n' "$GH_PR_HEAD_OID" "${GH_PR_BASE:?}"
      fi
      ;;
    pending)
      printf '4\tOPEN\tfalse\tCLEAN\tfeature\t%s\tmain\texample/repo\tfalse\thttps://github.test/example/repo/pull/4\tFeature PR\n' "$GH_PR_HEAD_OID"
      ;;
    dirty)
      printf '4\tOPEN\tfalse\tDIRTY\tfeature\t%s\tmain\texample/repo\tfalse\thttps://github.test/example/repo/pull/4\tFeature PR\n' "$GH_PR_HEAD_OID"
      ;;
    behind)
      printf '4\tOPEN\tfalse\tBEHIND\tfeature\t%s\tmain\texample/repo\tfalse\thttps://github.test/example/repo/pull/4\tFeature PR\n' "$GH_PR_HEAD_OID"
      ;;
    # GitHub still computing mergeability: the first read says UNKNOWN.
    unknown-settles)
      if [[ -f "$state_file" ]]; then
        printf '4\tMERGED\tfalse\tUNKNOWN\tfeature\t%s\tmain\texample/repo\tfalse\thttps://github.test/example/repo/pull/4\tFeature PR\n' "$GH_PR_HEAD_OID"
      elif [[ -f "$state_file.read" ]]; then
        printf '4\tOPEN\tfalse\tCLEAN\tfeature\t%s\tmain\texample/repo\tfalse\thttps://github.test/example/repo/pull/4\tFeature PR\n' "$GH_PR_HEAD_OID"
      else
        : >"$state_file.read"
        printf '4\tOPEN\tfalse\tUNKNOWN\tfeature\t%s\tmain\texample/repo\tfalse\thttps://github.test/example/repo/pull/4\tFeature PR\n' "$GH_PR_HEAD_OID"
      fi
      ;;
    merged-unknown)
      printf 'view\n' >>"$state_file.reads"
      printf '4\tMERGED\tfalse\tUNKNOWN\tfeature\t%s\tmain\texample/repo\tfalse\thttps://github.test/example/repo/pull/4\tFeature PR\n' "$GH_PR_HEAD_OID"
      ;;
    unknown-stays)
      printf 'view\n' >>"$state_file.reads"
      printf '4\tOPEN\tfalse\tUNKNOWN\tfeature\t%s\tmain\texample/repo\tfalse\thttps://github.test/example/repo/pull/4\tFeature PR\n' "$GH_PR_HEAD_OID"
      ;;
    merged-after-error)
      if [[ -f "$state_file" ]]; then
        printf '4\tMERGED\tfalse\tUNKNOWN\tfeature\t%s\tmain\texample/repo\tfalse\thttps://github.test/example/repo/pull/4\tFeature PR\n' "$GH_PR_HEAD_OID"
      else
        printf '4\tOPEN\tfalse\tCLEAN\tfeature\t%s\tmain\texample/repo\tfalse\thttps://github.test/example/repo/pull/4\tFeature PR\n' "$GH_PR_HEAD_OID"
      fi
      ;;
    checkout-head-after-merge | advance-head-after-merge | advance-remote-after-merge | create-remote-after-merge | diverge-base-after-merge)
      if [[ -f "$state_file" ]]; then
        printf '4\tMERGED\tfalse\tUNKNOWN\tfeature\t%s\tmain\texample/repo\tfalse\thttps://github.test/example/repo/pull/4\tFeature PR\n' "$GH_PR_HEAD_OID"
      else
        printf '4\tOPEN\tfalse\tCLEAN\tfeature\t%s\tmain\texample/repo\tfalse\thttps://github.test/example/repo/pull/4\tFeature PR\n' "$GH_PR_HEAD_OID"
      fi
      ;;
    head-moved-before-merge)
      # Someone pushed after the last read, so GitHub refused the pinned merge.
      if [[ -f "$state_file" ]]; then
        printf '4\tOPEN\tfalse\tCLEAN\tfeature\t%s\tmain\texample/repo\tfalse\thttps://github.test/example/repo/pull/4\tFeature PR\n' 2222222222222222222222222222222222222222
      else
        printf '4\tOPEN\tfalse\tCLEAN\tfeature\t%s\tmain\texample/repo\tfalse\thttps://github.test/example/repo/pull/4\tFeature PR\n' "$GH_PR_HEAD_OID"
      fi
      ;;
    queued)
      printf '4\tOPEN\tfalse\tCLEAN\tfeature\t%s\tmain\texample/repo\tfalse\thttps://github.test/example/repo/pull/4\tFeature PR\n' "$GH_PR_HEAD_OID"
      ;;
    fork)
      if [[ -f "$state_file" ]]; then
        printf '4\tMERGED\tfalse\tUNKNOWN\tfeature\t%s\tmain\tforker/repo\ttrue\thttps://github.test/example/repo/pull/4\tFork PR\n' "$GH_PR_HEAD_OID"
      else
        printf '4\tOPEN\tfalse\tCLEAN\tfeature\t%s\tmain\tforker/repo\ttrue\thttps://github.test/example/repo/pull/4\tFork PR\n' "$GH_PR_HEAD_OID"
      fi
      ;;
    foreign-target)
      printf '4\tOPEN\tfalse\tCLEAN\tforeign-head\t%s\tmain\tforeign/repo\tfalse\thttps://github.test/foreign/repo/pull/4\tForeign PR\n' "$GH_PR_HEAD_OID"
      ;;
    number-url-mismatch)
      printf '4\tOPEN\tfalse\tCLEAN\tfeature\t%s\tmain\texample/repo\tfalse\thttps://github.test/example/repo/pull/5\tMismatched number\n' "$GH_PR_HEAD_OID"
      ;;
    explicit-target-rebound)
      printf '5\tOPEN\tfalse\tCLEAN\tfeature\t%s\tmain\texample/repo\tfalse\thttps://github.test/example/repo/pull/5\tRebound PR\n' "$GH_PR_HEAD_OID"
      ;;
    branch-target-rebound)
      printf '4\tOPEN\tfalse\tCLEAN\tfeature\t%s\tmain\texample/repo\tfalse\thttps://github.test/example/repo/pull/4\tWrong branch PR\n' "$GH_PR_HEAD_OID"
      ;;
    post-action-rebound)
      if [[ -f "$state_file" ]]; then
        printf '5\tMERGED\tfalse\tUNKNOWN\tfeature\t%s\tmain\texample/repo\tfalse\thttps://github.test/example/repo/pull/5\tRebound PR\n' "$GH_PR_HEAD_OID"
      else
        printf '4\tOPEN\tfalse\tCLEAN\tfeature\t%s\tmain\texample/repo\tfalse\thttps://github.test/example/repo/pull/4\tFeature PR\n' "$GH_PR_HEAD_OID"
      fi
      ;;
    # Retargeted from the moment the file GH_RETARGETED exists.
    retargeted-before-merge)
      base=main
      [[ ! -e "${GH_RETARGETED:?}" ]] || base=release
      printf '4\tOPEN\tfalse\tCLEAN\tfeature\t%s\t%s\texample/repo\tfalse\thttps://github.test/example/repo/pull/4\tFeature PR\n' "$GH_PR_HEAD_OID" "$base"
      ;;
    retargeted-after-merge)
      if [[ -f "$state_file" ]]; then
        printf '4\tMERGED\tfalse\tUNKNOWN\tfeature\t%s\trelease\texample/repo\tfalse\thttps://github.test/example/repo/pull/4\tFeature PR\n' "$GH_PR_HEAD_OID"
      else
        printf '4\tOPEN\tfalse\tCLEAN\tfeature\t%s\tmain\texample/repo\tfalse\thttps://github.test/example/repo/pull/4\tFeature PR\n' "$GH_PR_HEAD_OID"
      fi
      ;;
    wrong-same-repo-head)
      printf '4\tOPEN\tfalse\tCLEAN\tfeature\t%s\tmain\tforeign/repo\tfalse\thttps://github.test/example/repo/pull/4\tWrong head repository\n' "$GH_PR_HEAD_OID"
      ;;
    wrong-cross-repo-head)
      printf '4\tOPEN\tfalse\tCLEAN\tfeature\t%s\tmain\texample/repo\ttrue\thttps://github.test/example/repo/pull/4\tWrong cross repository state\n' "$GH_PR_HEAD_OID"
      ;;
    malformed-draft)
      printf '4\tOPEN\tmaybe\tCLEAN\tfeature\t%s\tmain\texample/repo\tfalse\thttps://github.test/example/repo/pull/4\tMalformed draft\n' "$GH_PR_HEAD_OID"
      ;;
    malformed-cross)
      printf '4\tOPEN\tfalse\tCLEAN\tfeature\t%s\tmain\texample/repo\tmaybe\thttps://github.test/example/repo/pull/4\tMalformed cross state\n' "$GH_PR_HEAD_OID"
      ;;
    malformed-head)
      printf '4\tOPEN\tfalse\tCLEAN\tbad..head\t%s\tmain\texample/repo\tfalse\thttps://github.test/example/repo/pull/4\tMalformed head\n' "$GH_PR_HEAD_OID"
      ;;
    malformed-base)
      printf '4\tOPEN\tfalse\tCLEAN\tfeature\t%s\tbad..base\texample/repo\tfalse\thttps://github.test/example/repo/pull/4\tMalformed base\n' "$GH_PR_HEAD_OID"
      ;;
    same-head-base)
      printf '4\tOPEN\tfalse\tCLEAN\tmain\t%s\tmain\texample/repo\tfalse\thttps://github.test/example/repo/pull/4\tSame head and base\n' "$GH_PR_HEAD_OID"
      ;;
  esac
  exit 0
fi

# GH_CI_CASE: the pull request has no checks (see test/lib/fake-gh-no-ci.sh),
# judged for its own head; merged once the merge ran.
if [[ -n "${GH_CI_CASE:-}" ]]; then
  GH_CI_HEAD=${GH_CI_HEAD:-$GH_PR_HEAD_OID}
  GH_CI_MERGED_FILE=$state_file
  # shellcheck source=test/lib/fake-gh-no-ci.sh
  . "${GH_CI_FAKE:?}"
fi

# GH_CHECKS_CASE: this token may not read the pull request's checks, so
# they are read through the Actions API, where they pass (actions-pass),
# fail (actions-fail), or the read is refused (actions-forbidden) or
# rate-limited (actions-rate-limited), or hangs (actions-hang, writing its
# pid to GH_HANG_PID); actions-none has no runs and no statuses.
# checks-error is a different `gh pr checks` failure while GitHub still
# serves the checks. GH_ACTIONS_MSS sets the merge state GraphQL reports;
# GH_FORBIDDEN_BARE=1 leaves the pull request fields out of the refusal.
# GH_GRAPHQL_LOG gets one line per GraphQL query: checks or no-checks.
if [[ "$1 $2" == "pr checks" && -n "${GH_CHECKS_CASE:-}" ]]; then
  if [[ "$GH_CHECKS_CASE" == checks-error ]]; then
    printf 'GraphQL: Something went wrong\n' >&2
  else
    printf 'GraphQL: Resource not accessible by personal access token (repository.pullRequest.commits.nodes.0.commit.statusCheckRollup)\n' >&2
  fi
  exit 1
fi

if [[ "$1 $2" == "api graphql" && -n "${GH_CHECKS_CASE:-}" &&
  "$GH_CHECKS_CASE" != checks-error ]]; then
  query=""
  jq_program=""
  number=""
  previous=""
  for argument in "$@"; do
    [[ "$previous" != --jq ]] || jq_program=$argument
    case "$argument" in
      query=*) query=${argument#query=} ;;
      n00=*) number=${argument#n00=} ;;
    esac
    previous=$argument
  done
  printf 'HTTP/2.0 200 OK\r\nDate: Thu, 15 Oct 2026 14:14:10 GMT\r\n\r\n'
  state=OPEN
  [[ ! -f "$state_file" ]] || state=MERGED
  fields=$(printf '"number":%s,"url":"https://github.test/example/repo/pull/%s","state":"%s","isDraft":false,"mergeable":"MERGEABLE","mergeStateStatus":"%s","reviewDecision":null,"baseRefName":"main","headRefName":"feature","headRefOid":"%s","isCrossRepository":false,"autoMergeRequest":null' \
    "$number" "$number" "$state" "${GH_ACTIONS_MSS:-CLEAN}" "$GH_PR_HEAD_OID")
  if [[ "$query" == *statusCheckRollup* ]]; then
    printf 'checks\n' >>"${GH_GRAPHQL_LOG:-/dev/null}"
    [[ "${GH_FORBIDDEN_BARE:-0}" != 1 ]] || fields="\"number\":$number"
    printf '{"data":{"repository":{"p00":{%s,"commits":null}}},"errors":[{"type":"FORBIDDEN","path":["repository","p00","commits","nodes",0,"commit","statusCheckRollup"],"message":"Resource not accessible by personal access token"}]}\n' "$fields"
    exit 1
  fi
  printf 'no-checks\n' >>"${GH_GRAPHQL_LOG:-/dev/null}"
  printf '{"data":{"repository":{"p00":{%s}}}}\n' "$fields" | jq -r "$jq_program"
  exit 0
fi

# Actions API reads, with hand-written payloads: one run with one job, no
# statuses.
if [[ "$1" == api && "${2:-}" == repos/* ]]; then
  jq_program=""
  previous=""
  for argument in "$@"; do
    [[ "$previous" != --jq ]] || jq_program=$argument
    previous=$argument
  done
  printf '%s\n' "${2#repos/example/repo/}" >>"${GH_REST_LOG:-/dev/null}"
  conclusion=success
  [[ "${GH_CHECKS_CASE:-}" != actions-fail ]] || conclusion=failure
  case "${GH_CHECKS_CASE:-}:$2" in
    actions-hang:*/actions/runs\?*)
      printf '%s\n' "$$" >"${GH_HANG_PID:?}"
      exec sleep 30
      ;;
    actions-forbidden:*/actions/runs\?*)
      printf 'HTTP/2.0 403 Forbidden\r\nDate: Thu, 15 Oct 2026 14:14:10 GMT\r\n\r\n'
      printf '{"message":"Resource not accessible by personal access token"}\n'
      exit 1
      ;;
    actions-rate-limited:*/actions/runs\?*)
      printf 'HTTP/2.0 403 Forbidden\r\nDate: Thu, 15 Oct 2026 14:14:10 GMT\r\nX-Ratelimit-Remaining: 0\r\nX-Ratelimit-Reset: 1792073710\r\n\r\n'
      printf '{"message":"API rate limit exceeded"}\n'
      exit 1
      ;;
    actions-none:*/actions/runs\?*)
      body='{"total_count":0,"workflow_runs":[]}'
      ;;
    *:*/actions/runs\?*)
      body='{"total_count":1,"workflow_runs":[{"id":300,"run_attempt":1,"name":"Test","event":"pull_request","path":".github/workflows/test.yml","status":"completed","conclusion":"'$conclusion'","check_suite_id":1,"workflow_id":7,"display_title":"Made-up title"}]}'
      ;;
    *:*/actions/runs/300/attempts/1/jobs\?*)
      body='{"total_count":1,"jobs":[{"id":11,"run_id":300,"name":"build","status":"completed","conclusion":"'$conclusion'","completed_at":"2026-10-15T14:04:10Z"}]}'
      ;;
    *:*/status\?*)
      body='{"state":"pending","total_count":0,"statuses":[]}'
      ;;
    *)
      printf 'unexpected REST call: %s\n' "$2" >&2
      exit 99
      ;;
  esac
  printf 'HTTP/2.0 200 OK\r\nDate: Thu, 15 Oct 2026 14:14:10 GMT\r\n\r\n'
  printf '%s\n' "$body" | jq -r "$jq_program"
  exit 0
fi

if [[ "$1 $2" == "pr checks" ]]; then
  case "${GH_PR_CASE:-ready}" in
    pending) printf 'pending\n'; exit 8 ;;
    *) printf 'pass\n' ;;
  esac
  exit 0
fi

if [[ "$1 $2" == "pr merge" ]]; then
  if [[ -n "${GH_ROUTE_LOG:-}" ]]; then
    printf 'repo=%s host=%s %s\n' \
      "${GH_REPO:-}" "${GH_HOST:-}" "$*" >>"$GH_ROUTE_LOG"
  fi
  printf '%s\n' "$*" >>"$log"
  case "${GH_PR_CASE:-ready}" in
    merged-after-error | head-moved-before-merge)
      : >"$state_file"
      exit 1
      ;;
    checkout-head-after-merge)
      git -C "${GH_TEST_REPO:?}" worktree add "${GH_WORKTREE:?}" feature >/dev/null 2>&1
      : >"$state_file"
      ;;
    advance-head-after-merge)
      old=$(git -C "${GH_TEST_REPO:?}" rev-parse refs/heads/feature)
      tree=$(git -C "$GH_TEST_REPO" rev-parse "$old^{tree}")
      new=$(printf '%s\n' concurrent | git -C "$GH_TEST_REPO" commit-tree "$tree" -p "$old")
      git -C "$GH_TEST_REPO" update-ref refs/heads/feature "$new" "$old"
      printf '%s\n' "$new" >"${GH_ADVANCED_OID:?}"
      : >"$state_file"
      ;;
    advance-remote-after-merge)
      old=$(git -C "${GH_TEST_REPO:?}" rev-parse refs/remotes/origin/feature)
      tree=$(git -C "$GH_TEST_REPO" rev-parse "$old^{tree}")
      new=$(printf '%s\n' concurrent-remote | git -C "$GH_TEST_REPO" commit-tree "$tree" -p "$old")
      git -C "$GH_TEST_REPO" push --quiet origin "$new:refs/heads/feature"
      printf '%s\n' "$new" >"${GH_ADVANCED_OID:?}"
      : >"$state_file"
      ;;
    create-remote-after-merge)
      git -C "${GH_TEST_REPO:?}" push --quiet origin \
        "refs/heads/feature:refs/heads/feature"
      : >"$state_file"
      ;;
    diverge-base-after-merge)
      old=$(git -C "${GH_TEST_REPO:?}" rev-parse refs/heads/main)
      tree=$(git -C "$GH_TEST_REPO" rev-parse "$old^{tree}")
      new=$(printf '%s\n' concurrent-base | git -C "$GH_TEST_REPO" commit-tree "$tree" -p "$old")
      git -C "$GH_TEST_REPO" update-ref refs/heads/main "$new" "$old"
      printf '%s\n' "$new" >"${GH_ADVANCED_OID:?}"
      : >"$state_file"
      ;;
    queued)
      exit 0
      ;;
    *)
      : >"$state_file"
      ;;
  esac
  exit 0
fi

# The snapshot query of the one-shot `git pr-watch` that publishes the merge.
# Answer as gh would after applying the query's --jq program: merged once the
# merge ran, unless GH_WATCH_CASE=pending keeps it open with checks running.
if [[ "$1 $2" == "api graphql" ]]; then
  number=""
  for argument in "$@"; do
    [[ "$argument" != n00=* ]] || number=${argument#n00=}
  done
  printf '%s\n' "$number" >>"${GH_WATCH_LOG:-/dev/null}"
  state=OPEN
  checks=pending
  if [[ -f "$state_file" && "${GH_WATCH_CASE:-}" != pending ]]; then
    state=MERGED
    checks=pass
  fi
  printf 'HTTP/2.0 200 OK\r\nDate: Thu, 15 Oct 2026 14:14:10 GMT\r\n\r\n'
  printf 'pr p00 num=%s state=%s mergeable=UNKNOWN mss=UNKNOWN review=- head=%s judged=%s headmatch=yes cross=false am=false checks=%s zero=- nchecks=1 ref=feature\n' \
    "$number" "$state" "$GH_PR_HEAD_OID" "$GH_PR_HEAD_OID" "$checks"
  exit 0
fi

printf 'unexpected gh call: %s\n' "$*" >&2
exit 99
EOF
  chmod +x "$bin"
  cat >"$dir/git" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
real=${GIT_TOOLS_TEST_REAL_GIT:-/usr/bin/git}

# Tests use local bare repositories behind GitHub-shaped configured URLs. Keep
# the configured push URL visible to identity validation while real Git applies
# its ordinary insteadOf rule to ls-remote and push operations.
if [[ "${1:-} ${2:-} ${3:-} ${4:-}" == "remote get-url --push --all" ]] &&
  [[ "${GIT_TEST_REAL_EFFECTIVE_PUSH_URL:-0}" != 1 ]]; then
  remote=${5:-}
  url=$("$real" config --get-all "remote.$remote.pushurl" 2>/dev/null || true)
  [[ -n "$url" ]] || url=$("$real" config --get-all "remote.$remote.url")
  printf '%s\n' "$url"
  exit 0
fi
if [[ "${1:-} ${2:-} ${3:-}" == "remote get-url --all" ]]; then
  "$real" config --get-all "remote.${4:-}.url"
  exit $?
fi
if [[ "${1:-}" == -c && "${2:-}" == url.*.insteadOf=* &&
  "${3:-}" == -c && "${4:-}" == url.*.pushInsteadOf=* ]]; then
  pin=${2#url.}
  target=${pin%%.insteadOf=*}
  alias=${pin#*.insteadOf=}
  shift 4
  rewritten=()
  for argument in "$@"; do
    [[ "$argument" != "$alias" ]] || argument=$target
    rewritten+=("$argument")
  done
  set -- "${rewritten[@]}"
fi
exec "$real" "$@"
EOF
  chmod +x "$dir/git"
}

_write_worktree_list_failure_git() {
  cat >"$1/git" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
real=${GIT_TOOLS_TEST_REAL_GIT:-/usr/bin/git}
if [[ "${1:-}" == worktree && "${2:-}" == list ]]; then
  exit 88
fi
if [[ "${1:-} ${2:-} ${3:-}" == "remote get-url --all" ]]; then
  "$real" config --get-all "remote.${4:-}.url"
  exit $?
fi
if [[ "${1:-}" == -c && "${2:-}" == url.*.insteadOf=* &&
  "${3:-}" == -c && "${4:-}" == url.*.pushInsteadOf=* ]]; then
  pin=${2#url.}
  target=${pin%%.insteadOf=*}
  alias=${pin#*.insteadOf=}
  shift 4
  rewritten=()
  for argument in "$@"; do
    [[ "$argument" != "$alias" ]] || argument=$target
    rewritten+=("$argument")
  done
  set -- "${rewritten[@]}"
fi
exec "$real" "$@"
EOF
  chmod +x "$1/git"
}

_write_git_remote_ssh() {
  cat >"$1" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

for argument in "$@"; do
  [[ "$argument" != -G ]] || exit 1
done
command=""
for argument in "$@"; do
  command=$argument
done
case "$command" in
  "git-upload-pack "*) exec /usr/bin/git-upload-pack "${GIT_TEST_SSH_REPO:?}" ;;
  "git-receive-pack "*) exec /usr/bin/git-receive-pack "${GIT_TEST_SSH_REPO:?}" ;;
esac
printf 'unexpected ssh invocation: %s\n' "$*" >&2
exit 99
EOF
  chmod +x "$1"
}

printf '=== git pr-land: %s ===\n' "$(basename "$0" -test)"

# Advance the remote base by one commit and print the new OID.
_advance_remote_main() {
  local remote="$1" updater

  updater=$(_tmpdir) || return 1
  git clone --quiet "$remote" "$updater"
  git -C "$updater" config user.email test@test.com
  git -C "$updater" config user.name Test
  git -C "$updater" config core.hooksPath /dev/null
  _commit_file "$updater" base-2.txt base-2 base-2
  git -C "$updater" push --quiet origin main
  git -C "$updater" rev-parse HEAD
}

# The fake gh and git that every part puts first on PATH.
bin_dir=$(_tmpdir)
_write_gh_stub "$bin_dir"
