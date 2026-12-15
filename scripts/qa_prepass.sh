#!/bin/bash
# The QA pre-pass: runs the standing regression checks a simulator can make
# on one commit, and leaves a screenshot of every step for reading.
# docs/qa-prepass.md says what a pass does and doesn't mean, and which
# regression steps still need a device.
#
#   scripts/qa_prepass.sh <commit>                  # every check
#   scripts/qa_prepass.sh <commit> route-resume     # one check (or several)
#   scripts/qa_prepass.sh --list                    # the checks
#   scripts/qa_prepass.sh --prune                   # only step 5 below
#
# What it does:
#
#   1. Makes a detached worktree of <commit> beside the other worktrees
#      ($QA_WORKTREE_DIR, default ~/Desktop/Apps/PlowR-claude), so the build
#      is that commit and nothing else. It is removed at the end, with its
#      DerivedData, whether the run passed, failed or was interrupted.
#   2. Boots a simulator of its own, "$QA_SIM" (default "PlowR QA iPhone 17",
#      an iPhone 17 on the newest iOS, created the first time), with PlowR
#      removed first, so a run starts from no preferences.
#   3. Runs the selected QAPrepassTests there through the worktree's
#      scripts/ui_tests.sh: the unit tests' build, the app launched as the
#      sample business, off iCloud (DemoApp). Each step of a check saves
#      <check>-<nn>-<step>.png; a failure saves <check>-<nn>-FAILED.png.
#   4. Writes report.md beside the screenshots: the commit, the simulator,
#      and each check passed or failed with the failing step and assertion.
#   5. Deletes old run folders: the newest $QA_KEEP_RUNS stay (default 3, this
#      run among them). Only folders in ~/Desktop/Apps/qa-runs/PlowR/ still
#      named as this script names them, newest by the time in the name: rename
#      one to keep it for good. With $QA_RUN_DIR set it deletes nothing.
#
# Output goes outside the repo: $QA_RUN_DIR, or
# ~/Desktop/Apps/qa-runs/PlowR/<version>-<short sha>-<timestamp>/.
# Exits non-zero unless every selected check passed. One run at a time: it
# refuses to start while another xcodebuild is running.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
QA_SIM="${QA_SIM:-PlowR QA iPhone 17}"
DEVICE_TYPE="com.apple.CoreSimulator.SimDeviceType.iPhone-17"
BUNDLE_ID="Scoops.PlowR"
WORKTREES="${QA_WORKTREE_DIR:-$HOME/Desktop/Apps/PlowR-claude}"
TESTS_FILE="PlowRUITests/QAPrepassTests.swift"
RUNS="$HOME/Desktop/Apps/qa-runs/PlowR"
KEEP="${QA_KEEP_RUNS:-3}"
[[ "$KEEP" =~ ^[1-9][0-9]{0,3}$ ]] || {
    echo "QA_KEEP_RUNS must be a whole number, 1 or more: $KEEP" >&2
    exit 2
}

# The checks a tests file defines: test_route_resume is the check route-resume.
checks_in() { sed -n 's/.*func test_\([a-z_]*\)().*/\1/p' "$1" | tr '_' '-'; }

