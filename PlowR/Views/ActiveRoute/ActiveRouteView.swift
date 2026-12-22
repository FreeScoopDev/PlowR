import SwiftUI
import TipKit
import SwiftData
import CoreData
import Combine
import MapKit
import CoreLocation
import StoreKit

/// The in-progress route screen. It shows and drives `ActiveRouteStore`, which
/// owns the route: this view can appear, disappear or be torn down with the app
/// without starting, ending or losing the route.
struct ActiveRouteView: View {
    /// The route screen's one tip, on the first route (RouteTips).
    private let recordServicesTip = RecordServicesTip()
    let route: PlowRoute
    @Environment(ActiveRouteStore.self) private var store
    @Environment(\.access) private var access
    @State private var gate: ProGate?
    @Environment(\.modelContext) private var modelContext
    @Environment(\.requestReview) private var requestReview
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @Query private var allClients: [Client]
    @Query private var allServices: [ServiceItem]
    @Query private var allContracts: [Contract]

    @State private var locationManager = LocationManager()
    @State private var showingNotifyPrompt = false
    @State private var showingRouteRecap = false
    @State private var showingLocationDeniedAlert = false

    /// Where the strip's weather is for (WeatherStore): the first GPS fix's
    /// place, or the stops' (RouteWeatherSpot) without GPS.
    @State private var weatherPlace: WeatherPlace?
    /// The weather is the stops', fetched without GPS: a GPS fix replaces it.
    @State private var weatherFromStops = false
    /// When a GPS fix last asked for weather: a failed ask isn't repeated by
    /// the next fixes for 5 minutes (WeatherRules.mayAskAgain), even for a
    /// new place down the road.
    @State private var gpsWeatherAskedAt: Date?
    @State private var etaMinutes: Int? = nil
    /// When and from where "min away" was last asked for (ETARefresh).
    @State private var etaAskedAt: Date?
    @State private var etaAskedFrom: CLLocation?
    @State private var showingNavPicker = false
    @State private var navStop: RouteStop? = nil
    /// The map app picked in "Open in Maps", used from then on (MapLinks.navigationChoice).
    @AppStorage(MapLinks.rememberedAppKey) private var rememberedMapApp = ""
    /// The stop the card's Camera opened for, pinned like the recorder's.
    @State private var cameraStop: RouteStop?
    /// A photo from the card's Camera that wasn't saved: said once the camera has closed.
    @State private var cameraNotSaved: SaveOrAlert.Failure?
    @State private var shownCameraNotSaved: SaveOrAlert.Failure?
    /// "Completed <client>" over the stop card, briefly, after this screen completed a stop.
    @State private var completedFlash: CompletedFlash?
    /// The pinned buttons look disabled while `store.completionLockout`
    /// holds them (a tap then is ignored anyway, DoneTap).
    @State private var completionLockedOut = false
    /// The completion the heads-up sheet offers to undo (after Done), while
    /// its window is open: the Undo bar is under the sheet.
    @State private var promptUndo: ActiveRouteStore.UndoOffer?
    /// The stop the service recorder opened for, pinned like the notify
    /// prompt's. Siri or Control Center can complete the stop while the sheet
    /// is up, and a sheet reading the current stop would then have saved this
    /// client's services, photos and invoice on the next one.
    @State private var recorderStop: RouteStop?
    /// The stop being checked and found below its contract's trigger.
    @State private var belowTriggerStop: RouteStop?
    /// What Below Trigger did, acted on once its sheet has closed: iOS won't
    /// present the recap or an alert over a sheet.
    @State private var belowTriggerOutcome: TriggerChecks.PassOutcome?
    /// The stop Below Trigger moved past, for the heads-up offered after it.
    @State private var belowTriggerPassedID: UUID?
    @State private var showingBelowTriggerChangedAlert = false
    /// The stop Can't Service opened for, pinned like Below Trigger's.
    @State private var cantServiceStop: RouteStop?
    /// What Can't Service did, acted on once its sheet has closed.
    @State private var cantServiceResult: ActiveRouteStore.CompletionResult?
    /// The stop Can't Service moved past, for the heads-up offered after it.
    @State private var cantServicePassedID: UUID?
    /// What Can't Service had picked and typed when the long-run question
    /// kept it from skipping the stop: shown again when it reopens there.
    @State private var cantServiceDraft: CantService.Draft?
    @State private var showingMassMessage = false
    /// The route date's two choices are up (RouteDateLine).
    @State private var choosingRouteDate = false
    @State private var showingFirstStopPrompt = false
    /// Siri's "Notify next client": a text to this stop's client, completing
    /// nothing (NotifyNextAction).
    @State private var textOnlyStop: RouteStop?
    /// What the notify prompt's Send or Skip completes: the stop drawn on
    /// the card when its button was tapped (or, offered after leaving the
    /// stop's area, the current one), and the services a "Done:" button
    /// named. If sync has changed the stop meanwhile, nothing is recorded
    /// (ActiveRouteStore.CompletionResult.stopChanged). Made anew by every
    /// way of opening the prompt; Cancel drops it.
    @State private var promptCompletion = NotifyAdvance.Completion.nothing
    /// The copper button's last form, kept between redraws (each GPS fix
    /// redraws the screen) until the stop, its services or the database change.
    @State private var buttonMemo = MainButtonMemo()
    /// The same for Below Trigger and Can't Service (StopChecks).
    @State private var stopChecksMemo = StopChecksMemo()
    /// Counts the database's saves and synced changes, for `buttonMemo`.
    @State private var dataVersion = 0
    /// The client the notify prompt opened for, pinned so a sync change can't
    /// swap the recipient while the sheet is up.
    @State private var promptNextStop: RouteStop?
    @State private var showingRouteChangedAlert = false
    /// Set while the notify sheet is up; the alert shows once it closes
    /// (iOS won't present an alert over a view that is presenting a sheet).
    @State private var routeChangedAfterSheet = false
    /// After the exit offer's Send or Skip recorded less than its sheet
    /// named: which services weren't (OneTapServices.notRecordedNote).
    /// Shown once the sheet closes.
    @State private var notRecordedNote: String?
    @State private var showingNotRecordedAlert = false

    @AppStorage("completedRoutesCount") private var completedRoutesCount = 0
    /// The run last counted towards the review prompt: counted once per run.
    @AppStorage("reviewCountedRunID") private var reviewCountedRunID = ""
    /// The completion the Undo bar offers, while its window is open
    /// (ActiveRouteStore.undoOffer); cleared when the window ends.
    @State private var shownUndo: ActiveRouteStore.UndoOffer?

    // Map camera state
    @State private var mapCameraPosition: MapCameraPosition = .automatic
    @State private var followDriver = true

    var sortedStops: [RouteStop] { store.sortedStops }
    var currentStopIndex: Int { store.currentStopIndex }
    var currentStop: RouteStop? { store.currentStop }
    var nextStop: RouteStop? { store.nextStop }
    var isLastStop: Bool { store.isLastStop }

    private var nextStopClient: Client? {
        guard let next = nextStop, !next.isCustomStop else { return nil }
        return allClients.first { $0.id == next.clientID }
    }

    /// A sheet, dialog or other alert is up on this screen. A new one must be
    /// added here, or Control Center's message can try to show over it.
    private var isPresentingSomething: Bool {
        showingFirstStopPrompt || showingNotifyPrompt || textOnlyStop != nil || recorderStop != nil || showingMassMessage
            || belowTriggerStop != nil || showingBelowTriggerChangedAlert || cantServiceStop != nil
            || showingRouteRecap || showingNavPicker || showingRouteChangedAlert || showingLocationDeniedAlert
            || showingNotRecordedAlert || cameraStop != nil || shownCameraNotSaved != nil
            || gate != nil || choosingRouteDate
    }

    /// The names of the active services `stop` is expected to need, a
    /// per-square-foot one with no measured area marked (`expectedNames`).
    private func expectedServiceNames(for stop: RouteStop) -> [String] {
        let client = client(for: stop)
        return OneTapServices.expectedNames(expected: StopServices.expected(for: stop, client: client),
                                            active: ServiceLog.activeServices(allServices, operatorID: route.operatorID),
                                            zones: client.map { Place.zones(of: $0, propertyID: stop.propertyID) } ?? [],
                                            hasClient: client != nil)
    }

    /// The current stop's copper button: "Done:" with the services it
    /// records, when the stop expects some and nothing is recorded yet
    /// (OneTapServices); otherwise the ordinary Complete. The pinned
    /// button's and the exit offer's both come from here. `memoized`: the screen, drawn on every
    /// GPS fix, keeps the last answer until something it depends on changes;
    /// the exit offer asks afresh, as the memo may not have seen a save made
    /// a moment ago.
    private func mainButton(for stop: RouteStop, memoized: Bool = true) -> OneTapServices.MainButton {
        OneTapServices.mainButton(for: stop, client: client(for: stop), catalog: allServices,
                                  operatorID: route.operatorID, store: store,
                                  in: modelContext, memo: memoized ? buttonMemo : nil, dataVersion: dataVersion)
    }

    private func client(for stop: RouteStop) -> Client? {
        guard !stop.isCustomStop else { return nil }
        return allClients.first { $0.id == stop.clientID }
    }

