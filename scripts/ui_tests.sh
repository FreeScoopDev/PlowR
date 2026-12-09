#!/usr/bin/env bash
# Runs the UI tests (the PlowRUITests scheme): scripts/test.sh --ui calls this.
#
#   scripts/test.sh --ui                                  # every UI test
#   scripts/test.sh --ui SmokeTests                       # one class
#   scripts/test.sh --ui SmokeTests/testEveryTabOpensAndTheAppKeepsRunning
#
# The UI tests have a scheme of their own, so the PlowR scheme (what
# scripts/test.sh runs with no arguments, what CI runs, what Xcode Cloud
# archives) doesn't build or run them. The shared toolkit's runner reads one
# scheme from .claude/app.json, so this script does that runner's job for the
# second scheme, by the same rules:
#
#   - one simulator, the one the unit tests use (scripts/ci_pick_simulator.sh),
#     no parallel clones, no diagnostics archive;
#   - the toolkit runner's lock, so a UI run and a unit run of PlowR take turns
#     (two at once on one simulator end each other's app);
#   - a pass needs xcodebuild's exit code, its ** TEST SUCCEEDED ** line and a
#     result bundle that says Passed with more than 0 tests;
#   - the same build arguments as the unit tests (.claude/app.json's
#     CODE_SIGNING_ALLOWED=NO), so both share one build. The app is unsigned,
#     which is why every UI test launches it with -PlowRDemoOffline YES
#     (DemoApp): without it an unsigned PlowR is ended by iOS for reaching
#     iCloud with no entitlement.
#
# PLOWR_UI_TEST_ENV="NAME=value ..." hands variables to the tests (xcodebuild
# passes TEST_RUNNER_NAME on as NAME), for scripted runs that need a setting.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

ONLY=()
for name in "$@"; do ONLY+=("-only-testing:PlowRUITests/$name"); done
set -f   # split on spaces only: a * in a value is not a file pattern
for pair in ${PLOWR_UI_TEST_ENV:-}; do export "TEST_RUNNER_$pair"; done
set +f

SIM="${PLOWR_UI_TEST_SIM:-$(scripts/ci_pick_simulator.sh | tail -1)}"

# The toolkit runner's lock (bin/test.sh): a directory holding the owner's PID.
LOCK="${TEST_LOCK_DIR:-${TMPDIR:-/tmp}}/app-toolkit-test-plowr-$SIM.lock"
WAITED=0
until mkdir "$LOCK" 2>/dev/null; do
  OWNER_PID="$(cat "$LOCK/pid" 2>/dev/null || true)"
  if [[ -z "$OWNER_PID" && -n "$(find "$LOCK" -maxdepth 0 -mmin +1 2>/dev/null)" ]] \
     || { [[ -n "$OWNER_PID" ]] && ! kill -0 "$OWNER_PID" 2>/dev/null; }; then
    echo "Taking over a test lock left by a run that is gone (pid $OWNER_PID)."
    rm -rf -- "${LOCK:?}"
    continue
  fi
  [[ $WAITED -ne 0 ]] || echo "Waiting: another PlowR test run has this simulator (pid ${OWNER_PID:-?})."
  WAITED=$((WAITED + 1))
  sleep 2
done
echo $$ > "$LOCK/pid"
echo "$ROOT" > "$LOCK/root"
trap 'rm -rf -- "${LOCK:?}"' EXIT

OUT="$(mktemp -d -t plowr-ui-test)"
LOG="$OUT/xcodebuild.log"
BUNDLE="$OUT/result.xcresult"
echo "Running: PlowRUITests${*:+ ($*)} on simulator $SIM"
echo "Log:     $LOG  (deleted if the run passes)"

EXTRA=()
while IFS= read -r arg; do EXTRA+=("$arg"); done < <(python3 -c '
import json, sys
for a in json.load(open(".claude/app.json")).get("xcodebuildExtraArgs", []): print(a)')

set +e
xcodebuild test \
  -project PlowR.xcodeproj \
  -scheme PlowRUITests \
  -destination "id=$SIM" \
  -resultBundlePath "$BUNDLE" \
  -parallel-testing-enabled NO \
  -collect-test-diagnostics never \
  ${ONLY[@]+"${ONLY[@]}"} \
  ${EXTRA[@]+"${EXTRA[@]}"} \
  > "$LOG" 2>&1
XC_EXIT=$?
set -e

# Each install leaves the app it replaced in the simulator's Dead folder
# (see the toolkit runner): cleared here too.
DEAD="$HOME/Library/Developer/CoreSimulator/Devices/$SIM/data/Library/Caches/com.apple.containermanagerd/Dead"
find "$DEAD" -mindepth 1 -maxdepth 1 -name 'temp.*' -mmin +1 -exec rm -rf {} + 2>/dev/null || true

read -r PASSED FAILED TOTAL RESULT <<<"$(
  xcrun xcresulttool get test-results summary --path "$BUNDLE" 2>/dev/null \
  | python3 -c 'import sys, json
try:
    d = json.load(sys.stdin)
    print(d.get("passedTests", "?"), d.get("failedTests", "?"), d.get("totalTestCount", "?"), d.get("result", "?"))
except Exception:
    print("? ? ? ?")'
)"
echo "xcodebuild exit : $XC_EXIT"
echo "tests passed    : $PASSED"
echo "tests failed    : $FAILED"
echo "tests total     : $TOTAL  (bundle result: $RESULT)"

if [[ "$XC_EXIT" -eq 0 ]] && grep -q '\*\* TEST SUCCEEDED \*\*' "$LOG" \
   && [[ "$RESULT" == "Passed" && "$FAILED" == "0" && "$TOTAL" != "?" && "$TOTAL" -gt 0 ]]; then
  echo "** TEST SUCCEEDED **  (PlowRUITests only, NOT the PlowR scheme)"
  rm -rf -- "${OUT:?}"
  exit 0
fi
[[ "$TOTAL" != "0" ]] || echo "0 tests ran: a filter that matches nothing is not a pass."
echo "** TEST FAILED **  (PlowRUITests)"
xcrun xcresulttool get test-results summary --path "$BUNDLE" 2>/dev/null \
  | python3 -c 'import sys, json
try:
    for f in json.load(sys.stdin).get("testFailures", [])[:25]:
        print("  %s: %s" % (f.get("testName", "?"), f.get("failureText", "")))
except Exception:
    pass' || true
grep -E "^(/[^:]+:[0-9]+:([0-9]+:)? )?error: " "$LOG" | head -20 || true
echo "Full log: $LOG"
echo "Bundle:   $BUNDLE"
exit 1
