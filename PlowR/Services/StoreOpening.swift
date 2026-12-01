import CoreData
import Foundation
import SwiftData
import SwiftUI
import UIKit

/// Why the store couldn't open, said plainly on the screen PlowR shows
/// instead of stopping (StoreProblemView). The data is always left in place.
nonisolated enum StoreProblem: Equatable, Sendable {
    /// The phone is locked and its data protected: unlock, try again.
    case locked
    /// The device is out of space.
    case full
    /// Anything else: close PlowR and open it again.
    case other

    /// What the store's verdict (StoreArchive) and the device say. A
    /// locked phone first: its store can't even be read.
    static func reason(for verdict: StoreArchive.Verdict, protectedDataAvailable: Bool, spaceLow: Bool) -> StoreProblem {
        if !protectedDataAvailable { return .locked }
        if case .failedForAnotherReason(let code) = verdict, code == NSFileWriteOutOfSpaceError { return .full }
        return spaceLow ? .full : .other
    }

    var advice: String {
        switch self {
        case .locked: "Your device is locked. Unlock it and try again."
        case .full: "Your device is out of space. Free some up in the Settings app, then try again."
        case .other: "Close PlowR and open it again. If this keeps happening, contact support."
        }
    }
}

/// How the store opens at launch, as a rule with its steps passed in so
/// tests can drive every outcome. iCloud's database first, then the same
/// store without iCloud; if that fails too, the store is moved aside
/// (never deleted) and a new one made only when Core Data says it can't be
/// migrated to this model (`.cannotBeMigrated`). Any other failure, or an
/// archive or reopen that fails, is a problem with the data left in place:
/// never an empty store in place of one that failed to open.
nonisolated enum StoreOpening {
    enum Result<Container> {
        case opened(Container)
        case problem(StoreProblem, details: [String])
    }

    static func open<Container>(cloud: (() throws -> Container)?,
                                local: () throws -> Container,
                                verdict: () -> StoreArchive.Verdict,
                                archive: () -> Bool,
                                problem: (StoreArchive.Verdict) -> StoreProblem) -> Result<Container> {
        var errors: [String] = []
        if let cloud {
            do { return .opened(try cloud()) } catch { errors.append("iCloud: \(error)") }
        }
        do { return .opened(try local()) } catch { errors.append("local: \(error)") }
        let judged = verdict()
        guard judged == .cannotBeMigrated else {
            return .problem(problem(judged), details: errors + ["verdict: \(judged)"])
        }
        guard archive() else { return .problem(.other, details: errors + ["archive failed"]) }
        do { return .opened(try local()) } catch {
            return .problem(.other, details: errors + ["after archiving: \(error)"])
        }
    }

    /// Whether the device is short of space for the store to open.
    static func isSpaceLow(at url: URL) -> Bool {
        let folder = url.deletingLastPathComponent()
        guard let values = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
              let free = values.volumeAvailableCapacityForImportantUsage else { return false }
        return free < 50_000_000
    }
}

/// The store, or why it couldn't open. Opened at launch and again by Try
/// Again, when protected data becomes available, and when the app comes
/// to the front, until it opens. The unlock retry is watched here, not by
/// a view: on a background launch (a locked phone, iOS waking PlowR for
/// iCloud) no view may exist.
@MainActor @Observable
final class OpenedStore {
    private(set) var container: ModelContainer?
    private(set) var problem: StoreProblem?
    @ObservationIgnored private let open: () -> StoreOpening.Result<ModelContainer>
    @ObservationIgnored private let opened: (ModelContainer) -> Void
    @ObservationIgnored private let notifications: NotificationCenter
    @ObservationIgnored private var unlockObserver: NSObjectProtocol?
    /// Whether it's watching for the phone to be unlocked (for tests).
    var isWatchingForUnlock: Bool { unlockObserver != nil }

    /// `open` tries the store; `opened` runs once, when it first opens.
    init(open: @escaping () -> StoreOpening.Result<ModelContainer>, opened: @escaping (ModelContainer) -> Void,
         notifications: NotificationCenter = .default) {
        self.open = open
        self.opened = opened
        self.notifications = notifications
    }

    func tryOpening() {
        guard container == nil else { return }
        switch open() {
        case .opened(let store):
            problem = nil
            container = store
            stopWatchingForUnlock()
            opened(store)
        case .problem(let reason, _):
            problem = reason
            watchForUnlock()
        }
    }

    /// Tries again when the phone is unlocked, until the store opens.
    private func watchForUnlock() {
        guard unlockObserver == nil else { return }
        unlockObserver = notifications.addObserver(forName: UIApplication.protectedDataDidBecomeAvailableNotification,
                                                   object: nil, queue: nil) { [weak self] _ in
            MainActorNotice.run { [weak self] in self?.tryOpening() }
        }
    }

    private func stopWatchingForUnlock() {
        if let unlockObserver { notifications.removeObserver(unlockObserver) }
        unlockObserver = nil
    }
}

/// Shown instead of the app when the store couldn't open: what happened,
/// that nothing was deleted, and Try Again, which opens it in place.
struct StoreProblemView: View {
    let problem: StoreProblem
    let tryAgain: () -> Void

    var body: some View {
        VStack(spacing: PlowRLayout.space4) {
            Spacer()
            BrandMark(size: 72)
            Text("PlowR couldn't open your data")
                .font(.headline)
                .foregroundStyle(PlowRColor.ink)
                .multilineTextAlignment(.center)
            Text(problem.advice)
                .font(.subheadline)
                .foregroundStyle(PlowRColor.ink)
                .multilineTextAlignment(.center)
            Text("Nothing was deleted; your data is left in place.")
                .font(.subheadline)
                .foregroundStyle(PlowRColor.inkSecondary)
                .multilineTextAlignment(.center)
            Spacer()
            Button("Try Again", action: tryAgain)
                .buttonStyle(.plowRAction)
        }
        .padding(PlowRLayout.space6)
        .frame(maxWidth: .infinity)
        .background(PlowRColor.ground.ignoresSafeArea())
    }
}