    /// No offer to text the next client: they'd rather not be texted, or this
    /// device can't text (an iPad without Messages, a Mac). Completing then
    /// just moves on.
    private var shouldSkipNextNotify: Bool {
        nextStopClient?.skipNotificationPrompt == true || !MessageComposer.canSendText
            || (nextStop?.clientPhone.isEmpty ?? false)    // no number to text
    }

    var upcomingStops: [RouteStop] {
        guard currentStopIndex + 1 < sortedStops.count else { return [] }
        return Array(sortedStops[(currentStopIndex + 1)...])
    }

    var body: some View {
        screenWithSheets
        // The job-site areas follow the route by themselves (ActiveRouteStore,
        // SiteMonitor), with or without this screen.
        .onChange(of: store.currentStopID) { _, _ in
            if scenePhase == .active { store.markCurrentStopSeen() }
        }
        // Back in the app with this screen up: whatever stop it shows is seen,
        // and GPS comes back. In the background it's off: arrivals and
        // departures are the job-site areas', which iOS watches by itself
        // with Location set to Always (RouteGPS.needsAlways).
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { store.markCurrentStopSeen() }
            switch RouteGPS.action(for: phase, isMac: OnMac.isMac, status: locationManager.authorizationStatus) {
            case .start: locationManager.startTracking()
            case .stop: locationManager.stopTracking()
            case .none: break
            }
        }
        // Control Center's Complete Stop, when it couldn't complete the stop.
        // Held while something else is up: iOS won't present an alert over a
        // sheet, and shows it once the sheet has closed.
        .alert("Complete Stop", isPresented: Binding(
            get: { RouteSessionManager.shared.completeStopMessage != nil && !isPresentingSomething
                && !store.isLongRunQuestionOpen },
            set: { if !$0 { RouteSessionManager.shared.completeStopMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(RouteSessionManager.shared.completeStopMessage ?? "")
        }
        .onChange(of: locationManager.authorizationStatus) { _, status in
            guard !OnMac.isMac else { return }
            switch status {
            case .authorizedAlways, .authorizedWhenInUse:
                if scenePhase != .background { locationManager.startTracking() }
            case .denied, .restricted:
                showingLocationDeniedAlert = true
                Task { await fetchWeatherWithoutGPS() }
            default: break
            }
        }
        // Only a route that really ended: every stop completed, passed or
        // can't-serviced, once per run. End Route tapped by mistake, or the
        // recap opened again after Back, doesn't count (ReviewPrompt).
        .onChange(of: showingRouteRecap) { _, showing in
            guard showing, let runID = store.runID,
                  ReviewPrompt.counts(stopCount: sortedStops.count, allStopsDone: store.allStopsDone,
                                      runID: runID, lastCountedRunID: reviewCountedRunID) else { return }
            reviewCountedRunID = runID.uuidString
            completedRoutesCount += 1
            if completedRoutesCount >= ReviewPrompt.askAfterRoutes {
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                    requestReview()
                }
            }
        }
        // A route left running for hours (LongRun): asked before anything
        // more is completed, once nothing else is up. End Route opens the
        // recap; Back from it asks again.
        .alert("Route Still Running", isPresented: Binding(
            get: { store.isLongRunQuestionOpen && !isPresentingSomething },
            set: { _ in }
        )) {
            Button("Continue") { store.continueLongRun() }
            Button("End Route", role: .destructive) { showingRouteRecap = true }
        } message: {
            Text(LongRun.question(runStartedAt: store.runStartedAt ?? .now))
        }
        .alert("Not Recorded", isPresented: $showingNotRecordedAlert) {
            Button("OK", role: .cancel) { notRecordedNote = nil }
        } message: {
            Text(notRecordedNote ?? "")
        }
        .alert("Route Changed", isPresented: $showingRouteChangedAlert) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("This route was changed on another device, so the route didn't move on and nothing was recorded for that stop. Check the current stop and try again.")
        }
        // Location off used to offer only Open Settings or End Route, which
        // threw away the run. The route works without it, by hand, so
        // carrying on is the default; the note on the screen says what's missing.
        .alert("Location Is Off", isPresented: $showingLocationDeniedAlert) {
            Button("Open Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            }
            Button("Continue Without Location", role: .cancel) {}
        } message: {
            Text("Without location, PlowR can't show ETAs or record when you arrive at and leave each stop. You can still complete stops by hand. To turn it on: Settings > Privacy & Security > Location Services > PlowR.")
        }
        .confirmationDialog("Open in Maps", isPresented: $showingNavPicker, titleVisibility: .visible) {
            if let stop = navStop {
                ForEach(MapLinks.installedApps(for: stop.mapDestination), id: \.self) { app in
                    Button(app.title) {
                        // Used from then on; Navigate's long press asks again.
                        rememberedMapApp = app.rawValue
                        MapLinks.open(app, to: stop.mapDestination)
                    }
                }
                Button("Cancel", role: .cancel) {}
            }
        }
    }

    /// Location on While Using: GPS works on screen, but job-site arrivals
    /// and departures (and the offer to text the next client) need Always.
    private var alwaysLocationNote: some View {
        locationNote(RouteGPS.alwaysNote,
                     settingsLabel: "Open Settings to set Location to Always")
    }

    /// Approximate location: iOS watches no job-site areas (RouteGPS.needsPrecise).
    private var preciseLocationNote: some View {
        locationNote(RouteGPS.preciseNote,
                     settingsLabel: "Open Settings to turn on Precise Location")
    }

    /// Location off (RouteGPS.isOff): the route carries on, by hand.
    private var locationOffNote: some View {
        locationNote("Location is off: no ETAs, arrival or departure times. Complete each stop by hand.",
                     settingsLabel: "Open Settings to turn on Location")
    }

    private func locationNote(_ text: String, settingsLabel: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Label(text, systemImage: "location.circle")
                .font(.footnote)
                .foregroundStyle(PlowRColor.inkSecondary)
            Spacer(minLength: 0)
            Button {
                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            } label: {
                // The whole 44 pt row is the button, not just the word.
                Text("Settings")
                    .font(.footnote.weight(.semibold))
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(settingsLabel)
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
    }

    /// The route screen with its tracking and sheets. Split from `body`: one
    /// chain of all the screen's modifiers grew too long to type-check.
    private var screenWithSheets: some View {
        NavigationStack {
            // The Undo bar under the scrolling content, not over it: nothing on
            // the screen is hidden or hard to reach while it shows.
            VStack(spacing: 0) {
                ScrollView {
                    VStack(spacing: 0) {
                        progressHeader
                        RouteDateLine(store: store, isChoosing: $choosingRouteDate)
                        if OnMac.isMac {
                            // No GPS route-following or texting on a Mac (OnMac).
                            Label("On a Mac, GPS arrival times and texting aren't available. Run routes on your iPhone.",
                                  systemImage: "laptopcomputer")
                                .font(.caption)
                                .foregroundStyle(PlowRColor.inkSecondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal)
                                .padding(.vertical, 8)
                        }
                        if RouteGPS.isOff(status: locationManager.authorizationStatus, isMac: OnMac.isMac) {
                            locationOffNote
                        } else if RouteGPS.needsPrecise(status: locationManager.authorizationStatus,
                                                 accuracy: locationManager.accuracyAuthorization,
                                                 areasLimited: SiteMonitor.shared.accuracyLimited, isMac: OnMac.isMac) {
                            preciseLocationNote
                        } else if RouteGPS.needsAlways(status: locationManager.authorizationStatus, isMac: OnMac.isMac) {
                            alwaysLocationNote
                        }
                        VStack(spacing: PlowRLayout.space3) {
                            routeMap
                            weatherStrip
                            Group {
                                if let stop = currentStop {
                                    currentStopCard(stop)
                                } else {
                                    routeCompleteCard
                                }
                            }
                            .overlay {
                                if let flash = completedFlash {
                                    completedCheck(flash.clientName)
                                        .transition(reduceMotion ? .opacity
                                                    : .scale(scale: 0.85).combined(with: .opacity))
                                }
                            }
                            .animation(reduceMotion ? .easeInOut(duration: 0.2) : .spring(duration: 0.3),
                                       value: completedFlash)
                            if !upcomingStops.isEmpty {
                                upcomingStopsSection
                            }
                        }
                        .padding(.horizontal, PlowRLayout.space4)
                        .padding(.bottom, PlowRLayout.space6)
                    }
                }
                // The Undo bar over the bottom of the scrolling content, in its
                // inset (content can still scroll clear of it): the scroll
                // area keeps its size, so the pinned buttons below never move
                // when the bar shows or goes. They used to sit above it, and
                // Done and Undo swapped places under a gloved finger.
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if let offer = shownUndo { undoBar(offer) }
                }
                .animation(.easeInOut(duration: 0.2), value: shownUndo)
                // The main action, pinned to the bottom: always on screen,
                // whatever the map, notes or text size.
                if let stop = currentStop { pinnedActions(stop) }
            }
            // Shown for as long as the store allows an undo (its window, the
            // same with VoiceOver), from this screen's Complete, the notify
            // sheet, Siri or Control Center. The task ends with the offer or
            // the screen: no timer is left.
            .task(id: store.undoOffer) {
                guard let offer = store.undoOffer else {
                    shownUndo = nil
                    return
                }
                let wait = offer.expiresAt.timeIntervalSinceNow
                guard wait > 0 else {
                    shownUndo = nil
                    return
                }
                if shownUndo != offer {
                    AccessibilityNotification.Announcement("Completed \(offer.clientName). Undo available.").post()
                }
                shownUndo = offer
                do { try await Task.sleep(for: .seconds(wait)) } catch { return }
                if shownUndo == offer { shownUndo = nil }
                // A Below Trigger check the completion contradicted goes now.
                store.undoWindowEnded()
            }
            // On this screen's content only: a tint here reached the sheets
            // it opens, which aren't in the new design yet.
            .tint(PlowRColor.brand)
            .background(PlowRColor.ground)
            .navigationTitle(route.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                // Red on purpose (a system status colour): in the
                // confirmation slot iOS 26 draws a tinted go-ahead button.
                ToolbarItem(placement: .topBarTrailing) {
                    Button("End Route", role: .destructive) { showingRouteRecap = true }
                        .foregroundStyle(.red)
                }
            }
        }
        .onAppear {
            // The screen stays on while a route is up: a crew glancing at the
            // next stop shouldn't have to unlock the phone in gloves. iOS
            // ignores this while the app isn't in front; Lock still locks.
            UIApplication.shared.isIdleTimerDisabled = true
            beginTracking()
            // Built with the app in the background (a location relaunch), it
            // hasn't been seen: that waits for the app to come to the front.
            if scenePhase == .active { store.markCurrentStopSeen() }
            openRequestedText()
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            // Stops GPS for this screen only. The route itself carries on: only
            // End Route (store.end()) finishes it.
            locationManager.stopTracking()
            // Said about this route: not for the next one.
            RouteSessionManager.shared.completeStopMessage = nil
            RouteSessionManager.shared.textRequest = nil
        }
        // Again when the first fix arrives: the screen opens before it does.
        .task(id: "\(currentStopIndex)-\(locationManager.currentLocation != nil)") {
            etaMinutes = nil
            etaAskedAt = nil
            etaAskedFrom = nil
            if let stop = currentStop {
                etaAskedAt = .now
                etaAskedFrom = locationManager.currentLocation
                etaMinutes = await locationManager.calculateETA(to: stop)
            }
        }
        .onChange(of: locationManager.currentLocation) { _, loc in
            guard let loc else { return }
            refreshETAIfDue(from: loc)
            // GPS weather wins over the stops' (location switched back on),
            // and follows the phone once it's far from the place it's for.
            if RouteWeatherSpot.gpsReplaces(weatherPlace, fromStops: weatherFromStops, fix: loc.coordinate),
               WeatherRules.mayAskAgain(lastAsked: gpsWeatherAskedAt, now: Date()) {
                let place = WeatherPlace(loc.coordinate)
                gpsWeatherAskedAt = Date()
                Task {
                    let report = await WeatherStore.shared.weather(for: place)
                    // A place already shown is replaced only by one with weather.
                    if weatherPlace == nil || (report != nil
                        && RouteWeatherSpot.gpsReplaces(weatherPlace, fromStops: weatherFromStops, fix: loc.coordinate)) {
                        weatherPlace = place
                        weatherFromStops = false
                    }
                }
            }
            if followDriver { recenterMap() }
        }
        .onChange(of: currentStopIndex) { _, _ in
            if followDriver { recenterMap() }
        }
        // No GPS to fetch weather for (a Mac, location off): the stops' own.
        // Keyed by stop only to retry a fetch that failed.
        .task(id: currentStop?.id) { await fetchWeatherWithoutGPS() }
        // Leaving the stop's area only offers the text, once the phone has
        // stayed out (ExitPrompt); it never completes the stop. A newer exit
        // restarts the wait.
        .task(id: SiteMonitor.shared.lastExit) { await offerTextAfterExit() }
        // The copper button's record and invoice checks read the database:
        // worked out again after it changes (here or synced), not on every redraw.
        // Combine's `receive(on: DispatchQueue.main)` only queues the bump for
        // later, so whoever posted (a save on any thread, CloudKit's import)
        // never waits for this screen. It must not become
        // `NotificationCenter.addObserver(forName:object:queue: .main)`: that
        // makes a poster off the main thread wait for the main queue, which
        // deadlocked when the main thread was itself waiting on that poster
        // (fixed in #194; MainActorNotice is the other safe form).
        .onReceive(NotificationCenter.default.publisher(for: ModelContext.didSave)
            .merge(with: NotificationCenter.default.publisher(for: .NSPersistentStoreRemoteChange))
            .receive(on: DispatchQueue.main)) { _ in dataVersion &+= 1 }
        // Siri's "Notify next client", once nothing else is up.
        .onChange(of: RouteSessionManager.shared.textRequest) { _, _ in openRequestedText() }
        .onChange(of: isPresentingSomething) { _, _ in openRequestedText() }
        .onChange(of: store.isLongRunQuestionOpen) { _, _ in openRequestedText() }
        // Each sheet, dialog and alert on this screen is in isPresentingSomething.
        .sheet(item: $textOnlyStop) { stop in
            // A text only: Send, No Text and Cancel complete nothing.
            NotifyPromptView(stop: stop, locationManager: locationManager, onAdvance: {},
                             promptTitle: "Text Current Stop?")
        }
        .sheet(isPresented: $showingFirstStopPrompt) {
            if let first = sortedStops.first {
                NotifyPromptView(
                    stop: first,
                    locationManager: locationManager,
                    onAdvance: {},
                    promptTitle: "Notify First Client?"
                )
            }
        }
        .sheet(isPresented: $showingNotifyPrompt, onDismiss: {
            // Sent, skipped or cancelled: nothing is left for a later sheet.
            promptCompletion = promptCompletion.cancelled()
            promptUndo = nil
            if routeChangedAfterSheet {
                routeChangedAfterSheet = false
                showingRouteChangedAlert = true
            } else if notRecordedNote != nil {
                showingNotRecordedAlert = true
            }
        }) {
            if let next = promptNextStop {
                // The exit offer says what Send or Skip completes and records
                // (promptCompletion.notice); from a button, nothing more.
                NotifyPromptView(stop: next, locationManager: locationManager, onAdvance: {
                    advance(promptCompletion)
                }, skipLabel: promptCompletion.skipLabel, completionNotice: promptCompletion.notice,
                completedUndo: promptUndo.map { offer in
                    // The same Undo as the bar's; the sheet closes without texting.
                    NotifyPromptView.CompletedUndo(clientName: offer.clientName, expiresAt: offer.expiresAt) {
                        undo(offer)
                    }
                })
            }
        }
        .background(
            Color.clear
                .sheet(item: $recorderStop) { stop in
                    StopServiceRecorderView(
                        stop: stop,
                        client: client(for: stop),
                        operatorID: route.operatorID,
                        runID: store.runID,
                        stopStartedAt: stop.id == store.currentStopID ? store.stopStartedAt : store.runStartedAt,
                        runDay: store.runDay
                    )
                }
        )
        // The card's Camera: CameraPicker only (the camera guard). The photo
        // is saved at once on the stop's record (StopRecordingSave.savePhoto).
        .sheet(item: $cameraStop, onDismiss: cameraClosed) { stop in
            CameraPicker { image, metadata in
                savePhoto(PhotoCapture.fromCamera(image, metadata: metadata), at: stop)
            }
        }
        .saveFailureAlert($shownCameraNotSaved)
        .sheet(isPresented: $showingMassMessage) {
            // Everyone still ahead: the current stop and those after it, not
            // the clients already done (ActiveRouteStore.stopsAhead).
            MassMessageView(stops: store.stopsAhead, allClients: allClients)
        }
        .proGateSheet($gate)
        .sheet(item: $belowTriggerStop, onDismiss: belowTriggerDismissed) { stop in
            // A check already kept here this run (saved while the long-run
            // question was open) is shown to edit; saving updates it.
            let kept = TriggerChecks.existingCheckAtStop(stop.id, run: store.runID, in: modelContext)
            BelowTriggerSheet(clientName: stop.clientName, triggerLabel: belowTrigger(for: stop)?.label ?? "",
                              keptNote: kept?.note ?? "",
                              keptPhotoCount: kept.map { TriggerChecks.photos(of: $0, in: modelContext).count } ?? 0,
                              save: { passBelowTrigger(stop, note: $0, photos: $1) })
        }
        .sheet(item: $cantServiceStop, onDismiss: cantServiceDismissed) { stop in
            CantServiceSheet(clientName: stop.clientName,
                             draft: cantServiceDraft?.stopID == stop.id ? cantServiceDraft : nil,
                             save: { skip(stop, preset: $0, note: $1) })
        }
        .alert("Route Changed", isPresented: $showingBelowTriggerChangedAlert) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("This route was changed on another device, so it didn't move on. The below-trigger check was kept. Check the current stop.")
        }
        .sheet(isPresented: $showingRouteRecap) {
            RouteRecapView(
                route: route,
                stops: sortedStops,
                allClients: allClients,
                onEndRoute: { store.end() },
                runID: store.runID,
                runStartedAt: store.runStartedAt,
                runDay: store.runDay,
                notDone: store.stopsAhead.map(\.clientName)
            )
        }
    }

