import SwiftData
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Settings → Tools → Back Up to a File: one `.plowrbackup` of the
/// business's records and logo, with its job photos and receipts if asked
/// (BackupExport), then saved with the file exporter (Files, or anywhere a
/// file provider reaches) or shared. Never gated, like Export Data.
struct BackupView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(AuthManager.self) private var authManager
    @State private var withPictures = false
    @State private var estimates: (records: Int64, withPictures: Int64)?
    @State private var running: Task<Void, Never>?
    @State private var progress = BackupProgress()
    @State private var made: BackupExport.Made?
    @State private var problem: String?
    @State private var savingToFiles = false
    @State private var savedTo: String?
    @State private var background = BackupBackgroundTime()

    var body: some View {
        List {
            Section {
                Toggle(isOn: $withPictures) {
                    Label("Include photos and receipts", systemImage: "photo.on.rectangle")
                }
                .disabled(running != nil)
            } footer: {
                SectionNote(verbatim: sizeNote)
            }
            .listRowBackground(PlowRColor.surface)

            Section {
                if running != nil {
                    ProgressView(value: progress.fraction) {
                        Text("Backing up…")
                    }
                    Button("Cancel", role: .cancel) { running?.cancel() }
                } else {
                    Button { start() } label: {
                        Label(made == nil ? "Back Up Now" : "Back Up Again", systemImage: "externaldrive.badge.plus")
                    }
                }
            } footer: {
                if let problem {
                    SectionNote(verbatim: problem)
                } else {
                    SectionNote("Your clients, routes, schedule, documents, payments, contracts, Service Log, expenses, mileage, services and business profile, in one file you keep where you like: Files, iCloud Drive, a computer or a USB drive. Restore from a File loads it back. Settings and switches, the route in progress, your sign-in and your subscription aren't in it.")
                }
            }
            .listRowBackground(PlowRColor.surface)

            if let made {
                Section {
                    LabeledContent(made.url.lastPathComponent,
                                   value: ByteCountFormatter.string(fromByteCount: made.bytes, countStyle: .file))
                    Button { savingToFiles = true } label: {
                        Label("Save to Files", systemImage: "folder")
                    }
                    ShareLink(item: made.url) {
                        Label("Share", systemImage: "square.and.arrow.up")
                    }
                } header: {
                    SectionTitle("Your Backup")
                } footer: {
                    SectionNote(verbatim: madeNote(made))
                }
                .listRowBackground(PlowRColor.surface)
            }
        }
        .plowRGrouped()
        .navigationTitle("Back Up to a File")
        .navigationBarTitleDisplayMode(.inline)
        .fileExporter(isPresented: $savingToFiles, item: made.map { BackupFileItem(url: $0.url) },
                      contentTypes: [.plowrBackup], defaultFilename: made?.url.lastPathComponent) { result in
            if case let .success(url) = result { savedTo = url.lastPathComponent }
        }
        .task { await estimate() }
        .onDisappear { running?.cancel() }
    }

    private var sizeNote: String {
        guard let estimates else { return "Working out the size…" }
        let bytes = withPictures ? estimates.withPictures : estimates.records
        return "About \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)) before compression. The file isn't encrypted: it holds your clients' names, addresses and money, so keep it somewhere private."
    }

    private func madeNote(_ made: BackupExport.Made) -> String {
        var lines: [String] = []
        if let savedTo { lines.append("Saved as \(savedTo).") }
        if made.picturesLeftOut > 0 {
            lines.append(made.picturesLeftOut == 1 ? "1 photo couldn't be included."
                         : "\(made.picturesLeftOut) photos couldn't be included.")
        }
        lines.append("Save it somewhere off this phone: a copy left only here goes with the phone.")
        return lines.joined(separator: " ")
    }

    private func estimate() async {
        let storeURL = modelContext.container.configurations.first?.url
        estimates = await Task.detached(priority: .utility) {
            (BackupExport.estimate(storeURL: storeURL, withPictures: false),
             BackupExport.estimate(storeURL: storeURL, withPictures: true))
        }.value
    }

    private func start() {
        problem = nil
        savedTo = nil
        if let made { try? FileManager.default.removeItem(at: made.url) }
        made = nil
        let folder = Backup.workFolder()
        let estimate = withPictures ? estimates?.withPictures : estimates?.records
        if let needed = BackupExport.spaceNeeded(estimate: estimate ?? 0,
                                                 available: BackupExport.availableSpace(at: FileManager.default.temporaryDirectory)) {
            problem = Backup.Problem.notEnoughSpace(needed: needed).message
            return
        }
        let container = modelContext.container
        let operatorID = authManager.userID
        let pictures = withPictures
        let progress = progress
        progress.fraction = 0
        let task = Task {
            do {
                let result = try await BackupExport.run(container: container, operatorID: operatorID,
                                                        withPictures: pictures, folder: folder,
                                                        progress: { value in
                    Task { @MainActor in progress.fraction = value }
                })
                made = result
            } catch {
                problem = (error as? Backup.Problem)?.message ?? Backup.Problem.couldNotWrite.message
            }
            running = nil
            background.end()
        }
        running = task
        // Leaving the app: iOS is asked for time; if it runs out, the
        // backup is cancelled cleanly.
        background.begin { task.cancel() }
    }
}

/// How far a backup or restore has got, for its progress bar.
@Observable
final class BackupProgress {
    var fraction = 0.0
}

/// The made backup, for the file exporter: handed over as the file itself,
/// never read into memory.
nonisolated struct BackupFileItem: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .plowrBackup) { item in
            SentTransferredFile(item.url)
        }
    }
}

/// Background time while a backup or restore runs: asked of iOS when it
/// starts; if iOS takes it back, the work is cancelled.
final class BackupBackgroundTime {
    private var id: UIBackgroundTaskIdentifier = .invalid

    func begin(onExpiry: @escaping () -> Void) {
        end()
        id = UIApplication.shared.beginBackgroundTask(withName: "PlowR backup") { [weak self] in
            onExpiry()
            self?.end()
        }
    }

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}
