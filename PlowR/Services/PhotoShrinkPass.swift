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
/// whole pass finds nothing left to shrink, `doneKey` (standard
/// preferences, so Delete Account & Data clears it with the rest) stops
/// further passes.
///
/// Only the picture's bytes change on any record: its time, kind,
/// caption, links and order stay as they were.
nonisolated enum PhotoShrinkPass {
    static let doneKey = "photoShrinkPassDone"
    /// Pictures looked at per save.
    static let batchSize = 10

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

    static func isDone(_ defaults: UserDefaults) -> Bool { defaults.bool(forKey: doneKey) }

    /// One pass over every picture, off the main actor, each batch in a
    /// context of its own. `mayContinue` is asked before each batch (the
    /// app in front, no route running); a pass it stops, or one cancelled,
    /// returns unfinished. `shrink` is PhotoSize's rule; tests pass their own.
    @concurrent
    static func run(container: ModelContainer, defaults: UserDefaults, batchSize: Int = batchSize,
                    shrink: @escaping @Sendable (Data, PhotoSize.Kind) -> Data? = { PhotoSize.shrunk($0, $1) },
                    mayContinue: @escaping @Sendable () async -> Bool) async -> Outcome {
        var outcome = Outcome()
        guard !isDone(defaults) else {
            outcome.finished = true
            return outcome
        }
        let items = itemsToCheck(in: container)
        for start in stride(from: 0, to: items.count, by: max(1, batchSize)) {
            guard !Task.isCancelled, await mayContinue() else { return outcome }
            let batch = Array(items[start..<min(start + max(1, batchSize), items.count)])
            let result = shrinkBatch(batch, in: container, shrink: shrink)
            outcome.shrunk += result.shrunk
            outcome.left += result.left
        }
        outcome.finished = true
        if outcome.left == 0 { defaults.set(true, forKey: doneKey) }
        return outcome
    }

    /// Every picture there is, by its record's ID: the photos' bytes aren't
    /// loaded here (external storage), and only expenses with a receipt.
    static func itemsToCheck(in container: ModelContainer) -> [Item] {
        let context = ModelContext(container)
        var photos = FetchDescriptor<StopPhoto>()
        photos.propertiesToFetch = [\.id]
        var expenses = FetchDescriptor<Expense>(predicate: #Predicate { $0.receiptCapturedAt != nil })
        expenses.propertiesToFetch = [\.id]
        let photoIDs = ((try? context.fetch(photos)) ?? []).map { Item.photo($0.id) }
        let receiptIDs = ((try? context.fetch(expenses)) ?? []).map { Item.receipt($0.id) }
        let logoIDs = ((try? context.fetch(FetchDescriptor<BusinessProfile>())) ?? []).map { Item.logo($0.id) }
        return photoIDs + receiptIDs + logoIDs
    }

    /// Shrinks what's oversized in `batch` and saves once. A record deleted
    /// meanwhile is skipped. A failed save is undone, so nothing half-made
    /// is left for a later save, and its pictures count as left.
    static func shrinkBatch(_ batch: [Item], in container: ModelContainer,
                            shrink: (Data, PhotoSize.Kind) -> Data?) -> (shrunk: Int, left: Int) {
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
            try context.save()
            return (shrunk, left)
        } catch {
            context.rollback()
            return (0, left + shrunk)
        }
    }
}

/// Runs PhotoShrinkPass after launch and whenever the app comes back to
/// the front, until it's done: never under tests, never while a route is
/// running, and paused when the app leaves the front.
final class PhotoShrinking {
    static let shared = PhotoShrinking()
    private var task: Task<Void, Never>?
    private var generation = 0

    func resume(container: ModelContainer) {
        guard !PlowRApp.isRunningUnderTests, task == nil, !PhotoShrinkPass.isDone(.standard),
              !ActiveRouteStore.shared.isActive else { return }
        generation += 1
        let mine = generation
        task = Task {
            _ = await PhotoShrinkPass.run(container: container, defaults: .standard) {
                await MainActor.run { !ActiveRouteStore.shared.isActive }
            }
            if mine == self.generation { self.task = nil }
        }
    }

    /// Stops after the batch in hand (saved, or not at all).
    func pause() {
        task?.cancel()
        task = nil
    }
}
