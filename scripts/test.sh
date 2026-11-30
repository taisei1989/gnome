#!/bin/sh
# `make test`: two passes of `swift test`, split by the Swift Testing tag `.timing`.
#   1. every test without the tag, in parallel;
#   2. the tagged tests (real clocks, deadlines, budgets, latency bounds) alone and serially.
# Why: on a 3-core runner the cooperative pool has three threads, and CPU-heavy or blocking suites running beside a
# real-time test delayed a 120 ms sleep by 6 s. The tag stays the one list of such tests, but `swift test --filter` and
# `--skip` only match test ids, so the ids are read back from the tag. `_tags` is a field of the experimental event
# stream (version 99): if a toolchain stops emitting it, this script fails instead of silently skipping the pass.
# Arguments are passed on to every `swift test` call (the Makefile passes the build flags).
set -eu

list=$(mktemp -t gnome-test-list)
trap 'rm -f "$list"' EXIT

# Builds the tests when they are stale; the passes below then skip the build planning.
swift test list "$@" --event-stream-output-path "$list" --experimental-event-stream-version 99 >/dev/null

# The filter matches the whole id. A suite id selects its subtree (a `.` or `/` continues it). A function id is matched
# in full, `/File.swift:line:column` suffix included and anchored with `$`: without the suffix, tagging one overload
# (`f(_: Int)`) would select every other overload with the same name and labels.
timing=$(
  jq -rs '
    [ .[] | select(.kind == "test" and ((.payload._tags // []) | index(".timing"))) | .payload
      | (.id | gsub("(?<c>[.()\\[\\]{}*+?^$|\\\\])"; "\\\(.c)")) as $id
      | if .kind == "function" then "^" + $id + "$" else "^" + $id + "([./]|$)" end ]
    | join("|")' "$list"
)
if [ -z "$timing" ]; then
  echo "test.sh: no test carries the .timing tag in the event stream; refusing to run an unsplit suite" >&2
  exit 1
fi

status=0
echo "== pass 1/2: everything except .timing, in parallel"
swift test --skip-build "$@" --skip "$timing" || status=1
echo "== pass 2/2: .timing alone, serially"
swift test --skip-build "$@" --no-parallel --filter "$timing" || status=1
exit "$status"
