import CloudKit
import CoreData
import SwiftUI

/// Watches, from launch, iCloud sync's events: the one observer of
/// `eventChangedNotification`. It keeps whether the first import from
/// iCloud has ended (first-run setup waits for it) and whether one has
/// succeeded (the photo pass counts as done only after one), and hands
/// every finished import and export to SyncHealth. The import starts when
/// the store opens (PlowRApp), usually before the role and sign-in screens
/// are done: a watch started at sign-in missed it and waited out its whole
/// time limit.
@MainActor @Observable
final class CloudImportWatch {
    static let shared = CloudImportWatch()

    /// An import from iCloud has finished since launch, worked or not.
    private(set) var importEnded = false
    /// An import from iCloud has finished without an error since launch:
    /// what's in the store is what iCloud had then. The sample-data offer
    /// and Delete Everything wait for it. A failed first import (a new
    /// phone on a poor connection) ends setup's wait but proves nothing
    /// about whether the business is empty.
    private(set) var importSucceeded = false
    let launchedAt = Date()
    /// Called after each import that succeeded (the crew's work may have been
    /// waiting for the clients it brought).
    @ObservationIgnored var onImportSucceeded: (() -> Void)?
    @ObservationIgnored private var observer: NSObjectProtocol?
    @ObservationIgnored private let health: SyncHealth

    /// `health` defaults to the app's (a default argument can't name the
    /// main-actor `shared` without a Swift 6 warning).
    init(health: SyncHealth? = nil) {
        self.health = health ?? .shared
    }

    func start(center: NotificationCenter = .default) {
        guard observer == nil else { return }
        observer = center.addObserver(forName: NSPersistentCloudKitContainer.eventChangedNotification,
                                      object: nil, queue: nil) { note in
            // Read here, on CoreData's thread, then on to the main actor
            // without making the poster wait (MainActorNotice).
            let event = note.userInfo?[NSPersistentCloudKitContainer.eventNotificationUserInfoKey]
                as? NSPersistentCloudKitContainer.Event
            guard let event else { return }
            if let finished = SyncEvent.from(event) {
                MainActorNotice.run { self.record(finished) }
            } else if let started = SyncEvent.exportStart(event) {
                // Delete Everything's wait needs to know an upload is running.
                MainActorNotice.run { self.record(exportStarted: started.id, at: started.at) }
            }
        }
    }

    /// An event that finishes an import: an import, with an end date
    /// (a started one has none yet).
    nonisolated static func endsImport(isImport: Bool, endDate: Date?) -> Bool {
        isImport && endDate != nil
    }

    /// An upload has started (SyncEvent.exportStart): on to SyncHealth, so
    /// Delete Everything's wait knows one is running.
    func record(exportStarted id: UUID, at: Date) {
        health.exportStarted(id: id, at: at)
    }

    /// An event that finishes an import without an error.
    nonisolated static func endsImportSuccessfully(isImport: Bool, endDate: Date?, succeeded: Bool) -> Bool {
        endsImport(isImport: isImport, endDate: endDate) && succeeded
    }

    /// Once true, each stays true: a later failed import takes nothing back.
    func record(importEnded ended: Bool, succeeded: Bool = false) {
        if ended { importEnded = true }
        if ended && succeeded { importSucceeded = true }
    }

    /// A finished import or export.
    func record(_ event: SyncEvent) {
        if event.kind == .importing {
            importEnded = true
            if event.succeeded { importSucceeded = true }
        }
        health.record(event)
        if event.kind == .importing && event.succeeded { onImportSucceeded?() }
    }
}

/// Before first-run setup, the business's records may still be on their way
/// from iCloud: a new phone signed in to an account already used with
/// PlowR. Setup shown then made a second business profile beside the real
/// one (BusinessProfiles). So with iCloud available and sync on, setup waits
/// for the first import (CloudImportWatch), at most `limit` from launch;
/// with no account, or sync off on this device, it doesn't wait.
@MainActor @Observable
final class CloudImportWait {
    static let limit: TimeInterval = 25
    /// Who the waiting ended for: a wait finished for one business (or
    /// before the sign-in) doesn't count for the next, whichever order a
    /// sign-in's updates run in.
    private var doneFor: String?
    private(set) var user = ""
    var isDone: Bool { doneFor == user }
    private let watch: CloudImportWatch

    /// `watch` defaults to the app's (a default argument can't name the
    /// main-actor `shared` without a Swift 6 warning).
    init(watch: CloudImportWatch? = nil) {
        self.watch = watch ?? .shared
    }

    /// Setup can show: the import finished, or waiting is over.
    var isReady: Bool { isDone || watch.importEnded }

    /// Run from the waiting screen's task (cancelled when it goes away).
    func start(for user: String, syncOff: Bool, underTests: Bool = PlowRApp.isRunningUnderTests,
               accountAvailable: () async -> Bool = { (try? await ICloudStatus.accountStatus()) == .available },
               now: () -> Date = Date.init,
               sleep: (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds($0)) }) async {
        self.user = user
        if syncOff || underTests { return finish() }
        guard await accountAvailable() else { return finish() }
        guard !Task.isCancelled else { return }
        let left = Self.limit - now().timeIntervalSince(watch.launchedAt)
        if left > 0 { await sleep(left) }
        guard !Task.isCancelled else { return }
        finish()
    }

    /// Done waiting, for the business signed in: the time ran out, there's
    /// nothing to wait for, or the user chose to set up a new business.
    func finish() { doneFor = user }

    /// Another business signed in: wait afresh.
    func reset(for user: String) {
        self.user = user
    }
}

/// While CloudImportWait waits: what's happening, and a way past it.
struct LookingForBusinessView: View {
    let setUpNew: () -> Void

    var body: some View {
        VStack(spacing: PlowRLayout.space4) {
            Spacer()
            BrandMark(size: 72)
            ProgressView()
                .padding(.top, PlowRLayout.space4)
            Text("Looking for your business in iCloud…")
                .font(.headline)
                .foregroundStyle(PlowRColor.ink)
            Text("If you've used PlowR on another device, your clients, routes and documents will appear here.")
                .font(.subheadline)
                .foregroundStyle(PlowRColor.inkSecondary)
                .multilineTextAlignment(.center)
            Spacer()
            Button("Set Up a New Business", action: setUpNew)
                .buttonStyle(.plowRSecondary)
        }
        .padding(PlowRLayout.space6)
        .frame(maxWidth: .infinity)
        .background(PlowRColor.ground.ignoresSafeArea())
    }
}
