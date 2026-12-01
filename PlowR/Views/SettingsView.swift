import SwiftUI
import SwiftData
import TipKit
import UIKit
import UserNotifications

struct SettingsView: View {
    @AppStorage(UserRole.key) private var userRole = ""
    @Environment(AuthManager.self) private var authManager
    @Environment(ActiveRouteStore.self) private var activeRoute
    @Environment(CalendarSync.self) private var calendarSync
    @Environment(\.modelContext) private var modelContext
    @Environment(\.openURL) private var openURL
    @Environment(\.access) private var access
    @Environment(\.dismiss) private var dismiss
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
    @State private var showingDeleteConfirmation = false
    /// Export My Data First, from the Delete Account & Data dialog.
    @State private var showingExportFirst = false
    /// iCloud sync on this device (DeviceSync): off only by Remove from This
    /// Device; turned back on here, from the next launch.
    @AppStorage(DeviceSync.offKey) private var syncOffHere = false
    /// What Delete Account & Data couldn't remove, shown under the button.
    @State private var deleteFailures: [AccountEraser.Failure] = []
    /// Delete Everything is waiting for iCloud to take the deletions.
    @State private var removingFromICloud = false
    @State private var unconfirmedErase: PendingErase?
    @State private var iCloudDataNotArrived = false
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

