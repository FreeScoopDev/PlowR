# The QA pre-pass

Before a release, every regression step used to be worked by hand on a
phone, including steps a simulator could have shown to be broken first. The
pre-pass runs the steps a simulator can make, on the exact commit being
released, and leaves a screenshot of every step. Device time then goes only
to what needs a device.

Since 2.1 it is also run at every release, on the release's own commit, and
its result goes on the Ship Card: see "At every release" below.

It is a set of UI tests (`PlowRUITests/QAPrepassTests.swift`) and a script
that runs them on one commit (`scripts/qa_prepass.sh`). Like the other UI
tests it runs only when asked for: never on CI, never on Xcode Cloud, and
it is not in the `PlowR` scheme.

## Running it

    scripts/qa_prepass.sh <commit>                 # every check, about 30 minutes
    scripts/qa_prepass.sh <commit> route-resume    # one check (or several)
    scripts/qa_prepass.sh --list                   # the checks
    scripts/qa_prepass.sh --prune                  # only delete old run folders

`<commit>` is the commit the build was made from: for a release, the
release PR's merge commit. The script:

1. Makes a detached worktree of that commit beside the other worktrees, so
   what is built is that commit and nothing else, and removes it and its
   DerivedData at the end (also when the run fails or is interrupted).
2. Boots a simulator of its own, "PlowR QA iPhone 17" (created the first
   time, and then booted once with its appearance switched before any run:
   a simulator on its first boot ignored a check's request for dark
   appearance, and on 2026-12-14 `dark-mode` saved twelve light screenshots
   and passed; it now fails unless the screen is dark), removes PlowR from it so no preferences are left from an earlier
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
5. Deletes old run folders, saying which: the newest 3 stay (`QA_KEEP_RUNS`
   for another number), the run just made among them. It looks only in
   `~/Desktop/Apps/qa-runs/PlowR/`, only at folders still named as above, and
   goes by the time in the name, so **renaming a folder keeps it for good**.
   A run of one check counts like a full one: rename a full run worth keeping
   before repeating single checks, or give those a `QA_RUN_DIR`.
   With `QA_RUN_DIR` set, or when a run stops before its report, nothing is
   deleted.

It exits non-zero unless every selected check passed. It refuses to start
while another `xcodebuild` is running: one build and one simulator at a
time. That is looked at once, at the start: don't start a unit test run or
another build while a pre-pass is going.

