#!/usr/bin/env bash
# Shows or sets PlowR's build number: CURRENT_PROJECT_VERSION in
# Versions.xcconfig (CFBundleVersion, for the app and the widget alike). The
# version people see, MARKETING_VERSION, is changed by hand in the same file.
#
#   scripts/bump_build.sh        # build + 1 (the release PR runs this)
#   scripts/bump_build.sh 215    # build = 215 (past a Release Flow build)
#   scripts/bump_build.sh --show # print version and build, change nothing
#
# App Store Connect refuses a build number it already holds, and
# scripts/ship.sh refuses one that isn't above the highest there, so the
# release PR bumps it once, and the change is committed in that PR.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
FILE="$ROOT/Versions.xcconfig"
VERSION=$(sed -n 's/^MARKETING_VERSION = \(.*\)$/\1/p' "$FILE")
BUILD=$(sed -n 's/^CURRENT_PROJECT_VERSION = \(.*\)$/\1/p' "$FILE")
# A build number here is 1 to 9 digits with no leading zero: App Store
# Connect compares builds as numbers, a leading zero reads as another number
# to people, and 9 digits keep the shell's arithmetic and tests exact.
whole() { [[ "$1" =~ ^[1-9][0-9]{0,8}$ ]]; }
whole "$BUILD" || { echo "bump_build.sh: CURRENT_PROJECT_VERSION in $FILE isn't a whole number from 1 to 999999999 with no leading zero: '$BUILD'" >&2; exit 1; }
if [ $# -gt 1 ]; then echo "usage: scripts/bump_build.sh [--show | <whole number>]" >&2; exit 2; fi
if [ "${1:-}" = "--show" ]; then
  echo "version $VERSION, build $BUILD"
  exit 0
fi
if [ $# -eq 1 ]; then
  whole "$1" || { echo "bump_build.sh: '$1' isn't a whole number from 1 to 999999999 with no leading zero (usage: scripts/bump_build.sh [--show | <whole number>])" >&2; exit 2; }
  NEXT=$1
else
  [ "$BUILD" -lt 999999999 ] || { echo "bump_build.sh: build $BUILD is the largest this script handles" >&2; exit 1; }
  NEXT=$((BUILD + 1))
fi
if [ "$NEXT" -le "$BUILD" ]; then
  echo "bump_build.sh: $NEXT isn't above the current build $BUILD; a build number never goes down" >&2
  exit 2
fi
sed -i '' "s/^CURRENT_PROJECT_VERSION = $BUILD\$/CURRENT_PROJECT_VERSION = $NEXT/" "$FILE"
grep -q "^CURRENT_PROJECT_VERSION = $NEXT\$" "$FILE" || { echo "bump_build.sh: could not write $NEXT to $FILE" >&2; exit 1; }
echo "version $VERSION, build $BUILD -> $NEXT"
