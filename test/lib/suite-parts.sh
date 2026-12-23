#!/usr/bin/env bash
# Command suites that are split into parts.
#
# A long suite lives in test/<command>/ as programs named <part>-test, which
# test/run starts side by side. test/<command>-test names the parts, so it
# stays the one entry point for the command: it runs them in turn, or lists
# them for test/run. Each part builds its own fixtures and shares no state.

# Run, or with --list-parts print, the parts of the suite for COMMAND:
#   gt_test_suite_parts ROOT COMMAND "PART..." [--list-parts | PART]
#
# The named parts must be exactly the programs in test/<command>/: a part
# that was deleted, renamed, or never listed fails here before any case runs,
# rather than leaving its cases out of a passing run.
gt_test_suite_parts() {
  local root="$1" command="$2" parts="$3" request="${4:-}"
  local dir="$root/test/$command" part file status=0 part_status

  for part in $parts; do
    if [[ ! -f "$dir/$part-test" || ! -x "$dir/$part-test" ]]; then
      printf 'error: missing or not executable: test/%s/%s-test\n' \
        "$command" "$part" >&2
      status=1
    fi
  done
  for file in "$dir"/*-test; do
    part=${file##*/}
    part=${part%-test}
    if [[ -e "$file" && " $parts " != *" $part "* ]]; then
      printf 'error: test/%s-test does not list test/%s/%s-test\n' \
        "$command" "$command" "$part" >&2
      status=1
    fi
  done
  ((status == 0)) || return 1

  case "$request" in
    --list-parts)
      for part in $parts; do
        printf '%s\n' "$dir/$part-test"
      done
      return 0
      ;;
    "") ;;
    *)
      if [[ " $parts " != *" $request "* ]]; then
        printf 'error: no part %s in test/%s-test; parts: %s\n' \
          "$request" "$command" "$parts" >&2
        return 2
      fi
      # Become the part, so a signal sent to this program reaches it.
      exec "$dir/$request-test"
      ;;
  esac

  for part in $parts; do
    part_status=0
    "$dir/$part-test" || part_status=$?
    if ((part_status != 0)); then
      printf 'not ok - test/%s/%s-test exited %s\n' \
        "$command" "$part" "$part_status" >&2
      ((status != 0)) || status=$part_status
    fi
    # A part ended by HUP, INT, or TERM means stop, not run the next one.
    case "$part_status" in
      129 | 130 | 143) return "$part_status" ;;
    esac
  done
  return "$status"
}

_GT_TEST_PART_FINISHED=0

# End a part whose cases recorded FAILURES failures. Every part's last line
# calls this, and its exit trap calls gt_test_part_exit_status.
gt_test_part_finish() {
  local failures="$1"

  _GT_TEST_PART_FINISHED=1
  if ((failures > 0)); then
    printf '%s failure(s)\n' "$failures" >&2
    exit 1
  fi
  printf 'all tests passed\n'
}

# Print the status a part should exit with, given the STATUS its exit trap saw.
# A part cut short, by a stray `exit 0` say, fails instead of passing with
# fewer cases.
gt_test_part_exit_status() {
  local status="$1"

  if ((status == 0 && ! _GT_TEST_PART_FINISHED)); then
    printf 'not ok - %s stopped before its end\n' "${0##*/}" >&2
    status=1
  fi
  printf '%s\n' "$status"
}
