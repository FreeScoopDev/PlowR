import SwiftData
import SwiftUI
import UniformTypeIdentifiers

/// Settings → Tools → Restore from a File: choose a `.plowrbackup`, see
/// what's in it (checked whole first: BackupRestore.open), then Restore
/// into an empty app or Add What's Missing to one with data. Nothing
/// changes before that tap, nothing here is ever changed or deleted, and
/// it isn't a Pro feature: the plan's rules apply afterwards as they stand.
/// Never while a route is running, and with iCloud on, only once this
/// launch has heard from iCloud and while no other device's restore is
/// under a day old (BackupRestoreGate).
///
/// First-run setup opens it too (`setup`), before setup adds anything: a
/// business coming back from a backup gets the backup's services and
/// payment methods, not setup's standard ones beside them. Cancel goes back
/// to setup; after a restore, Continue opens the app.
struct RestoreBackupView: View {
    /// From first-run setup: what Cancel and Continue do.
    struct FromSetup {
        var cancel: () -> Void
        var done: () -> Void
    }

    var setup: FromSetup?

    @Environment(\.modelContext) private var modelContext
    @Environment(AuthManager.self) private var authManager
    @Environment(ActiveRouteStore.self) private var activeRoute
    @AppStorage(DeviceSync.offKey) private var syncOffHere = false
    private let iCloud = ICloudStatus.shared
    private let importWatch = CloudImportWatch.shared

    @State private var choosing = false
    @State private var running: Task<Void, Never>?
    @State private var runningWhat = ""
    @State private var progress = BackupProgress()
    @State private var opened: BackupRestore.Opened?
    @State private var appIsEmpty = true
    /// What Restore offers (BackupRestore.choice).
    @State private var choice = BackupRestore.Choice.restore
    /// Start Fresh would also put the backup's profile in place of the one setup made.
    @State private var freshReplacesProfile = false
    @State private var confirmingAdd = false
    @State private var confirmingRestore = false
    /// Another device's restore of this business, under a day old
    /// (BackupMarkers), read fresh when a file is opened and before restoring.
    @State private var restoredElsewhere: Date?
    @State private var outcome: BackupRestore.Outcome?
    @State private var problem: String?
    @State private var background = BackupBackgroundTime()

