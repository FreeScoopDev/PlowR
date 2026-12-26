# PlowR — project memory

Read this first. It exists so each session doesn't re-derive the same facts.
Written 2026-09-10, refreshed 2026-11-03. Correct it when it goes stale — a
wrong note is worse than none.

**This repo is public.** Nothing goes into a commit, a PR description or this
file that shouldn't be on the open internet: no credentials, no account or
team IDs beyond what ships in the app, no Notion/Slack/Claude links, and no
references to other projects. PlowR stands on its own.

## What this is

**PlowR** — iOS route and client management for snow removal, lawn care, and
landscaping crews. Two roles: the business running routes, and clients who
find a business and request work. Solo project; Joe is not a developer by trade
and asks for the reasoning, not just the command.

| Thing | Name |
| --- | --- |
| GitHub repo | `FreeScoopDev/PlowR` |
| Joe's folder | `~/Desktop/Apps/PlowR` (read-only for Claude, see Process) |
| Claude's worktrees | `~/Desktop/Apps/PlowR-claude/<branch>`, one per branch (shared PROCESS.md, step 1) |
| App target / scheme | `PlowR` |
| Widget + Live Activity + Control Center | `PlowRWidgets` (scheme `PlowRWidgetsExtension`) |
| Unit tests | `PlowRTests` (Swift Testing, `@Test`, not XCTest) |
| UI tests | `PlowRUITests` (XCTest; scheme `PlowRUITests`; `scripts/test.sh --ui`; never on CI) |
| Bundle IDs | `Scoops.PlowR`, `Scoops.PlowR.PlowRWidgets` |
| App group | `group.com.Scoops.PlowR` |
| CloudKit container | `iCloud.com.Scoops.PlowR` |
| Web | `getplowr.app` (privacy policy + terms in `docs/`, GitHub Pages) |

Zero third-party dependencies — every import is an Apple framework. Keep it
that way unless there's a strong reason; adding the first one is a real decision.

