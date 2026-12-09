#!/bin/bash
# Retakes the help page's screenshots by driving the app through the UI tests
# (PlowRUITests/HelpScreenshotTests.swift: one test per screenshot).
#
#   scripts/help_screenshots.sh              # every scripted screenshot
#   scripts/help_screenshots.sh routes       # one section (file-name prefix: start, clients, routes, run)
#   scripts/help_screenshots.sh routes-schedule-tab   # one screenshot (file name without .jpg)
#   scripts/help_screenshots.sh --list       # what is scripted
#
# The screens that still can't be scripted are listed under "Still manual" in
# docs/help/SCREENSHOTS.md. What it does:
#
#   1. Boots its own simulator, "$HELP_SIM" (default "PlowR Help iPhone 17", an
#      iPhone 17 on the newest iOS, created the first time), so it never drives
#      a simulator another run is using. Light appearance, the 9:41 status bar.
#   2. Runs the selected HelpScreenshotTests there through scripts/ui_tests.sh
#      (the same build as the unit tests; the app is launched as the sample
#      business, off iCloud, by DemoApp). Each test saves a PNG once the
#      screen has stopped changing.
#   3. Shrinks each PNG (sips -Z 1300, JPEG quality 80) into docs/help/<file>.jpg.
#   4. Runs scripts/help_guide.py and --check.
#
# Exits non-zero if any selected screenshot was not taken; that file is left
# as it was. It checks that each test reached its screen, not how the screen
# looks: look at every image it replaced before committing.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

HELP_SIM="${HELP_SIM:-PlowR Help iPhone 17}"
DEVICE_TYPE="com.apple.CoreSimulator.SimDeviceType.iPhone-17"
BUNDLE_ID="Scoops.PlowR"

# Every scripted screenshot: the file name without .jpg. Its test is the same
# name with underscores, after "test_".
SHOTS="$(sed -n 's/.*func test_\([a-z_]*\)().*/\1/p' PlowRUITests/HelpScreenshotTests.swift | tr '_' '-')"

if [[ "${1:-}" == "--list" ]]; then
    echo "$SHOTS"
    exit 0
fi
if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
    sed -n '2,26p' "$0" | sed 's/^# \{0,1\}//'
    exit 0
fi

# --- Select ---------------------------------------------------------------
selected=()
while read -r file; do
    [[ -z "$file" ]] && continue
    keep=0
    [[ $# -eq 0 ]] && keep=1
    for f in "$@"; do [[ "$file" == "$f"* ]] && keep=1; done
    [[ $keep -eq 1 ]] && selected+=("$file")
done <<< "$SHOTS"
if [[ ${#selected[@]} -eq 0 ]]; then
    echo "No scripted screenshot matches: $*  (see --list; the rest are manual, SCREENSHOTS.md)" >&2
    exit 2
fi
echo "Retaking ${#selected[@]} screenshot(s)"

if pgrep -x xcodebuild >/dev/null; then
    echo "Another xcodebuild is running; wait for it to finish (one build at a time)." >&2
    exit 3
fi

# --- Simulator ------------------------------------------------------------
udid="$(xcrun simctl list devices available -j | python3 -c '
import json, sys
for devices in json.load(sys.stdin)["devices"].values():
    for d in devices:
        if d["name"] == sys.argv[1]:
            print(d["udid"]); raise SystemExit
' "$HELP_SIM")"
if [[ -z "$udid" ]]; then
    runtime="$(xcrun simctl list runtimes -j | python3 -c '
import json, sys
ios = [r for r in json.load(sys.stdin)["runtimes"] if r["platform"] == "iOS" and r["isAvailable"]]
print(sorted(ios, key=lambda r: [int(x) for x in r["version"].split(".")])[-1]["identifier"])')"
    udid="$(xcrun simctl create "$HELP_SIM" "$DEVICE_TYPE" "$runtime")"
    echo "Created simulator \"$HELP_SIM\" ($udid)"
fi
xcrun simctl boot "$udid" 2>/dev/null || true
xcrun simctl bootstatus "$udid" -b >/dev/null
xcrun simctl ui "$udid" appearance light
xcrun simctl status_bar "$udid" override --time 9:41 --dataNetwork wifi --wifiMode active --wifiBars 3 \
    --cellularMode active --cellularBars 4 --batteryState charged --batteryLevel 100

SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/plowr-help-shots.XXXXXX")"
cleanup() {
    xcrun simctl terminate "$udid" "$BUNDLE_ID" 2>/dev/null || true
    xcrun simctl status_bar "$udid" clear 2>/dev/null || true
    xcrun simctl shutdown "$udid" 2>/dev/null || true
    rm -rf "$SCRATCH"
}
trap cleanup EXIT
# Always, not While Using: the route screen asks to upgrade to Always, and
# notes that arrival times need it, so either would land in a capture.
xcrun simctl privacy "$udid" grant location-always "$BUNDLE_ID" 2>/dev/null || true

# --- Take -----------------------------------------------------------------
started=$SECONDS
tests=()
for file in "${selected[@]}"; do tests+=("HelpScreenshotTests/test_${file//-/_}"); done
mkdir -p "$SCRATCH/raw"
# Judged below by which images exist, not by the run's exit code: one test
# that fails mustn't lose the screenshots the others took.
PLOWR_UI_TEST_SIM="$udid" PLOWR_UI_TEST_ENV="PLOWR_SHOT_DIR=$SCRATCH/raw" \
    scripts/ui_tests.sh "${tests[@]}" || true

missing=0
for file in "${selected[@]}"; do
    if [[ -s "$SCRATCH/raw/$file.png" ]]; then
        sips -Z 1300 -s format jpeg -s formatOptions 80 "$SCRATCH/raw/$file.png" --out "docs/help/$file.jpg" >/dev/null
        echo "Placed docs/help/$file.jpg ($(sips -g pixelWidth -g pixelHeight "docs/help/$file.jpg" | awk '/pixel/ {printf "%s ", $2}'))"
    else
        echo "NOT TAKEN: $file (its test failed: see the failures above)" >&2
        missing=$((missing + 1))
    fi
done

python3 scripts/help_guide.py
python3 scripts/help_guide.py --check
echo "Done in $(( (SECONDS - started) / 60 )) min: $(( ${#selected[@]} - missing )) of ${#selected[@]} retaken."
[[ $missing -eq 0 ]]
