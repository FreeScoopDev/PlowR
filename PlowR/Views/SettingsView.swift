import SwiftUI
import SwiftData
import TipKit
import UIKit
import UserNotifications

struct SettingsView: View {
    @AppStorage(UserRole.key) private var userRole = ""
    @Environment(AuthManager.self) private var authManager
    @Environment(CalendarSync.self) private var calendarSync
    @Environment(\.modelContext) private var modelContext
    @Environment(\.openURL) private var openURL
    @Environment(\.access) private var access
    @Environment(\.dismiss) private var dismiss
    @Environment(ActiveRouteStore.self) private var activeRoute
    /// A crew this phone helps on (crew sharing): the switch to its routes.
    private let helperSync = CrewHelperSync.shared
    @State private var crewSwitchRefusal: String?
    @State private var showingSignOutConfirmation = false
    @State private var gate: ProGate?
    @State private var showingPaywall = false
    @State private var showingManage = false
    @State private var restoreFailed = false
    /// Show Tips Again was tapped: they come back at the next launch.
    @State private var tipsComeBack = PlowRTips.isResetPending()
    /// Get Started was hidden with steps left: Show Get Started brings it back.
    @State private var offersGetStarted = false

    @State private var showingFindService = false
    /// The request screen at the end of Find Services requires this store.
    /// Client mode provides one; this entry point didn't, which crashed on Send.
    @State private var workOrderStore = ClientWorkOrderStore()
    @State private var sampleDataInserted = false
    @State private var schemaStatus: String?
    @State private var crewSyncOn = CrewFeature.isAvailable
    private let crew = CrewModel.shared
    /// iCloud sync on this device (DeviceSync): off only by Remove from This
    /// Device; turned back on here, from the next launch.
    @AppStorage(DeviceSync.offKey) private var syncOffHere = false
    private let iCloud = ICloudStatus.shared

    private var iCloudSymbol: String {
        switch iCloud.summary.kind {
        case .backedUp: return "icloud.fill"
        case .unknown: return "icloud"
        case .problem: return "icloud.slash"
        }
    }

    private var iCloudTint: Color {
        switch iCloud.summary.kind {
        case .backedUp: return PlowRColor.Status.done.text
        case .unknown: return PlowRColor.inkSecondary
        case .problem: return iCloud.blocked != nil ? PlowRColor.Status.overdue.text : PlowRColor.Status.owed.text
        }
    }

    @State private var tips = TipGroup(.ordered) { RequestLinkTip() }

    /// Signing out deletes only the sign-in (AuthManager.signOut): every
    /// record stays in the store, syncing as before, and shows again on
    /// signing back in with the same Apple ID, which takes a connection.
    static let signOutMessage = "You'll need a connection to sign back in with Apple. Your data stays on this device, and in iCloud if it's on, and comes back when you sign in with the same Apple ID."

    /// The crew's name while this phone is on one and crew sharing is
    /// available; nil otherwise ("" when its name isn't known yet).
    private var helperCrew: String? {
        CrewFeature.isAvailable ? helperSync.membership?.companyName : nil
    }

