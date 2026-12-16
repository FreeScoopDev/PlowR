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
case "$BUILD" in
  '' | *[!0-9]* | *$'\n'*) echo "bump_build.sh: CURRENT_PROJECT_VERSION in $FILE isn't one whole number: '$BUILD'" >&2; exit 1 ;;
esac
if [ "${1:-}" = "--show" ]; then
  echo "version $VERSION, build $BUILD"
  exit 0
fi
NEXT=${1:-$((BUILD + 1))}
case "$NEXT" in
  '' | *[!0-9]*) echo "usage: scripts/bump_build.sh [--show | <whole number>]" >&2; exit 2 ;;
esac
if [ "$NEXT" -le "$BUILD" ]; then
  echo "bump_build.sh: $NEXT isn't above the current build $BUILD; a build number never goes down" >&2
  exit 2
fi
sed -i '' "s/^CURRENT_PROJECT_VERSION = $BUILD\$/CURRENT_PROJECT_VERSION = $NEXT/" "$FILE"
grep -q "^CURRENT_PROJECT_VERSION = $NEXT\$" "$FILE" || { echo "bump_build.sh: could not write $NEXT to $FILE" >&2; exit 1; }
echo "version $VERSION, build $BUILD -> $NEXT"