    // MARK: - Progress Header

    /// Where the route stands: a segment per stop (done, current, ahead),
    /// or a bar on a long route, where segments would be slivers.
    private var progressHeader: some View {
        VStack(alignment: .leading, spacing: PlowRLayout.space2) {
            // Large text: "N done" goes under "Stop N of M", not beside it.
            let headerLayout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
                : AnyLayout(HStackLayout(alignment: .firstTextBaseline))
            headerLayout {
                Text("Stop \(min(currentStopIndex + 1, sortedStops.count)) of \(sortedStops.count)")
                    .font(PlowRFont.number)
                    .monospacedDigit()
                if !typeSize.isAccessibilitySize { Spacer() }
                Text("\(min(currentStopIndex, sortedStops.count)) done")
                    .font(.subheadline)
                    .monospacedDigit()
                    .foregroundStyle(PlowRColor.inkSecondary)
            }
            .foregroundStyle(PlowRColor.ink)
            if sortedStops.count <= 24 {
                HStack(spacing: PlowRLayout.space1) {
                    ForEach(sortedStops.indices, id: \.self) { index in
                        Capsule()
                            .fill(index < currentStopIndex ? PlowRColor.Status.done.fill
                                  : index == currentStopIndex ? PlowRColor.action : PlowRColor.line)
                            .frame(height: 6)
                    }
                }
                .accessibilityHidden(true)
            } else {
                ProgressView(value: Double(currentStopIndex), total: Double(max(sortedStops.count, 1)))
                    .tint(PlowRColor.Status.done.fill)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, PlowRLayout.space4)
        .padding(.vertical, PlowRLayout.space3)
        .accessibilityElement(children: .combine)
    }

    // MARK: - Route Map

    private var routeMap: some View {
        ZStack(alignment: .bottomTrailing) {
            Map(position: $mapCameraPosition) {
                // Custom prominent driver annotation
                if let loc = locationManager.currentLocation {
                    Annotation("", coordinate: loc.coordinate, anchor: .center) {
                        driverAnnotationView
                    }
                }

                // Current stop — red with house icon
                if let stop = currentStop, stop.hasPin {
                    Annotation("", coordinate: CLLocationCoordinate2D(latitude: stop.latitude, longitude: stop.longitude), anchor: .bottom) {
                        currentStopAnnotationView(name: stop.clientName)
                    }
                }

                // Upcoming stops — numbered orange pins
                ForEach(Array(upcomingStops.prefix(5).enumerated()), id: \.element.id) { idx, stop in
                    if stop.hasPin {
                        Annotation("", coordinate: CLLocationCoordinate2D(latitude: stop.latitude, longitude: stop.longitude), anchor: .bottom) {
                            upcomingStopAnnotationView(number: currentStopIndex + 2 + idx)
                        }
                    }
                }
            }
            .mapStyle(.standard(pointsOfInterest: .excludingAll))
            .frame(height: typeSize.isAccessibilitySize ? 150 : 240)   // large text: the stop card starts higher
            .clipShape(RoundedRectangle(cornerRadius: PlowRLayout.cornerLarge, style: .continuous))
            // Frame the driver and the stop from the start: MapKit's
            // automatic framing put the stop's pin on the top edge.
            .onAppear { recenterMap() }
            // Only a finger on the map stops following the driver. Telling
            // the app's camera moves apart by their camera changes failed:
            // MapKit can report more than one for a move, and the screen took
            // the extra one for a pan, showing Re-center before anyone had
            // touched the map.
            .simultaneousGesture(DragGesture(minimumDistance: 8).onChanged { _ in followDriver = false })
            .simultaneousGesture(MagnifyGesture().onChanged { _ in followDriver = false })
            .simultaneousGesture(RotateGesture().onChanged { _ in followDriver = false })
            .simultaneousGesture(SpatialTapGesture(count: 2).onEnded { _ in followDriver = false })

            // Re-center button appears when user has panned away
            if !followDriver {
                Button {
                    followDriver = true
                    recenterMap()
                } label: {
                    Label("Re-center", systemImage: "location.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(PlowRColor.brand)
                        .padding(.horizontal, PlowRLayout.space3)
                        .frame(minHeight: PlowRLayout.minTapTarget)
                        .background(PlowRColor.surface, in: Capsule())
                        .overlay(Capsule().strokeBorder(PlowRColor.line))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .padding(PlowRLayout.space2)
            }
        }
    }

    // The driver: the brand. The pins use the same colors as
    // the rest of the route: copper for where you're going now, outlined
    // brand for what's ahead (RouteDetailView's pins follow in its own PR).
    private var driverAnnotationView: some View {
        ZStack {
            Circle()
                .fill(PlowRColor.brand.opacity(0.18))
                .frame(width: 56, height: 56)
            Circle()
                .fill(PlowRColor.brand)
                .frame(width: 38, height: 38)
                .overlay(Circle().stroke(PlowRColor.surface, lineWidth: 3))
            Image(systemName: "truck.box.fill")
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(PlowRColor.onBrand)
        }
        .accessibilityLabel("You")
    }

    private func currentStopAnnotationView(name: String) -> some View {
        VStack(spacing: PlowRLayout.space1) {
            ZStack {
                Circle()
                    .fill(PlowRColor.action)
                    .frame(width: 38, height: 38)
                    .overlay(Circle().stroke(PlowRColor.surface, lineWidth: 3))
                Image(systemName: PlowRSymbol.home.name)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(PlowRColor.onAction)
            }
            Text(name)
                .font(.caption2.weight(.bold))
                .foregroundStyle(PlowRColor.onAction)
                .lineLimit(1)
                .padding(.horizontal, PlowRLayout.space2)
                .padding(.vertical, PlowRLayout.space1)
                .background(PlowRColor.action, in: Capsule())
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Current stop, \(name)")
    }

    private func upcomingStopAnnotationView(number: Int) -> some View {
        Text("\(number)")
            .font(PlowRFont.label)
            .monospacedDigit()
            .foregroundStyle(PlowRColor.brand)
            .frame(width: 28, height: 28)
            .background(PlowRColor.surface, in: Circle())
            .overlay(Circle().stroke(PlowRColor.brand, lineWidth: 2.5))
            .accessibilityLabel("Stop \(number)")
    }

    // MARK: - Map Camera Logic

    private func recenterMap() {
        mapCameraPosition = computedMapCamera
    }

    private var computedMapCamera: MapCameraPosition {
        let userLoc = locationManager.currentLocation

        // If stop has no geocoded coordinates, center on driver instead
        guard let stop = currentStop, stop.hasPin else {
            if let loc = userLoc {
                return .camera(MapCamera(centerCoordinate: loc.coordinate, distance: 1000))
            }
            return .userLocation(fallback: .automatic)
        }

        if let userLoc {
            return .region(RouteMapFraming.region(
                driver: userLoc.coordinate,
                stop: CLLocationCoordinate2D(latitude: stop.latitude, longitude: stop.longitude)))
        }
        return .camera(MapCamera(
            centerCoordinate: CLLocationCoordinate2D(latitude: stop.latitude, longitude: stop.longitude),
            distance: 600
        ))
    }

    // MARK: - Weather Strip

    @ViewBuilder
    private var weatherStrip: some View {
        let status = WeatherStore.shared.status(for: weatherPlace)
        if case let .shown(report, _, _) = status {
            let w = report.current
            // A card like the stop's, the weather's colour on its icon only:
            // white text on the old coloured strip was faint in dark mode,
            // where the system grey turns light.
            HStack(spacing: PlowRLayout.space2) {
                Image(systemName: w.symbolName)
                    .foregroundStyle(WeatherKind(w.description).iconColor)
                Text("\(Int(w.temperatureF))°F")
                    .font(PlowRFont.number)
                Text("·")
                    .foregroundStyle(PlowRColor.inkSecondary)
                Text(w.description)
                Spacer()
                Text("\(Int(w.windSpeedMph)) mph \(w.windDirectionLabel)")
                    .foregroundStyle(PlowRColor.inkSecondary)
                Image(systemName: "chevron.right")
                    .font(.caption2)
                    .foregroundStyle(PlowRColor.inkSecondary)
            }
            .font(.subheadline)
            .foregroundStyle(PlowRColor.ink)
            .padding(.horizontal, PlowRLayout.space4)
            .padding(.vertical, PlowRLayout.space3)
            .background(PlowRColor.surface,
                        in: RoundedRectangle(cornerRadius: PlowRLayout.cornerMedium, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: PlowRLayout.cornerMedium, style: .continuous)
                    .strokeBorder(PlowRColor.line)
            )
            .onTapGesture { WeatherLink.open() }
            HStack(alignment: .center) {
                weatherFreshness(status)
                Spacer()
                // WeatherKit's attribution goes wherever its weather shows.
                WeatherAttribution()
            }
        } else if status == .unavailable {
            weatherFreshness(status)
        }
    }

    /// When the strip's weather is from, or that it couldn't update.
    @ViewBuilder
    private func weatherFreshness(_ status: WeatherStatus?) -> some View {
        WeatherFreshnessLine(status: status, text: WeatherStore.shared.freshnessText(for: weatherPlace)) {
            guard let weatherPlace else { return }
            Task { await WeatherStore.shared.refresh(weatherPlace, force: true) }
        }
    }

    // MARK: - Stop Cards

    private func currentStopCard(_ stop: RouteStop) -> some View {
        VStack(alignment: .leading, spacing: PlowRLayout.space4) {
            // Who and where, with the time to get there as big as the name.
            // Large text: the minutes away go under the name, not beside it.
            let whoLayout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: PlowRLayout.space3))
                : AnyLayout(HStackLayout(alignment: .top, spacing: PlowRLayout.space3))
            whoLayout {
                VStack(alignment: .leading, spacing: PlowRLayout.space1) {
                    Text("NOW · STOP \(currentStopIndex + 1)")
                        .font(PlowRFont.label)
                        .tracking(0.6)
                        .foregroundStyle(PlowRColor.actionText)
                        .padding(.horizontal, PlowRLayout.space2)
                        .padding(.vertical, PlowRLayout.space1)
                        .background(PlowRColor.actionSoft, in: RoundedRectangle(cornerRadius: PlowRLayout.cornerSmall, style: .continuous))
                    Text(stop.clientName)
                        .font(PlowRFont.stopName)
                        .foregroundStyle(PlowRColor.ink)
                        .fixedSize(horizontal: false, vertical: true)
                        // While the Undo bar shows, VoiceOver can undo from
                        // the stop's name too, without finding the bar.
                        .accessibilityActions {
                            if let offer = shownUndo {
                                Button("Undo completing \(offer.clientName)") { undo(offer) }
                            }
                        }
                    if !stop.clientAddress.isEmpty {
                        Text(stop.clientAddress)
                            .font(.body)
                            .foregroundStyle(PlowRColor.inkSecondary)
                    }
                    if !stop.clientPhone.isEmpty {
                        Text(stop.clientPhone)
                            .font(.subheadline)
                            .foregroundStyle(PlowRColor.inkSecondary)
                            .wholeValue()
                    }
                }
                if !typeSize.isAccessibilitySize { Spacer(minLength: 0) }
                if let eta = etaMinutes {
                    VStack(alignment: typeSize.trailingColumnAlignment, spacing: 0) {
                        Text("\(eta)")
                            .font(PlowRFont.bigNumber)
                            .monospacedDigit()
                            .foregroundStyle(PlowRColor.ink)
                        Text("min away")
                            .font(.footnote)
                            .foregroundStyle(PlowRColor.inkSecondary)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("\(eta) minutes away")
                }
            }

            // What this stop is expected to need, and its target time, as set
            // on the stop's page before the route.
            let expected = expectedServiceNames(for: stop)
            let target = RouteFacts.targetMinutes(of: stop, client: client(for: stop))
            if !expected.isEmpty || target > 0 {
                VStack(alignment: .leading, spacing: PlowRLayout.space2) {
                    if !expected.isEmpty {
                        Label(OneTapServices.englishList(expected), systemImage: PlowRSymbol.services.name)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(PlowRColor.ink)
                    }
                    if target > 0 {
                        Label("Target \(RouteFacts.duration(target))", systemImage: "timer")
                            .font(.subheadline)
                            .foregroundStyle(PlowRColor.inkSecondary)
                    }
                }
            }

            // Getting there, the record of the work and a photo: right under
            // who and where, before the notes. Side by side, in equal parts,
            // while the widest label fits on one line in its share; stacked,
            // full width, when it doesn't (a narrow phone, large text), so a
            // label never wraps inside its button.
            ViewThatFits(in: .horizontal) {
                EqualWidthRow(spacing: PlowRLayout.space2) { stopActionButtons(stop) }
                VStack(spacing: PlowRLayout.space2) { stopActionButtons(stop) }
            }

            // The first route only, inline under the button it's about.
            if !stop.isCustomStop {
                TipView(recordServicesTip)
            }

            // The place's Route Notes (they follow the client's page) and, when
            // it says something else, this stop's own note: each labelled.
            let ownNotes = stop.shownOwnNotes.trimmingCharacters(in: .whitespacesAndNewlines)
            let placeNotes = stop.placeNotes.trimmingCharacters(in: .whitespacesAndNewlines)
            if !placeNotes.isEmpty || !ownNotes.isEmpty || !stop.equipmentNotes.isEmpty {
                VStack(alignment: .leading, spacing: PlowRLayout.space2) {
                    if !placeNotes.isEmpty {
                        StopCardNote(title: "Route Notes", text: placeNotes, symbol: .routeNotes)
                    }
                    if !ownNotes.isEmpty {
                        StopCardNote(title: "This Stop Only", text: ownNotes, symbol: .stopNote)
                    }
                    if !stop.equipmentNotes.isEmpty {
                        Label(stop.equipmentNotes, systemImage: "wrench.and.screwdriver")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(PlowRColor.Status.owed.text)
                    }
                }
                .padding(PlowRLayout.space3)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(PlowRColor.raised, in: RoundedRectangle(cornerRadius: PlowRLayout.cornerMedium, style: .continuous))
            }

            // Instead of completing it: a contract with a snow trigger in force today, where less may have
            // fallen here than the forecast said.
            if belowTrigger(for: stop) != nil {
                Button {
                    $gate.unless(ProGate.proFeature("Marking below trigger", access)) { belowTriggerStop = stop }
                } label: {
                    Label("Below Trigger", systemImage: "arrow.down.circle")
                }
                .buttonStyle(.plowRSecondary)
            }

            // Couldn't do it at all (a vehicle in the way, a locked gate): moves on
            // with nothing recorded. Not beside work already recorded here.
            if !isWorkRecorded(at: stop) {
                Button { cantServiceStop = stop } label: {
                    Label("Can't Service", systemImage: PlowRSymbol.cantService.name)
                }
                .buttonStyle(.plowRSecondary)
                .accessibilityHint("Moves on without recording a visit, time or services.")
            }

            // Calling the client (about a locked gate, say): only with a number
            // and a device that can place a call. Read only: it changes nothing
            // on the route and records nothing.
            if let callURL = MapLinks.callLink(stop.clientPhone), MapLinks.canCall(phone: stop.clientPhone) {
                Button { openURL(callURL) } label: {
                    Label("Call", systemImage: PlowRSymbol.call.name)
                }
                .buttonStyle(.plowRSecondary)
                .accessibilityLabel("Call \(stop.clientName)")
            }
        }
        .padding(PlowRLayout.space4)
        .background(PlowRColor.surface, in: RoundedRectangle(cornerRadius: PlowRLayout.cornerLarge, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: PlowRLayout.cornerLarge, style: .continuous)
            .stroke(PlowRColor.line, lineWidth: 1))
    }

    /// The one main action, in copper, glove-sized, and Complete Without
    /// Services when "Done:" names services: pinned to the bottom, under
    /// the Undo bar (which sits over the scrolling content and never moves
    /// them), so it's always on screen whatever the map, the notes or the
    /// text size (2.0). The card keeps who and where.
    private func pinnedActions(_ stop: RouteStop) -> some View {
        let main = mainButton(for: stop)
        return VStack(spacing: PlowRLayout.space2) {
            // "Done:" records the services it names; this completes as the
            // ordinary button would, with nothing recorded (the work wasn't
            // the usual, or Record Services will say what it was). Above the
            // main button, so that one is at the bottom, in the same place on
            // every stop, with this shown or not.
            if main.offersCompletingWithout {
                Button { complete(stop, recording: []) } label: {
                    Label("Complete Without Services", systemImage: PlowRSymbol.complete.name)
                }
                .buttonStyle(.plowRSecondary)
                .disabled(completionLockedOut)
                .accessibilityHint(isLastStop ? "Completes the route without recording services."
                                   : "Completes the stop without recording services.")
            }

            Button { complete(stop, recording: main.recordedServiceIDs) } label: {
                mainButtonLabel(main)
            }
            .buttonStyle(.plowRAction)
            .disabled(completionLockedOut)
        }
        .padding(.horizontal, PlowRLayout.space4)
        .padding(.vertical, PlowRLayout.space3)
        .background(PlowRColor.ground)
        .overlay(alignment: .top) {
            Rectangle().fill(PlowRColor.line).frame(height: 1)
        }
        // Disabled for the lockout after the route moves on, then back.
        .task(id: store.completionLockout) {
            // Never more than the lockout's length, whatever the clock did.
            let wait = store.completionLockout.remaining(at: store.currentTime)
            guard wait > 0 else {
                completionLockedOut = false
                return
            }
            completionLockedOut = true
            do { try await Task.sleep(for: .seconds(wait)) } catch { return }
            completionLockedOut = false
        }
    }

    /// What VoiceOver adds to the main button: the text offered after
    /// completing, only when one will be (not the last stop, someone to text).
    private var textOfferHint: String {
        isLastStop || shouldSkipNextNotify ? "" : "Then offers a text to the next client."
    }

    /// The copper button's label. "Done:" shows every name that fits on one
    /// line, then fewer names and "+N more" (OneTapServices.doneTitles):
    /// never wrapped, so no name is split; at the largest sizes the last
    /// form shrinks to fit. VoiceOver reads every name.
    @ViewBuilder
    private func mainButtonLabel(_ main: OneTapServices.MainButton) -> some View {
        switch main {
        case .done(_, let names):
            let titles = OneTapServices.doneTitles(names)
            ViewThatFits(in: .horizontal) {
                ForEach(Array(titles.enumerated()), id: \.offset) { index, title in
                    Label(title, systemImage: PlowRSymbol.complete.name)
                        .lineLimit(1)
                        .minimumScaleFactor(index == titles.count - 1 ? 0.5 : 1)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(OneTapServices.doneAccessibilityLabel(names))
            .accessibilityHint(textOfferHint)
        case .completeRoute, .completeStop:
            Label(OneTapServices.ordinaryTitle(isLastStop: isLastStop), systemImage: PlowRSymbol.complete.name)
                .accessibilityHint(textOfferHint)
        }
    }

    /// The copper button and Complete Without Services complete the stop at
    /// once, with the services the button named (Joe, 2.0); the text to the
    /// next client is offered afterwards, completing nothing. `services`:
    /// what "Done:" named.
    /// What to do is DoneTap's (tested there): a second tap of a stop
    /// already done, or a tap inside the lockout, does nothing.
    private func complete(_ stop: RouteStop, recording services: [String]) {
        let then = DoneTap.run(stop.id, recording: services, in: store) { canText($0) }
        if then.successHaptic { hapticSuccess() }
        if then.opensRecap { showingRouteRecap = true }
        if then.showsRouteChanged { showingRouteChangedAlert = true }
        if then.showsNotSaved { sayNotSaved() }
        if then.showsCompletedCheck { completedHere(stop, headsUp: then.headsUp) }
    }

    /// Whether `stop`'s client can be sent the heads-up text: they haven't
    /// said no, have a number, and the device texts.
    private func canText(_ stop: RouteStop) -> Bool {
        MessageComposer.canSendText && client(for: stop)?.skipNotificationPrompt != true
            && !stop.clientPhone.isEmpty
    }

    /// After this screen completed `stop` and moved on: a brief "Completed
    /// <client>" over the card, then the heads-up text to the client now
    /// current, if `headsUp` offers one. It completes nothing
    /// (`offerHeadsUp`), and carries the Undo when `headsUp` says so.
    private func completedHere(_ stop: RouteStop, headsUp: DoneTap.HeadsUp) {
        let flash = CompletedFlash(clientName: stop.clientName)
        completedFlash = flash
        let passedID = stop.id
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(DoneTap.checkShownFor))
            if completedFlash == flash { completedFlash = nil }
            guard case .offer(let withUndo) = headsUp else { return }
            // Not over something opened meanwhile, or the long-run question.
            guard !isPresentingSomething, !store.isLongRunQuestionOpen else { return }
            _ = offerHeadsUp(after: passedID, playsHaptic: false, withUndo: withUndo)
        }
    }

    /// The check shown over the stop card for a moment after completing.
    private func completedCheck(_ clientName: String) -> some View {
        VStack(spacing: PlowRLayout.space2) {
            Image(systemName: PlowRSymbol.complete.name)
                .font(.system(size: 48))
                .foregroundStyle(PlowRColor.Status.done.fill)
            Text("Completed \(clientName)")
                .font(PlowRFont.title)
                .foregroundStyle(PlowRColor.ink)
                .multilineTextAlignment(.center)
        }
        .padding(PlowRLayout.space4)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(PlowRColor.surface, in: RoundedRectangle(cornerRadius: PlowRLayout.cornerLarge, style: .continuous))
        // VoiceOver hears the Undo bar's announcement instead.
        .accessibilityHidden(true)
    }

    /// "Completed <client> · Undo", for `ActiveRouteStore.undoWindow` after a
    /// stop is completed. Undo takes back that stop only; a text already
    /// sent to the next client stays sent, so the bar says nothing about it.
    /// The look is shared with the Undo toast elsewhere (UndoBar).
    private func undoBar(_ offer: ActiveRouteStore.UndoOffer) -> some View {
        UndoBar(title: "Completed \(offer.clientName)", systemImage: PlowRSymbol.complete.name,
                accessibilityLabel: "Undo completing \(offer.clientName)") {
            undo(offer)
        }
    }

    /// The Undo bar's button (or the stop card's VoiceOver action): the stop
    /// it named goes back to being current. Refused, the bar just closes,
    /// with a word for VoiceOver.
    /// A tap a moment after the completion (`CompletionLockout.undoHold`)
    /// is a bounce of the completing tap: ignored, and the bar stays.
    private func undo(_ offer: ActiveRouteStore.UndoOffer) {
        let result = store.undoLastCompletion(expecting: offer.stopID, guardingRepeat: true)
        if result == .tooSoon { return }
        shownUndo = nil
        let refusal: String
        switch result {
        case .tooSoon: return
        case .undone:
            haptic()
            return
        case .expired: refusal = "Too late to undo."
        case .recordChanged: refusal = "Can't undo: work was saved on that stop since."
        case .stopChanged, .nothingToUndo: refusal = "Can't undo: the route has moved on."
        }
        Haptics.warning()
        AccessibilityNotification.Announcement(refusal).post()
    }

    /// Navigate, Record Services and Camera, for the current stop card's row.
    @ViewBuilder
    private func stopActionButtons(_ stop: RouteStop) -> some View {
        Button { openNavigation(for: stop) } label: {
            Label("Navigate", systemImage: PlowRSymbol.navigate.name)
        }
        .buttonStyle(.plowRSecondary)
        .disabled(!stop.mapDestination.isReachable)
        // A long press asks for the map app again.
        .contextMenu {
            Button { openNavigation(for: stop, choosing: true) } label: {
                Label("Choose Map App…", systemImage: "map")
            }
        }
        if !stop.isCustomStop {
            // Keeps its name once work is recorded: it's still the
            // way back in to add a service or a photo.
            let recorded = stop.completedServiceIDs.count
            // The count sits in the icon's place, so the label stays
            // as short as it can.
            Button { recorderStop = stop } label: {
                Label {
                    Text("Record Services")
                } icon: {
                    if recorded == 0 {
                        Image(systemName: "doc.badge.plus")
                    } else {
                        Text("\(recorded)")
                            .font(PlowRFont.label)
                            .monospacedDigit()
                            .foregroundStyle(PlowRColor.onBrand)
                            .frame(minWidth: 20, minHeight: 20)
                            .background(PlowRColor.brand, in: Circle())
                    }
                }
            }
            .buttonStyle(.plowRSecondary)
            .accessibilityLabel("Record Services")
            .accessibilityValue(recorded == 0 ? "" : "\(recorded) recorded")
        }
        // One tap to an "after" photo on the stop's record, with a client
        // and a camera (CameraPicker.isAvailable) only.
        if client(for: stop) != nil, CameraPicker.isAvailable {
            let photos = photoCount(at: stop)
            Button { cameraStop = stop } label: {
                Label {
                    Text("Camera")
                } icon: {
                    if photos == 0 {
                        Image(systemName: "camera")
                    } else {
                        Text("\(photos)")
                            .font(PlowRFont.label)
                            .monospacedDigit()
                            .foregroundStyle(PlowRColor.onBrand)
                            .frame(minWidth: 20, minHeight: 20)
                            .background(PlowRColor.brand, in: Circle())
                    }
                }
            }
            .buttonStyle(.plowRSecondary)
            .accessibilityLabel("Camera")
            .accessibilityHint("Takes an after photo and saves it on this stop.")
            .accessibilityValue(photos == 0 ? "" : "\(photos) \(photos == 1 ? "photo" : "photos")")
        }
    }

    /// Once the camera has closed: an alert can't show over a sheet.
    private func cameraClosed() {
        shownCameraNotSaved = cameraNotSaved
        cameraNotSaved = nil
    }

    /// The photos on `stop`'s record this run.
    private func photoCount(at stop: RouteStop) -> Int {
        guard let client = client(for: stop), let run = store.runID else { return 0 }
        return StopRecordingSave.photoCount(for: stop, of: client, run: run, startedAt: recordingStart(of: stop),
                                            runDay: store.runDay, in: modelContext)
    }

    /// When `stop`'s work started, as Record Services is given it.
    private func recordingStart(of stop: RouteStop) -> Date {
        (stop.id == store.currentStopID ? store.stopStartedAt : store.runStartedAt) ?? .now
    }

    /// The card's Camera took a photo: saved at once, as Record Services'
    /// Save would save it with nothing else changed. A failure takes the
    /// photo back and says so once the camera has closed.
    private func savePhoto(_ photo: CapturedPhoto, at stop: RouteStop) {
        guard let client = client(for: stop), let run = store.runID else { return }
        let outcome = StopRecordingSave.savePhoto(photo, catalog: allServices, for: stop, of: client, run: run,
                                                  operatorID: route.operatorID, startedAt: recordingStart(of: stop),
                                                  runDay: store.runDay, in: modelContext)
        if let failure = outcome.failure {
            cameraNotSaved = failure
        } else if outcome.photosNotAdded > 0 {
            cameraNotSaved = SaveOrAlert.Failure(message: PhotoNotice.message(notAdded: outcome.photosNotAdded) + ".")
        } else {
            Haptics.success()
        }
    }

    private var routeCompleteCard: some View {
        VStack(spacing: PlowRLayout.space4) {
            Image(systemName: PlowRSymbol.complete.name)
                .font(.system(size: 56))
                .foregroundStyle(PlowRColor.Status.done.fill)
                .accessibilityHidden(true)
            Text("All stops complete")
                .font(PlowRFont.title)
                .foregroundStyle(PlowRColor.ink)
            Button { showingRouteRecap = true } label: {
                Text("Review & End Route")
            }
            .buttonStyle(.plowRAction)
        }
        .padding(PlowRLayout.space4)
        .frame(maxWidth: .infinity)
        .background(PlowRColor.surface, in: RoundedRectangle(cornerRadius: PlowRLayout.cornerLarge, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: PlowRLayout.cornerLarge, style: .continuous)
            .stroke(PlowRColor.line, lineWidth: 1))
    }

    private var upcomingStopsSection: some View {
        VStack(alignment: .leading, spacing: PlowRLayout.space2) {
            // Large text: the Message All pill goes under the label.
            let headerLayout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: PlowRLayout.space2))
                : AnyLayout(HStackLayout())
            headerLayout {
                Text("NEXT UP")
                    .font(PlowRFont.label)
                    .tracking(0.8)
                    .foregroundStyle(PlowRColor.inkSecondary)
                    .accessibilityAddTraits(.isHeader)
                if !typeSize.isAccessibilitySize { Spacer() }
                Button {
                    showingMassMessage = true
                } label: {
                    Label("Message All", systemImage: PlowRSymbol.text.name)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(PlowRColor.ink)
                        .padding(.horizontal, PlowRLayout.space3)
                        .frame(minHeight: PlowRLayout.minTapTarget)
                        .background(PlowRColor.raised, in: Capsule())
                        // Wraps at the space, never inside "Message".
                        .fixedSize(horizontal: false, vertical: true)
                }
                .buttonStyle(.plain)
            }
            ForEach(Array(upcomingStops.enumerated()), id: \.element.id) { index, stop in
                // Large text: the number and the navigate button on one line,
                // the name and address under them at the full width.
                let badge = StopNumberBadge(number: currentStopIndex + 2 + index)
                let details = VStack(alignment: .leading, spacing: 2) {
                    Text(stop.clientName)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(PlowRColor.ink)
                    if !stop.clientAddress.isEmpty {
                        Text(stop.clientAddress)
                            .font(.subheadline)
                            .foregroundStyle(PlowRColor.inkSecondary)
                    }
                }
                let navigate = Button { openNavigation(for: stop) } label: {
                    Image(systemName: PlowRSymbol.navigate.name)
                        .font(.title2)
                        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)   // the glyph stays inside its tap target
                        .foregroundStyle(PlowRColor.brand)
                        .frame(width: PlowRLayout.minTapTarget, height: PlowRLayout.minTapTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!stop.mapDestination.isReachable)
                .accessibilityLabel("Directions to \(stop.clientName)")
                Group {
                    if typeSize.isAccessibilitySize {
                        VStack(alignment: .leading, spacing: PlowRLayout.space1) {
                            HStack {
                                badge
                                Spacer(minLength: 0)
                                navigate
                            }
                            details
                        }
                    } else {
                        HStack(spacing: PlowRLayout.space3) {
                            badge
                            details
                            Spacer()
                            navigate
                        }
                    }
                }
                .padding(.vertical, PlowRLayout.space1)
                .padding(.leading, PlowRLayout.space3)
                .padding(.trailing, PlowRLayout.space1)
                .background(PlowRColor.surface, in: RoundedRectangle(cornerRadius: PlowRLayout.cornerMedium, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: PlowRLayout.cornerMedium, style: .continuous)
                    .stroke(PlowRColor.line, lineWidth: 1))
            }
        }
    }

    // MARK: - Navigation

    /// The weather at the stops, where there's no GPS fix to fetch it for.
    /// With GPS it comes with the first fix (onChange of currentLocation).
    /// The place is picked once per screen, like the GPS weather; at each
    /// stop the store fetches it again if its result is stale or failed.
    private func fetchWeatherWithoutGPS() async {
        if let weatherPlace {
            await WeatherStore.shared.refresh(weatherPlace)
            return
        }
        guard RouteWeatherSpot.usesStops(isMac: OnMac.isMac, status: locationManager.authorizationStatus),
              let spot = RouteWeatherSpot.coordinate(
                stops: store.sortedStops.map { (latitude: $0.latitude, longitude: $0.longitude) },
                currentIndex: currentStopIndex) else { return }
        let place = WeatherPlace(spot)
        await WeatherStore.shared.refresh(place)
        guard weatherPlace == nil else { return }
        weatherPlace = place
        weatherFromStops = true
    }

    /// Navigate (the card's and Next Up's): the remembered map app, or
    /// "Open in Maps" to pick one, which is then remembered
    /// (MapLinks.navigationChoice). `choosing`: the long press, asking again.
    private func openNavigation(for stop: RouteStop, choosing: Bool = false) {
        switch MapLinks.navigationChoice(offered: MapLinks.installedApps(for: stop.mapDestination),
                                         remembered: rememberedMapApp, choosing: choosing) {
        case .open(let app):
            MapLinks.open(app, to: stop.mapDestination)
        case .ask:
            navStop = stop
            showingNavPicker = true
        }
    }

    // MARK: - Haptics

    private func haptic(_ style: UIImpactFeedbackGenerator.FeedbackStyle = .medium) {
        Haptics.impact(style)
    }

    private func hapticSuccess() {
        Haptics.success()
    }

    // MARK: - Route Logic

    /// Starts GPS for the map and ETA (the job-site areas are SiteMonitor's).
    /// Runs every time the screen appears, including after a relaunch restores
    /// the route; only a freshly started route offers to notify its first client.
    private func beginTracking() {
        // A Mac isn't on the route (OnMac): no location asked for or followed.
        if !OnMac.isMac {
            switch locationManager.authorizationStatus {
            case .notDetermined:
                locationManager.requestPermission()
            case .authorizedAlways:
                if scenePhase != .background { locationManager.startTracking() }
            case .authorizedWhenInUse:
                if scenePhase != .background { locationManager.startTracking() }
                // Arrivals and departures need Always (RouteGPS.needsAlways):
                // iOS offers the change once; the screen says so after that.
                if scenePhase != .background { locationManager.requestAlways() }
            case .denied, .restricted:
                showingLocationDeniedAlert = true
            @unknown default:
                locationManager.requestPermission()
            }
        }
        guard store.isFirstStopPromptPending else { return }
        store.isFirstStopPromptPending = false
        hapticSuccess()
        // Prompt to notify the first client before driving to them
        if MessageComposer.canSendText,
           let firstStop = sortedStops.first,
           !firstStop.clientPhone.isEmpty,
           !(allClients.first { $0.id == firstStop.clientID }?.skipNotificationPrompt ?? false) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                showingFirstStopPrompt = true
            }
        }
    }

    /// After the phone left the current stop's area: the text to the next
    /// client, offered once it has stayed out (ExitPrompt). Opens the prompt
    /// and nothing else: leaving never completes a stop. Its Send or Skip
    /// completes the stop left, recording what that stop's copper button
    /// would, and the sheet says so (NotifyAdvance.Completion.exitOffer).
    private func offerTextAfterExit() async {
        guard let exit = SiteMonitor.shared.lastExit else { return }
        let wait = ExitPrompt.delay - Date().timeIntervalSince(exit.time)
        if wait > 0 {
            do { try await Task.sleep(for: .seconds(wait)) } catch { return }
        }
        // A next stop with no number can't be texted, as the first stop's prompt says.
        let canText = !shouldSkipNextNotify && !(nextStop?.clientPhone.isEmpty ?? true)
        // The stop left: shouldOffer checks it's the exit's stop.
        let left = currentStop
        guard ExitPrompt.shouldOffer(exitStopID: exit.stopID, exitedAt: exit.time,
                                     currentStopID: left?.id, site: store.site,
                                     hasNextStop: nextStop != nil, canText: canText,
                                     // The long-run question drops the offer, as another sheet does.
                                     isPresentingSomething: isPresentingSomething || store.isLongRunQuestionOpen,
                                     now: Date()),
              let left else { return }
        openNotifyPrompt(.exitOffer(leftStop: left.id, clientName: left.clientName,
                                    main: mainButton(for: left, memoized: false)))
    }

    /// "min away" again while the screen is in front, as the truck moves
    /// (ETARefresh: every 90 s at most, after 300 m). A failed estimate keeps
    /// the last number; one that arrives after the stop changed is dropped.
    private func refreshETAIfDue(from location: CLLocation) {
        guard let stop = currentStop,
              ETARefresh.isDue(lastAt: etaAskedAt, lastFrom: etaAskedFrom, now: .now, location: location,
                               isActive: scenePhase == .active) else { return }
        etaAskedAt = .now
        etaAskedFrom = location
        let stopID = stop.id
        Task {
            guard let minutes = await locationManager.calculateETA(to: stop), store.currentStopID == stopID
            else { return }
            etaMinutes = minutes
        }
    }

    /// Opens the text Siri asked for, when nothing else is up, if it's still
    /// wanted (NotifyNextAction.stopToOpen). Asked again while that text is
    /// already open, it's dropped rather than reopened after it's sent.
    private func openRequestedText() {
        guard let request = RouteSessionManager.shared.textRequest else { return }
        if request.stopID == textOnlyStop?.id {
            RouteSessionManager.shared.textRequest = nil
            return
        }
        guard !isPresentingSomething, !store.isLongRunQuestionOpen else { return }
        RouteSessionManager.shared.textRequest = nil
        textOnlyStop = NotifyNextAction.stopToOpen(request, in: store)
    }

    /// After Done, Below Trigger or Can't Service moved on: the client now
    /// current is offered the "on my way" text (unless they'd rather not be
    /// texted, have no number, or the device can't text). It names no stop
    /// to complete (`Completion.headsUp`), so its Send or No Text completes
    /// nothing, even if iCloud brings the passed stop back. After Done it
    /// carries that completion's Undo while its window is open. Returns
    /// whether it was offered.
    private func offerHeadsUp(after passedID: UUID, playsHaptic: Bool = true, withUndo: Bool = true) -> Bool {
        guard let next = currentStop, !showingNotifyPrompt, store.isBehindCurrentStop(passedID),
              canText(next) else { return false }
        promptCompletion = .headsUp
        promptNextStop = next
        promptUndo = withUndo ? store.undoOffer.flatMap { $0.stopID == passedID ? $0 : nil } : nil
        if playsHaptic { haptic(.light) }
        showingNotifyPrompt = true
        return true
    }

    /// Leaving a stop's geofence lands here (ExitPrompt).
    private func openNotifyPrompt(_ completion: NotifyAdvance.Completion) {
        guard let next = nextStop, !showingNotifyPrompt else { return }
        promptCompletion = completion
        promptNextStop = next
        promptUndo = nil
        haptic(.light)
        showingNotifyPrompt = true
    }

    /// Completes what `completion` names; the heads-up after Below Trigger
    /// completes nothing (NotifyAdvance). After the exit offer, says which
    /// of the services its sheet named weren't recorded, if any.
    private func advance(_ completion: NotifyAdvance.Completion) {
        let result = completion.runNotingUnrecorded(store: store)
        // Shown once the sheet has closed, like Route Changed (nil: nothing missing).
        notRecordedNote = OneTapServices.notRecordedNote(clientName: completion.clientName, names: result.notRecorded)
        if result.outcome == .stopChanged {
            if showingNotifyPrompt { routeChangedAfterSheet = true } else { showingRouteChangedAlert = true }
            return
        }
        // Not written down, so not done: said once the sheet has closed.
        if result.outcome == .notSaved {
            if showingNotifyPrompt { notRecordedNote = StopNotSaved.text } else { sayNotSaved() }
            return
        }
        // Nothing completed: the long-run question shows once the sheet closes.
        if result.outcome == .longRunQuestionOpen { return }
        didAdvance()
    }

    /// A stop that couldn't be written down (`RouteRecorder`): the route
    /// didn't move on.
    private func sayNotSaved() {
        notRecordedNote = StopNotSaved.text
        showingNotRecordedAlert = true
    }

    /// The contract trigger Below Trigger offers at `stop` today, unless
    /// Record Services already saved work there this run: that record (and
    /// any invoice) would stand beside a "not cleared" check.
    private func belowTrigger(for stop: RouteStop) -> StormWatch.Trigger? {
        stopChecks(for: stop).belowTrigger
    }

    /// Whether Record Services already saved work at `stop` this run (services
    /// on the stop, or its Service Log record): then neither Below Trigger nor
    /// Can't Service is offered (CantService.isWorkRecorded).
    private func isWorkRecorded(at stop: RouteStop) -> Bool {
        stopChecks(for: stop).isWorkRecorded
    }

    /// Both, kept until something they depend on changes (StopChecksMemo):
    /// a GPS fix redraws without reading the database.
    private func stopChecks(for stop: RouteStop) -> StopChecks.Answer {
        StopChecks.answer(for: stop, client: client(for: stop), store: store, contracts: allContracts,
                          services: allServices, in: modelContext, memo: stopChecksMemo, dataVersion: dataVersion)
    }

    /// Can't Service, saved: the store skips the stop the sheet opened for,
    /// if it's still the current one. A stop already behind (a double tap,
    /// Siri) changes nothing. What follows waits for the sheet to close.
    /// Refused while the long-run question is open, the reason and note are
    /// kept for the sheet to show again.
    private func skip(_ stop: RouteStop, preset: String, note: String) {
        guard !store.isBehindCurrentStop(stop.id) else { return }
        cantServicePassedID = stop.id
        let reason = CantService.reason(preset: preset, note: note)
        cantServiceResult = store.skipCurrentStop(expecting: stop.id, reason: reason)
        cantServiceDraft = cantServiceResult == .longRunQuestionOpen || cantServiceResult == .notRecorded
            ? CantService.Draft(stopID: stop.id, preset: preset, note: note) : nil
    }

    private func cantServiceDismissed() {
        let passed = cantServicePassedID
        defer {
            cantServiceResult = nil
            cantServicePassedID = nil
        }
        switch cantServiceResult {
        case .advanced:
            // As after Below Trigger: a heads-up that completes nothing.
            if let passed, offerHeadsUp(after: passed) { break }
            didAdvance()
        case .finishedLastStop:
            hapticSuccess()
            showingRouteRecap = true
        case .stopChanged: showingRouteChangedAlert = true
        // Nothing was skipped: the long-run question shows now the sheet has
        // closed. The reason is kept (cantServiceDraft) for the sheet reopened.
        case .notRecorded: sayNotSaved()
        case .noActiveRoute, .allStopsAlreadyDone, .longRunQuestionOpen, .tooSoon, nil: break
        }
    }

    /// Below Trigger, saved (TriggerChecks.passBelowTrigger). What follows
    /// waits for the sheet to close.
    /// Returns how many photos couldn't be stored, for the sheet to say.
    private func passBelowTrigger(_ stop: RouteStop, note: String, photos: [CapturedPhoto]) -> Int {
        guard let client = client(for: stop) else { return 0 }
        belowTriggerPassedID = stop.id
        var notAdded = 0
        belowTriggerOutcome = TriggerChecks.passBelowTrigger(stop, of: client, store: store, routeName: route.name,
                                                             operatorID: route.operatorID, note: note,
                                                             photos: photos, in: modelContext,
                                                             photosNotAdded: { notAdded = $0 })
        return notAdded
    }

    private func belowTriggerDismissed() {
        defer {
            belowTriggerOutcome = nil
            belowTriggerPassedID = nil
        }
        switch belowTriggerOutcome {
        case .movedOn:
            // The prompt's own advance plays the haptic; without it, play it here.
            if let passed = belowTriggerPassedID, offerHeadsUp(after: passed) { break }
            didAdvance()
        case .finishedRoute:
            hapticSuccess()
            showingRouteRecap = true
        case .routeChanged: showingBelowTriggerChangedAlert = true
        case .notSaved: sayNotSaved()
        // The check is kept but nothing moved on: the long-run question shows
        // now the sheet has closed. Below Trigger reopened after Continue
        // shows the check and updates it.
        case .alreadyPast, .longRunQuestionOpen, nil: break
        }
    }

    /// After this screen moved the store to the next stop. The new stop's
    /// geofence follows the store (`onChange(of: store.currentStopID)`), so it
    /// also moves when Siri or Control Center completes a stop.
    private func didAdvance() {
        haptic()
    }
}