    var body: some View {
        ScrollViewReader { proxy in
        Form {
            ProSettingsSection(showingPaywall: $showingPaywall, showingManage: $showingManage,
                               restoreFailed: $restoreFailed)

            // The Request Link's tip, above the section it's in.
            if let tip = tips.currentTip {
                Section {
                    TipView(tip)
                }
                .listRowBackground(PlowRColor.surface)
            }

            Section(title: "Your Business") {
                NavigationLink(destination: BusinessProfileView()) {
                    Label("Business Profile", systemImage: "building.2")
                        .labelStyle(.settingsLink)
                }
                NavigationLink(destination: ServiceCatalogView()) {
                    Label("Service Catalog", systemImage: "list.bullet.clipboard")
                        .labelStyle(.settingsLink)
                }
                NavigationLink(destination: PaymentMethodsView()) {
                    Label("Payment Methods", systemImage: "creditcard")
                        .labelStyle(.settingsLink)
                }
                if let blocked = ProGate.proFeature("The Request Link", access) {
                    Button { gate = blocked } label: {
                        Label("Request Link", systemImage: "link")
                    }
                    .foregroundStyle(.primary)
                } else {
                    NavigationLink(destination: RequestLinkView()) {
                        Label("Request Link", systemImage: "link")
                            .labelStyle(.settingsLink)
                    }
                }
                // Crew sharing: in no release build yet (CrewFeature). On
                // Pro, or with sharing already set up (an owner whose plan
                // ended must still reach Remove and Stop Sharing), the
                // Crew screen; otherwise why it needs Pro.
                if crew.isAvailable {
                    if crew.opensCrewScreen(access: access) || CrewWork.hasAny(operatorID: authManager.userID, in: modelContext) {
                        NavigationLink(destination: CrewView()) {
                            Label("Crew", systemImage: "person.2")
                                .labelStyle(.settingsLink)
                        }
                    } else {
                        Button { gate = ProGate.inviteCrew(access) } label: {
                            Label("Crew", systemImage: "person.2")
                        }
                        .foregroundStyle(.primary)
                    }
                }
            }
            .listRowBackground(PlowRColor.surface)

            // Tools: bringing data in and out, the calendar, and iCloud. The
            // calendar and iCloud keep their own sections, for their notes.
            Section(title: "Tools") {
                // A Pro tool: without Pro, the row says why instead of opening.
                if let blocked = ProGate.proFeature("Import from Spreadsheet", access) {
                    Button { gate = blocked } label: {
                        Label("Import from Spreadsheet", systemImage: "square.and.arrow.down.on.square")
                    }
                    .foregroundStyle(.primary)
                } else {
                    NavigationLink(destination: ImportClientsView()) {
                        Label("Import from Spreadsheet", systemImage: "square.and.arrow.down.on.square")
                            .labelStyle(.settingsLink)
                    }
                }
                NavigationLink(destination: ExportDataView()) {
                    Label("Export Data", systemImage: "square.and.arrow.up.on.square")
                        .labelStyle(.settingsLink)
                }
                // A file PlowR can load back (BackupExport, BackupRestore).
                // Neither is gated: backing up is like exporting, and
                // restoring is free (Access applies to what comes back).
                NavigationLink(destination: BackupView()) {
                    Label("Back Up to a File", systemImage: "externaldrive.badge.plus")
                        .labelStyle(.settingsLink)
                }
                NavigationLink(destination: RestoreBackupView()) {
                    Label("Restore from a File", systemImage: "clock.arrow.circlepath")
                        .labelStyle(.settingsLink)
                }
            }
            .listRowBackground(PlowRColor.surface)

            Section {
                Toggle(isOn: Binding(get: { calendarSync.isEnabled || calendarSync.isAsking },
                                     set: { on in Task { await calendarSync.setEnabled(on) } })) {
                    Label("Add Visits to Calendar", systemImage: "calendar")
                }
            } header: {
                Text("Calendar")
                    .foregroundStyle(PlowRColor.inkSecondary)
            } footer: {
                if calendarSync.needsAccess {
                    // Only the note is styled: the button keeps its tint.
                    VStack(alignment: .leading, spacing: 6) {
                        SectionNote("PlowR needs full access to your calendars to keep its events in step with your visits.")
                        Button("Allow in Settings") {
                            if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                        }
                        .font(.caption.weight(.semibold))
                    }
                } else if let problem = calendarSync.problem {
                    Text(problem)
                        .foregroundStyle(PlowRColor.Status.overdue.text)
                } else {
                    SectionNote("Adds your visits from the last month and the next six months to a “PlowR” calendar, with a reminder an hour before, and keeps it up to date when visits are moved, skipped or deleted. The switch is for this device; in iCloud, the calendar shows on your other devices too.")
                }
            }
            .listRowBackground(PlowRColor.surface)

            Section {
                // It said "Backed Up" whatever iCloud's state (ICloudStatus).
                IconRow(alignment: .top, spacing: 12) {
                    Image(systemName: iCloudSymbol)
                        .font(.title2)
                        .foregroundStyle(iCloudTint)
                } content: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(iCloud.summary.title)
                            .font(.subheadline.weight(.semibold))
                        Text(iCloud.summary.message)
                            .font(.caption)
                            .foregroundStyle(PlowRColor.inkSecondary)
                    }
                }
                .padding(.vertical, 4)

                // What iCloud sync last reported on this device (SyncHealth).
                if PlowRApp.isCloudKitAvailable && !PlowRApp.isSyncTurnedOff {
                    LabeledContent("Last uploaded", value: SyncHealth.relative(iCloud.health.lastExport))
                    LabeledContent("Last received", value: SyncHealth.relative(iCloud.health.lastImport))
                    if let error = iCloud.health.lastError {
                        LabeledContent("Last problem") {
                            Text("\(error.error.line), \(SyncHealth.relative(error.at))")
                                .multilineTextAlignment(.trailing)
                        }
                    }
                }

                if PlowRApp.isSyncTurnedOff {
                    if syncOffHere {
                        Button("Turn iCloud Sync Back On") { DeviceSync.turnOn() }
                    } else {
                        Text("Close PlowR and open it again to sync. Your iCloud data comes back to this device, and anything added here while sync was off goes to iCloud.")
                            .font(.caption)
                            .foregroundStyle(PlowRColor.Status.owed.text)
                    }
                }

            } header: {
                Text("Data & Backup")
                    .foregroundStyle(PlowRColor.inkSecondary)
            } footer: {
                SectionNote("Your data syncs through your private iCloud to every device signed in to your Apple ID. To take PlowR's data off one device and leave the others alone, use Delete Account & Data → Remove from This Device: that also turns sync off on that device until you turn it back on here. Export Data (under Tools) keeps a copy as spreadsheets; Back Up to a File keeps one PlowR can load back.")
                    .font(.caption)
            }
            .listRowBackground(PlowRColor.surface)

            // The guide is the bundled HelpGuide.json, the same file the
            // website's help page is made from.
            Section {
                NavigationLink(destination: HelpGuideView()) {
                    Label("Help Guide", systemImage: PlowRSymbol.help.name)
                        .labelStyle(.settingsLink)
                }
                Link(destination: HelpGuide.shared.web) {
                    Label("Help on the Web", systemImage: "safari")
                }
                // What PlowR needs, each with its fix (never gated).
                NavigationLink(destination: CheckPlowRView()) {
                    Label("Check PlowR", systemImage: "checkmark.shield")
                        .labelStyle(.settingsLink)
                }
                Button {
                    if let url = URL(string: "mailto:\(CheckPlowR.supportAddress)?subject=PlowR%20Support") {
                        openURL(url)
                    }
                } label: {
                    Label("Contact Support", systemImage: "envelope")
                }
                SendDiagnosticsButton()
                Button {
                    PlowRTips.scheduleReset()
                    tipsComeBack = true
                } label: {
                    Label("Show Tips Again", systemImage: "lightbulb")
                }
                .disabled(tipsComeBack)
                // Only while a client tagged Sample exists (SampleData).
                ClearSampleDataButton()
                if offersGetStarted {
                    Button {
                        FirstRun.showChecklistAgain(operatorID: authManager.userID)
                        offersGetStarted = false
                    } label: {
                        Label("Show Get Started", systemImage: "checklist")
                    }
                }
            } header: {
                Text("Help")
                    .foregroundStyle(PlowRColor.inkSecondary)
            } footer: {
                if tipsComeBack {
                    SectionNote("Tips come back the next time you open PlowR.")
                }
            }
            .listRowBackground(PlowRColor.surface)

            if OnMac.isMac {
                Section {
                    ForEach(OnMac.limitations, id: \.self) { line in
                        Text(line).font(.subheadline)
                    }
                } header: {
                    Text("On a Mac")
                        .foregroundStyle(PlowRColor.inkSecondary)
                }
                .listRowBackground(PlowRColor.surface)
            }

            Section {
                // On someone's crew: their routes, a switch away (crew mode).
                if let helperCrew {
                    Button { switchToCrew() } label: {
                        Label(CrewSettingsCopy.crewRoutesRow(company: helperCrew), systemImage: "person.2")
                    }
                    let waiting = helperSync.waiting
                    if waiting != CrewLeftBehind() {
                        Text(CrewUnsentCopy.waitingRow(jobs: waiting.jobs, changes: waiting.changes, photos: waiting.photoCount, company: helperCrew))
                            .font(.subheadline).foregroundStyle(PlowRColor.inkSecondary)
                    }
                }
                CrewUnsentRows(sync: helperSync)
                if !authManager.operatorName.isEmpty {
                    LabeledContent("Name", value: authManager.operatorName)
                }
                // The role chosen on PlowR's first screen, changeable: looking
                // for a service yourself. Nothing of the business changes;
                // client mode's menu switches back.
                if UserRole.offersClientMode {
                    Button {
                        userRole = UserRole.client
                    } label: {
                        Label("Switch to Client Mode", systemImage: "arrow.left.arrow.right")
                    }
                }
                Button(role: .destructive) {
                    showingSignOutConfirmation = true
                } label: {
                    Text("Sign Out")
                }
                // Discover (client mode's Find Services), hidden with it
                // (UserRole.offersClientMode); its code stays.
                if UserRole.offersClientMode {
                    Button {
                        showingFindService = true
                    } label: {
                        Label("Find Services Near Me", systemImage: "location.magnifyingglass")
                    }
                }
            } header: {
                SectionTitle("Account")
            } footer: {
                // What crew mode pauses, said where the switch is.
                if let helperCrew { SectionNote(verbatim: CrewSettingsCopy.crewRoutesFooter(company: helperCrew)) }
            }
            .listRowBackground(PlowRColor.surface)
            .id(Self.accountSection)

            Section(title: "Legal") {
                if let url = URL(string: "https://getplowr.app/privacy-policy.html") {
                    Link("Privacy Policy", destination: url)
                }
                if let url = URL(string: "https://getplowr.app/terms-of-service.html") {
                    Link("Terms of Service", destination: url)
                }
                // Barlow's licence (SIL Open Font License) travels with the font.
                NavigationLink("Font Licenses") { FontLicenseView() }
            }
            .listRowBackground(PlowRColor.surface)

            #if DEBUG
            Section {
                Button {
                    insertSampleData()
                } label: {
                    Label(
                        sampleDataInserted ? "Sample Data Added" : "Populate Sample Clients",
                        systemImage: sampleDataInserted ? "checkmark.circle.fill" : "person.badge.plus"
                    )
                }
                .disabled(sampleDataInserted)
                Button {
                    setUpSchema()
                } label: {
                    Label(schemaStatus ?? "Set Up iCloud Schema", systemImage: "icloud.and.arrow.up")
                }
                .disabled(schemaStatus == "Setting Up…")
                Toggle(isOn: Binding(get: { crewSyncOn }, set: { on in
                    crewSyncOn = on
                    if !on { CrewHelperSync.shared.switchWillTurnOff() }
                    CrewSync.shared.setSwitch(on)
                    CrewHelperSync.shared.switchChanged()
                })) {
                    Label("Crew Sync", systemImage: "person.2.badge.gearshape")
                }
                if crewSyncOn {
                    LabeledContent("Crew Sync Status", value: Self.crewStatusText(CrewSync.shared.status))
                    Button {
                        CrewSync.shared.lookAgain()
                    } label: {
                        Label("Check iCloud for Crew Zone", systemImage: "arrow.clockwise.icloud")
                    }
                    CrewHelperDebugRows()
                }
            } header: {
                Text("Developer")
                    .foregroundStyle(PlowRColor.inkSecondary)
            } footer: {
                SectionNote("Populate adds sample Claremont, NH clients for testing. Set Up iCloud Schema puts every record type and field into iCloud's Development database, to deploy to Production before a release (CloudKitSchemaSetup). Crew Sync makes crew sharing available in this Debug build and adopts a crew zone this business already has; it never makes one. Start Crew Sharing makes the zone, as the owner's Continue will (CrewSync).")
            }
            .listRowBackground(PlowRColor.surface)
            #endif

            // Last in Settings, on its own: its own screen says what each
            // choice does (DeleteDataView).
            Section {
                NavigationLink {
                    DeleteDataView()
                } label: {
                    Text("Delete Account & Data…")
                        .foregroundStyle(PlowRColor.Status.overdue.text)
                }
            }
            .listRowBackground(PlowRColor.surface)
        }
        .plowRGrouped()
        #if DEBUG
        // The sample state for the row above (`-PlowRDemoHelper business`).
        .task {
            guard CrewHelperDemo.current?.state == .business else { return }
            try? await Task.sleep(for: .milliseconds(500))
            proxy.scrollTo(Self.accountSection, anchor: .center)
        }
        #endif
        }
        .navigationTitle("Settings")
        .alert(crewSwitchRefusal ?? "", isPresented: Binding(
            get: { crewSwitchRefusal != nil }, set: { if !$0 { crewSwitchRefusal = nil } })) {
            Button("OK", role: .cancel) {}
        }
        .toolbar {
            // Settings is a sheet: Done closes it (pushed pages keep Back).
            ToolbarItem(placement: .cancellationAction) {
                Button("Done") { dismiss() }
            }
            ToolbarItem(placement: .topBarTrailing) {
                HelpToolbarButton(screen: .settings)
            }
        }
        .confirmationDialog("Sign Out?", isPresented: $showingSignOutConfirmation, titleVisibility: .visible) {
            Button("Sign Out", role: .destructive) { authManager.signOut() }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text(Self.signOutMessage)
        }
        .proGateSheet($gate)
        // What crew sync knows of the zone decides where the Crew row goes.
        .onAppear { crew.refresh() }
        .onChange(of: crew.sync.status) { crew.refresh() }
        .task { await readGetStarted() }
        // PlowR Pro's sheets, here on the Form, never on its section.
        .modifier(ProSettingsSection.Presentations(showingPaywall: $showingPaywall, showingManage: $showingManage,
                                                   restoreFailed: $restoreFailed))
        .sheet(isPresented: $showingFindService) {
            FindServiceFlow()
                .environment(workOrderStore)
        }
    }

    static let accountSection = "account"

    /// To crew mode, unless a business route is running.
    private func switchToCrew() {
        // Read again from its file: it may have become readable since.
        let outcome = CrewRoleSwitch.toCrew(onCrew: helperSync.joinedZone() != nil,
                                            businessRouteRunning: activeRoute.isActive)
        if case .switched(let role) = outcome {
            dismiss()
            userRole = role
        } else {
            crewSwitchRefusal = CrewRoleSwitch.refusal(outcome)
        }
    }

    /// Whether to offer Show Get Started (FirstRun.offersShowAgain), with
    /// the card's steps as Home works them out.
    private func readGetStarted() async {
        let id = authManager.userID
        let defaults = UserDefaults.standard
        guard FirstRun.isChecklistHidden(operatorID: id, defaults: defaults) else {
            offersGetStarted = false
            return
        }
        let alertsUndecided = await UNUserNotificationCenter.current().notificationSettings()
            .authorizationStatus == .notDetermined
        offersGetStarted = FirstRun.offersShowAgain(
            completedSetup: defaults.bool(forKey: FirstRun.completedKey(id)), hidden: true,
            checklist: FirstRun.checklist(operatorID: id, in: modelContext, alertsUndecided: alertsUndecided))
    }

    #if DEBUG
    private func setUpSchema() {
        schemaStatus = "Setting Up…"
        Task { @MainActor in
            await Task.yield()
            do {
                try CloudKitSchemaSetup.run()
                schemaStatus = "Schema Set Up"
            } catch {
                schemaStatus = "Failed: \(error.localizedDescription)"
            }
        }
    }

    /// Crew Sync's status in words, for the Developer section only.
    static func crewStatusText(_ status: CrewSync.Status) -> String {
        switch status {
        case .off: "Off"
        case .notSetUp: "Not set up"
        case .idle: "Up to date"
        case .sending: "Sending…"
        case .problem(.syncOffHere): "iCloud sync is off on this device"
        case .problem(.notSignedIn): "Not signed in to iCloud"
        case .problem(.needsPro): "Needs PlowR Pro"
        case .problem(.iCloudFull): "iCloud is full"
        case .problem(.zoneDeleted): "Turned off on another device; invite a helper to share again"
        case .problem(.otherBusiness(let name)): "This iCloud account already shares \(name.isEmpty ? "another business" : name)"
        case .problem(.couldNotReachICloud): "Couldn't reach iCloud"
        case .problem(.couldNotSend(let code)): "iCloud refused a change (\(code))"
        }
    }

    private func insertSampleData() {
        let operatorID = authManager.userID
        let clients = DemoLaunch.sampleClients
        for c in clients {
            let client = Client(name: c.name, phone: c.phone, address: c.address, operatorID: operatorID)
            client.latitude = c.lat
            client.longitude = c.lon
            modelContext.insert(client)
        }
        sampleDataInserted = true
    }
    #endif
}

#Preview {
    SettingsView()
        .environment(AuthManager())
        .environment(ActiveRouteStore.shared)
        .environment(CalendarSync.shared)
}

/// While Delete Everything waits for iCloud to take the deletions
/// (ICloudDeleteWait), at most a minute.
struct RemovingFromICloudView: View {
    var body: some View {
        VStack(spacing: PlowRLayout.space4) {
            Spacer()
            ProgressView()
            Text("Removing your data from iCloud…")
                .font(.headline)
                .foregroundStyle(PlowRColor.ink)
            Text("This can take up to a minute. Keep PlowR open.")
                .font(.subheadline)
                .foregroundStyle(PlowRColor.inkSecondary)
                .multilineTextAlignment(.center)
            Spacer()
        }
        .padding(PlowRLayout.space6)
        .frame(maxWidth: .infinity)
        .background(PlowRColor.ground.ignoresSafeArea())
        .interactiveDismissDisabled()
    }
}
