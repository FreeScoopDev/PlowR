# The QA pre-pass

Before a release, every regression step used to be worked by hand on a
phone, including steps a simulator could have shown to be broken first. The
pre-pass runs the steps a simulator can make, on the exact commit being
released, and leaves a screenshot of every step. Device time then goes only
to what needs a device.

It is a set of UI tests (`PlowRUITests/QAPrepassTests.swift`) and a script
that runs them on one commit (`scripts/qa_prepass.sh`). Like the other UI
tests it runs only when asked for: never on CI, never on Xcode Cloud, and
it is not in the `PlowR` scheme.

## Running it

    scripts/qa_prepass.sh <commit>                 # every check, about 25 minutes
    scripts/qa_prepass.sh <commit> route-resume    # one check (or several)
    scripts/qa_prepass.sh --list                   # the checks

`<commit>` is the commit the build was made from: for a release, the
release PR's merge commit. The script:

1. Makes a detached worktree of that commit beside the other worktrees, so
   what is built is that commit and nothing else, and removes it and its
   DerivedData at the end (also when the run fails or is interrupted).
2. Boots a simulator of its own, "PlowR QA iPhone 17" (created the first
   time), removes PlowR from it so no preferences are left from an earlier
   run, and sets light appearance and the default text size.
3. Runs the checks through `scripts/ui_tests.sh`: the unit tests' unsigned
   Debug build, launched as the sample business with iCloud off
   (`-PlowRDemoOffline YES`).
4. Writes the run folder, outside the repository:
   `~/Desktop/Apps/qa-runs/PlowR/<version>-<short sha>-<timestamp>/` (or
   `QA_RUN_DIR`), holding `<check>-<nn>-<step>.png` for every step,
   `<check>-<nn>-FAILED.png` where a check stopped, `report.md` (commit,
   simulator and iOS, each check passed or failed with the failing step and
   assertion) and `ui_tests.log`.

It exits non-zero unless every selected check passed. It refuses to start
while another `xcodebuild` is running: one build and one simulator at a
time. Run folders are not cleaned up by the script; delete old ones when
the release is out.

