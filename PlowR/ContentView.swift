import SwiftData
import SwiftUI

struct ContentView: View {
    @Environment(AuthManager.self) private var authManager
    @Environment(CalendarSync.self) private var calendarSync
    @Environment(\.modelContext) private var modelContext
    @AppStorage(UserRole.key) private var userRole = ""
    @State private var selectedTab = 0
    @AppStorage(DeviceSync.removeKey) private var removalPending = false
    @State private var incomingLinks = IncomingLinks.shared
    @State private var leadWindow = LeadRequestWindow.shared
    @Environment(ActiveRouteStore.self) private var activeRoute
    /// A tapped notification or a visit link, kept until it can open.
    @State private var destinations = IncomingDestinations.shared
    /// Where a visit, or "no longer exists", shows: over any sheet open.
    @State private var destinationWindow = DestinationWindow.shared
    /// Delete Everything under way, or ended with something left: the tabs
    /// are covered (AccountErase).
    @State private var accountErase = AccountErase.shared
    /// A helper's crew (crew mode), and where a crew invite opens.
    @State private var helperSync = CrewHelperSync.shared
    @State private var joinWindow = CrewJoinWindow.shared
    /// The phone has been unlocked since it started: a crew file that still
    /// can't be read then isn't waiting on the lock (CrewModeGate).
    @State private var protectedDataAvailable = UIApplication.shared.isProtectedDataAvailable
    /// The sign-in alert was seen: the link waits quietly for the sign-in.
    @State private var signInAcknowledged = false
    /// The sign-in screen's way back to the crew was refused, and why.
    @State private var switchRefusal: CrewRoleSwitch.Outcome?
    @State private var alertGap = AlertGap()
    /// The root's alert on screen, as it was when it came up: OK is about it,
    /// whatever else there is to say by then.
    @State private var shownAlert: RootAlert?
    @Query private var profiles: [BusinessProfile]
    @Query private var clients: [Client]
    /// Setup finished on this device (FirstRun), re-read when it finishes.
    @State private var setupFinished = false
    /// The business whose tabs have shown this session: setup never takes
    /// over the app afterwards (say, when the last client is deleted).
    @State private var tabsShownFor: String?
    @State private var importWait = CloudImportWait()
    /// Setup's Restore from a Backup File is open: kept up until its result
    /// is read, though the records it adds end setup's need for itself.
    @State private var restoringFromSetup = false
    /// What setup had on screen when its restore was chosen (dropped).
    @State private var setupAnswers = FirstRun.Answers()

    /// A new business, with nothing yet: first-run setup (FirstRun).
    private var needsSetup: Bool {
        let id = authManager.userID
        guard tabsShownFor != id else { return false }
        return FirstRun.needsSetup(profiles: profiles, clients: clients, operatorID: id,
                                   completed: setupFinished || UserDefaults.standard.bool(forKey: FirstRun.completedKey(id)))
    }

    /// The root's alerts are on a view that stays: on the screens themselves,
    /// one up at launch closed as they changed under it, and counted as read.
    var body: some View {
        ZStack { screens }
            .alert(shownAlert?.title ?? "", isPresented: Binding(get: { shownAlert != nil }, set: { _ in }), presenting: shownAlert) { shown in
                // Only this says that it was read.
                Button("OK", role: .cancel) {
                    dismiss(shown)
                    shownAlert = nil
                    alertGap.begin()
                }
            } message: { shown in
                if let message = shown.message { Text(message) }
            }
            .onChange(of: alertToShow, initial: true) { _, alert in
                if let alert { shownAlert = alert }
            }
            .modifier(CrewUnsentQuestion(sync: helperSync, gap: alertGap, isBusy: rootAlert != nil || shownAlert != nil || joinWindow.isShowing
                                         || accountErase.coversApp || removalPending))
    }