The commit must already hold the pre-pass (it runs the commit's own tests),
so it can't be pointed at a release from before it existed.

## What a pass means, and doesn't

A passed check means each step's assertions held: the screen was reached,
the named labels and amounts were on it. It does not mean the screen looks
right. **Read the screenshots**: layout, clipped text, colour and wording
are judged by eye, and the dark mode and large text checks assert only
that each screen opened, that it really was in dark appearance or at the
largest text size, and that Start Route and Complete Stop are on screen,
uncovered and big enough to tap.

A pass is also about this build only in this setting:

- a **Debug** build, unsigned, where the release is a signed Release build;
- **iCloud off**, the store in memory, or for the two checks that open the
  app again (`route-resume`, `delete-account`) in a file of its own that the
  check wipes first (`-PlowRDemoKeepStore YES`, `-PlowRDemoWipeStore YES`;
  Debug only), so nothing about sync, the shared app-group store or
  migration from an older version's data is exercised;
- an ended route's **Live Activity is dismissed at once**, where a phone
  keeps it 30 seconds (`SystemRouteSurfaces.endedLinger`). When those
  seconds were up and the app wasn't running, iOS launched it in the
  background to say so, with none of the launch's arguments, so the
  unsigned build opened iCloud and was ended; a check that launched the app
  at that moment failed at its first step with "Scoops.PlowR crashed"
  (2026-12-17), and every run left a crash report after its last check.
  This is the one background launch handled: job-site areas still run, and
  a crossing while the app isn't running launches it the same way. No
  check here moves the simulator's location, so none can cross; the help
  screenshots have one test that does, and it ends its route before the
  location is taken away (`HelpScreenshotTests.test_run_notify_next_client`);
- the **sample business**, on the free plan, not a real account's data. The
  checks of 2.1's screens launch it with a few more records
  (`-PlowRDemoQA YES`, Debug only: a client with two overdue invoices and
  one not yet due, another with one overdue, three photos, more jobs and a
  running contract), and
  `service-report-period` launches it as PlowR Pro (`-PlowRDemoPro YES`);
- a **simulator**: no camera, no Messages, no Mail account, no purchases,
  no lock screen worth judging.

So a pass never covers a step marked "device only" below, and the report
says so too.

## The checks

| Check | What it does | What it asserts |
| --- | --- | --- |
| `route-resume` | Starts the sample route, completes the first stop, ends the app, opens it again, completes the second stop | The route screen comes back on the second stop with one done, and goes on to the third with two done; the recap counts two stops serviced; today's Jobs are those two stops, once each |
| `undo-stop` | Completes a stop, taps Undo | The completed stop is the current stop again, none done; the recap counts none serviced and no job is on record for today |
| `route-recap` | Completes every stop | The recap opens by itself and counts all five (a count of stops, which says nothing about records); today's Jobs are one for each stop, five in all, which is what shows the job records |
| `invoice-totals` | Makes a $53.00 invoice (one service and tax), Mark Sent, Mark Paid | The total while building it and in Mark Paid's question; Outstanding (Documents) and Owed (Home) agree, don't move for a draft, rise by 53 when sent and fall back when paid; Drafts counts it only as a draft; In this month (Home) rises by 53 once paid and not before; the paid invoice's own Payments sheet reads Invoice Total $53.00, Paid $53.00, Balance Due $0.00 |
| `invoice-page` | Makes the same $53.00 invoice, opens it from Documents, and on its own page selects text in the PDF, taps Mark Sent, then Payments and Record Payment | The page is titled with the invoice's number; a draft offers Mark Sent and not Payments; text in its PDF can be selected, and Mark Sent with it selected doesn't freeze the page; sent, it says the day it was sent and offers Payments, not Mark Sent; Payments reads Invoice Total $53.00, Paid $0.00, Balance Due $53.00, with Record Payment ready; once recorded the sheet closes and the page offers Revise and no longer Email; Payments then reads Paid $53.00, Balance Due $0.00; the row in Documents says Paid, Owed (Home) is what it was before and In this month is up by 53 |
| `invoice-preview` | Builds a new $53.00 invoice, taps Preview PDF before saving it, goes Back, adds a $25 service, previews again and taps Save in the preview | The first Preview PDF opens the preview, not a blank sheet, with the PDF ready to share; the changed invoice totals $79.50; the second preview opens and doesn't look the same as the first; Save closes the builder and the document is in Documents once, as a draft at $79.50, with nothing left at $53.00. What each PDF says is for the screenshots' reader |
| `quote-preview` | The same for a new quote | The same, saved as a quote |
| `dark-mode` | Opens Home, each tab, a client, the route, an invoice, Settings and the route screen in dark appearance | Each screen opened; Home, Clients, Documents and Settings are dark (the screen's mean brightness is under 0.25 of 1: it measures 0.12 to 0.17 in dark appearance and about 0.9 in light), so the screenshots are of dark mode; Start Route and Complete Stop are on screen, uncovered and at least 44 points each way. Colour and contrast are not checked (screenshots are for reading) |
| `large-text` | Opens Home at the default text size, then the same screens at the largest accessibility text size | The size took: the business's name on Home is at least half as tall again as at the default size; each screen opened, and the two buttons are still wholly on screen at that size. Clipped or overlapping text is not checked (screenshots are for reading) |
| `service-wording` | Sets up a new business choosing Lawn Care only, adds the app's own sample data, opens Home, Clients, a client, New Client, Routes, Documents, Schedule, Schedule Visit, Settings, the route's page and the route screen | No snow-only word (snow, plow, salt, shovel, ice melt, de-ice, storm, blizzard) in any label, value or placeholder on them, each screen scrolled to its end (the route screen is read as it opens, unscrolled) |
| `delete-account` | Delete Account & Data → Delete Everything, then opens the app twice more and sets the business up again | Asked to confirm first; back at sign-in; signed in again as the same business, first-run setup starts, which it only does with no business profile and no clients in the store; after setup, none of the sample business's clients, route, documents, visits or jobs is on Clients, Routes, Documents, Schedule or Jobs. (The relaunch that shows sign-in again is a screenshot, not proof: see the table below) |
| `send-reminders` | Opens Send Reminders from Home's Owed tile (Money Owed), then from Documents' Overdue filter | Each way in says 2 clients are overdue (they have 3 overdue invoices between them), and Documents offers it only under Overdue; the list has exactly two rows, each client once: Marcus Hale, $381.60, "2 overdue invoices, oldest 40 days late" (his third invoice, not yet due, isn't counted), and Tom Brewer, $95.40, "1 overdue invoice, 5 days late"; each row says this device can't send texts and none has a Text or Email button, which is where the check stops |
| `photo-labels` | On a client's Photos page, opens the Before photo, picks the label Damage, then filters by it | Three photos: a Before and an After with no label, and an After labelled Ice; the filter offers Ice and not Damage; the photo's page says None, then Damage; the thumbnail reads "Before photo, Damage" and the other two are unchanged; the filter now offers Damage, and under it the page is Photos (1) with that photo alone, neither the unlabelled one nor the one labelled Ice. That the label is still there after the app is closed isn't checked here (the store is in memory); saving it is a unit test's (`PhotoLabelTests`) |
| `service-report-period` | As PlowR Pro, opens a client's Service Report and picks This Year, Last 30 Days and the running contract again | With nothing picked the Period row names the contract (the first offered) and Visits is 4; after each pick the Period row names that period and Visits is its own count (9 this year once all of them fall in it, from early March, 7 in the last 30 days, 4 in the contract; the sample has a job a day each side of where the contract and the 30 days begin). Make PDF isn't tapped |
| `payment-link` | Settings, Payment Methods: adds Venmo with a whole link typed after the field's "venmo.com/u/", then another with only a handle | The field holds the start and the link joined, as a paste leaves it; saved, the method reads `https://venmo.com/u/summitridge` alone and nothing reads "venmo.com/u/https"; the handle is saved as `venmo.com/u/summitridge` |
| `paywall-redeem` | Settings, See PlowR Pro | The paywall opens and has a Redeem button. It isn't tapped |
| `route-date` | Starts the sample route with the app's time zone set so it is about 6 AM there, sets the date to the day before, completes a stop, ends the route; then starts it again at about 6 PM | In the morning the route screen has "Route date" with today's date, as a button; it offers the day before and today; once chosen it shows the day before; after a stop is completed the date is still shown and is no longer a button; in the evening no route date is shown |
| `schedule-invoiced` | On the Schedule, swipes today's visit to Invoice, saves a draft, then deletes that invoice in Documents | The visit reads Scheduled; once invoiced, "Scheduled, Invoiced", while today's other visit still reads Scheduled; with the invoice deleted, Scheduled again |

Limits worth knowing: the 2.1 checks read rows the way VoiceOver does (a
row's texts joined, a chip as the row's value), so a chip that is drawn
wrong but named right passes: read the screenshots. `route-date` moves the
hour by launching the app with the `TZ` environment variable, since a
simulator keeps the Mac's clock and PlowR has no clock override (so the
dates in its screenshots are that time zone's, sometimes a day ahead); the rule
itself (where exactly noon falls, daylight-saving nights, the day carried
onto each job) is the unit tests' (`RouteDateTests`): the check starts a
route at about 6 AM and 6 PM only, and reads the date on screen, not the
job's record. `payment-link` types the link
where a paste would put it; the paste itself isn't made.
`service-report-period` tells the periods apart by their Visits counts for
most of the year; in the second half of January This Year's count can equal
the contract's or the last 30 days', and only the Period row's own words
tell them apart then.

Two more: an invoice's page is a drawn PDF, which a test
can't read, so `invoice-page` checks the page's buttons and its Payments
sheet, and what the PDF itself says is for the screenshot's reader (it never
taps Email, Text or Share; a query made while the PDF draws can time out, so
the checks first wait for Share Invoice to be ready,
`Shots.waitForInvoicePage`); and Delete Everything is judged by what
the app shows, not by reading the store's file: that every kind of record
is deleted is a unit test's claim (`AccountEraserTests`), and the route
checkpoint's removal isn't exercised here, since no route is running when
the check deletes. The wording check scrolls with a swipe at the middle of
the screen, so a screen whose middle is a map may not move.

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
| Invoice: make, Mark Sent, Mark Paid from Documents; what is owed and what came in agree in Documents and on Home | simulator (`invoice-totals`) | The money is worked out in the app; no account or network is involved |
| The invoice's own page: Mark Sent, Payments and Record Payment, and what it offers as a draft, sent and paid | simulator (`invoice-page`) | The buttons and the money are the app's own. The PDF is drawn, so the check reads the figures from the Payments sheet; how the PDF looks is in its screenshots |
| Preview PDF on a new invoice and a new quote, before saving: it shows the first time, follows a change, and saves | simulator (`invoice-preview`, `quote-preview`) | All in the app; sharing from the preview is by hand |
| The invoice's page: Email, Text and Share (Mail, Messages, AirDrop) | device only | They need a Mail account, Messages and other devices; no check taps them |
| Main screens in dark mode | simulator for the first look (`dark-mode`), device for the final read | A simulator shows layout and gross contrast mistakes; how colours read on a real display, outdoors, is a device judgement |
| Main screens at the largest text sizes | simulator for the first look (`large-text`), device for the final read | A simulator shows clipping and overlap; whether it is usable by thumb at that size is a device judgement |
| Service wording on a lawn-only business | simulator (`service-wording`) | Labels are the same on any device |
| Delete Account & Data → Delete Everything, on this device: back at sign-in, no business left in the store | simulator (`delete-account`) | The records and the return to sign-in are the app's own |
| Delete Everything removes the saved sign-in (Keychain), so a relaunch stays signed out | device only | An unsigned simulator build shows sign-in at a relaunch whether or not the saved sign-in was removed, so the check's relaunch step is a screenshot and asserts nothing. That sign-out clears what sign-in saved is the unit test `deleteEverythingRemovesTheSavedSignIn` (`AccountEraserTests`), with a stand-in for the Keychain |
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

## New in 2.1: simulator or device

| 2.1 step | Where | Why |
| --- | --- | --- |
| Send Reminders lists each overdue client once, with their count and total, from Money Owed and from Documents' Overdue filter | simulator (`send-reminders`) | The list is worked out in the app |
| Send Reminders: Text and Email open the message in Messages or Mail, with every overdue invoice and the pay link; once sent the row says Reminded Today | device only | A simulator can't text and has no Mail account, so the rows have no buttons. What the message says and that only a sent one is recorded are unit tests (`InvoiceRemindersTests`) |
| A label set on a photo shows on its thumbnail and in the client's Photos filter | simulator (`photo-labels`) | All in the app, on the sample photos |
| Labelling a photo while recording a stop's services | device only | A photo there comes from the camera or the photo library; a simulator has no camera, and the pre-pass doesn't drive the system's photo picker |
| Photo labels printed on the Service Report | device only | The report is a drawn PDF, which a test can't read, and making one asks the weather service |
| The Service Report's Period row and counts match the period picked: a running contract, This Year, Last 30 Days | simulator (`service-report-period`) | The period and the counts are the app's own |
| The Service Report PDF prints the same period | device only | A drawn PDF, and Make PDF asks the weather service. That the PDF is made from the period shown is a unit test (`ProofOfServiceTests`) |
| Route date: shown for a route started between midnight and noon, the day before can be chosen until a stop is recorded | simulator (`route-date`) | The app goes by its own calendar, which the launch's time zone moves; the rule's edges are unit tests (`RouteDateTests`) |
| Route date on a real night: a route started after midnight completes the evening's visits | device only | Needs the real clock past midnight and a real schedule; the unit tests cover the rule, not the night |
| A pay link pasted whole into a new payment method is saved alone | simulator (`payment-link`) | The field and what's saved are the app's own |
| The saved pay link prints as a QR code on an invoice and goes in an emailed or texted invoice | device only | The QR code is in a drawn PDF; sending needs Mail and Messages |
| The Schedule says Invoiced for an invoiced visit, and stops when the invoice is deleted | simulator (`schedule-invoiced`) | All in the app. Deleting here also unlinks the visit, so the check can't make the case 2.1 fixed (a link left behind); that rule is a unit test's (`VisitActionsTests`) |
| "Invoiced" after the invoice was deleted on another device | device only | Needs two signed installs on one iCloud account |
| The paywall shows Redeem Code | simulator (`paywall-redeem`) | The button is on the paywall whether or not the App Store answers |
| Redeeming an offer code turns on PlowR Pro | device only | Needs the App Store, a real code and a signed build |

## At every release

The pre-pass is part of cutting a version, not something Joe asks for:

1. When the release PR is open, Claude runs `scripts/qa_prepass.sh <head of
   the release branch>` and puts the result on the Ship Card, under **QA
   pre-pass**: the commit, passed or failed check by check (from
   `report.md`), anything the screenshots showed, and how long it took.
2. A failed check, or a screenshot that looks wrong, is fixed through the
   normal process before Joe is asked to merge, or is listed on the Ship
   Card as a known issue for him to accept.
3. Once Joe merges, Claude runs it again on the release PR's merge commit
   (the commit the build is made from; the shared toolkit's
   `bin/release-build-check.sh` confirms that) and replaces the Ship Card's result with that run's.
4. The Ship Card lists every **device only** step from the two tables above
   as **untested**, and a step moves to tested only when Joe says he ran it
   on the TestFlight build. A pass never stands in for one.
5. A release's new feature gets its checks, and its rows in a table here,
   in the PR that adds the feature or before the release PR opens: a step
   with no row is untested.

## When a check breaks

A check fails at a named step: `report.md` has the step and the assertion,
and `<check>-<nn>-FAILED.png` is the screen at that moment. Two causes look
the same:

- **The app is wrong.** That is what the pre-pass is for: fix it through
  the normal process, then run the pre-pass on the new commit.
- **The screen changed on purpose** (a renamed button, a new confirmation).
  The checks find everything by its visible label, so update the taps in
  `QAPrepassTests.swift` in the PR that changes the screen.

- **`dark-mode` fails with a brightness near 0.9.** The simulator didn't
  go dark. One that was created but never finished its first boot (a run
  interrupted just then) stays that way: delete it
  (`xcrun simctl delete "PlowR QA iPhone 17"`) and run again, and the script
  makes a new one and boots it once first.

Run one check while working on it, from the branch's own worktree, with
somewhere to put the screenshots:

    PLOWR_UI_TEST_ENV="PLOWR_SHOT_DIR=/path/outside/the/repo" scripts/test.sh --ui QAPrepassTests/test_route_resume

Without `PLOWR_SHOT_DIR` every check is skipped, so a plain
`scripts/test.sh --ui` doesn't run the pre-pass.
