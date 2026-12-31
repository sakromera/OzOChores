#!/usr/bin/env bash
# Runs the unit tests in an iPhone simulator, without opening a window, unless nothing changed since they last passed.
# A Copilot hook also runs this before a session that changed code here can finish.
#   scripts/test-fast.sh          only if something changed
#   scripts/test-fast.sh --all    always
set -uo pipefail
cd "$(dirname "$0")/.."

PASSED="$(git rev-parse --absolute-git-dir)/test-fast" # one per worktree, never committed
mkdir -p "$PASSED"
# One run at a time. Two would use the same build folder and could fail for no reason
[ "${LOCKED:-}" ] || LOCKED=1 exec /usr/bin/lockf -k "$PASSED/lock" bash "$PWD/scripts/test-fast.sh" "$@"
export PATH="/opt/homebrew/bin:$PATH"

fingerprint() {
  git ls-files -co --exclude-standard -z -- App AppTests project.yml scripts/test-fast.sh | xargs -0 shasum 2>/dev/null | shasum
}
before="$(fingerprint)"
if [ "${1:-}" != --all ] && [ "$(cat "$PASSED/unit_tests" 2>/dev/null)" = "$before" ]; then
  echo "unchanged  unit_tests"
  exit 0
fi

project=OzOChores.xcodeproj # made from project.yml, and not in git
if command -v xcodegen >/dev/null; then
  if ! xcodegen generate --quiet --use-cache; then
    echo "FAILED     unit_tests: XcodeGen can't make $project from project.yml"
    exit 1
  fi
elif [ project.yml -nt $project/project.pbxproj ] && [ -d $project ]; then
  echo "FAILED     unit_tests: project.yml is newer than $project. Run xcodegen generate"
  exit 1
fi
simulator="$(xcrun simctl list devices available -j | python3 -c '
import json, re, sys
found = []
for runtime, devices in json.load(sys.stdin)["devices"].items():
    version = re.search(r"\.iOS-([\d-]+)$", runtime)  # Runtimes for one new model have a longer name
    phones = [d["udid"] for d in devices if d["name"].startswith("iPhone")]
    if version and phones:
        found.append(([int(n) for n in version[1].split("-")], phones[0]))
print(max(found)[1] if found else "")')"
if [ ! -d $project ] || [ -z "$simulator" ]; then
  echo "not run    unit_tests: needs an iPhone simulator, and XcodeGen to make $project"
  exit 0
fi
# Without XcodeGen, a new file wouldn't be built, and new tests in it would silently not run
while IFS= read -r file; do
  if [ -f "$file" ] && ! grep -qF "/* $(basename "$file") */" $project/project.pbxproj; then
    echo "FAILED     unit_tests: $file isn't in $project yet. Run xcodegen generate"
    exit 1
  fi
done < <(git ls-files -co --exclude-standard -- App AppTests | grep '\.swift$')

log="$(mktemp)"
trap 'rm -f "$log"' EXIT
run() { # one at a time on this Mac, because all worktrees use the same simulator
  /usr/bin/lockf -k "$HOME/Library/Caches/ozochores-tests.lock" xcodebuild test -project $project -scheme OzOChores -destination "id=$simulator" -derivedDataPath .build/test-fast \
    -only-testing:OzOChoresTests > "$log" 2>&1
}
errors() {
  grep -E '\.swift:[0-9:]+ (Fatal )?error:' "$log" | sort -u | head -30
  sed -n '/^Failing tests:/,/^$/p' "$log"
}
# Sometimes the simulator doesn't start. Only then, it gets a second try
never_started() { [ -z "$(errors)" ] && ! grep -q '^Test Case ' "$log"; }
rm -f "$PASSED/unit_tests"
SECONDS=0
if run || { never_started && run; }; then
  echo "passed     unit_tests (${SECONDS} s)"
  # Another session may have changed a file meanwhile, and then this result is for neither version
  if [ "$(fingerprint)" = "$before" ]; then echo "$before" > "$PASSED/unit_tests"; fi
else
  echo "FAILED     unit_tests (${SECONDS} s)"
  errors | grep . || tail -30 "$log"
  exit 1
fi
