# CI — what runs, where, and why

Written 2026-09-26. Correct it when it goes stale.

Xcode Cloud is configured in App Store Connect and **cannot be expressed as a
file in this repo**. Xcode Cloud has no workflow-as-code format, so this
document records its settings. Since 2026-10-10 what gates `main` is GitHub
Actions (`.github/workflows/`, see the Status table); Xcode Cloud keeps only
`Release Flow`.

This repo is public, so this file holds settings only. It has no account IDs,
no links into App Store Connect, and no internal channel or tool references
beyond names that reveal nothing.
It is also excluded from the getplowr.app website by `docs/_config.yml`,
because GitHub Pages publishes everything else in `docs/`.

## Status

| | |
| --- | --- |
| GitHub Actions `Tests` (`.github/workflows/tests.yml`) | Removed 2026-09-27 for Xcode Cloud's `CI Tests`. **Back 2026-10-10**, job `Unit tests (iOS)` on `macos-26` (on `xcode-27`, Xcode 27, since 2026-11-25): the membership's Xcode Cloud hours ran out and every `CI Tests` run was cancelled. It runs the full scheme through the toolkit's `bin/test.sh` (pinned commit). First run 9 min (965 tests, Xcode 26.6). Since 2026-10-19 each test may take 2 minutes, and the log and result bundle are uploaded when a run fails or is cancelled: a hung test had run into the job's 45 minutes with no log kept. Since 2026-11-24 the tests run one at a time (`-parallel-testing-enabled NO`, as a local run does): with parallel testing on, Swift Testing started all ~1000 tests at once in the one test process, they queued on the main thread for ~145 s, and every test's 2-minute clock ran from launch, so ~40 tests a run were cut off unseen and now and then one failed after 120.000 s, a different one each time. **Required since 2026-10-10** in place of `CI Tests`. Free on a public repo. |
| GitHub Actions `Tests re-run` (`.github/workflows/tests-rerun.yml`) | **Added 2026-12-17.** `xcode-27` is the only GitHub-hosted image with Xcode 27 (no `macos-` image has it), and some days no runner of it frees up in 15 minutes: GitHub cancels `Unit tests (iOS)` before any step runs and the run fails. This workflow re-runs such a run, six tries in all with a ten-minute pause before each re-run (three tries with no pause was not enough on day one), and only when a job was cancelled with no step run and no job really failed, the run failed (a run a newer push replaced is "cancelled"), and its commit is still the head of its pull request or of main. The rules are `scripts/ci_rerun_unstarted.sh`; `DRY_RUN=1 scripts/ci_rerun_unstarted.sh <run-id>` says what it would do with any run. It is not a required check. |
| Xcode Cloud `CI Tests` | **Created 2026-09-26** (steps 1–13). Green on its first run (#7); failed a deliberate break (#8) as it should. **Retired 2026-10-10**: no longer required; its Pull Request start condition is to be removed in App Store Connect so it stops spending hours. |
| Xcode Cloud `Release Flow` | **Created 2026-09-26** (steps 14–19). Built every release through 2.1.0 (build 206, the last Xcode Cloud build). **The fallback since 2026-12-16**: releases are archived and uploaded on the Mac by `scripts/ship.sh` ("How a release is built" below), and Release Flow is used only when that can't run. |
| GitHub Actions `Critic verdict` (`.github/workflows/critic-verdict.yml`) | **Added 2026-10-09.** Fails a major PR (a `feat/` branch, or more than `criticMinLines` changed lines of Swift outside `PlowRTests`) whose description has no critic verdict, or a BLOCK one; re-runs when the description is edited. **Required since 2026-10-09**, after it posted on #127 and failed a deliberate break (#128: red with no verdict, red with BLOCK, green with APPROVE). |
| Branch protection on `main` | **Active since 2026-09-27.** Ruleset "Protect main": no deletion, no force-push, changes only through a PR (squash merge, 0 approvals), required checks `Unit tests (iOS)` (GitHub Actions, since 2026-10-10; it replaced `PlowR \| CI Tests \| Test - iOS`), `Service-language guard` and `SwiftLint` (added 2026-09-27), and `Critic verdict` (added 2026-10-09). No bypass list. Check with `gh api repos/FreeScoopDev/PlowR/rules/branches/main`, not the settings page. |

Update this table as each row changes.

## UI tests: not on CI

`PlowRUITests` (since 2026-12) has a scheme of its own, `PlowRUITests`. The
`PlowR` scheme, which `tests.yml` tests and Release Flow archives, doesn't
name the target, so no CI run builds or runs it and it uses no Xcode Cloud
hours. Run it on a Mac with `scripts/test.sh --ui`. Adding it to CI (a job in
`tests.yml` on the free GitHub runner, or the `PlowR` scheme) is a decision
for Joe: it would add minutes to every pull request.

## When the macOS tests run

Added 2026-10-25. The `Tests` workflow always starts, because `Unit tests
(iOS)` is a required check and a workflow that never started would leave it
pending forever. A small Linux job (`Classify changes`) decides whether the
macOS job runs; a skipped required job counts as passing.

| Event | macOS tests |
| --- | --- |
| Push to `main` | Always run. |
| Pull request, draft | Skipped. |
| Pull request, ready for review, docs only | Skipped. Docs only means every changed file is under `docs/` or `changelog.d/`, or is a Markdown file. |
| Pull request, ready for review, anything else | Run (Swift, the Xcode project, tests, assets, scripts, workflows). |

To run the tests on a draft, mark the PR **ready for review**; that starts the
run (`ready_for_review` is one of the workflow's triggers). A newer push to
the same PR still cancels the run in progress.

## How a release is built

Since 2026-12-16 a release is archived and uploaded on the Mac, not by
Xcode Cloud. `scripts/ship.sh` is a thin wrapper around the shared ship
command (`~/.claude/toolkit/bin/ship.sh`, described in the toolkit's
`docs/ship.md`), driven by the `ship` section of `.claude/app.json`.

1. **The release PR** bumps `MARKETING_VERSION` by hand and the build number
   with `scripts/bump_build.sh` (+1), both in `Versions.xcconfig`, and folds
   `changelog.d/` as usual. On its branch Claude runs
   `scripts/ship.sh --rehearse`: every check, the QA pre-pass, the unit
   tests, `xcodebuild archive`, and the export, with nothing uploaded,
   tagged, or kept. Its report goes on the Ship Card.
2. **After Joe merges it and says "ship it"**, Claude runs
   `scripts/ship.sh` from a clean worktree of the merge commit (`--prepare`
   to also fill in App Store Connect from the Ship Card). It runs the
   checks, the QA pre-pass and the unit tests again on that commit, archives
   and exports once, uploads with the App Store Connect key, waits until
   the build is `VALID`, and tags `v<version>`. It never submits for review.
3. **Release Flow is the fallback**, for when the Mac can't do it (signing
   or upload refused, the Mac unavailable). See the next section first.

What `scripts/ship.sh` checks before it builds: the tree is clean, HEAD is
the release PR's merge commit on `origin/main`, `changelog.d/` is folded, the
build number is above every build App Store Connect holds, every target
that ships (the app and `PlowRWidgetsExtension`) has the version and build
from `Versions.xcconfig`, the bundle IDs and team match, export compliance
(`ITSAppUsesNonExemptEncryption`) is NO, the app has its privacy manifest,
and the App Store icon has no alpha channel. Then, in a copy of the commit:
the CloudKit schema check against `cloudkit/production-schema.ckdb`, and
the QA pre-pass (`scripts/qa_prepass.sh <commit>`, about 30
minutes). Expect about 40 minutes for the checks and the unit tests, a few
minutes for the archive, and the upload and processing on top.

### The CloudKit schema export

When a release changes the SwiftData models (any file under
`PlowR/Models/`, or `PlowR/PlowRApp.swift`, which lists the models that
sync) since the last `v*` tag, the release PR commits the Production
schema's export as `cloudkit/production-schema.ckdb`, and the ship checks
the models against it (the toolkit's `bin/cloudkit-schema-check.sh`). Joe
exports it himself: CloudKit Console → the PlowR container → **Production**
→ **Schema** → **Export Schema…**, saved as that file; Claude can't. Without
the file, a ship of such a release **fails at preflight**
(`... is required: no cloudkit/production-schema.ckdb in the commit, and N
file(s) matching requiredIfChanged changed since v<last>`), and
`--rehearse` on the release PR prints a `REHEARSAL WARNING` line saying so,
so it shows before the merge. When no model file changed, the check is
skipped and the run says so. (The `requiredIfChanged` rule is the toolkit's,
`docs/ship.md`; the crew container's schema is separate and checked by
`CrewCloudRecordTests` against `cloudkit/crew-schema.ckdb`.)

### The build number, and keeping the fallback ahead

`CURRENT_PROJECT_VERSION` in `Versions.xcconfig` is the build number that
ships. It started at 209 on 2026-12-16, above Xcode Cloud's last build (206,
version 2.1.0), so the first local ship is build 210.

Release Flow does not read it: Xcode Cloud numbers every build from its own
counter, one for the whole app ("Xcode Cloud ignores
`CURRENT_PROJECT_VERSION`" below), and App Store Connect takes the number of
the Xcode Cloud build. Apple's documentation doesn't say that counter
moves for builds uploaded from the Mac, so assume it doesn't: after a local
ship it may still offer 207, a number App Store Connect may already hold.
So:

- **Before starting Release Flow**, Joe moves Xcode Cloud's counter above the
  highest build App Store Connect lists for PlowR (TestFlight → iOS Builds,
  or Claude reads it with `asc.py builds`): App Store Connect → Apps →
  PlowR → **Xcode Cloud** tab → **Settings** in the sidebar → **Build
  Number** tab → **Edit** next to **Next Build Number** → enter the highest
  build plus one → Save. (Apple: "Setting the next build number for Xcode
  Cloud builds"; it needs the Admin or App Manager role.) Not needed when
  every release since the last Release Flow build also went through Release
  Flow.
- **After a Release Flow build**, the next release PR sets the local number
  past it: `scripts/bump_build.sh <Release Flow's build + 1>` instead of the
  plain +1. If it is forgotten, `scripts/ship.sh` stops at preflight with
  "build N is not higher than M", and nothing is built or uploaded.

## Xcode Cloud

Two workflows, both on `https://github.com/FreeScoopDev/PlowR.git` /
`PlowR.xcodeproj`, scheme `PlowR`.

**The 25 compute hours a month belong to the developer membership, not to one
app.** Keep PR runs to the unit tests (plus a short UI smoke suite once one
exists) and keep one change per PR.

### `CI Tests` — retired 2026-10-10

Kept as a record, and for re-creating it if Xcode Cloud hours allow. It no
longer gates `main`: GitHub Actions `Unit tests (iOS)` does.

| | |
| --- | --- |
| Start condition | **Pull Request Changes**, source `Any Branch`, target `main`, starts if any file changes |
| Auto-cancel | On. A newer push to the same branch cancels the running build. |
| Action | **Test - iOS**, scheme `PlowR`, **Required to Pass**, Test Option `Test (Use Scheme Setting)`, 1 destination: **iPhone 17** simulator, latest iOS |
| Environment | Xcode **26.6 (17F113)**, macOS **Tahoe 26.5.1**, pinned, as it was when retired. A re-created workflow uses Latest Release, as Release Flow does. |
| Clean | **Off**, so caches are restored and runs stay fast |
| Notifies | Slack `#plowr-ci`, all successes and failures |

It posts the `PlowR | CI Tests | Test - iOS` check. "Use Scheme Setting" means
**the `PlowR` scheme decides which test targets run.** Adding a target to the
scheme's Test action changes CI coverage with no edit here.

### `Release Flow` — the fallback release path

| | |
| --- | --- |
| Start condition | **Manual Start** only, restricted to **`main`**. Pull Request and Tag **Not Enabled**. |
| Action | **Archive - iOS**, scheme `PlowR`, Distribution Preparation **TestFlight and App Store** |
| Environment | Xcode **Latest Release** (not beta), since 2026-11-25: Xcode 27 today. It was pinned to Xcode 26.6 / Tahoe 26.5.1 through 1.10.0, whose upload Apple warned about (ITMS-90725: the iOS 27 SDK is required from April 2027). Not pinned, so a new Xcode reaches release builds by itself: when a new major Xcode ships, move `tests.yml` to it too, so the tests check what ships. |
| Clean | **On**. Slower, but a release build must not depend on a cache. |
| Post-action | **TestFlight Internal Testing** to the internal tester group |
| Notifies | Slack `#plowr-releases`, all successes and failures |

**Why "TestFlight and App Store" and not "TestFlight (Internal Testing
Only)":** Apple never accepts an internal-only build for App Store review or
external testing. The check that matters: a Release Flow build must be offered
under **Add Build** on an App Store version page.

**Why `main` only:** with `Any Branch`, a mis-click in the Start dialog can
archive a feature branch straight to TestFlight.

### Xcode Cloud behaviour to know

- **One build-number counter for the whole app.** Every `CI Tests` run uses up
  a number, just as an archive does. Never predict the next build number; read
  it off the finished archive. Xcode Cloud ignores `CURRENT_PROJECT_VERSION`:
  every Release Flow build up to 206 shipped while the file said 1. Keeping
  its counter ahead of local ships is under "The build number, and keeping
  the fallback ahead".
- **Pinned toolchains get retired** (Release Flow is on Latest Release since
  2026-11-25, so this applies only to a pinned workflow). Pinning makes a toolchain change a dated,
  deliberate edit instead of a silent one. The cost: Apple periodically
  removes old macOS images. When that happens, the parent `PlowR | CI Tests`
  status fails within seconds and no `… | Test - iOS` check-run ever appears,
  because nothing compiled. Fix: Manage Workflows → Environment, on **both**
  workflows, pick the newest macOS offered, Rebuild.
- **Sometimes Xcode Cloud never hears about a PR.** No status appears, not
  even `pending`. Re-fire with `gh pr close <N> && gh pr reopen <N>`. First
  check that the PR's base is `main`: a PR stacked on another branch gets no
  run, by design.
- **Tests must never touch real CloudKit.** `PlowRApp.isRunningUnderTests`
  skips CloudKit mirroring. Without it the host app traps a few seconds after
  launch ("Test crashed with signal trap before establishing connection").

## Setting it up (one time, Joe)

Written from Apple's documentation, not yet walked through for PlowR. If a
screen doesn't match a step, stop and tell Claude what you see.

**Before you start**

1. In Terminal, check that your PlowR folder is on an up-to-date `main`:
   `git -C ~/Desktop/Apps/PlowR status -sb`. You should see
   `## main...origin/main` with no `[behind N]`. If you see `behind`, run
   `git -C ~/Desktop/Apps/PlowR pull --ff-only` first.
2. Open https://appstoreconnect.apple.com → **Apps**. Check that **PlowR**
   is listed. If it isn't, stop and tell Claude. Xcode Cloud needs the app
   record first.
3. In Slack, create two channels, **#plowr-ci** and **#plowr-releases**.

**Create `CI Tests` (in Xcode — Apple requires the first workflow to be made there)**

4. Open `~/Desktop/Apps/PlowR/PlowR.xcodeproj` in Xcode.
5. Menu **Product → Xcode Cloud → Create Workflow…**. If the menu isn't
   there, open the Report navigator (⌘9), choose the **Cloud** tab and click
   **Get Started**.
6. Choose the product **PlowR** and click **Next**. Xcode proposes a
   default workflow. Click **Edit Workflow**.
7. **General**: set Name to `CI Tests`.
8. **Environment**: set Xcode Version to **Latest Release** (not a beta),
   as Release Flow uses, and macOS to what it pairs with.
9. **Start Conditions**: delete the default "Branch Changes" condition. Add
   **Pull Request Changes** with Source `Any Branch`, Target `main`, "Start a
   build for any changes". Turn **Auto-cancel Builds** on.
10. **Actions**: delete the default Archive action. Add **Test**: platform
    iOS, scheme `PlowR`, Test Option **Use Scheme Setting**, destination
    **iPhone 17** / Latest iOS. Tick **Required to pass**.
11. **Post-Actions**: add **Notify → Slack** → `#plowr-ci` → Success and
    Failure. If Xcode asks you to authorize Slack, accept for Slack only.
12. Click **Save**, then **Next**. Xcode asks to **Grant Access** to GitHub.
    Click it. On GitHub, set the Xcode Cloud app's repository access so it
    includes **FreeScoopDev/PlowR**. Save.
13. Back in Xcode, click **Complete**. Don't start a build by hand. Tell
    Claude, who opens a small PR to trigger the first run.

**Create `Release Flow` (in App Store Connect)**

14. App Store Connect → Apps → **PlowR** → **Xcode Cloud** tab → **Manage
    Workflows** → **+**.
15. Name `Release Flow`. Environment: same pins as step 8. Clean: **On**.
16. Start Conditions: remove any defaults. Add **Manual Start**, restricted
    to branch **`main`**.
17. Actions: add **Archive**, platform iOS, scheme `PlowR`, Distribution
    Preparation **TestFlight and App Store**. Double-check this one; see
    "Why" above.
18. Post-Actions: add **TestFlight Internal Testing** → your internal tester
    group. Add **Notify → Slack** → `#plowr-releases` → Success and Failure.
19. Click **Save**. Don't press Start. Release Flow is first used in a
    release, whenever the first PlowR release is decided.

**What Claude does after**

- Watched the first `CI Tests` run (PR #7, green). Proved it gates by
  opening a throwaway PR that broke the app on purpose (#8): `Test - iOS`
  reported 1 test failure and `CI Tests` failed. Then removed
  `.github/workflows/tests.yml`.
