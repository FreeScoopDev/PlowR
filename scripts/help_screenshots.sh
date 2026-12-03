#!/bin/bash
# Retakes the help page's screenshots that the Debug demo launch arguments
# reach on their own, with no tapping.
#
#   scripts/help_screenshots.sh              # every scripted screenshot
#   scripts/help_screenshots.sh routes       # one section (file-name prefix: start, routes, run)
#   scripts/help_screenshots.sh routes-schedule-tab   # one screenshot (file name without .jpg)
#   scripts/help_screenshots.sh --list       # what is scripted, and how it is launched
#
# There is no UI test target, so only screens a launch argument opens are
# scripted; the rest are listed under "Still manual" in docs/help/SCREENSHOTS.md.
# What it does (SCREENSHOTS.md has the manual recipe):
#
#   1. Boots its own simulator, "$HELP_SIM" (default "PlowR Help iPhone 17", an
#      iPhone 17 on the newest iOS, created the first time), so it never drives
#      a simulator another run is using. Light appearance, the 9:41 status bar.
#   2. Builds a signed Debug build into a scratch folder (never
#      CODE_SIGNING_ALLOWED=NO: that build traps on CloudKit at launch).
#   3. For each screenshot: a fresh install where it needs one, launch with
#      its arguments, wait until the screen stops changing, capture, shrink
#      (sips -Z 1300, JPEG quality 80) into docs/help/<file>.jpg.
#   4. Runs scripts/help_guide.py and --check.
#
# Deletes the scratch build at the end (KEEP_BUILD=1 keeps it). Exits non-zero
# if any selected screenshot was not taken; that file is left as it was.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

HELP_SIM="${HELP_SIM:-PlowR Help iPhone 17}"
DEVICE_TYPE="com.apple.CoreSimulator.SimDeviceType.iPhone-17"
BUNDLE_ID="Scoops.PlowR"

# file (without .jpg) | install (fresh = uninstall first, keep = as it is) | launch arguments
# In this order: a -PlowRDemoNew launch signs in a new business, so the
# -PlowRDemo shots after it start from a fresh install. Home (tab 0) is not
# here: on a simulator with no iCloud account it shows a "Not backed up to
# iCloud" card that only a tap dismisses (SCREENSHOTS.md, "Still manual").
SHOTS="
start-welcome-to-plowr-setup|fresh|-PlowRDemoNew YES
routes-schedule-tab|fresh|-PlowRDemo YES -PlowRDemoTab 4
run-route-screen-current-stop|keep|-PlowRDemo YES -PlowRDemoRoute YES
"

if [[ "${1:-}" == "--list" ]]; then
    echo "$SHOTS" | sed '/^$/d' | awk -F'|' '{printf "%-32s %-5s %s\n", $1, $2, ($3 == "" ? "(no arguments)" : $3)}'
    exit 0
fi
if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
    sed -n '2,25p' "$0" | sed 's/^# \{0,1\}//'
    exit 0
fi

# --- Select ---------------------------------------------------------------
selected=()
while IFS='|' read -r file install args; do
    [[ -z "$file" ]] && continue
    keep=0
    [[ $# -eq 0 ]] && keep=1
    for f in "$@"; do [[ "$file" == "$f"* ]] && keep=1; done
    [[ $keep -eq 1 ]] && selected+=("$file|$install|$args")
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
    if [[ "${KEEP_BUILD:-0}" == "1" ]]; then echo "Kept $SCRATCH"; else rm -rf "$SCRATCH"; fi
}
trap cleanup EXIT

# --- Build ----------------------------------------------------------------
started=$SECONDS
if ! xcodebuild build -project PlowR.xcodeproj -scheme PlowR -configuration Debug \
        -destination "id=$udid" -derivedDataPath "$SCRATCH/DerivedData" > "$SCRATCH/build.log" 2>&1; then
    grep -E "error:" "$SCRATCH/build.log" | head -20 >&2 || true
    echo "Build failed; log kept in $SCRATCH" >&2
    KEEP_BUILD=1
    exit 1
fi
APP="$SCRATCH/DerivedData/Build/Products/Debug-iphonesimulator/PlowR.app"
echo "Built in $(( (SECONDS - started) / 60 )) min"

install_fresh() {
    xcrun simctl terminate "$udid" "$BUNDLE_ID" 2>/dev/null || true
    xcrun simctl uninstall "$udid" "$BUNDLE_ID" 2>/dev/null || true
    xcrun simctl install "$udid" "$APP"
    # Always, not While Using: the route screen asks to upgrade to Always, and
    # notes that arrival times need it, so either would land in a capture.
    xcrun simctl privacy "$udid" grant location-always "$BUNDLE_ID"
}

# Captures once the screen has stopped changing: two captures 2 s apart that
# match, after at least $1 seconds (launch, CloudKit import wait, map tiles).
# Gives up after 60 s and keeps nothing.
capture_settled() {
    local out="$1" min_wait="$2" prev="" cur waited=0
    sleep "$min_wait"
    while (( waited < 60 )); do
        xcrun simctl io "$udid" screenshot --type=png "$SCRATCH/try.png" >/dev/null 2>&1
        cur="$(md5 -q "$SCRATCH/try.png")"
        if [[ "$cur" == "$prev" ]]; then mv "$SCRATCH/try.png" "$out"; return 0; fi
        prev="$cur"
        sleep 2
        waited=$((waited + 2))
    done
    return 1
}

# --- Take -----------------------------------------------------------------
installed=0
missing=0
for entry in "${selected[@]}"; do
    IFS='|' read -r file install args <<< "$entry"
    if [[ "$install" == "fresh" || $installed -eq 0 ]]; then install_fresh; installed=1; fi
    xcrun simctl terminate "$udid" "$BUNDLE_ID" 2>/dev/null || true
    # shellcheck disable=SC2086  # the arguments are meant to split
    xcrun simctl launch "$udid" "$BUNDLE_ID" $args >/dev/null
    if capture_settled "$SCRATCH/$file.png" 8; then
        sips -Z 1300 -s format jpeg -s formatOptions 80 "$SCRATCH/$file.png" --out "docs/help/$file.jpg" >/dev/null
        echo "Placed docs/help/$file.jpg ($(sips -g pixelWidth -g pixelHeight "docs/help/$file.jpg" | awk '/pixel/ {printf "%s ", $2}'))"
    else
        echo "NOT TAKEN: $file (the screen never stopped changing within 60 s)" >&2
        missing=$((missing + 1))
    fi
done

python3 scripts/help_guide.py
python3 scripts/help_guide.py --check
echo "Done in $(( (SECONDS - started) / 60 )) min: $(( ${#selected[@]} - missing )) of ${#selected[@]} retaken."
[[ $missing -eq 0 ]]