/// The "Completed <client>" check shown over the stop card for a moment:
/// each completion its own, so an earlier one's timer can't hide a later's.
private struct CompletedFlash: Equatable {
    let id = UUID()
    let clientName: String
}

/// One of the stop card's labelled notes (Route Notes, This Stop Only): its
/// title above its text, read as one by VoiceOver.
private struct StopCardNote: View {
    let title: String
    let text: String
    let symbol: PlowRSymbol

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: PlowRLayout.space1) {
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(PlowRColor.inkSecondary)
                Text(text)
                    .font(.subheadline)
                    .foregroundStyle(PlowRColor.ink)
            }
        } icon: {
            Image(systemName: symbol.name)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Children side by side in equal widths. Its ideal width is the widest
/// child's ideal width times the count (plus spacing), not the sum, so
/// `ViewThatFits` takes it only when every child fits its share on one line.
private struct EqualWidthRow: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard !subviews.isEmpty else { return .zero }
        let gaps = spacing * CGFloat(subviews.count - 1)
        let ideal = subviews.map { $0.sizeThatFits(.unspecified) }
        let widest = ideal.map(\.width).max() ?? 0
        let width = proposal.width ?? widest * CGFloat(subviews.count) + gaps
        let share = (width - gaps) / CGFloat(subviews.count)
        let height = subviews.map { $0.sizeThatFits(ProposedViewSize(width: share, height: nil)).height }.max() ?? 0
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard !subviews.isEmpty else { return }
        let gaps = spacing * CGFloat(subviews.count - 1)
        let share = (bounds.width - gaps) / CGFloat(subviews.count)
        var x = bounds.minX
        for subview in subviews {
            subview.place(at: CGPoint(x: x, y: bounds.minY), anchor: .topLeading,
                          proposal: ProposedViewSize(width: share, height: bounds.height))
            x += share + spacing
        }
    }
}
