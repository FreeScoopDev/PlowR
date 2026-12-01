import CloudKit
import Foundation
import SwiftData

/// Photos stored before PhotoSize existed (job photos, receipts, the logo)
/// are shrunk once, in the background, a few at a time. Nothing is ever
/// deleted, and a picture is replaced only by a copy that has been made
/// and checked (PhotoSize.isGoodCopy) and is saved with its batch: a copy
/// that can't be made or fails the check, a save that fails, or the app
/// closing mid-batch leaves the original as it was. Already-small pictures
/// are skipped (read from the file's header), so a pass cut short simply
/// carries on at the next launch and never shrinks a picture twice. When a
/// whole pass finds nothing left to shrink, read from a store that's
/// complete (every fetch worked, and iCloud's first import since launch
/// had finished before the pass looked, or there's nothing to import), the
/// date goes in `doneKey` (standard preferences, so Delete Account & Data
/// clears it with the rest) and stops further passes for `rerunAfter`:
/// after that a pass runs again, for full-size photos another device's
/// older PlowR has synced since.
///
/// Only the picture's bytes change on any record: its time, kind,
/// caption, links and order stay as they were.
nonisolated enum PhotoShrinkPass {
    /// When the last pass that found nothing left finished.
    static let doneKey = "photoShrinkPassDoneAt"
    /// How long a finished pass holds: then it runs again.
    static let rerunAfter: TimeInterval = 7 * 24 * 60 * 60
    /// Pictures looked at per save.
    static let batchSize = 10
    /// The pause between batches, so the pass doesn't hold the CPU.
    static let pause: Duration = .milliseconds(200)

    struct Outcome: Equatable, Sendable {
        /// Pictures replaced by a smaller copy.
        var shrunk = 0
        /// Pictures over the limit left as they were (no good copy, or the
        /// save failed): the next pass tries them again.
        var left = 0
        /// The pass went through everything (it wasn't paused).
        var finished = false
    }

    enum Item: Sendable, Equatable {
        case photo(UUID), receipt(UUID), logo(UUID)
    }

    /// The pictures to look at, and whether that's all of them: false when
    /// any fetch failed.
    struct Listing: Sendable {
        var items: [Item]
        var complete: Bool
    }

    /// A pass finished less than `rerunAfter` ago. A date ahead of `now`
    /// (the clock was changed) doesn't count: the pass runs again.
    static func isDone(_ defaults: UserDefaults, now: Date = .now) -> Bool {
        guard let finished = defaults.object(forKey: doneKey) as? Date else { return false }
        let elapsed = now.timeIntervalSince(finished)
        return elapsed >= 0 && elapsed < rerunAfter
    }

    /// Whether the store holds what iCloud has for it, as far as this
    /// launch can tell: the first import has finished, or there's nothing
    /// to import (the iCloud database didn't open, sync is off on this
    /// device, or no iCloud account is signed in). An account CloudKit
    /// couldn't say anything about (nil) isn't taken as none.
    static func importSettled(importEnded: Bool, databaseOpened: Bool, syncOff: Bool,
                              accountMissing: Bool?) -> Bool {
        importEnded || !databaseOpened || syncOff || accountMissing == true
    }

    /// One pass over every picture, off the main actor, each batch in a
    /// context of its own, with a short pause between batches.
    /// `mayContinue` is asked before each batch (the app in front, no route
    /// running); a pass it stops, or one cancelled, returns unfinished.
    /// `importSettled` is asked once, before the store is read: a pass that
    /// read it before iCloud's first import finished shrinks what it found
    /// but doesn't count as done. `shrink` is PhotoSize's rule and `list`
    /// the store's pictures; tests pass their own.
    @concurrent
    static func run(container: ModelContainer, defaults: UserDefaults, batchSize: Int = batchSize,
                    now: @escaping @Sendable () -> Date = { Date() },
                    pause: Duration = pause,
                    shrink: @escaping @Sendable (Data, PhotoSize.Kind) -> Data? = { PhotoSize.shrunk($0, $1) },
                    list: @escaping @Sendable (ModelContainer) -> Listing = { itemsToCheck(in: $0) },
                    importSettled: @escaping @Sendable () async -> Bool,
                    mayContinue: @escaping @Sendable () async -> Bool) async -> Outcome {
        var outcome = Outcome()
        guard !isDone(defaults, now: now()) else {
            outcome.finished = true
            return outcome
        }
        // Asked before reading: what an import brings in after the read
        // isn't in this pass.
        let settled = await importSettled()
        let listing = list(container)
        let items = listing.items
        let size = max(1, batchSize)
        for start in stride(from: 0, to: items.count, by: size) {
            if start > 0 { try? await Task.sleep(for: pause) }
            guard !Task.isCancelled, await mayContinue() else { return outcome }
            let batch = Array(items[start..<min(start + size, items.count)])
            let result = shrinkBatch(batch, in: container, shrink: shrink)
            outcome.shrunk += result.shrunk
            outcome.left += result.left
        }
        outcome.finished = true
        if outcome.left == 0, listing.complete, settled { defaults.set(now(), forKey: doneKey) }
        return outcome
    }

    /// Every picture there is, by its record's ID: the photos' bytes aren't
    /// loaded here (external storage), and only expenses with a receipt.
    /// Not complete when any fetch failed: what it couldn't read isn't
    /// taken as nothing.
    static func itemsToCheck(in container: ModelContainer) -> Listing {
        let context = ModelContext(container)
        var photos = FetchDescriptor<StopPhoto>()
        photos.propertiesToFetch = [\.id]
        var expenses = FetchDescriptor<Expense>(predicate: #Predicate { $0.receiptCapturedAt != nil })
        expenses.propertiesToFetch = [\.id]
        let photoIDs = (try? context.fetch(photos))?.map { Item.photo($0.id) }
        let receiptIDs = (try? context.fetch(expenses))?.map { Item.receipt($0.id) }
        let logoIDs = (try? context.fetch(FetchDescriptor<BusinessProfile>()))?.map { Item.logo($0.id) }
        return Listing(items: (photoIDs ?? []) + (receiptIDs ?? []) + (logoIDs ?? []),
                       complete: photoIDs != nil && receiptIDs != nil && logoIDs != nil)
    }

    /// Shrinks what's oversized in `batch` and saves once. A record deleted
    /// meanwhile is skipped. A failed save is undone, so nothing half-made
    /// is left for a later save, and its pictures count as left.
    static func shrinkBatch(_ batch: [Item], in container: ModelContainer,
                            shrink: (Data, PhotoSize.Kind) -> Data?,
                            save: (ModelContext) throws -> Void = { try $0.save() }) -> (shrunk: Int, left: Int) {
        let context = ModelContext(container)
        context.autosaveEnabled = false
        var shrunk = 0, left = 0
        func replace(_ data: Data?, _ kind: PhotoSize.Kind, _ set: (Data) -> Void) {
            guard let data, PhotoSize.isOversized(data, kind) else { return }
            if let copy = shrink(data, kind), PhotoSize.isGoodCopy(copy, of: data, kind) {
                set(copy)
                shrunk += 1
            } else {
                left += 1
            }
        }
        for item in batch {
            switch item {
            case .photo(let id):
                var fetch = FetchDescriptor<StopPhoto>(predicate: #Predicate { $0.id == id })
                fetch.fetchLimit = 1
                guard let photo = (try? context.fetch(fetch))?.first else { continue }
                replace(photo.imageData, .photo) { photo.imageData = $0 }
            case .receipt(let id):
                var fetch = FetchDescriptor<Expense>(predicate: #Predicate { $0.id == id })
                fetch.fetchLimit = 1
                guard let expense = (try? context.fetch(fetch))?.first else { continue }
                // Straight to the bytes: setReceipt would date it again.
                replace(expense.receiptData, .photo) { expense.receiptData = $0 }
            case .logo(let id):
                var fetch = FetchDescriptor<BusinessProfile>(predicate: #Predicate { $0.id == id })
                fetch.fetchLimit = 1
                guard let profile = (try? context.fetch(fetch))?.first else { continue }
                replace(profile.logoData, .logo) { profile.logoData = $0 }
            }
        }
        guard shrunk > 0 else { return (0, left) }
        do {
            try save(context)
            return (shrunk, left)
        } catch {
            context.rollback()
            return (0, left + shrunk)
        }
    }
}

/// Runs PhotoShrinkPass after launch and whenever the app comes back to
/// the front, until it's done (and again a week after): never under
/// tests, never while a route is running, and paused when the app leaves
/// the front. At utility priority, so it gives way to what's on screen.
/// A pass that went through everything runs at most once per launch
/// (`mayStart`), or once more after iCloud's first import has worked if
/// it ran before: a picture that can't be shrunk, or a store still
/// waiting for its import, made it re-read every picture each time the
/// app came back.
final class PhotoShrinking {
    static let shared = PhotoShrinking()
    private var task: Task<Void, Never>?
    private var generation = 0
    /// Whether the import had settled for the last pass that went through
    /// everything this launch; nil while none has.
    private var finishedPassSawImport: Bool?

    func resume(container: ModelContainer) {
        guard !PlowRApp.isRunningUnderTests, task == nil, !PhotoShrinkPass.isDone(.standard),
              !ActiveRouteStore.shared.isActive,
              Self.mayStart(finishedPassSawImport: finishedPassSawImport,
                            importSucceeded: CloudImportWatch.shared.importSucceeded) else { return }
        generation += 1
        let mine = generation
        task = Task(priority: .utility) {
            // Asked once, before the pass reads the store (as `run` would).
            let settled = await Self.importSettled()
            let outcome = await PhotoShrinkPass.run(container: container, defaults: .standard,
                                                    importSettled: { settled }) {
                await MainActor.run { !ActiveRouteStore.shared.isActive }
            }
            if outcome.finished { self.finishedPassSawImport = settled }
            if mine == self.generation { self.task = nil }
        }
    }

    /// A pass may start: none has gone through everything this launch, or
    /// the last one did before the import had settled and an import has
    /// worked since. A pass cut short (the app left the front) carries on.
    nonisolated static func mayStart(finishedPassSawImport: Bool?, importSucceeded: Bool) -> Bool {
        guard let saw = finishedPassSawImport else { return true }
        return !saw && importSucceeded
    }

    /// Stops after the batch in hand (saved, or not at all).
    func pause() {
        task?.cancel()
        task = nil
    }

    /// iCloud's first import since launch has finished and worked
    /// (CloudImportWatch, started in PlowRApp.init: a failed one may have
    /// left the store partial), or there's nothing to import. The account
    /// is asked only when neither already says so.
    nonisolated static func importSettled() async -> Bool {
        let (succeeded, opened, syncOff) = await MainActor.run {
            (CloudImportWatch.shared.importSucceeded, PlowRApp.isCloudKitAvailable, PlowRApp.isSyncTurnedOff)
        }
        if PhotoShrinkPass.importSettled(importEnded: succeeded, databaseOpened: opened, syncOff: syncOff,
                                         accountMissing: false) { return true }
        let status = try? await ICloudStatus.accountStatus()
        return PhotoShrinkPass.importSettled(importEnded: succeeded, databaseOpened: opened, syncOff: syncOff,
                                             accountMissing: accountMissing(status))
    }

    /// Whether an account status says there's no iCloud account to import
    /// from: none, or restricted. Available isn't; one CloudKit couldn't
    /// give (or anything else) is unknown, never taken as none.
    nonisolated static func accountMissing(_ status: CKAccountStatus?) -> Bool? {
        switch status {
        case .noAccount?, .restricted?: true
        case .available?: false
        default: nil
        }
    }
}