The commit must already hold the pre-pass (it runs the commit's own tests),
so it can't be pointed at a release from before it existed.

## What a pass means, and doesn't

A passed check means each step's assertions held: the screen was reached,
the named labels and amounts were on it. It does not mean the screen looks
right. **Read the screenshots**: layout, clipped text, colour and wording
are judged by eye, and the dark mode and large text checks assert nothing
but that each screen opened.

A pass is also about this build only in this setting:

- a **Debug** build, unsigned, where the release is a signed Release build;
- **iCloud off**, a store in a file of its own that the check wipes first
  (`-PlowRDemoKeepStore YES`, `-PlowRDemoWipeStore YES`; Debug only), so
  nothing about sync, the shared app-group store or migration from an older
  version's data is exercised;
- the **sample business**, on the free plan, not a real account's data;
- a **simulator**: no camera, no Messages, no Mail account, no purchases,
  no lock screen worth judging.

So a pass never covers a step marked "device only" below, and the report
says so too.

## The checks

| Check | What it does | What it asserts |
| --- | --- | --- |
| `route-resume` | Starts the sample route, completes the first stop, ends the app, opens it again | The route screen comes back on the second stop, and the first stop's job is in the record |
| `undo-stop` | Completes a stop, taps Undo | The completed stop is the current stop again |
| `route-recap` | Completes every stop | The recap shows, with one job record per stop |
| `invoice-totals` | Makes an invoice, Mark Sent, Mark Paid | The same amounts on the invoice, in Documents and on Home at each stage |
| `dark-mode` | Opens the main screens in dark appearance | Each screen opened (screenshots are for reading) |
| `large-text` | Opens the main screens at the largest accessibility text size | Each screen opened (screenshots are for reading) |
| `service-wording` | Sets up a new lawn-only business and opens the shared screens | No snow or plow wording in any label on them |
| `delete-account` | Delete Account & Data → Delete Everything, then opens the app again | Back at sign-in; after a relaunch the store holds nothing of the business |

## From a release's QA cards to checks

Each release has a regression card and cards for what is new. The cards
are kept outside this repository. For each step on a card:

1. If the table below says **simulator**, the named check covers it: take
   its result and screenshots from the run.
2. If it says **simulator for the first look**, the check's screenshots
   are read first, and the step is still done on a device.
3. If it says **device only**, or the step isn't in the table (a release's
   new feature usually isn't), it is done by hand on the TestFlight build.
4. A check that failed, or whose screenshots look wrong, is a step for the
   device too, with the screenshot as the starting point.

A new standing regression step gets a row here when it is added to the
card, and a check if a simulator can make it.

## Standing regression checks: simulator or device

| Regression step | Where | Why |
| --- | --- | --- |
| Start the route, complete a stop, force-quit, reopen: the route resumes on the next stop | simulator (`route-resume`) | The checkpoint and the store are the app's own; ending the process from the test is the same as a force-quit to them |
| Undo Complete Stop restores the stop | simulator (`undo-stop`) | All in the app |
| Complete the route: the recap shows, one job record per stop | simulator (`route-recap`) | All in the app |
| Invoice: make, Mark Sent, Mark Paid; totals agree on the invoice, Documents and Home | simulator (`invoice-totals`) | The money is worked out in the app; no account or network is involved |
| Sharing an invoice's PDF (Mail, Messages, AirDrop) | device only | The share sheet's targets need a Mail account, Messages and other devices |
| Main screens in dark mode | simulator for the first look (`dark-mode`), device for the final read | A simulator shows layout and gross contrast mistakes; how colours read on a real display, outdoors, is a device judgement |
| Main screens at the largest text sizes | simulator for the first look (`large-text`), device for the final read | A simulator shows clipping and overlap; whether it is usable by thumb at that size is a device judgement |
| Service wording on a lawn-only business | simulator (`service-wording`) | Labels are the same on any device |
| Delete Account & Data → Delete Everything, on this device | simulator (`delete-account`) | Local records, preferences and sign-in are the app's own |
| Delete Everything reaches iCloud and the other devices | device only | Needs a signed build, an iCloud account and a second device |
| Remove from This Device leaves iCloud's copy alone | device only | Its whole point is what iCloud keeps; the pre-pass runs with iCloud off |
| Updating over the App Store build's data from TestFlight | device only | Needs the live version's signed build and its real store, then the new build installed over it; a simulator build shares neither the signature nor the app-group store |
| Purchases, the free trial, Restore Purchases, Manage Subscription | device only | The pre-pass makes no purchase and asks the App Store nothing; the sandbox needs a signed build and an account |
| iCloud sync between two devices (credit, sends, invoice numbers staying unique) | device only | Needs two signed installs on one iCloud account |
| Backup restore onto a second device | device only | Needs a second device and the Files app between them |
| Send Diagnostics opens a Mail draft with the file attached | device only | A simulator has no Mail account, so no draft opens |
| Notifications: follow-up and overdue reminders arriving | device only | Delivery, sound and the lock screen are the system's, and time has to pass |
| The overnight storm alert with the app closed | device only | Needs background refresh, the weather service and a signed build; the pre-pass asks for no weather |
| Texting a client (Notify Next Client, Messages) | device only | A simulator can't send texts, so the app doesn't offer the sheet at all |
| Camera: taking a stop or property photo | device only | A simulator has no camera, so the Camera button isn't shown |
| Live Activity on the lock screen and Dynamic Island | device only | Starts in a simulator, but the lock screen, the island and the timing are only real on a phone |
| Widget on the Home Screen, Control Center's Complete Stop | device only | An unsigned build has no app group, so the widget has nothing to read |
| Siri and Shortcuts (Complete Current Stop, Notify Next Client) | device only | Needs Siri and a signed build |
| Job-site arrival and departure times (geofences) | device only | Needs real movement with Location set to Always |
| Calendar sync adds visits to the "PlowR" calendar | device only | The pre-pass keeps the app out of the calendar; Joe's calendar accounts are on his phone |
| VoiceOver reads each screen sensibly | device only | A listening test; the simulator has no VoiceOver |
| Sign in with Apple | device only | Needs a signed build and an Apple Account; the pre-pass signs in as the sample user |

## When a check breaks

A check fails at a named step: `report.md` has the step and the assertion,
and `<check>-<nn>-FAILED.png` is the screen at that moment. Two causes look
the same:

- **The app is wrong.** That is what the pre-pass is for: fix it through
  the normal process, then run the pre-pass on the new commit.
- **The screen changed on purpose** (a renamed button, a new confirmation).
  The checks find everything by its visible label, so update the taps in
  `QAPrepassTests.swift` in the PR that changes the screen.

Run one check while working on it, from the branch's own worktree, with
somewhere to put the screenshots:

    PLOWR_UI_TEST_ENV="PLOWR_SHOT_DIR=/path/outside/the/repo" scripts/test.sh --ui QAPrepassTests/test_route_resume

Without `PLOWR_SHOT_DIR` every check is skipped, so a plain
`scripts/test.sh --ui` doesn't run the pre-pass.
