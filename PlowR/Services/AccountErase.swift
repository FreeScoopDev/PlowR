import Foundation
import Observation

/// Delete Everything, held at the app's root rather than in Settings.
///
/// The erase deletes every record, then waits up to a minute for iCloud
/// (ICloudDeleteWait) before its preferences step and the sign-out. Any
/// screen still alive in that time can redraw (the erase itself ends the
/// route and drops the Undo offer, which Home watches) and read a record
/// that's gone, and reading a deleted record's relationship stops the app:
/// Home did, on a real phone and in `DeleteEverythingTests` (a UI test).
/// So while this `coversApp`, ContentView shows
/// `ErasingAccountView` in place of the tabs: every tab, and the Settings
/// sheet presented from them, is gone, and nothing on screen reads the
/// business's records. The erase starts only once that cover is up
/// (`coverShown`), and its state (the wait, what iCloud answered, what
/// failed) lives here, so it outlives the Settings screen that started it.
///
/// When it ends: everything gone, the sign-out shows the sign-in screen;
/// iCloud's data not here yet, nothing was deleted and the tabs come back;
/// anything left, the cover stays, saying what's left, with Try Again,
/// until a retry works or PlowR is opened again. The tabs never come back
/// over a part-finished erase in this launch: a record whose related
/// records were deleted could still be on screen.
@Observable
@MainActor
final class AccountErase {
    static let shared = AccountErase()

    enum Phase: Equatable {
        /// No erase: the app as usual.
        case idle
        /// Chosen: waiting for the cover to be on screen before deleting.
        case starting
        /// Deleting.
        case deleting
        /// Deleted here; waiting for iCloud to take the deletions.
        case removingFromICloud
        /// iCloud hasn't confirmed: said before the preferences step and the sign-out.
        case unconfirmed
        /// The store was empty before iCloud's data arrived: nothing was deleted.
        case notArrived
        /// These steps failed. Still signed in, so it can be tried again.
        case failed([AccountEraser.Failure])
    }

    /// What one Delete Everything needs, kept for a retry.
    struct Job {
        var eraser: AccountEraser
        /// The wait for iCloud, asked when the erase runs (nil: none).
        var wait: @MainActor () -> ICloudDeleteWait?
        var signOut: @MainActor () -> Void
    }

    private(set) var phase: Phase = .idle

    /// The tabs must not be on screen: an erase is under way, or ended
    /// part-finished.
    var coversApp: Bool { phase != .idle }

    @ObservationIgnored private var job: Job?
    /// What failed before iCloud's answer was said (`.unconfirmed`).
    @ObservationIgnored private var failuresBeforeAnswer: [AccountEraser.Failure] = []
    /// What an earlier try left, once one has ended part-finished: the
    /// tabs stay covered whatever a retry answers.
    @ObservationIgnored private var leftBefore: [AccountEraser.Failure]?
    /// The erase running, if any.
    @ObservationIgnored private(set) var running: Task<Void, Never>?

    /// Delete Everything was confirmed: covers the app. Nothing is deleted
    /// until the cover says it's up (`coverShown`).
    func start(_ job: Job) {
        guard phase == .idle else { return }
        self.job = job
        phase = .starting
    }

    /// The cover is on screen, so no screen can read the records: the erase runs.
    func coverShown() {
        guard phase == .starting, running == nil else { return }
        running = Task {
            await run()
            running = nil
        }
    }

    /// The erase, as Settings ran it before.
    func run() async {
        guard let job else { return }
        phase = .deleting
        let (erased, iCloud) = await job.eraser.eraseAllWaitingForICloud(job.wait()) {
            phase = .removingFromICloud
        }
        if iCloud == .notArrived {
            // Nothing was deleted: no preferences step, no sign-out.
            phase = .notArrived
        } else if iCloud.unconfirmed {
            // Said first, then the preferences step and the sign-out.
            failuresBeforeAnswer = erased.failures
            phase = .unconfirmed
        } else {
            finish(erased.failures)
        }
    }

    /// OK on "iCloud hasn't confirmed": the preferences step and the sign-out.
    func acknowledgeUnconfirmed() {
        guard phase == .unconfirmed else { return }
        finish(failuresBeforeAnswer)
    }

    /// OK on "your iCloud data isn't here yet": nothing was deleted, so the
    /// tabs come back; after an earlier try that deleted, what it left
    /// is shown again instead.
    func acknowledgeNotArrived() {
        guard phase == .notArrived else { return }
        if let leftBefore {
            phase = .failed(leftBefore)
        } else {
            job = nil
            phase = .idle
        }
    }

    /// Try again after a part-finished erase: the whole of Delete
    /// Everything again, as choosing it again in Settings did. The cover is
    /// already up.
    func retry() {
        guard case .failed = phase, job != nil else { return }
        phase = .starting
        coverShown()
    }

    private func finish(_ failures: [AccountEraser.Failure]) {
        guard let job else { return }
        let left = job.eraser.finishErase(failures, thenSignOut: job.signOut)
        failuresBeforeAnswer = []
        if left.isEmpty {
            // Signed out: the sign-in screen takes over.
            self.job = nil
            leftBefore = nil
            phase = .idle
        } else {
            leftBefore = left
            phase = .failed(left)
        }
    }

    /// The app's wait for iCloud (a Debug offline launch can stand one in,
    /// DemoLaunch.deleteWait).
    static func appWait() -> ICloudDeleteWait? {
        #if DEBUG
        if let wait = DemoLaunch.deleteWait { return wait }
        #endif
        return ICloudDeleteWait.forApp()
    }
}
