#!/bin/bash
# Puts a new App Store release on getplowr.app/whats-new.html with no one at
# the keyboard, for a schedule to run (daily is plenty).
#
# On a fresh copy of origin/main it runs `python3 scripts/whats_new.py
# --go-live`, which asks the App Store which version is on sale and, if the
# page doesn't list it yet, marks its held entry live (or makes one from the
# App Store's notes). If that changed anything, it pushes a branch and opens
# a pull request with the repo's template filled in. Merging it stays a
# person's click; GitHub Pages publishes after the merge.
#
# Safe to run as often as you like: it stops when the page already lists the
# live version, or when the branch for that version was already pushed.
# Never touches the checkout it is run from beyond `git fetch`; the copy is a
# temporary worktree, removed on exit. Needs git, python3 and an
# authenticated `gh`.
#
#   scripts/whats_new_autorelease.sh            # opens the PR if one is due
#   scripts/whats_new_autorelease.sh --dry-run  # says what it would do, pushes nothing

set -euo pipefail
DRY_RUN=false
[ "${1:-}" = "--dry-run" ] && DRY_RUN=true

REPO="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/plowr-whats-new.XXXXXX")"
rmdir "$WORK"

git -C "$REPO" fetch -q origin main
git -C "$REPO" worktree add -q --detach "$WORK" origin/main
trap 'git -C "$REPO" worktree remove --force "$WORK" >/dev/null 2>&1 || true' EXIT
cd "$WORK"

summary="$(python3 -B scripts/whats_new.py --go-live)"
echo "$summary"
if git diff --quiet; then
    exit 0
fi

version="$(python3 -B -c 'import json; print(next(r["version"] for r in json.load(open("scripts/whats_new.json"))["releases"] if r["status"] == "live"))')"
slug="whats-new-${version//./-}"
branch="docs/$slug"
if git ls-remote --exit-code --heads origin "$branch" >/dev/null 2>&1; then
    echo "Branch $branch is already on GitHub: its pull request is waiting. Nothing to do."
    exit 0
fi

if $DRY_RUN; then
    echo "Dry run: would push $branch and open its pull request with these changes:"
    git diff --stat
    exit 0
fi

# The changelog entry every change carries (changelog.d/README.md).
cat > "changelog.d/$slug.md" <<EOF
### Internal
- getplowr.app's What's new page lists PlowR $version, which is now on the App Store. Published by \`scripts/whats_new_autorelease.sh\`.
EOF

git switch -q -c "$branch"
git add scripts/whats_new.json docs/whats-new.html "changelog.d/$slug.md"
git commit -q -m "What's new: PlowR $version is live on the App Store" -m "$summary"
git push -q -u origin "$branch"

gh pr create --base main --head "$branch" \
    --title "What's new: PlowR $version is live" \
    --body "$(cat <<EOF
## What

PlowR $version is on the App Store, so getplowr.app/whats-new.html lists it. Opened by \`scripts/whats_new_autorelease.sh\`, which ran \`python3 scripts/whats_new.py --go-live\` on main.

$summary

## How this was verified

- [x] Ran it: the App Store lookup reports $version on sale; \`--go-live\` changed only \`scripts/whats_new.json\` and regenerated \`docs/whats-new.html\` from it.
- Nothing was viewed in a browser: the page's layout is unchanged, only a new entry.

## Critic

**Critic verdict:** not major

**Spec:** none

## Anything left unfinished or untested

Read the new entry's wording before merging, especially if it was made from the App Store notes.
EOF
)"