# Deletes all but the newest $KEEP run folders. $1, when given, is the run just
# made: always one of those kept, whatever the clock did. Never fails a run.
prune_runs() {
    local just_made="${1:-}" made='^([0-9]+(\.[0-9]+)*|unknown)-[0-9a-f]{7}-([0-9]{8}-[0-9]{6})$'
    local path name stamp kept=0 found=()
    if [[ -n "${QA_RUN_DIR:-}" ]]; then
        echo "QA_RUN_DIR is set: no run folder deleted."
        return 0
    fi
    [[ -d "$RUNS" && ! -L "$RUNS" ]] || return 0
    for path in "$RUNS"/*; do
        name="${path##*/}"
        [[ -d "$path" && ! -L "$path" && "$name" =~ $made ]] || continue
        stamp="${BASH_REMATCH[3]}"
        if [[ "$path" == "$just_made" ]]; then kept=1; else found+=("$stamp $name"); fi
    done
    [[ ${#found[@]} -gt 0 ]] || return 0
    while read -r stamp name; do
        if [[ $kept -lt $KEEP ]]; then
            kept=$((kept + 1))
        elif rm -rf -- "${RUNS:?}/${name:?}"; then
            echo "Deleted old run folder: $RUNS/$name"
        else
            echo "Warning: couldn't delete old run folder: $RUNS/$name" >&2
        fi
    done < <(printf '%s\n' "${found[@]}" | LC_ALL=C sort -r)
    return 0
}

if [[ "${1:-}" == "-h" || "${1:-}" == "--help" || $# -eq 0 ]]; then
    sed -n '2,35p' "$0" | sed 's/^# \{0,1\}//'
    [[ $# -gt 0 ]]; exit
fi
if [[ "$1" == "--list" ]]; then
    checks_in "$ROOT/$TESTS_FILE"
    exit 0
fi

if [[ "$1" == "--prune" ]]; then
    [[ $# -eq 1 ]] || { echo "--prune takes nothing else" >&2; exit 2; }
    prune_runs
    exit 0
fi

SHA="$(git -C "$ROOT" rev-parse --verify --quiet "$1^{commit}")" || {
    echo "Not a commit in this repository: $1" >&2
    exit 2
}
SHORT="$(git -C "$ROOT" rev-parse --short=7 "$SHA")"
shift

if pgrep -x xcodebuild >/dev/null; then
    echo "Another xcodebuild is running; wait for it to finish (one build at a time)." >&2
    exit 3
fi

WT="$WORKTREES/qa-prepass-$SHORT"
if [[ -e "$WT" ]]; then
    echo "$WT already exists: another pre-pass of this commit is running, or one was killed." >&2
    echo "If none is running: git -C \"$ROOT\" worktree remove --force \"$WT\"" >&2
    exit 3
fi

udid=""
RUN=""
cleanup() {
    status=$?
    trap - EXIT INT TERM
    if [[ -n "$udid" ]]; then
        xcrun simctl terminate "$udid" "$BUNDLE_ID" 2>/dev/null || true
        # PlowR and the store its checks kept don't stay on the simulator.
        xcrun simctl uninstall "$udid" "$BUNDLE_ID" 2>/dev/null || true
        xcrun simctl status_bar "$udid" clear 2>/dev/null || true
        xcrun simctl ui "$udid" appearance light 2>/dev/null || true
        xcrun simctl shutdown "$udid" 2>/dev/null || true
    fi
    # The worktree's DerivedData: the folder Xcode made for this project path.
    for plist in "$HOME"/Library/Developer/Xcode/DerivedData/PlowR-*/info.plist; do
        [[ -f "$plist" ]] || continue
        if [[ "$(/usr/libexec/PlistBuddy -c 'Print :WorkspacePath' "$plist" 2>/dev/null)" == "$WT/PlowR.xcodeproj" ]]; then
            rm -rf -- "$(dirname "$plist")"
        fi
    done
    if [[ -d "$WT" ]]; then
        git -C "$ROOT" worktree remove --force "$WT" 2>/dev/null || rm -rf -- "${WT:?}"
    fi
    git -C "$ROOT" worktree prune 2>/dev/null || true
    [[ -z "$RUN" ]] || echo "Run folder: $RUN"
    exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT TERM

# --- The commit, checked out by itself ---------------------------------------
mkdir -p "$WORKTREES"
git -C "$ROOT" worktree add --detach "$WT" "$SHA" >/dev/null
if [[ ! -f "$WT/$TESTS_FILE" || ! -x "$WT/scripts/ui_tests.sh" ]]; then
    echo "Commit $SHORT has no $TESTS_FILE: it is from before the pre-pass existed." >&2
    exit 2
fi

ALL="$(checks_in "$WT/$TESTS_FILE")"
selected=()
for want in "$@"; do
    grep -qx -- "$want" <<< "$ALL" || {
        echo "No check named $want in commit $SHORT. It has:" >&2
        echo "$ALL" | sed 's/^/  /' >&2
        exit 2
    }
    selected+=("$want")
done
if [[ ${#selected[@]} -eq 0 ]]; then
    while read -r check; do [[ -z "$check" ]] || selected+=("$check"); done <<< "$ALL"
fi

VERSION="$(sed -n 's/^MARKETING_VERSION *= *\([0-9.]*\).*/\1/p' "$WT/Versions.xcconfig" | head -1)"
RUN="${QA_RUN_DIR:-$RUNS/${VERSION:-unknown}-$SHORT-$(date +%Y%m%d-%H%M%S)}"
case "$RUN" in
    *" "*) echo "The run folder's path can't hold a space: $RUN" >&2; RUN=""; exit 2 ;;
    "$ROOT"/*|"$WT"/*) echo "The run folder must be outside the repository: $RUN" >&2; RUN=""; exit 2 ;;
esac
mkdir -p "$RUN"
echo "Pre-pass of $SHORT (PlowR ${VERSION:-?}): ${#selected[@]} check(s)"

# --- Simulator ---------------------------------------------------------------
udid="$(xcrun simctl list devices available -j | python3 -c '
import json, sys
for devices in json.load(sys.stdin)["devices"].values():
    for d in devices:
        if d["name"] == sys.argv[1]:
            print(d["udid"]); raise SystemExit
' "$QA_SIM")"
if [[ -z "$udid" ]]; then
    runtime="$(xcrun simctl list runtimes -j | python3 -c '
import json, sys
ios = [r for r in json.load(sys.stdin)["runtimes"] if r["platform"] == "iOS" and r["isAvailable"]]
print(sorted(ios, key=lambda r: [int(x) for x in r["version"].split(".")])[-1]["identifier"])')"
    udid="$(xcrun simctl create "$QA_SIM" "$DEVICE_TYPE" "$runtime")"
    echo "Created simulator \"$QA_SIM\" ($udid)"
    # A simulator on its first boot ignores a test's request for dark
    # appearance (iOS 27.2, 2026-12-14: dark-mode saved light screenshots and
    # passed). Booted once with its appearance switched, then shut down, it
    # doesn't. dark-mode now fails if the screen isn't dark, whatever the cause.
    xcrun simctl boot "$udid"
    xcrun simctl bootstatus "$udid" -b >/dev/null
    xcrun simctl ui "$udid" appearance dark
    xcrun simctl ui "$udid" appearance light
    xcrun simctl shutdown "$udid"
fi
SIM_OS="$(xcrun simctl list devices -j | python3 -c '
import json, sys
for runtime, devices in json.load(sys.stdin)["devices"].items():
    if any(d["udid"] == sys.argv[1] for d in devices):
        print(runtime.rsplit(".", 1)[-1].replace("-", " ", 1).replace("-", "."))
' "$udid")"
xcrun simctl boot "$udid" 2>/dev/null || true
xcrun simctl bootstatus "$udid" -b >/dev/null
# No preferences, sign-in flags or store left by an earlier run.
xcrun simctl uninstall "$udid" "$BUNDLE_ID" 2>/dev/null || true
xcrun simctl ui "$udid" appearance light
xcrun simctl ui "$udid" content_size large 2>/dev/null || true
xcrun simctl status_bar "$udid" override --time 9:41 --dataNetwork wifi --wifiMode active --wifiBars 3 \
    --cellularMode active --cellularBars 4 --batteryState charged --batteryLevel 100
# Always, so the route screen neither asks nor notes that it wants more.
xcrun simctl privacy "$udid" grant location-always "$BUNDLE_ID" 2>/dev/null || true

# --- Run ---------------------------------------------------------------------
started=$SECONDS
tests=()
for check in "${selected[@]}"; do tests+=("QAPrepassTests/test_${check//-/_}"); done
set +e
( cd "$WT" && PLOWR_UI_TEST_SIM="$udid" PLOWR_UI_TEST_ENV="PLOWR_SHOT_DIR=$RUN" \
    scripts/ui_tests.sh "${tests[@]}" ) 2>&1 | tee "$RUN/ui_tests.log"
ui_exit=${PIPESTATUS[0]}
set -e
# A failed run keeps its log and result bundle in a temporary folder: the log
# is kept with the run, the rest (large) is deleted.
kept_log="$(sed -n 's/^Full log: //p' "$RUN/ui_tests.log" | tail -1)"
if [[ -n "$kept_log" && -f "$kept_log" ]]; then
    cp "$kept_log" "$RUN/xcodebuild.log"
    case "$(dirname "$kept_log")" in */plowr-ui-test.*) rm -rf -- "$(dirname "$kept_log")" ;; esac
fi

# --- Report ------------------------------------------------------------------
# Each check wrote <check>.status as it ended (QAPrepassTests.tearDown): no
# file means it never finished (a build failure, or the runner was ended).
set +e
python3 - "$RUN" "$SHA" "$(git -C "$ROOT" log -1 --format=%s "$SHA")" "${VERSION:-?}" "$QA_SIM" "$SIM_OS" \
    "$ui_exit" "$(( (SECONDS - started) / 60 ))" "${selected[@]}" <<'PY'
import datetime, os, sys
run, sha, subject, version, sim, sim_os, ui_exit, minutes, *checks = sys.argv[1:]
rows, bad = [], 0
for check in checks:
    shots = sorted(f for f in os.listdir(run) if f.startswith(check + "-") and f.endswith(".png"))
    path = os.path.join(run, check + ".status")
    if os.path.exists(path):
        lines = open(path).read().strip().splitlines() or ["did not finish"]
        result, detail = lines[0], " / ".join(lines[1:])
        os.remove(path)
    else:
        result, detail = "did not finish", "no result: see ui_tests.log (and xcodebuild.log if it is here)"
    if result != "passed":
        bad += 1
    rows.append((check, result, len(shots), detail))
with open(os.path.join(run, "report.md"), "w") as out:
    out.write("# PlowR QA pre-pass\n\n")
    out.write("- Commit: `%s` (%s)\n- Version: %s\n" % (sha, subject, version))
    out.write("- Simulator: %s, %s\n" % (sim, sim_os))
    out.write("- Run: %s, %s min\n" % (datetime.datetime.now().strftime("%Y-%m-%d %H:%M"), minutes))
    out.write("- Result: **%s** (%d of %d checks passed)\n\n" % (
        "PASSED" if bad == 0 and ui_exit == "0" else "FAILED", len(rows) - bad, len(rows)))
    out.write("| Check | Result | Screenshots | Failing step and assertion |\n| --- | --- | --- | --- |\n")
    for check, result, shots, detail in rows:
        out.write("| %s | %s | %d | %s |\n" % (check, result, shots, detail.replace("|", "\\|")))
    out.write("\nA pass says each step's assertions held in a simulator, off iCloud, on the sample\n"
              "business. Read the screenshots: layout, wording and colour are judged by eye, not\n"
              "asserted. The device-only steps in docs/qa-prepass.md are not covered by this run.\n")
for check, result, shots, detail in rows:
    print("  %-16s %s%s" % (check, result, "  " + detail if detail else ""))
sys.exit(0 if bad == 0 and ui_exit == "0" else 1)
PY
result=$?
set -e
echo "Report: $RUN/report.md"
[[ ! -f "$RUN/report.md" ]] || prune_runs "$RUN" || true
exit "$result"
