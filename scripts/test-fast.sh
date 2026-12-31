#!/usr/bin/env bash
# Runs the unit tests directly on the Mac, without a simulator, unless nothing changed since they last passed.
# A Copilot hook also runs this before a session that changed code here can finish.
#   scripts/test-fast.sh          only if something changed
#   scripts/test-fast.sh --all    always
set -uo pipefail
cd "$(dirname "$0")/.."

PASSED="$(git rev-parse --absolute-git-dir)/test-fast" # one per worktree, never committed
mkdir -p "$PASSED"
# One run at a time. Two would use the same build folder and could fail for no reason
[ "${LOCKED:-}" ] || LOCKED=1 exec /usr/bin/lockf -k "$PASSED/lock" bash "$PWD/scripts/test-fast.sh" "$@"

fingerprint() {
  { git ls-files -co --exclude-standard -z -- App AppTests MacTests scripts/test-fast.sh | xargs -0 shasum 2>/dev/null
    readlink MacTests/*; } | shasum
}
before="$(fingerprint)"
if [ "${1:-}" != --all ] && [ "$(cat "$PASSED/unit_tests" 2>/dev/null)" = "$before" ]; then
  echo "unchanged  unit_tests"
  exit 0
fi

rm -f "$PASSED/unit_tests"
tmp="$(mktemp -d)"
log="$tmp/log"
trap 'rm -rf "$tmp"' EXIT
SECONDS=0
# A home folder of their own, because the app's code saves drafts and photos there
if (cd MacTests && TEST_RUNNER_CFFIXED_USER_HOME="$tmp/home" xcodebuild test -scheme OzOChoresMacTests-Package -destination 'platform=macOS,variant=Mac Catalyst' \
  -derivedDataPath ../.build/test-fast) > "$log" 2>&1 && ran="$(grep -oE 'Executed [1-9][0-9]* tests?' "$log" | tail -1)"; then
  echo "passed     unit_tests (${SECONDS} s, ${ran#Executed })"
  # Another session may have changed a file meanwhile, and then this result is for neither version
  if [ "$(fingerprint)" = "$before" ]; then echo "$before" > "$PASSED/unit_tests"; fi
else
  echo "FAILED     unit_tests (${SECONDS} s)"
  { grep -E '(\.swift:[0-9:]+|<unknown>:0:) (error|Fatal error|Assertion failed):' "$log" | sort -u | head -30
    sed -n '/^Failing tests:/,/^$/p' "$log"; } | grep . || tail -30 "$log"
  exit 1
fi
