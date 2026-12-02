import SwiftData
import SwiftUI
import UniformTypeIdentifiers

/// Settings → Tools → Restore from a File: choose a `.plowrbackup`, see
/// what's in it (checked whole first: BackupRestore.open), then Restore
/// into an empty app or Add What's Missing to one with data. Nothing
/// changes before that tap, nothing here is ever changed or deleted, and
/// it isn't a Pro feature: the plan's rules apply afterwards as they stand.
/// Never while a route is running, and with iCloud on, only once this
/// launch has heard from iCloud (BackupRestoreGate).
struct RestoreBackupView: View {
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
    @State private var confirmingAdd = false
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
            Text("Records from the backup that aren't here are added. Nothing here is changed or removed, but anything deleted since the backup was made comes back.")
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
                Label(message, systemImage: gate == .waitingForICloud ? "icloud" : "exclamationmark.triangle")
                    .foregroundStyle(PlowRColor.Status.owed.text)
            } else if appIsEmpty {
                Button { restore() } label: {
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
            SectionNote(verbatim: resultNote(outcome))
        }
        .listRowBackground(PlowRColor.surface)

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

    private func resultNote(_ outcome: BackupRestore.Outcome) -> String {
        var lines = ["\(outcome.restoredTotal) records restored, \(outcome.skippedTotal) already here."]
        if outcome.picturesFailed > 0 {
            lines.append("\(outcome.picturesFailed) photos or receipts couldn't be added. Restore again to add the rest.")
        }
        return lines.joined(separator: " ")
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
            accountAvailable: iCloud.state == .available || iCloud.state == .checking,
            syncOnHere: PlowRApp.isCloudKitAvailable && !PlowRApp.isSyncTurnedOff && !syncOffHere,
            importFinishedThisLaunch: BackupRestoreGate.importFinishedThisLaunch(
                importEnded: importWatch.importEnded, lastImport: iCloud.health.lastImport,
                launchedAt: importWatch.launchedAt))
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

    private func restore() {
        guard let opened, gate == .ready else {
            if gate == .endRouteFirst { problem = Backup.Problem.routeRunning.message }
            return
        }
        problem = nil
        runningWhat = appIsEmpty ? "Restoring…" : "Adding what's missing…"
        let container = modelContext.container
        let operatorID = authManager.userID
        let progress = progress
        progress.fraction = 0
        let task = Task {
            do {
                outcome = try await BackupRestore.run(opened, container: container, operatorID: operatorID,
                                                      progress: { value in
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
