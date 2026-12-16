#!/usr/bin/env bash
# Thin wrapper. Ships a PlowR version to App Store Connect with the shared
# ship command, ~/.claude/toolkit/bin/ship.sh (its docs/ship.md; APP_TOOLKIT
# points at another toolkit folder, as for scripts/test.sh), driven by
# the "ship" section of .claude/app.json. Claude runs it; Joe never needs to.
#
#   scripts/ship.sh --rehearse    # on the release PR's branch: QA pre-pass,
#                                 # tests, archive, export; uploads nothing
#   scripts/ship.sh               # after Joe says "ship it", on the release
#                                 # PR's merge commit: also upload, wait for
#                                 # VALID, tag v<version>
#   scripts/ship.sh --prepare     # the same, then fill in App Store Connect
#                                 # from the Ship Card (never submits)
#
# Every other mode (--no-upload, --upload-only, --verify-only,
# --prepare-only) is the toolkit's; run it from a clean worktree, never Joe's
# folder. Xcode Cloud Release Flow stays the fallback (docs/ci.md).
set -euo pipefail
TOOLKIT="${APP_TOOLKIT:-$HOME/.claude/toolkit}"
if [[ ! -x "$TOOLKIT/bin/ship.sh" ]]; then
  echo "Shared toolkit not found: no $TOOLKIT/bin/ship.sh (set APP_TOOLKIT to override)." >&2
  exit 1
fi
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
exec "$TOOLKIT/bin/ship.sh" "$ROOT" "$@"