    var body: some View {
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

            Section(title: "Business") {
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

            // Client Mode is hidden (UserRole.offersClientMode); its code stays.
            if UserRole.offersClientMode {
                Section(title: "Discover") {
                    Button {
                        showingFindService = true
                    } label: {
                        Label("Find Services Near Me", systemImage: "location.magnifyingglass")
                    }
                }
                .listRowBackground(PlowRColor.surface)
            }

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
                SectionNote("Your data syncs through your private iCloud to every device signed in to your Apple ID. To take PlowR's data off one device and leave the others alone, use Delete Account & Data → Remove from This Device: that also turns sync off on that device until you turn it back on here. Export Data (under Business) keeps a copy as spreadsheets.")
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
                Button {
                    if let url = URL(string: "mailto:support@getplowr.app?subject=PlowR%20Support") {
                        openURL(url)
                    }
                } label: {
                    Label("Contact Support", systemImage: "envelope")
                }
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

            Section(title: "Account") {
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
            }
            .listRowBackground(PlowRColor.surface)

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
            } header: {
                Text("Developer")
                    .foregroundStyle(PlowRColor.inkSecondary)
            } footer: {
                SectionNote("Populate adds sample Claremont, NH clients for testing. Set Up iCloud Schema puts every record type and field into iCloud's Development database, to deploy to Production before a release (CloudKitSchemaSetup).")
            }
            .listRowBackground(PlowRColor.surface)
            #endif

            // Last in Settings, on its own: it was directly under Sign Out.
            Section {
                Button(role: .destructive) {
                    showingDeleteConfirmation = true
                } label: {
                    Text("Delete Account & Data")
                }
            } footer: {
                if !deleteFailures.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Not everything was deleted. Left: \(deleteFailures.map(\.step).joined(separator: ", ")). You're still signed in, so you can try again.")
                        // Only the user can fix this one, so say how.
                        if let calendar = deleteFailures.first(where: { $0.step == AccountEraser.calendarStep }) {
                            Text(calendar.reason)
                        }
                    }
                    .foregroundStyle(PlowRColor.Status.overdue.text)
                }
            }
            .listRowBackground(PlowRColor.surface)
        }
        .plowRGrouped()
        .navigationTitle("Settings")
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
        .task { await readGetStarted() }
        // PlowR Pro's sheets, here on the Form, never on its section.
        .modifier(ProSettingsSection.Presentations(showingPaywall: $showingPaywall, showingManage: $showingManage,
                                                   restoreFailed: $restoreFailed))
        .sheet(isPresented: $showingFindService) {
            FindServiceFlow()
                .environment(workOrderStore)
        }
        .navigationDestination(isPresented: $showingExportFirst) { ExportDataView() }
        .fullScreenCover(isPresented: $removingFromICloud) { RemovingFromICloudView() }
        .alert("iCloud Hasn't Confirmed Yet", isPresented: Binding(
            get: { unconfirmedErase != nil }, set: { if !$0 { finishUnconfirmedErase() } }
        )) {
            Button("OK") { finishUnconfirmedErase() }
        } message: {
            Text(ICloudDeleteWait.unconfirmedMessage)
        }
        .alert("Your iCloud Data Isn't Here Yet", isPresented: $iCloudDataNotArrived) {
            Button("OK") {}
        } message: {
            Text(ICloudDeleteWait.notArrivedMessage)
        }
        .confirmationDialog("Delete Account & Data", isPresented: $showingDeleteConfirmation, titleVisibility: .visible) {
            Button("Export My Data First") { showingExportFirst = true }
            Button("Remove from This Device", role: .destructive, action: removeFromThisDevice)
            // With sync off it couldn't reach iCloud (DeviceSync).
            if !PlowRApp.isSyncTurnedOff {
                Button("Delete Everything", role: .destructive, action: deleteAccount)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(PlowRApp.isSyncTurnedOff
                 ? "Export My Data First saves your clients, proposals, invoices, payments, contracts, schedule, Service History, expenses and mileage as spreadsheets, a copy to keep: they can't be loaded back into PlowR, and routes, photos and settings aren't in them (share photos from each client's Photos page).\n\niCloud sync is off on this device, so Remove from This Device is the only way to delete here: it permanently removes what's on this device, which isn't in iCloud. To delete your iCloud data, turn sync back on above, reopen PlowR, then choose Delete Everything, or do it from another device." + Self.subscriptionNoteOne
                 : "Export My Data First saves your clients, proposals, invoices, payments, contracts, schedule, Service History, expenses and mileage as spreadsheets, a copy to keep: they can't be loaded back into PlowR, and routes, photos and settings aren't in them (share photos from each client's Photos page).\n\nRemove from This Device takes PlowR's data off this device only and turns iCloud sync off here; your iCloud and your other devices keep it. Anything this device hasn't sent to iCloud yet is lost, so be online and give it a minute first.\n\nDelete Everything permanently removes all your PlowR data: clients, routes, jobs, documents, contracts, photos and settings, from this device and from your iCloud, so also from your other devices. Stay online with PlowR open for a minute afterwards so iCloud gets the deletion." + Self.subscriptionNote)
        }
    }

    /// Deleting data leaves an App Store subscription running (App Review
    /// checks this is said).
    static let subscriptionNote = "\n\nNeither cancels a PlowR Pro subscription: Apple keeps billing it until you cancel it in PlowR Pro → Manage Subscription, above."
    static let subscriptionNoteOne = "\n\nRemoving your data doesn't cancel a PlowR Pro subscription: Apple keeps billing it until you cancel it in PlowR Pro → Manage Subscription, above."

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

    /// Remove from This Device: nothing in iCloud is touched (AccountEraser,
    /// DeviceSync). Finished at the next launch.
    private func removeFromThisDevice() {
        let eraser = AccountEraser(context: modelContext,
                                   archiveFolders: AccountEraser.archiveFolders(for: modelContext.container),
                                   routeStore: activeRoute)
        deleteFailures = eraser.removeFromThisDevice(thenSignOut: authManager.signOut)
    }

    private func deleteAccount() {
        // Everything on this device: records, preferences, files, notifications,
        // geofences, the route in progress, the widget and the PlowR calendar
        // (see AccountEraser).
        let eraser = AccountEraser(context: modelContext,
                                   archiveFolders: AccountEraser.archiveFolders(for: modelContext.container),
                                   routeStore: activeRoute)
        // With iCloud on, it waits for iCloud to take the deletions before
        // the preferences go and it signs out (ICloudDeleteWait); signed
        // out only once everything is gone, so what's left can be retried.
        Task {
            let (erased, iCloud) = await eraser.eraseAllWaitingForICloud(ICloudDeleteWait.forApp()) {
                removingFromICloud = true
            }
            removingFromICloud = false
            if iCloud == .notArrived {
                // Nothing was deleted: no preferences step, no sign-out.
                iCloudDataNotArrived = true
            } else if iCloud.unconfirmed {
                // Said first, then the preferences step and the sign-out.
                unconfirmedErase = PendingErase(eraser: eraser, failures: erased.failures)
            } else {
                deleteFailures = eraser.finishErase(erased.failures, thenSignOut: authManager.signOut)
            }
        }
    }

    /// Delete Everything, waiting on the user to read that iCloud hasn't
    /// confirmed, before its preferences step and the sign-out.
    struct PendingErase {
        var eraser: AccountEraser
        var failures: [AccountEraser.Failure]
    }

    private func finishUnconfirmedErase() {
        guard let pending = unconfirmedErase else { return }
        unconfirmedErase = nil
        deleteFailures = pending.eraser.finishErase(pending.failures, thenSignOut: authManager.signOut)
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
