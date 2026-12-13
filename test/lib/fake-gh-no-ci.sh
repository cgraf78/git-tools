#!/usr/bin/env bash
# shellcheck shell=bash
#
# A fake-gh fragment for a pull request that has no checks, sourced by a
# suite's fake `gh` when GH_CI_CASE is set. It answers the calls
# gt_pr_checks_status makes for such a pull request the way gh does after
# applying each call's --jq program, so a suite exercises the real no-CI
# wiring of its command instead of a stubbed `no-ci` state:
#
#   gh pr checks     "no checks reported" (exit 1), or with GH_CI_CHECKS=json
#                    an empty list (`none`, exit 0)
#   snapshot query   one open pull request with no checks for GH_CI_HEAD,
#                    based on GH_CI_BASE (default main); merged once the
#                    file GH_CI_MERGED_FILE exists
#   CI probe         GH_CI_CASE, for the commit asked about: absent (no CI) or
#                    present (workflows); other-head answers for another
#                    commit, and fail answers 502
#
# GH_CI_LOG gets one line per GraphQL call: `snapshot`, or `probe` and the
# call's arguments. Any other call returns to the sourcing fake.

if [[ "${1:-} ${2:-}" == "pr checks" ]]; then
  if [[ "${GH_CI_CHECKS:-}" == json ]]; then
    printf 'none\n'
    exit 0
  fi
  printf 'no checks reported on the '\''feature'\'' branch\n' >&2
  exit 1
fi

if [[ "${1:-} ${2:-}" == "api graphql" ]]; then
  _gh_ci_query=""
  _gh_ci_number=""
  _gh_ci_asked=""
  for _gh_ci_argument in "$@"; do
    case "$_gh_ci_argument" in
      query=*) _gh_ci_query=${_gh_ci_argument#query=} ;;
      n00=*) _gh_ci_number=${_gh_ci_argument#n00=} ;;
      h00=*) _gh_ci_asked=${_gh_ci_argument#h00=} ;;
    esac
  done
  if [[ "$_gh_ci_query" == *PrCiProbe* ]]; then
    printf 'probe %s\n' "$*" >>"${GH_CI_LOG:-/dev/null}"
    if [[ "$GH_CI_CASE" == fail ]]; then
      printf 'HTTP/2.0 502 Bad Gateway\r\nDate: Thu, 15 Oct 2026 14:14:10 GMT\r\n\r\n'
      exit 1
    fi
    printf 'HTTP/2.0 200 OK\r\nDate: Thu, 15 Oct 2026 14:14:10 GMT\r\n\r\n'
    # Like GitHub, the probe answers for the commit it was asked about.
    case "$GH_CI_CASE" in
      absent) printf 'ci p00 head=%s ci=absent\n' "$_gh_ci_asked" ;;
      present) printf 'ci p00 head=%s ci=present\n' "$_gh_ci_asked" ;;
      other-head) printf 'ci p00 head=cccccccccccccccccccccccccccccccccccccccc ci=absent\n' ;;
    esac
    exit 0
  fi
  printf 'snapshot\n' >>"${GH_CI_LOG:-/dev/null}"
  _gh_ci_state=OPEN
  [[ -z "${GH_CI_MERGED_FILE:-}" || ! -f "$GH_CI_MERGED_FILE" ]] || _gh_ci_state=MERGED
  printf 'HTTP/2.0 200 OK\r\nDate: Thu, 15 Oct 2026 14:14:10 GMT\r\n\r\n'
  printf 'pr p00 num=%s state=%s mergeable=MERGEABLE mss=CLEAN review=- head=%s judged=%s headmatch=yes cross=false am=false checks=none zero=- nchecks=0 ref=feature base=%s\n' \
    "$_gh_ci_number" "$_gh_ci_state" "${GH_CI_HEAD:?}" "$GH_CI_HEAD" "${GH_CI_BASE:-main}"
  exit 0
fi