    private var screens: some View {
        Group {
            if accountErase.coversApp {
                // In place of the tabs and any screen over them, so none
                // can read a record the erase has deleted (AccountErase).
                ErasingAccountView(erase: accountErase)
            } else if removalPending {
                // Remove from This Device finishes when PlowR next opens: the
                // database can't be removed while it's open.
                RemovedFromDeviceView()
            } else if UserRole.resolved(userRole) == UserRole.client {
                ClientHomeView()
            } else if crewGate == .crewMode {
                // A helper's phone on a business's crew: its own screens,
                // on the helper's store only.
                CrewModeView()
            } else if crewGate == .waiting {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(PlowRColor.ground)
            } else {
                if authManager.isSignedIn {
                    if restoringFromSetup {
                        NavigationStack {
                            RestoreBackupView(setup: .init(cancel: { restoringFromSetup = false }, done: {
                                FirstRun.leave(.restoredFromBackup(discarding: setupAnswers),
                                               operatorID: authManager.userID, in: modelContext)
                                setupFinished = true
                                restoringFromSetup = false
                            }))
                        }
                    } else if needsSetup {
                        if importWait.isReady {
                            SetupFlowView(onFinish: { setupFinished = true },
                                          onRestore: { answers in
                                              setupAnswers = answers
                                              restoringFromSetup = true
                                          })
                        } else {
                            LookingForBusinessView { importWait.finish() }
                                .task(id: authManager.userID) {
                                    await importWait.start(for: authManager.userID, syncOff: DeviceSync.isOff())
                                }
                        }
                    } else {
                        MainTabView(selectedTab: $selectedTab)
                            .onAppear { tabsShownFor = authManager.userID }
                    }
                } else if authManager.isChecking {
                    // The saved sign-in is still being checked: the sign-in
                    // screen flashed up for someone already signed in.
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(PlowRColor.ground)
                } else {
                    SignInView(backToCrew: wayBackToCrew, onBackToCrew: backToCrew)
                        .safeAreaInset(edge: .top) {
                            if !helperSync.unsent.isEmpty { CrewUnsentRows(sync: helperSync).padding(PlowRLayout.space4) }
                        }
                        #if DEBUG
                        // A helper's phone may never sign in: the stand-in
                        // Join is here too, with the crew switch on.
                        .safeAreaInset(edge: .bottom) {
                            if CrewFeature.isAvailable {
                                VStack(alignment: .leading, spacing: PlowRLayout.space2) { CrewHelperDebugRows() }
                                    .padding(PlowRLayout.space4)
                                    .background(PlowRColor.surface)
                            }
                        }
                        #endif
                }
            }
        }
        #if DEBUG
        // Screenshots from the command line (DemoLaunch): signed in, with a
        // sample business, on the tab asked for.
        .onAppear {
            DemoLaunch.prepare(auth: authManager, context: modelContext)
            if let tab = DemoLaunch.tab { selectedTab = tab }
        }
        #endif
        // No role screen (Client Mode is hidden): no role stored is a
        // business, saved so everything that reads the role agrees.
        .onChange(of: userRole, initial: true) { _, role in
            if role.isEmpty { userRole = UserRole.resolved(role) }
        }
        // Crew with no crew behind it (ended, crew sharing off, the files
        // gone): the business, written so every check for it agrees.
        .onChange(of: crewGate, initial: true) { _, gate in
            if let role = gate.roleToStore { userRole = role }
        }
        // A crew invite, or the "Update PlowR" alert, opens over whatever
        // is up once nothing is erasing the app.
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataDidBecomeAvailableNotification)) { _ in
            _ = helperSync.joinedZone()
            protectedDataAvailable = true
        }
        .onChange(of: helperSync.invite, initial: true) { showJoinWindow() }
        .onChange(of: joinWindow.queue) { showJoinWindow() }
        .onChange(of: accountErase.coversApp) { showJoinWindow() }
        .onChange(of: removalPending) { showJoinWindow() }
        // Only the signed-in business's visits go in the calendar.
        .onChange(of: authManager.userID, initial: true) { _, userID in
            calendarSync.operatorID = userID
            CrewSync.shared.operatorID = userID
            // Another business signed in (or the same after Delete Account &
            // Data): its own first run.
            setupFinished = false
            restoringFromSetup = false
            if tabsShownFor != userID { tabsShownFor = nil }
            importWait.reset(for: userID)
        }
        .onOpenURL { url in open(url) }
        // A web link (getplowr.app/lead/…) can arrive as a browsing activity.
        .onContinueUserActivity(NSUserActivityTypeBrowsingWeb) { activity in
            if let url = activity.webpageURL { open(url) }
        }
        // A request for the business signed in here, or a damaged link,
        // opens in a window of its own over whatever is on screen
        // (LeadRequestWindow); where no business can take it, an alert says so.
        .onChange(of: route, initial: true) { showLeadWindow() }
        // A tapped notification or visit link opens once it can: signed in,
        // with the tabs up and no route running (IncomingDestinations).
        .onChange(of: destinationKey, initial: true) { openDestination() }
        // A request that came in while another was open opens once it closes.
        .onChange(of: leadWindow.isShowing) { showLeadWindow() }
        .onChange(of: destinationWindow.isShowing) { showLeadWindow() }
        .onChange(of: accountErase.coversApp) { showLeadWindow() }
    }

    /// The sign-in screen's way back, while this phone is on a crew (or its
    /// crew file can't be read now): crew mode isn't a dead end, and neither
    /// is the sign-in screen for a helper with no business of their own.
    private var wayBackToCrew: String? {
        guard CrewFeature.isAvailable, helperSync.membership != nil || helperSync.membershipNotReadYet else { return nil }
        return CrewSettingsCopy.backToCrew(company: helperSync.membership?.companyName)
    }

    private func backToCrew() {
        // The crew file is read again: one that couldn't be read may be now.
        _ = helperSync.joinedZone()
        switch CrewRoleSwitch.toCrew(onCrew: helperSync.membership != nil, businessRouteRunning: activeRoute.isActive) {
        case .switched(let role): userRole = role
        case let refusal: switchRefusal = refusal
        }
    }

    /// A link that opened the app: the route in progress, a visit (kept
    /// until it can be opened), or Add to PlowR (kept until it can be acted on).
    private func open(_ url: URL) {
        switch PlowRLink(url) {
        case .activeRoute:
            selectedTab = 2
        case .visit(let id):
            destinations.receive(.visit(id))
        case nil:
            if RequestLink.isLeadLink(url) {
                incomingLinks.pending = url
                signInAcknowledged = false
            }
        }
    }

    /// Whether the stored role shows crew mode, or falls back (CrewModeGate).
    private var crewGate: CrewModeGate {
        let available = CrewFeature.isAvailable
        let onCrew: Bool? = helperSync.membership != nil ? true : helperSync.membershipNotReadYet ? nil : false
        return CrewModeGate.decide(role: userRole, crewAvailable: available, onCrew: onCrew,
                                   protectedDataAvailable: protectedDataAvailable)
    }

    /// The join screen (or the update alert), unless the app is being erased.
    private func showJoinWindow() {
        guard !accountErase.coversApp, !removalPending else { return }
        let activeRoute = activeRoute
        joinWindow.showIfDue(sync: helperSync, businessSignedIn: authManager.isSignedIn,
                             businessRouteRunning: { activeRoute.isActive },
                             setRole: { UserDefaults.standard.set($0, forKey: UserRole.key) })
    }

    /// The tabs are what's on screen (not setup, sign-in or another role).
    private var showsTabs: Bool {
        !accountErase.coversApp && !removalPending && userRole == UserRole.business && authManager.isSignedIn && !needsSetup
            && !restoringFromSetup
    }

    /// Everything a destination's decision depends on.
    private struct DestinationKey: Equatable {
        let pending: UUID?
        let role: String
        let isChecking: Bool
        let isSignedIn: Bool
        let removalPending: Bool
        let showsTabs: Bool
        let routeActive: Bool
        let windowShowing: Bool
    }

    private var destinationKey: DestinationKey {
        DestinationKey(pending: destinations.pending?.id, role: userRole, isChecking: authManager.isChecking,
                       isSignedIn: authManager.isSignedIn, removalPending: removalPending, showsTabs: showsTabs,
                       routeActive: activeRoute.isActive, windowShowing: windowShowing)
    }

    /// One of PlowR's own windows is up: a destination waits for it to close.
    private var windowShowing: Bool { destinationWindow.isShowing || leadWindow.isShowing }

    /// Opens the destination waiting, or says it's gone, once it can
    /// (IncomingDestinations.decide).
    private func openDestination() {
        guard let pending = destinations.pending else { return }
        let operatorID = authManager.userID
        let context = modelContext
        let decision = IncomingDestinations.decide(
            pending, now: .now, role: userRole, isChecking: authManager.isChecking,
            isSignedIn: authManager.isSignedIn, removalPending: removalPending, showsTabs: showsTabs,
            routeActive: activeRoute.isActive, windowShowing: windowShowing) { destination in
                switch destination {
                case .client(let id): IncomingDestinations.client(id, operatorID: operatorID, in: context) != nil
                case .visit(let id): IncomingDestinations.visit(id, operatorID: operatorID, in: context) != nil
                case .overdueInvoices, .home: true
                }
            }
        switch decision {
        case .wait:
            return
        case .drop:
            break
        case .missing(let missing):
            if missing == .client { selectedTab = 1 }
            destinationWindow.show(.missing(missing), container: context.container, authManager: authManager)
        case .open(.home):
            selectedTab = 0
        case .open(.overdueInvoices):
            selectedTab = 3
            destinations.showOverdue = true
        case .open(.client(let id)):
            selectedTab = 1
            destinations.clientToOpen = IncomingDestinations.client(id, operatorID: operatorID, in: context)
        case .open(.visit(let id)):
            if let visit = IncomingDestinations.visit(id, operatorID: operatorID, in: context) {
                destinationWindow.show(.visit(visit), container: context.container, authManager: authManager)
            }
        }
        destinations.pending = nil
    }

    /// The New Lead screen, or why a link can't be read, when one is due.
    private func showLeadWindow() {
        // One window at a time: a link that arrives while a visit is open waits for it.
        guard let route, route.opensWindow, !leadWindow.isShowing, !destinationWindow.isShowing,
              // Not into a store Delete Everything is emptying: it waits.
              !accountErase.coversApp else { return }
        leadWindow.show(route, container: modelContext.container, authManager: authManager)
    }

    private var route: IncomingLinks.Route? {
        incomingLinks.pending.flatMap {
            IncomingLinks.route(for: $0, role: UserRole.resolved(userRole), isChecking: authManager.isChecking,
                                isSignedIn: authManager.isSignedIn, removalPending: removalPending)
        }
    }

    /// What the root has to say, first first: a refused switch (just
    /// tapped), a crew that ended (kept in `ended.json` until seen; the join
    /// window says it itself when it is up), what the helper's delete left,
    /// what went with a run that ended by itself, then a request it can't open here.
    private enum RootAlert: Equatable {
        case refusal(CrewRoleSwitch.Outcome)
        case ending(CrewEnding)
        case notice(CrewHelperSync.Notice)
        case lost(CrewLostWork)
        case link(URL, title: String, message: String)

        var title: String {
            switch self {
            case .refusal(let outcome): CrewRoleSwitch.refusal(outcome) ?? ""
            case .ending(let ending): CrewEndingCopy.title(ending)
            case .notice(let notice): CrewNoticeCopy.title(notice)
            case .lost(let work): work.title
            case .link(_, let title, _): title
            }
        }

        var message: String? {
            switch self {
            case .refusal: nil
            case .ending(let ending): CrewEndingCopy.text(ending)
            case .notice(let notice): CrewNoticeCopy.text(notice)
            case .lost(let work): work.text
            case .link(_, _, let message): message
            }
        }
    }

    /// The next one, with none up.
    private var alertToShow: RootAlert? { shownAlert == nil && !alertGap.isOn ? rootAlert : nil }

    private var rootAlert: RootAlert? {
        if let switchRefusal { return .refusal(switchRefusal) }
        if !joinWindow.isShowing, let ending = helperSync.ending { return .ending(ending) }
        if let notice = helperSync.notice { return .notice(notice) }
        if !joinWindow.isShowing, let work = helperSync.outbox.lost.first { return .lost(work) }
        guard let link = incomingLinks.pending else { return nil }
        switch route {
        case .signIn where !signInAcknowledged:
            return .link(link, title: "Sign In to Add This Request",
                         message: "This request is for your business's PlowR. Sign in, and it opens.")
        case .notBusiness where UserRole.resolved(userRole) == UserRole.crew && authManager.isSignedIn:
            // Crew mode on a phone whose own business is signed in.
            return .link(link, title: CrewSettingsCopy.requestTitle, message: CrewSettingsCopy.requestText)
        case .notBusiness:
            return .link(link, title: "A Request for a Business",
                         message: "This link adds a service request to the PlowR of the business it was sent to. It can't be added on this device.")
        case .unavailable:
            return .link(link, title: "Can't Add Requests Right Now",
                         message: "PlowR's data is being removed from this device. Open PlowR again to finish, then tap the link again.")
        default:
            return nil
        }
    }

    /// OK on the root's alert: a crew message is seen (and not said again);
    /// the link goes, except one waiting for a sign-in, which opens once
    /// signed in.
    private func dismiss(_ alert: RootAlert) {
        switch alert {
        case .refusal: switchRefusal = nil
        case .ending(let ending): if helperSync.ending == ending { helperSync.dismissEnding() }
        case .notice(let notice): if helperSync.notice == notice { helperSync.dismissNotice() }
        case .lost(let work): helperSync.outbox.lostWasSaid(work)
        case .link(let link, _, _):
            // Not one tapped since.
            guard incomingLinks.pending == link else { return }
            switch route {
            case .signIn: signInAcknowledged = true
            case .notBusiness, .unavailable: incomingLinks.pending = nil
            default: break        // waiting on sign-in, or opening: the link stays
            }
        }
    }
}

/// After Remove from This Device, until PlowR is opened again.
struct RemovedFromDeviceView: View {
    var body: some View {
        ContentUnavailableView {
            Label("Removed from This Device", systemImage: "iphone.slash")
        } description: {
            if DeviceSync.removalFailedAtLaunch {
                Text("PlowR couldn't finish removing its data from this device when it opened. Close it and open it again to try once more; if this stays, restart your phone, or contact \(CheckPlowR.supportAddress).")
            } else {
                Text("To finish, close PlowR: swipe up from the bottom of the screen, then swipe PlowR away. When it opens again, its data is gone from this device. What had reached iCloud is still there and on your other devices, and iCloud sync stays off here until you turn it back on in Settings.")
            }
        }
    }
}

#Preview {
    ContentView()
        .environment(AuthManager())
        .environment(ActiveRouteStore.shared)
        .environment(UndoCenter.shared)
        .environment(CalendarSync.shared)
}