    var body: some View {
        List {
            if let outcome {
                resultSections(outcome)
            } else if let opened {
                summarySections(opened)
            } else {
                startSection
            }
        }
        .plowRGrouped()
        .navigationTitle("Restore from a File")
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.plowrBackup]) { picked in
            switch picked {
            case let .success(url): open(url)
            case let .failure(error):
                if (error as? CocoaError)?.code != .userCancelled {
                    problem = "That file couldn't be opened. Try again, or choose another."
                }
            }
        }
        .confirmationDialog("Add What's Missing?", isPresented: $confirmingAdd, titleVisibility: .visible) {
            Button("Add What's Missing") { restore() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Records from the backup that aren't here are added. Nothing here is changed or removed, but anything deleted since the backup was made comes back. \(BackupRestoreGate.oneDeviceLine)")
        }
        .confirmationDialog("Restore This Backup?", isPresented: $confirmingRestore, titleVisibility: .visible) {
            if choice == .startFreshOrKeepBoth {
                Button("Start Fresh", role: .destructive) { restore(startFresh: true) }
                Button("Keep Both") { restore() }
            } else {
                Button("Restore") { restore() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            if choice == .startFreshOrKeepBoth {
                Text("Start Fresh removes the services set up on this phone\(freshReplacesProfile ? " and uses the backup's business details" : ""). Keep Both keeps them, and some services may show twice. \(BackupRestoreGate.oneDeviceLine)")
            } else {
                Text("Everything in the backup is added to this business. \(BackupRestoreGate.oneDeviceLine)")
            }
        }
        .toolbar {
            if let setup, outcome == nil {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        running?.cancel()
                        discard()
                        setup.cancel()
                    }
                    .disabled(running != nil && opened != nil)
                }
            }
        }
        .onDisappear {
            running?.cancel()
            discard()
        }
    }

    // MARK: Choosing

    @ViewBuilder private var startSection: some View {
        Section {
            if running != nil {
                ProgressView { Text(runningWhat) }
                Button("Cancel", role: .cancel) { running?.cancel() }
            } else {
                Button { choosing = true } label: {
                    Label("Choose a Backup File", systemImage: "doc.badge.plus")
                }
            }
        } footer: {
            if let problem {
                SectionNote(verbatim: problem)
            } else {
                SectionNote("A .plowrbackup file made with Back Up to a File. PlowR checks the whole file and shows what's in it before anything changes.")
            }
        }
        .listRowBackground(PlowRColor.surface)
    }

    // MARK: What's in it

    @ViewBuilder private func summarySections(_ opened: BackupRestore.Opened) -> some View {
        Section {
            LabeledContent("Made on", value: opened.manifest.madeAt.formatted(date: .abbreviated, time: .shortened))
            LabeledContent("PlowR version", value: opened.manifest.appVersion.isEmpty ? "Unknown"
                           : "\(opened.manifest.appVersion) (\(opened.manifest.appBuild))")
            LabeledContent("Photos and receipts", value: opened.manifest.hasPhotos ? "Included" : "Not included")
        } header: {
            SectionTitle("This Backup")
        } footer: {
            if opened.madeUnderAnotherSignIn(than: authManager.userID) {
                SectionNote("Made under another sign-in; its records become this business's.")
            }
        }
        .listRowBackground(PlowRColor.surface)

        Section {
            ForEach(Self.rows(opened.records.mapValues(\.count)), id: \.title) { row in
                LabeledContent(row.title, value: "\(row.count)")
            }
        } header: {
            SectionTitle("In It")
        }
        .listRowBackground(PlowRColor.surface)

        Section {
            if running != nil {
                ProgressView(value: progress.fraction) { Text(runningWhat) }
                Button("Cancel", role: .cancel) { running?.cancel() }
            } else if let message = gate.message {
                Label(message, systemImage: gate == .endRouteFirst ? "exclamationmark.triangle" : "icloud")
                    .foregroundStyle(PlowRColor.Status.owed.text)
            } else if appIsEmpty {
                Button { confirmingRestore = true } label: {
                    Label("Restore", systemImage: "arrow.counterclockwise.circle")
                }
            } else {
                Button { confirmingAdd = true } label: {
                    Label("Add What's Missing", systemImage: "arrow.counterclockwise.circle")
                }
            }
            Button("Choose Another File") {
                discard()
                choosing = true
            }
            .disabled(running != nil)
        } footer: {
            if let problem {
                SectionNote(verbatim: problem)
            } else {
                SectionNote(verbatim: appIsEmpty
                    ? "Everything in the backup is added to this business."
                    : "This business already has records. Add What's Missing adds what the backup has and this business doesn't, and changes nothing that's here.")
            }
        }
        .listRowBackground(PlowRColor.surface)
    }

    // MARK: The result

    @ViewBuilder private func resultSections(_ outcome: BackupRestore.Outcome) -> some View {
        Section {
            ForEach(Self.rows(outcome.restored), id: \.title) { row in
                LabeledContent(row.title, value: "\(row.count)")
            }
            if outcome.profileFilled {
                Label("Business profile filled in", systemImage: "checkmark.circle.fill")
            }
        } header: {
            SectionTitle("Restored")
        } footer: {
            SectionNote(verbatim: Self.resultNote(outcome))
        }
        .listRowBackground(PlowRColor.surface)

        if let setup {
            Section {
                Button { setup.done() } label: { Text("Continue") }
                    .buttonStyle(.plowRAction)
            }
            .listRowBackground(PlowRColor.surface)
        }

        if outcome.skippedTotal > 0 {
            Section {
                ForEach(Self.rows(outcome.skipped), id: \.title) { row in
                    LabeledContent(row.title, value: "\(row.count)")
                }
            } header: {
                SectionTitle("Already Here, Skipped")
            }
            .listRowBackground(PlowRColor.surface)
        }
    }

    /// What the result screen says under the counts.
    static func resultNote(_ outcome: BackupRestore.Outcome) -> String {
        var lines = ["\(outcome.restoredTotal) records restored, \(outcome.skippedTotal) already here."]
        if outcome.picturesFailed > 0 {
            lines.append("\(outcome.picturesFailed) job photos couldn't be added. Restore again to add the rest.")
        }
        if outcome.receiptsFailed > 0 {
            lines.append("\(outcome.receiptsFailed) receipts couldn't be added; their expenses are here without them.")
        }
        if outcome.invoiceNumbersReused > 0 {
            lines.append("\(outcome.invoiceNumbersReused) restored invoices have a number an invoice here already has; PlowR gives the one of each pair that wasn't sent a new number.")
        }
        if outcome.doublesNotTracked {
            lines.append("PlowR couldn't keep its list of what this restore added, so it won't be able to remove doubles of these records if iCloud brings them too.")
        }
        if let replaced = Self.replacedLine(outcome) { lines.append(replaced) }
        if outcome.servicesSameName > 0 {
            lines.append("Your service catalog may show some services twice: the backup's and the ones already here. Remove the extras in Settings → Service Catalog.")
        }
        return lines.joined(separator: " ")
    }

    /// Start Fresh's: what of setup's gave way to the backup's.
    static func replacedLine(_ outcome: BackupRestore.Outcome) -> String? {
        func count(_ n: Int, _ one: String, _ many: String) -> String? { n > 0 ? "\(n) \(n == 1 ? one : many)" : nil }
        let services = count(outcome.servicesReplaced, "service", "services").map { "\($0) set up on this phone" }
        let profile = outcome.profileReplaced ? "the business details setup made" : nil
        let parts = [services, profile].compactMap { $0 }
        guard !parts.isEmpty else { return nil }
        let single = parts.count == 1 && outcome.servicesReplaced == 1
        let list = parts.joined(separator: " and ")
        return list.prefix(1).uppercased() + list.dropFirst() + " \(single ? "was" : "were") replaced by the backup's."
    }

    /// A model's count, by its name, in the backup's order; none for zero.
    static func rows(_ counts: [String: Int]) -> [(title: String, count: Int)] {
        Backup.tables.compactMap { table in
            guard let count = counts[table.name], count > 0 else { return nil }
            return (table.title.prefix(1).uppercased() + table.title.dropFirst(), count)
        }
    }

    // MARK: Working

    private var gate: BackupRestoreGate.State {
        BackupRestoreGate.state(
            routeRunning: activeRoute.isActive,
            accountAvailable: accountAvailable,
            syncOnHere: syncOnHere,
            importFinishedThisLaunch: BackupRestoreGate.importFinishedThisLaunch(importWatch,
                                                                                 lastImport: iCloud.health.lastImport),
            restoredElsewhereAt: restoredElsewhere)
    }

    private var accountAvailable: Bool { iCloud.state == .available || iCloud.state == .checking }
    private var syncOnHere: Bool { PlowRApp.isCloudKitAvailable && !PlowRApp.isSyncTurnedOff && !syncOffHere }

    /// Reads iCloud's markers afresh (BackupMarkers.restoredElsewhere).
    private func readMarkers() {
        restoredElsewhere = BackupMarkers.restoredElsewhere(.app, operatorID: authManager.userID, now: .now)
    }

    private func open(_ url: URL) {
        problem = nil
        discard()
        runningWhat = "Checking the backup…"
        let task = Task {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                let result = try await BackupRestore.open(url)
                appIsEmpty = BackupRestore.isEmpty(modelContext, operatorID: authManager.userID)
                // Decided now, so the dialog says what Start Fresh would do.
                let plan = (try? BackupRestore.freshPlan(
                    result, in: modelContext, operatorID: authManager.userID, defaults: .standard, now: .now,
                    iCloudInUse: accountAvailable && syncOnHere, lastImport: iCloud.health.lastImport))
                    ?? BackupRestore.FreshPlan()
                freshReplacesProfile = plan.profile != nil
                choice = BackupRestore.choice(isEmpty: appIsEmpty, canStartFresh: !plan.isEmpty, fromSetup: setup != nil)
                readMarkers()
                opened = result
            } catch {
                problem = (error as? Backup.Problem)?.message ?? Backup.Problem.damaged("").message
            }
            running = nil
            background.end()
        }
        running = task
        background.begin { task.cancel() }
    }

    private func restore(startFresh: Bool = false) {
        // Fresh from iCloud: another device may have restored since the file was opened.
        readMarkers()
        guard let opened, gate == .ready else {
            if gate == .endRouteFirst { problem = Backup.Problem.routeRunning.message }
            return
        }
        problem = nil
        runningWhat = appIsEmpty ? "Restoring…" : "Adding what's missing…"
        let container = modelContext.container
        let operatorID = authManager.userID
        let iCloudInUse = accountAvailable && syncOnHere
        let lastImport = iCloud.health.lastImport
        let progress = progress
        progress.fraction = 0
        let task = Task {
            do {
                outcome = try await BackupRestore.run(opened, container: container, operatorID: operatorID,
                                                      startFresh: startFresh, iCloudInUse: iCloudInUse,
                                                      lastImport: lastImport, progress: { value in
                    Task { @MainActor in progress.fraction = value }
                })
                self.opened = nil
            } catch {
                // The work folder went with the failure: choose the file again.
                self.opened = nil
                problem = (error as? Backup.Problem)?.message ?? Backup.Problem.couldNotSave.message
            }
            running = nil
            background.end()
        }
        running = task
        background.begin { task.cancel() }
    }

    /// The opened file's work folder, when it won't be restored.
    private func discard() {
        guard running == nil, let opened else { return }
        try? FileManager.default.removeItem(at: opened.folder)
        self.opened = nil
    }
}