Deployment target is **iOS 26.0** (was 26.5 until 2026-09-29; nothing needed more). Swift language mode is 5, so the Swift 6
strict-concurrency diagnostics show as warnings, not errors. Since
2026-10-06 a Release build has none; keep it at none. Two causes, two fixes:
passing a function by name (`map(Type.init)`, `map(render)`) is checked as
having no actor, so write a closure (`map { Type($0) }`) instead; and code
with no actor (nonisolated helpers such as `StopRecording`, the
`WeatherService` actor, ActivityKit with the Live Activity's attributes)
can only call what's marked `nonisolated`, as `PlowRColor` is. Since the
same day a Release build has no warnings at all: the APIs iOS 26 deprecated
(`CLGeocoder`, `MKPlacemark` and `placemark`, `UIScreen.main`) were replaced.
Look addresses up with `AddressPin` (`MKGeocodingRequest`), and read a map
item's `location` and `address`.

## Architecture in one paragraph

SwiftData with a CloudKit-backed `ModelContainer`, the `@Model` types listed
in `PlowRApp.models` (a count here went stale twice). `AuthManager` (Sign in with Apple, Keychain) is
injected as an environment object. Services under `PlowR/Services/` own the
platform work: `LocationManager` (the route screen's GPS and ETAs), `SiteMonitor` (job-site
areas, see below), `ActiveRouteStore`
(the in-progress route: current stop, stop timer, checkpoint that survives a
relaunch; Live Activity and widget via `SystemRouteSurfaces`),
`RouteSessionManager` (what Siri and Control Center hand the route screen:
a text to open, a message to show),
`NotificationService` (weather alerts), `NotificationPlanner` (follow-up and
overdue reminders, rebuilt as a set from the model by `AppNotifications`;
taps and `plowr://visit/<id>` open through `IncomingDestinations`; a
visit shows in `DestinationWindow`, over any sheet already open), `CalendarSync`
(Settings switch, off by default: keeps a "PlowR" calendar in step with the
schedule through EventKit; `VisitCalendar` works out the changes),
`WeatherService` (Apple WeatherKit; its attribution must show wherever weather does, `WeatherAttribution`),
`ElevationService` (Open-Topo-Data), `RouteOptimizer` (nearest-neighbor over
`MKDirections` or haversine), `WidgetDataStore` (app-group `UserDefaults`,
key `todayRoute`, read by the widget). Views are grouped by feature under
`PlowR/Views/`. `Intents/PlowRIntents.swift` holds the Siri/Shortcuts intents.

## Non-obvious things

- **`Versions.xcconfig` owns the version numbers** for every target (app,
  widget, tests). The project's Debug and Release configurations are based on
  it and no target sets its own values, so bump `MARKETING_VERSION` there and
  nowhere else. `CURRENT_PROJECT_VERSION` is the build number that ships
  (since 2026-12-16; it started at 209, above Xcode Cloud's last build, 206):
  the release PR bumps it with `scripts/bump_build.sh`, and `scripts/ship.sh`
  archives with it. Xcode Cloud's Release Flow ignores it and numbers builds
  from its own counter, so that counter is moved ahead before Release Flow is
  used, and the next release PR bumps past a Release Flow build
  (`docs/ci.md`, "The build number, and keeping the fallback ahead").
- **How a release is built** (since 2026-12-16): on the Mac, by
  `scripts/ship.sh`, a thin wrapper around the toolkit's shared ship command,
  configured by `.claude/app.json`'s `ship` section. Claude rehearses on the
  release PR's branch (`scripts/ship.sh --rehearse`: checks, QA pre-pass,
  unit tests, archive, export, nothing uploaded), and ships after Joe merges
  it and says "ship it" (`scripts/ship.sh`, or `--prepare`), from a clean
  worktree of the merge commit. Release Flow is the fallback.
  **Joe submits for review himself; Claude never does** (the ship command
  has no submit step, and `--prepare` only fills in App Store Connect).
  When the release changed the SwiftData models (`PlowR/Models/`, or the
  model list in `PlowR/PlowRApp.swift`) since the last `v*` tag, the
  release PR commits the Production schema's export as
  `cloudkit/production-schema.ckdb`. Joe exports it from CloudKit Console
  himself (Claude can't); without it the ship fails at preflight, and
  `--rehearse` warns on the release PR.
  `docs/ci.md` ("How a release is built") has the details.
- **`GENERATE_INFOPLIST_FILE = YES`** for the app, *and* there is a
  `PlowR/Info.plist`. Both feed the built plist. Since the Xcode 27 upgrade the
  usage strings, `NSSupportsLiveActivities` and `ITSAppUsesNonExemptEncryption`
  are `INFOPLIST_KEY_*` build settings (Debug and Release, both), and the file
  keeps only what has no build setting: URL schemes,
  `LSApplicationQueriesSchemes`, the icon name. Before saying a key is missing,
  check both — and preferably the built artifact.
- **Tests must never touch real CloudKit.** A `ModelContainer` with a
  `cloudKitDatabase:` config returns fine under `try?`, then CoreData sets
  CloudKit up asynchronously and *traps* when there is no iCloud account —
  every CI runner. No `catch` can reach it. `PlowRApp.isRunningUnderTests`
  skips CloudKit mirroring; without it the host app dies with "Test crashed
  with signal trap before establishing connection." That kept CI red from
  2026-08-27 until #1 (2026-09-26). Every test database also turns off
  autosave (`mainContext.autosaveEnabled = false`): a pending autosave fired
  after a test had let its store go and trapped in `ModelContext.autosave`,
  intermittently crashing the test host mid-run and taking the remaining
  tests with it (#99). A new test container needs that line too.
- **UI tests (`PlowRUITests`, since 2026-12) have a scheme of their own**, so
  the `PlowR` scheme, CI and Xcode Cloud don't build or run them: only
  `scripts/test.sh --ui [Class[/test]]` does (`scripts/ui_tests.sh`, on the
  unit tests' simulator, taking turns with a unit run). Putting the target
  in the `PlowR` scheme would add it to every PR's run and is Joe's call. A
  UI test's app is its own process, so `isRunningUnderTests` is false in it
  and an unsigned build would trap on CloudKit: every UI test launches
  through `DemoApp.launch()`, which adds `-PlowRDemoOffline YES` (Debug
  only: `PlowRApp.isOfflineDemo`, a store in memory, new at every launch,
  the plan fixed at free, or Pro with `-PlowRDemoPro YES`).
  Anything new that opens or asks iCloud must check `skipsCloudKit`, not
  `isRunningUnderTests`; anything new that reaches the App Store,
  WeatherKit or the calendar by itself must also stand down for
  `isOfflineDemo`. What a tap opens (the paywall, Restore Purchases, Manage
  Subscription) still asks StoreKit. `SmokeTests` fails if the app is ended (shown by
  launching without the argument, 2026-12-09). iOS can also launch the app
  by itself, in the background, with no arguments at all, and an unsigned
  build is then ended the same way. The one such launch seen is handled:
  in an offline demo launch an ended route's Live Activity is dismissed at
  once (`SystemRouteSurfaces.endedLinger`; its 30 seconds ending between
  two checks failed one with "Scoops.PlowR crashed", 2026-12-17). Job-site
  areas (`SiteMonitor`) still run in an offline demo launch, and a
  crossing does the same: seen once, when a help screenshot test set the
  simulator's location and left a route running, and handled in that test
  (`test_run_notify_next_client` ends its route before the location is
  taken away). A UI test that sets `XCUIDevice.shared.location` must end
  its route first, the same way. Anything new that asks iOS
  to launch the app later needs the same care. Preferences and the Keychain
  sign-in are not reset between launches: only the store is.
  The help page's screenshots are UI tests too (`HelpScreenshotTests`,
  skipped unless `scripts/help_screenshots.sh` runs them): a screen that
  changes may need its test's taps updated, and the failing test says which.
  So is the **QA pre-pass** (`QAPrepassTests`, run on one commit by
  `scripts/qa_prepass.sh <commit>`, screenshots and `report.md` in a run
  folder outside the repo): the standing regression steps a simulator can
  make. `docs/qa-prepass.md` lists every step as simulator or device only;
  a pass never covers a device-only step. **It runs at every release**
  (the doc's "At every release"): on the release branch's head, again on
  the merge commit, the result on the Ship Card, device-only steps listed
  as untested unless Joe ran them; a new feature gets its checks and rows
  before its release PR. The checks of 2.1's screens launch the sample
  business with more records (`-PlowRDemoQA YES`, `DemoLaunch.seedQARecords`,
  Debug only), and `route-date` moves the hour with the app's `TZ`
  environment variable, not a clock override. Its relaunch checks keep the
  offline store in a file (`-PlowRDemoKeepStore YES`, wiped by
  `-PlowRDemoWipeStore YES`; Debug only, `PlowRApp.offlineDemoStoreURL` is
  nil in a Release build).
- **`ICloudStatus` asks CloudKit for the account's status** (the Dashboard
  card, Settings > Data & Backup). `PlowRApp.isCloudKitAvailable` only says
  whether the iCloud database opened, and it opens fine for a user who isn't
  signed in to iCloud. `ICloudStatus.accountStatus()` never asks CloudKit
  under tests, for the reason above; tests pass in a stand-in `check` and
  their own `NotificationCenter`. Unverified: whether the "local" fallback
  (`localConfiguration`, CloudKit setting left automatic) really stays off
  iCloud on a signed build, so the card says sync "may be off".
- **The `ModelContainer` fallback chain archives the store rather than
  deleting it** (`default.store.<timestamp>.bak` and the photo folder, beside
  the store: the app-group container on a signed build), and only when the
  store can't be migrated even with iCloud off: a Core Data migration error, not a full disk or a locked file (`StoreArchive.verdict`). Any
  other failure stops the app with the data in place. That is deliberate: a
  user's data survives a bad migration, and a store that merely failed to open
  is never hidden behind an empty app. Don't "simplify" it to a delete, or to
  archiving on any failure.
- **SwiftLint gates merges.** The `SwiftLint` job in `guards.yml` fails on any
  error-severity violation (force unwrap, force cast, `try!`) and is a required
  check on `main`. It was report-only until the 35 force-unwraps were removed
  (#17). The annotations stop at 10; the log's `Found N violations, M serious`
  line has the full count. **Blind spot:** `force_unwrapping` does not flag a
  force-unwrapped initializer call such as `URL(string: "…")!` (verified
  2026-09-27), so the gate isn't a guarantee that no `!` exists. The app and
  widget have none since 2026-09-30 (the six were literal URLs in
  `SettingsView` and `ActiveRouteView`); check by hand with
  `git grep -nE '\)!([^=]|$)' -- 'PlowR/*.swift' 'PlowRWidgets/*.swift'`,
  which should print nothing. `PlowRTests` is outside the lint and keeps its
  own. Never add a `swiftlint:disable` to get past it:
  remove the unwrap. Never run `scripts/lint.sh --fix` without
  `scripts/test.sh` after it.
- **The camera opens only through `CameraPicker`** (`Views/Shared`), and a
  Camera button shows only when `CameraPicker.isAvailable`: opening it on a
  device without one (some iPads, a Mac) throws. The `Camera guard` step,
  inside the required `Service-language guard` job, fails a camera opened or
  checked anywhere else, so a red check there may be about the camera.
- **A route in progress lives in `ActiveRouteStore`, never in a view.** Only
  `start(_:)` and `end()` begin and finish it; the route screen can disappear or
  be killed without losing the stop. `MainTabView` shows the route screen
  whenever `isActive`. A checkpoint (route ID, current stop's ID and index, stop
  start time) is saved in `UserDefaults` on every change and restored at launch
  in `PlowRApp.init`, before any view. The current stop is tracked by ID, not
  position, because iCloud can reorder or delete stops (or the whole route)
  from another device; `validate()` runs on every store save, on remote
  changes and when the app becomes active, and ends a route that no longer
  exists. UI completions pass the stop that was on screen
  (`completeCurrentStop(expecting:)`); if sync changed it, nothing is recorded
  (`.stopChanged`), so a visit is never credited to the wrong client. Tests of
  "after a relaunch" must build the before-store with `makeClosedAppStore()`:
  a configured store observes saves and fixes its own checkpoint, which hid
  two bugs. Siri's Complete Current Stop and Control Center's Complete Stop go
  through the store too (`CompleteStopAction`), so they work without the route
  screen, and they complete only the stop the user saw: Siri the current one
  unless iCloud changed it unseen (`stopChangedUnseen`, kept in the checkpoint,
  since iOS can end the app before the user looks), Control Center the one its
  control showed: the control shows the current stop's client, drawn from the
  widget data, its intent carries that stop (`stopID`), and the app reloads
  the control whenever the data changes. "Seen" is a stand-in:
  the route screen was up with the app in front, not proof that anyone
  looked. Only a role that runs routes (`UserRole.runsRoutes`: a business,
  or crew mode) completes stops from outside, on its own store
  (`RouteStores.store(for:)`); crew mode's is there only while its routes'
  database is open, and without it Siri says no route is in progress. Siri's Notify Next Client only opens a text to the current
  stop's client and completes nothing (`NotifyNextAction`): it leaves a
  request in `RouteSessionManager.textRequest`, and the route screen opens
  it once nothing else is up, if `NotifyNextAction.stopToOpen` says it's
  still for the current stop and under two minutes old.
- **`ActiveRouteStore` keeps where the run is; its `RouteRecorder` writes
  the work down.** The store reads no model but `PlowRoute` and `RouteStop`,
  so it can run on a database that has nothing else: anything about clients,
  the Service Log, visits or Below Trigger checks goes in `BusinessRecorder`
  (`RouteRecorderTests` fails if the store's file names one). A recorder can
  refuse, and then nothing moves on (`.notRecorded`); the business's never
  does. A store takes its own preference keys (`StorageKeys`; the business's
  must stay `activeRouteCheckpoint` and `siteDepartures`, or a route in
  progress is lost at the update). Crew mode's is `CrewHelperSync.routeStore`,
  on the helper's database with a `CrewRecorder`; `putAway` takes that
  database away before it closes and keeps the saved run. **Only the live store touches what a phone
  has one of** (the Live Activity, the widget, the job-site areas):
  `RouteStores` is the one place that says which is live, and a second store
  refuses `start` while the other has a run, one saved and not restored yet
  included (`hasRun`; a closed crew store has no say). New code in the store reaches
  the Live Activity through `liveSurfaces`, never `surfaces`.
- **Job-site areas (geofences) belong to `SiteMonitor`, started at launch**
  (`PlowRApp.init` calls `start()`), not to a screen: iOS relaunches the app
  for a crossing and holds it until a monitor of the same name is open.
  They are `CLMonitor` conditions (since 1.8; legacy region monitoring is
  deprecated) in one monitor, `PlowRSites`, opened once and only after
  protected data is available. iOS keeps the conditions across launches in
  its own file; PlowR keeps its record of what it placed, when, and where
  the phone was last heard to be (`SiteEvents.placedKey`, preferences).
  Placing is diffed (`SiteArea.plan`); areas iOS holds that PlowR's record
  doesn't are removed, and none are touched before the route says what it
  wants (it must be restored first). Legacy `CLCircularRegion`s left from 1.7
  are stopped at the first watch. Events carry iOS's own `date`: that is the
  arrival or departure time. An area is added with its state unknown
  (deliberately not `assuming:`), so iOS's first answer is known as one
  (`SiteEvents.crossing`): first "inside" within a minute of placing is
  already there ("arrival not caught"), first "outside" makes the next
  "inside" an arrival however soon; a first "inside" later than a minute is
  taken as the arrival (iOS may answer only when the phone crosses).
  An event dated before its area's placement (a moved area, same ID) is
  ignored. An event with iOS 18 diagnostics is never a crossing
  (`SiteEvents.reading`: diagnostics first): `accuracyLimited` shows the
  route screen's Precise Location note (`SiteMonitor.accuracyLimited`); all
  are logged, and all but `authorizationRequestInProgress` mark a gap
  (`PlacedSite.afterGap`): the next "inside" is never an arrival. So does
  location allowed only now, including a change made while PlowR wasn't
  running (last status and accuracy kept, `SiteEvents.accessKey`, read by
  `resume`). Already inside the current stop ends the wait for an earlier
  stop's departure, as an entry does (#185). The monitor opens on protected
  data or becoming active, and reloads the record first if it read empty. A `CLServiceSession`
  is held only while areas are placed or wanted, at the level already
  allowed (`SiteEvents.sessionNeed`: never one that asks), retaken in
  `start()` from the record: iOS gives a backgrounded app with Always no
  events without one. Approximate location places nothing; Precise again
  places every area afresh. Delete Account & Data removes every condition
  (`SiteErasing`, both paths; an erase before the monitor opens leaves no
  record, so the next open removes them as strays). Under tests nothing
  CoreLocation is made: `SiteMonitor`'s init makes no monitor, session or
  manager, and tests pass fakes (`SiteConditions`, `SiteSession`). Areas
  need Location set to Always: on While Using a crossing reaches PlowR only
  while it's on screen, so the route screen asks for Always once and says so
  (`RouteGPS.needsAlways`). There is no background location mode (removed
  2026-10-10); the route screen's own GPS runs only in the foreground.
  `ActiveRouteStore` decides what's watched (the current stop, and completed
  stops awaiting a departure, `SiteDepartures`, for two hours and past End
  Route) and what a crossing means (`SiteTimes`: arrival and departure, put
  on the stop's `ServiceRecord` as `arrivedAt` and `leftAt`). Only what GPS
  saw is kept: already inside when placed, or an exit with no entry, is
  "arrival not caught", never a made-up time; a crossing dated before a
  stop was completed, handed over late, isn't its departure and doesn't
  cancel it. `LocationManager` must not place or clear areas: replacing an
  area makes iOS work out afresh whether the phone is inside it, and a
  crossing then is missed. Unverified until Joe's 1.8 drive test: that iOS
  reports the first state promptly after placing, and how late event dates
  are on a real drive.
- **Below a contract's snow trigger** (`TriggerCheck`, `TriggerChecks`): a
  day a client's place got less snow than their trigger, though the forecast
  (the storm card, `StormWatch`) said a storm. Marked by hand (storm card,
  contract page) or checked at the stop (Below Trigger on the route screen,
  which calls `ActiveRouteStore.passCurrentStop(expecting:)`: moves on like
  completing, but records no visit, time or Service Log record). A marked
  stop starts skipped on its route's page (`TodaysRun.belowTrigger`). The
  Service Report lists the days, saying which kind each is.
- **A control that acts in the app needs its intent in both targets.**
  Control Center's `CompleteStopControlIntent` is compiled into the app and
  the widget extension, with `openAppWhenRun`, so the system runs it in the
  app, where the route is; each target defines `complete(shownStop:)` for
  itself (the extension's does nothing). What the user saw has to travel in
  the intent's parameters: read in the app, it's whatever the app just
  changed. Returning an `OpenURLIntent` from an intent that lived only in the
  extension opened nothing on iOS 26 ("Failed to fetch metadata for
  OpenURLIntent", simulator, 2026-09-29).
- **A route stop keeps its own copy of the client's name, phone, address and
  pin** (`RouteStop`), and `ClientStops` keeps it in step: every screen that
  changes those on a client calls `ClientStops.update(for:)`, and
  `ClientStops.updateAll(in:)` runs at launch, whenever iCloud brings changes
  and whenever the app comes back to the front, for stops that fell behind
  (a client edited on a device with an older PlowR, or a stop made there
  from an old copy). Visits from today on follow the same way
  (`ClientVisits`, called from `ClientStops`); earlier days' visits are a
  record. A new place that edits a client's details must still call
  `update(for:)`, or its routes lag until the next sweep. Stop notes and
  run results are the stop's own.
- **Deleting a client or marking them inactive goes through
  `ClientRemoval`**: both take the client's stops off every route (Joe's
  call: inactive clients come off routes, and aren't put back when made
  active again; clients already inactive came off once, at the first launch
  of that version, `ClientRemoval.takeInactiveClientsOffRoutes`). A delete
  also removes their visits still ahead, their photos (only the client's
  page shows photos) and the texts kept for their Timeline (`TextLog`), and keeps or deletes their invoices, proposals and
  past visits as the user chooses. "Past" goes by date, not status: running
  a route doesn't mark a visit complete. Kept documents and visits carry the
  client's ID and a copy of their name.
- **PlowR Pro (the subscription) has one rule book: `Access`.** Pro
  (Apple's free trial, paid, billing grace, billing retry, or the offline
  hold) is everything; free is 10
  active clients (leads included; marking one inactive frees a place) and
  one route (the business's oldest); a
  business that cancels keeps the free tier with 10 or fewer clients, and
  is read only with more: see, export and record payments, nothing new, no
  documents, no routes. Nothing is ever deleted or hidden by the plan, and
  exporting and recording payments are never locked (Joe, 2026-10-09).
  Every gate asks `@Environment(\.access)`, worked out live by
  `.providesAccess()` in `MainTabView` (a screen hosted outside it, like
  `LeadRequestWindow`, applies it too); never re-derive a rule in a view.
  A gate is a `ProGate` check (`addClient`, `bringBack`, `createRoute`,
  `startRoute`, `proFeature`) run as `$gate.unless(check) { action }` with
  `.proGateSheet($gate)`, which says why and opens the paywall: a new way
  to add a client, bring one back (Mark Active, a visit for an inactive
  client), make or start a route, or open a Pro tool must go through one.
  Every PDF generator takes `madeWithPlowR:` (no default):
  `access.showsMadeWithPlowR` puts PlowR's line on every document not
  made with Pro. Read only, `ProGate.shareDocument` lets only an invoice
  with money owed be shared. Read only, an editor screen shows
  `ReadOnlyNotice` instead of its form (`.editsNeedPro()` on its body,
  whoever opens it), and an action that changes a record in place asks
  `ProGate.edit`; a screen that also shows a record (the client page, a
  job) locks its fields instead. Never gated: viewing, payments, export,
  deleting by choice, Mark Inactive, a route already running. A new
  editor gets `.editsNeedPro()`. Exceptions decided in 3c: Mark Sent on
  an invoice still owed follows `ProGate.shareDocument` (sending it is
  getting paid); an existing property locks its fields and keeps Remove
  Property; payment methods, the service catalog and a route's stops are
  setup and stay locked with their editors. `Subscription` reads the plan from
  StoreKit (product `Scoops.PlowR.pro.monthly`), follows
  `Transaction.updates` from `PlowRApp.init`, re-reads when the app comes
  back (an expiry sends no update) and keeps the last plan in standard
  preferences (`subscriptionPlan`, beside `subscriptionProConfirmedAt` and
  `subscriptionPaymentIssue`), so Delete Account & Data removes them. The
  plan is one pure function, `Subscription.plan(for:last:confirmedAt:now:)`,
  over current entitlements and the App Store's renewal state
  (`Product.SubscriptionInfo.Status`): billing grace and billing retry are
  Pro with a "Payment problem" banner (`Access.needsPaymentFix`, Joe
  2026-11-30); when the App Store can't be asked, a business that was Pro
  stays Pro for `Subscription.offlineHold` (3 days) after StoreKit last
  confirmed it, so read only never starts in the truck for want of a
  signal. The hold ends on its own and never follows a refund. A
  refunded purchase counts as never made. A purchase made in the app counts
  for up to five minutes before StoreKit's lists show it
  (`Subscription.purchased`): they reach a just-made purchase a moment
  late, and someone who has just paid mustn't read as unsubscribed. The
  app's tests never ask the real App Store (`Subscription.shared` reads nothing under tests);
  `SubscriptionStoreKitTests` uses Apple's local test store from
  `PlowRTests/PlowR.storekit`, the same file the PlowR scheme's Run action
  uses; it runs only from `scripts/test.sh` (`PLOWR_STOREKIT_TESTS`),
  because on Xcode Cloud the test store finds no products (#133's first
  CI run), so CI never covers StoreKit itself. With the Run action's
  copy, running from Xcode can buy, renew and expire with no App Store
  Connect. The paywall is Apple's `SubscriptionStoreView`
  (`ProPaywallView`), which shows the price and trial itself: never write
  the price into PlowR's copy.
- **First run (1.7):** a business with no profile and no clients gets
  `SetupFlowView` instead of the tabs (`FirstRun.needsSetup`; done is a
  per-operator flag in standard defaults), then Home's Get Started card.
  The notification permission is only asked from setup or Get Started,
  with a reason. Every business-profile lookup goes through
  `BusinessProfiles.current` (never `profiles.first { … }`): devices made
  their own before syncing, and `mergeDuplicates` (launch, remote change)
  folds extras into that one. `CloudImportWatch` starts in `PlowRApp.init`
  before the store opens, and setup waits for the first iCloud import,
  at most 25 s from launch (`CloudImportWait`). Debug: `-PlowRDemoNew YES` signs in a fresh business;
  `-PlowRDemo YES` a seeded one (`DemoLaunch`), for screenshots.
- **Delete Account & Data** (Settings) is an App Review 5.1.1(v) requirement.
  It removes all SwiftData records, the encrypted work-orders file, the route
  checkpoint and Live Activities (`ActiveRouteStore.eraseAll()`), the job-site
  areas in iOS's monitor (`SiteMonitor.eraseAll()`), the widget's saved route, the "PlowR" calendar (`CalendarSync.eraseAll()`), and Keychain
  credentials. Any new persistent store must be added to that path or
  the deletion is incomplete and review can fail on it.
- **Delete Account & Data has two paths.** *Delete Everything*
  (`AccountEraser.eraseAll`) deletes every record through SwiftData, and the
  deletes reach iCloud and the user's other devices (confirmed on a
  device with a control, 2026-10-07). *Remove from This Device* (`removeFromThisDevice`) deletes no
  record: it erases what's device-only, then `DeviceSync` turns sync off here
  and deletes the database's files at the next launch, before it opens.
  iCloud sync follows the device's iCloud account, not PlowR's sign-in, so a
  wiped copy on a syncing device comes straight back. With sync off the
  database opens with `offlineConfiguration` (`cloudKitDatabase: .none`):
  SwiftData's default, which `localConfiguration` uses, is `.automatic` and
  can pick the entitlements' container. Sync is turned off only by Remove
  from This Device, never by itself, so a device with sync off holds only
  what was made on it since, none of it in iCloud, and turning sync back on
  can only add; Delete Everything isn't offered while it's off.
  Delete Everything runs from the app's root (`AccountErase`, since
  2026-12-17): ContentView shows `ErasingAccountView` in place of the tabs
  from the moment it's chosen until it signs out, and for the rest of the
  launch if something is left, because a screen left up during the wait
  for iCloud read a deleted record and stopped the app. Never let a screen
  that reads records stay up while it runs.
- **Crew sharing is in no release build yet** (`CrewFeature.isAvailable`:
  the Developer switch in Debug, a constant `false` in Release, turned on
  only by the release that ships the whole feature). `CrewSync` owns the
  crew zone in a second iCloud container; the zone is made only by the
  owner's Continue tap on What Helpers See. The screens (Settings > Crew,
  a route's Shared with Crew switch) go through `CrewModel`, and **nothing
  is removed from a helper's phone without the owner's answer**: a screen
  asks (`askTo…`, `unshare`), shows the `CrewConfirmation` it gets back,
  and only `CrewModel.confirm` acts. A new action that takes crew data off
  another device needs its own confirmation case, and a test that the ask
  alone does nothing. **Stop Sharing fetches and imports first**
  (`CrewSync.saveWork`): a fetch that fails, is cut short, or was made by an
  engine since replaced stops nothing, and
  what can't be saved (`workNotSaved`) is counted and asked about
  (`stopSharingAnyway`, good only for the records it names). Who is invited comes from the zone's share
  (`CrewShares` over `CrewShareStore`; tests and the sample launch use
  fakes). Debug: `-PlowRDemoCrew on` (or `new`, `nohelpers`, `unsaved`, `work`
  (helpers' work with every reason it can need a look), `workempty`, `progress`
  (helpers' runs in every state), `nospace` and `nospaceall` (iCloud full), `full`, `six`,
  `elsewhere`, `other`, `syncoff`, `signedout`) beside `-PlowRDemo YES
  -PlowRDemoOffline YES -crewSyncDebugOn YES` shows the Crew screen from
  sample data with no iCloud (`CrewDemo`).
  **Helpers' work is looked at in Crew Work** (`CrewWork`; Settings > Crew, and
  Home's row, which counts jobs, never reasons): one item per job, each reason
  with its sentence and buttons. A new reason goes there, never in a view, and
  an answer goes through `CrewWork.answer`, on every copy of the job, saved or
  undone whole. What isn't in the records comes from `CrewSync.waitingWork`. A
  line with no price has no total (`ServiceLog.knownTotal` is nil): never show
  or add up its $0.
  **Where helpers are on a route is only ever shown** (`CrewProgress`, from
  `CrewSync.helperRuns`): never written to the route or its stops. Whose run it is comes
  from iCloud (`CrewRecordOrigin`), never `memberID`. **Every start of a business's route
  goes through `RouteStart.begin`** and shows the question it may give back, never
  `ActiveRouteStore.start` (`CrewProgressTests` scans for it: any `.start(` given something
  with no label is listed there). The question counts every run but the owner's own
  (`CrewSync.runsToAskAbout`), never only those of who seems to be on the crew. Who joined, who left,
  and each helper's last run are in `CrewSyncState` and go with the zone
  (`forgetCrew`); a new way for the owner to take someone off goes through
  `CrewSync.takingOff` (the system's sheet: `CrewSync.shareSheet`; a list asked for before it closed is
  never heard, `sheetCloses`), or it says they left.
  **A helper's side** (step 4): `CrewHelperSync` joins from a tapped
  invite and reads the owner's zone through `CrewHelperEngine` (the only
  way to iCloud; it takes names to save and can't delete), into its own store under
  `Application Support/CrewHelper/` (left out of backups), never the
  business's. Joining sets `UserRole.crew` (crew mode, `CrewModeView`);
  an ending (removed, left, account changed) wipes the copy, writes
  `ended.json` until its message is seen, and writes the business role.
  Every role change runs reminders, weather, and import pins again
  (`RoleChangeWork`, `PlowRApp`). **What a helper records goes to
  `CrewOutbox`** (`CrewRecorder`; one JSON file per record under `outbox/`,
  pictures in `outbox/photos/`), never to a database and never with a price
  (`CrewRecorderTests` pins the fields). Each file
  names its crew and its writer and may go out only as that one
  (`toSend(as:)`), and an ending keeps whatever iCloud hasn't confirmed.
  What Record Job was told waits for Done in `job-drafts.json`, its photos'
  pictures in `job-photos/`; both go with the run, and **whatever is dropped
  is named with its photos** (`CrewOutbox.said`, `whatIsLostIsAlwaysNamed`,
  and for every ending `CrewEndingTableTests`). A run that ends with no End
  Route here leaves what went with it in `lost-jobs.json` (`CrewLostWork`)
  until the app's root or the ending's message has said it; the entered jobs
  it names are deleted only once it is on file (`CrewOutbox.keepOwedLost`
  tries again), and joining moves an unread ending's list there. An Apple Account
  change keeps the saved run's drafts with it, Record Job's open form
  included: `openRoutes` gives them back to the same person, or names them.
  Siri's or Control Center's Done saves an open Record Job first
  (`CrewRecorder.complete`). Jobs that can't go from here (the crew ended, or
  another Apple Account's) are `CrewUnsentWork`: asked about at each launch,
  shared as text, or deleted by the person, and never said to be anyone's.
  A change to a job the business has is a "job change", never a job
  (`CrewOutboxEntry.isUnsentChange`), and a photo iCloud hasn't answered for
  "may not have been sent". Their services' names go to `crew-names.json`
  before the copy: until that is written (a full phone, or a copy that can't
  be read just then, which isn't one with no services), the copy and the
  membership stay, and neither may be opened again. An ending that couldn't
  finish is marked on the membership (`endingPending`): crew mode says so
  instead of the routes, `finishEnding` tries at each launch and opening, and
  anything that reads, sends, or opens goes by `activeMembership`, never
  `membership`. An earlier Apple Account's copy stays shut the same way
  (`isCopyOld`). Both marks go through `CrewHelperFiles.saveMark`, which
  uses the room of `spare.bin` (kept from joining on) and, with none even
  then, renames the membership's file to say it. The root's alerts are `RootAlerts`: the join window takes a
  crew message down unread, and it comes back if it still holds.
  Leave Crew and every delete try to send first and say the count.
  `CrewHelperSync` sends the outbox: every engine start queues all that waits
  again, a report held for Undo goes when the hold runs out (Done in the
  background sends only the run then; with PlowR asleep the report goes at
  the next stop, the end of the route, or the next opening), and "sent" is
  set only from a record iCloud handed back for a save. A refused save is
  noted on its file (`problem`) and tried at the next opening, read, or Send
  Now, never at each change (noting it is a change: it would loop).
  `CrewHelperOutgoing` is the last check before anything leaves: runs,
  reports, and photos only, this zone only, no deletes. Real sending needs
  two devices: tests use `FakeCrewHelperEngine`.
  Who a helper is (`memberID`) comes from `whoAmI`, asked while it's empty
  (cleared by an Apple Account change), after every accept, and after every
  engine start with no saved state (`asksWhoThisIs`): nothing is sent until
  iCloud answers, and another person's ID is an account change. A saved run
  comes back only for the person who started it, and waits with the crew
  store closed until that is known. A route can come back to a stop already done (stops reordered
  mid-run): Done leaves its report as it is unless Record Job was saved on that
  visit, and then only the work in it changes. Once the business has the done
  job (`CrewOutbox.isWithBusiness`), Record Job opens to look at, Continue
  Route takes Done's place, and what was entered meanwhile is named as too
  late. A done report takes
  a pass's place even after the business received the pass.
  **Which version the business has is a number** (`CrewStopReport.revision`
  on the report, `CrewReceipt.revision` on the receipt), never a time: only
  `CrewOutbox` sets it, up with every change, Undo included, and a job reads
  as received only when the receipt's is at least its own
  (`CrewVersionTests`). A received job takes one change, a missing departure
  time. A report Undo put back that iCloud already had is sent, and goes
  again for its number alone (`isRenumbered`: `isConfirmed` says whether work
  could be lost, `needsSending` whether anything is to go).
  On the business's side `CrewSync` keeps who made and last changed a record
  from iCloud, never from its fields (`CrewRecordOrigin`), and lists what it
  couldn't read (`CrewSyncState.unread`), fetched again by name: a picture at
  each return to the app, the rest once PlowR is another build.
  **A helper's done report becomes a job through `CrewImporter`**, run by
  `CrewSync` at launch, on return to the app, and after a fetch or the app's
  own import, one database context per report. It leaves the inbox only once
  its job is saved; one that can't be a job yet stays, and
  `CrewSync.heldReports` says why. **Its receipt is written only then**, from what
  is read back from the records (`CrewKeptReceipt`, in `CrewSyncState.receipts`,
  never in `sent`, or publishing would delete it). One counts only if the
  business's own account wrote it last. A receipt with nothing here to show for
  it means another device has the job, or the owner deleted it (`problem` is
  `removed`): neither is made again unless the owner asks
  (`CrewSync.missingReports`, `addToLog`, `dontAdd`: Needs a Look), nor is
  anything made while a fetch is cut short, whose receipts come last. A report that
  can't be read is listed too, and Dismiss (`CrewSync.dismiss`) writes `problem`
  `unreadable`: as `removed`, but its helper never reads "received". Any
  other receipt beats it, whatever the revisions (`CrewReceipt.combined`). It answers
  only for versions that can't be read, never for one that can. A broken
  later version of a report the business has is dismissed on this device alone
  (`CrewUnreadRecord.isDismissed`), and nothing is written to iCloud. So **new code
  in which the owner deletes a job, check, missed stop, or photo calls
  `CrewRemovals.note`** (many at once: `tell`, once), or a helper's comes back; a merge must not. A deleted
  photo has a receipt too, under its own name. **What is deleted from the zone is
  `CrewCleanup`'s rule alone**, after a whole fetch, and anything not known means no:
  a report or photo a week after a receipt that iCloud has as it is here
  (`isConfirmed`), once this device has the record (or the owner deleted it) and an
  upload of the app's own records that began after that was saved here
  (`savedHere`, `SyncHealth.lastExportStart`) has worked; a run a week after its end;
  a receipt last, at 90 days, if nothing here still needs it (`needsReceipt`). So **code that saves something of a helper's calls
  `noteSavedHere`**. iCloud is asked first whether it still has the same
  (`stillTrue`); the names go in `crewDeletes`, saved before the engine is told, never
  in `pendingDeletes`; and `mayDelete` is the last check before one leaves: iCloud's
  answer is good for two minutes (by `Dependencies.instant`, never the phone's clock),
  since the engine may send hours later. A run's start
  and route name are kept (`runsGone`) for a report that comes after it has gone. On a
  helper's phone, a report of theirs that is gone from the zone with no receipt for
  that version waits again under who recorded it, each version once a launch
  (`CrewOutbox.sendAgain`; lost again, its name stays for the next launch), but
  only once the read has ended well, and not if its receipt was deleted too: the business
  had it. What was heard waits for that in the membership's file (`reportsGone`,
  `receiptsGone`), written before the engine's next state, which is never held back; an
  ending, an Apple Account change, or a last try at sending puts those reports back to
  waiting first (`putGoneBack`), so they are kept and named, and
  until then the delete screens count them (`workAtRisk`). So `tidy` keeps sent work
  no receipt covers until such a read, and what is in `reportsGone` after it. A job knows its report (`crewReportID`), so
  it is made once. A report carries no price: its lines are priced from the
  business's catalog as they come in (`InvoiceLines.recordedPrice`), and one
  the catalog can't price has `needsPrice`. While such a line would be charged
  a billable job's status is `needsPrice` and nothing invoices it (`isBillable` is the owner's word, or a hold's:
  `holdBillingIfNeeded`). Ask `billingStatus` with the job's `charge`. Which
  records are copies of one job is `ServiceLog.jobs`' rule alone: a shared
  source key or report, and never two people's. A visit already ticked off keeps its
  own lines, prices, and billing; a job with no services is as the business's
  own, listed as needing them. A later version of a report changes only what the
  helper changed and the owner hasn't (`CrewJobChange`), never a job on an
  invoice; the rest is kept in `takenIn` and flagged. A job's page saves
  through `ServiceLog.update` with the record as it `opened`, or it would put
  the older version back.
  **A stop a helper passed** is a `TriggerCheck` or a `MissedStop`
  (`CrewPasses`), never a job or a visit, and one report is only ever one of
  the three: what it says now replaces what it said before in one save, except
  a job, which stays, held (`CrewReview.undone`). A client chosen for that job
  leaves their visit due: which one is in `takenIn` (`visitLeftDue`), and the job
  takes that one alone, once it is billed after all
  (`ServiceLog.takeVisitAfterPass`). Each keeps the report's
  version (`crewReportRevision`, 0 if it isn't known; a job's is in `takenIn`),
  and a report of an earlier one changes nothing: it may have waited on one
  device while another took the later in. `CrewPasses.settle` does the
  same for two devices, by version and then by when the helper said so; it and
  the importer choose the one to keep by `CrewPasses.latest`. Never delete a helper's
  check with `TriggerChecks.delete` to replace it: that deletes its photos.
  **A helper's photo** goes with what was made of its report, whenever it comes
  (`CrewPhotoImporter`, after the reports, one save each), and waits in the inbox
  while there is nothing (`CrewSync.heldPhotos`). It is known by its own ID
  (`StopPhoto.id`), and `CrewSyncState.photosTaken` keeps one taken in here
  from coming back. `CrewPhotos.settle` keeps one of two devices' copies, told
  apart only by `takenAt`, whose place in its minute (its second, when that is the
  time shown) each device picks (`signed`): never delete a copy by anything a
  device can't see alike, or each deletes the other's. Copies share an `id` until
  then: list photos by `rowID`. It also
  puts a photo whose job or check was folded away with the one that stayed. A
  picture that can't be read is fetched again once, and then its job says so.
  **Two people's jobs at one place on one day**: one
  is held (`CrewTwoPeople`), worked out from the log at import and wherever
  `mergeDuplicates` runs, and let go the same way once no other job asks for
  it. Which one must come out the same on every device, so it goes only by what
  syncs. A device places a hold by its own calendar day and keeps when that day
  began and ended with it (`day.<from>.<to>` in `crewReviewRaw`;
  `utcOffset.<seconds>` is only read, in older holds); every device then
  goes by that day, for letting it go and for whose job it is
  about, or two in different time zones would undo each other. A helper's job
  with any `invoiceID` counts as billed there, its invoice here or not. An
  answered hold is kept as `answered.<reason>` in `crewReviewRaw`, never just
  removed, or the next pass would hold it again.
  New code that adds up or bills lines must not read a `needsPrice` line's $0
  as a price.
  A field added to a crew record goes in `CrewSchema` and
  `cloudkit/crew-schema.ckdb` together. Every erase path removes the folder but
  a `leave-owed.json` still owed (a list; a leave marked as another
  Apple Account's is never tried, after an account change). Debug: `-PlowRDemoHelper <state>`
  (`CrewHelperDemo` lists them); `-PlowRCrewAnyVersion YES` ignores the
  business's minimum version; `-PlowRCrewCleanupMinutes 5` shortens the week that
  sent work stays in iCloud; Settings' Developer rows run a crew route.
- **Calendar events are matched to visits by their `plowr://visit/<id>`
  link**, not by an ID saved on the visit (`externalCalendarID` is unused): an
  event's ID is only good on the device that made it, and visits sync.
  `CalendarSync` runs after every store save, so no screen calls it. Until
  2026-09-28 PlowR asked for write-only access, which can't create a calendar
  or move an event into one, so calendar sync never added an event (seen on
  a simulator). Two devices can each make a "PlowR" calendar before iCloud
  brings the other's: every PlowR calendar is treated as one.

## Conventions

- **Service language is industry-agnostic** (since 1.1.0): snow, lawn, and
  landscaping share the same screens. Don't reintroduce "plow" into user-facing
  copy for a generic action. The `Service-language guard` job in
  `.github/workflows/guards.yml` fails a PR that puts snow-only wording or a
  snowflake icon on a shared screen (dashboard, active route, routes,
  schedule, clients, documents, contracts except their snow trigger,
  settings except the service catalog, Live Activity, intents, widgets, tab
  bar), and fails if a path it lists is gone.
  The same step also fails a retired word in a string on a shared screen:
  say client, quote and job, never customer, proposal, Service History,
  Work Log or All Work (comments, type names and stored values are fine).
  Run it locally with `bash -e`, as GitHub runs it (zsh doesn't split its
  path list, and without `-e` a grep that finds nothing hides a failure).
  Snow-only features go in their own files.
- **Colours come from `PlowR/DesignSystem.swift`** (`PlowRColor`). The accent is
  the brand since 1.7: forest green in light mode, muted sage in dark (`PlowRColor.accent` = `brand`, applied
  once with `.tint()` in `PlowRApp`; the asset catalog's AccentColor holds the
  same two colours, so `Color.accentColor` matches). Navy remains only for a
  business's own documents: `navyUIColor` (PDFs), `navyHex`
  (`BusinessProfile`'s default). The enum is `nonisolated` because
  SwiftData's generated code reads it off the main actor. The file is
  compiled into the app and the widget extension (membership exception in
  `project.pbxproj`). Add a token the moment a value is needed in a second
  place, instead of copying it.
  **A status is a `PlowRColor.Status`, not a system colour** (moving there
  screen by screen in 1.7; raw `.green`/`.orange`/`.red` still left on some
  screens are to convert, not to copy): owed amber, overdue red, done
  green, scheduled blue, lead purple, void grey, neutral (a draft, comped);
  a zero has none (plain ink). `StatusChip`, `StatTile`, `AccentBar` and
  `IconBadge` take one (`status:`), and invoices, visits, contracts and
  pipeline stages say theirs with `chipStatus`. Main buttons are
  `.plowRAction` (copper), `.plowRSecondary`, and `.plowRProminent()` (the
  system's prominent button with a label readable on the brand; never
  `.white` on the accent, which is pale sage in dark mode); cards are
  `PlowRCard`. Every List and Form takes `.plowRGrouped()` and every
  Section (and ForEach straight in a List) `.listRowBackground(PlowRColor.surface)`:
  the guard step "List rows check" (`scripts/check_list_rows.py --check`)
  fails a PR that misses one of those, and the script without `--check`
  adds them. It can't see rows of `List(data) { row }`, bare rows straight
  in a List/Form, or rows built in helper properties: put those in a
  Section, or add the modifier by hand. A Section's title is written
  `Section(title: "…") { }` (`SectionTitle`, in `PlowRColor.inkSecondary`),
  never bare `Section("…")`, which iOS draws in its own pale grey; the same
  guard fails a bare one, and a custom `header:` colours its own text. A
  `footer:` note is `SectionNote("…")` (or `SectionNote(Text(…))`,
  `SectionNote(verbatim:)`), never a bare `Text`: the guard fails that too. iOS 26 ignores UIKit's title
  fonts and crashes on a flexible view in the `.largeTitle` toolbar slot, so
  a Barlow screen heading goes in the content, as the route screen does.
  **1.7 design (Evergreen & Copper, Joe 2026-10-10):** the tokens screens move
  to are in the same file: surfaces (`ground`, `surface`, `raised`, `line`),
  text (`ink`, `inkSecondary`), `brand` (forest green; muted sage in dark), `action` (copper, the
  one main action per screen), `PlowRColor.Status` (done, scheduled, owed,
  overdue, lead, void: fill, soft, text) and `PlowRColor.Service` (snow, lawn,
  landscaping); `PlowRFont` roles (Barlow headings, numbers and buttons,
  scaling with Dynamic Type; system font for body); `PlowRLayout` spacing
  `space1`, `2`, `3`, `4`, `6` (4–24 pt, no 20) and tap targets; `PlowRSymbol`,
  one SF Symbol per idea (no snow symbol: snow-only icons stay with snow-only
  features; `check_symbols.py` checks its cases). `DesignTokensTests` checks
  that dark surfaces stay neutral graphite (Joe, 2026-11-06: no green cast, and
  the sage brand stays apart from the done green), and
  every text token on every surface at 4.5:1 in light and dark: a new token
  goes in its lists. Screens move over one PR at a
  time; until then they keep the older colors.
- **Help copy has one source: `PlowR/Help/HelpGuide.json`** (since 1.8).
  The app bundles it (`HelpGuide`: Settings → Help, each screen's Help
  item via `HelpScreen`, and the tips). The website describes the version
  on the App Store, not `main`: `scripts/help_guide.py` makes
  `docs/help.html` from `scripts/help_guide_published.json`, a copy of the
  JSON as the newest release shipped (its `version` key). **The release PR
  moves the pin:** `python3 scripts/help_guide_pin.py <x.y.z>`, then run the
  script. Help about crew sharing is marked in the JSON (`needsCrew`, an
  answer's `withCrew` form, `audience: crew` for a helper's own topics):
  the app shows it only as `HelpGuide.shown(to:)` allows, and the pin leaves
  it out until the release that has crew sharing, which adds `--crew`.
  `HelpGuideTests` fails until `version` is the newest `## [x.y.z]`
  in `CHANGELOG.md`, and checks the hashes the page records. Between
  releases, edit the copy only to fix what the live version's page says
  wrong. Never edit the page. Both files are held to the service-language
  rule outside `snowOnly` topics (the guard reads only Swift). Markup:
  `**UI label**`, `[text](https://…)`, `[PRO]`.
- **The site's What's new page follows the App Store, by itself.**
  `scripts/whats_new.py` makes `docs/whats-new.html` from
  `scripts/whats_new.json` (never edit the page). The release PR adds the
  new version there with `"status": "held"`, from the Ship Card's What's
  New; a held entry isn't shown. `scripts/whats_new_autorelease.sh`, run on
  a schedule, asks the App Store which version is on sale and, once it's
  the held one, opens a PR marking it live with its date (no held entry:
  it makes one from the App Store's notes). Merging that PR publishes it.
- **Tips (TipKit, since 1.8) live in `Services/Tips`**: `PlowRTips` sets
  TipKit up in `PlowRApp.init` (never under tests; `.applicationDefault`
  store; demo launches hide tips, Debug `-PlowRShowTips YES` shows all) and
  holds the rule parameters (`gettingStarted` from the Dashboard, `canEdit`,
  `isPro` and `clientCount` from `.feedsTips()`, `onMac`, `hasRunRoute`
  seeded at launch, `hasRouteWidget`, and a screen's own: `pinnedStopsReady`,
  `hasPipeline`, `clientHasArrivals`, `dayVisitCount`, `hasUnbilledWork`,
  `hasOverdue`, `needsPaymentMethod`). A screen's own parameter is
  `@Parameter(.transient)`, so a value left by a page the app was ended on
  doesn't outlive the launch. Set a parameter only through
  `PlowRTips.update { }`, which does nothing until TipKit is configured
  (never under tests, where views and the route store still run). A tip is a `nonisolated
  struct` conforming to `PlowRTip`, whose `helpID` names its copy in
  `HelpGuide.json`; add the id to the type's list for `TipsTests`. One
  `TipGroup` per screen, a `TipView` in its own Section on a list:
  `.firstAvailable` unless every earlier tip can always become eligible
  (`.ordered` waits on each earlier tip, so one with a data-dependent rule
  can hold the rest back for good).
  The action calls `PlowRTips.done(tip, event)`. Delete Account & Data
  leaves `resetTipsAtLaunch`: TipKit's store resets only before configure.
- **The widget reads only the app group `UserDefaults`.** Anything it needs to
  show has to be written by `WidgetDataStore` from the app side; the widget
  never touches SwiftData.
- **The changelog entry ships with the change**, in the same commit, explaining
  *why*. Since 2026-09-27 it goes in its own file in `changelog.d/`, not in
  `CHANGELOG.md`. `changelog.d/README.md` has the format. The PR that cuts a
  version gathers the files into `CHANGELOG.md`. Two open PRs that both edited
  `[Unreleased]` conflicted every time, and a conflicted PR cannot auto-merge.

## Process

@~/.claude/toolkit/PROCESS.md

The process is shared by every app and lives in the toolkit
(`FreeScoopDev/app-toolkit`, checked out at `~/.claude/toolkit`): every
change, auto-merge, `changelog.d/`, the release PR and Joe's release steps,
git rules, verifying claims and working with Joe. **If you cannot see its
"Every change: no Joe step" section, the import did not load: read
`~/.claude/toolkit/PROCESS.md` now, before any git work.** Change the process
there, not here.

PlowR's specifics:

- **Worktrees**: one per branch, at `~/Desktop/Apps/PlowR-claude/<branch>`
  with the slash as a dash (`PlowR-claude/fix-route-store`), removed after the
  merge. Since 2026-10-09, so several sessions can work on PlowR at once; the
  single `PlowR-claude` worktree was retired. Joe's folder is
  `~/Desktop/Apps/PlowR`.
- **Required checks** on `main` (`.claude/app.json` → `requiredChecks`, ruleset
  since 2026-09-27): `Unit tests (iOS)` (since 2026-10-10, pinned to GitHub
  Actions; it replaced Xcode Cloud's `PlowR | CI Tests | Test - iOS`),
  `Service-language guard`, `SwiftLint`, and `Critic verdict` (since
  2026-10-09). `~/.claude/toolkit/bin/repo-check.sh .` confirms GitHub still
  matches.
- **CI**: GitHub Actions runs the `PlowR` scheme's tests on every PR to `main`
  (`.github/workflows/tests.yml`, GitHub's `xcode-27` image with Xcode 27
  since 2026-11-25, as Release Flow, about 9 minutes, free on a
  public repo), plus the Linux guards in `guards.yml` and the critic-verdict
  check. Xcode Cloud keeps **Release Flow** only, now the fallback release
  path (`scripts/ship.sh` builds releases on the Mac): its monthly hours are
  shared by every app on the membership and ran out on 2026-10-10 with PR
  runs. `docs/ci.md` has the workflow settings and setup steps.
- **GitHub Pages** deploys `docs/` to getplowr.app on every push to `main`;
  `docs/_config.yml` keeps `ci.md` and `qa-prepass.md` off the site.

Run the tests locally before pushing:

    scripts/test.sh              # full scheme, same as CI
    scripts/test.sh --unit-only  # faster; NOT what CI runs
    scripts/test.sh --ui         # the UI tests only (PlowRUITests); CI never runs them
    scripts/lint.sh              # SwiftLint with the exclusions proved in effect
    scripts/bump_build.sh        # build + 1 in Versions.xcconfig (the release PR)
    scripts/ship.sh --rehearse   # the release dry run; no upload (docs/ci.md)

These are thin wrappers around the toolkit's `bin/`, configured by
`.claude/app.json`. CI does not use them, so a clone without the toolkit still
builds and passes CI.
