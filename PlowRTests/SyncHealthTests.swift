import CloudKit
import CoreData
import Foundation
import SwiftData
import Testing
import UIKit
@testable import PlowR

/// Whether PlowR's changes reach iCloud (SyncHealth), what Home and Settings
/// say about it, Delete Everything's wait for iCloud, and the screen shown
/// when the store can't open. Events are fed in: nothing here asks CloudKit.
@MainActor
struct SyncHealthTests {
    /// A SyncHealth on preferences of its own.
    @MainActor
    final class Health {
        let suite = "SyncHealthTests-\(UUID().uuidString)"
        let defaults: UserDefaults
        let health: SyncHealth

        init() throws {
            defaults = try #require(UserDefaults(suiteName: suite))
            health = SyncHealth(defaults: defaults)
        }

        deinit { UserDefaults.standard.removePersistentDomain(forName: suite) }
    }

    static let start = Date(timeIntervalSince1970: 1_800_000_000)

    static func at(_ hours: Double) -> Date { start.addingTimeInterval(hours * 3600) }

    static func export(_ hours: Double, ok: Bool, _ error: SyncError? = nil) -> SyncEvent {
        SyncEvent(kind: .exporting, started: at(hours) - 5, ended: at(hours), succeeded: ok, error: error)
    }

    static func importing(_ hours: Double, ok: Bool) -> SyncEvent {
        SyncEvent(kind: .importing, started: at(hours) - 5, ended: at(hours), succeeded: ok,
                  error: ok ? nil : SyncError(domain: CKError.errorDomain, code: CKError.Code.networkFailure.rawValue))
    }

    static let quota = SyncError(domain: CKError.errorDomain, code: CKError.Code.quotaExceeded.rawValue)
    static let offline = SyncError(domain: CKError.errorDomain, code: CKError.Code.networkUnavailable.rawValue)
    static let badRecord = SyncError(domain: CKError.errorDomain, code: CKError.Code.invalidArguments.rawValue)

    // MARK: Recording

    @Test func theFirstFailureSetsFailingSinceALaterOneKeepsItASuccessClearsIt() throws {
        let h = try Health()
        h.health.record(Self.export(0, ok: true))
        #expect(h.health.lastExport == Self.at(0))
        #expect(h.health.failingSince == nil)
        h.health.record(Self.export(1, ok: false, Self.offline))
        #expect(h.health.failingSince == Self.at(1))
        h.health.record(Self.export(2, ok: false, Self.quota))
        #expect(h.health.failingSince == Self.at(1))           // kept from the first
        #expect(h.health.exportFailure == Self.quota)          // the latest error
        #expect(h.health.lastExport == Self.at(0))
        h.health.record(Self.export(3, ok: true))
        #expect(h.health.failingSince == nil)
        #expect(h.health.exportFailure == nil)
        #expect(h.health.lastExport == Self.at(3))
        #expect(h.health.lastError?.error == Self.quota)       // still said in Settings
    }

    @Test func importsAreKeptApartFromUploads() throws {
        let h = try Health()
        h.health.record(Self.importing(1, ok: true))
        #expect(h.health.lastImport == Self.at(1))
        h.health.record(Self.importing(2, ok: false))
        #expect(h.health.lastImport == Self.at(1))
        #expect(h.health.failingSince == nil)                  // an import never blocks uploads
        #expect(h.health.lastError?.kind == .importing)
        #expect(h.health.lastError?.at == Self.at(2))
    }

    @Test func itSurvivesARelaunchAndForgetClearsIt() throws {
        let h = try Health()
        h.health.record(Self.export(0, ok: true))
        h.health.record(Self.importing(1, ok: true))
        h.health.record(Self.export(2, ok: false, Self.quota))
        let relaunched = SyncHealth(defaults: h.defaults)
        #expect(relaunched.lastExport == Self.at(0))
        #expect(relaunched.lastImport == Self.at(1))
        #expect(relaunched.failingSince == Self.at(2))
        #expect(relaunched.exportFailure == Self.quota)
        #expect(relaunched.lastError?.error == Self.quota)
        #expect(relaunched.latestExport == nil)                // this launch's only
        relaunched.forget()
        for key in SyncHealth.keys { #expect(h.defaults.object(forKey: key) == nil, "\(key)") }
        #expect(relaunched.lastExport == nil && relaunched.failingSince == nil)
    }

    /// A CloudKit error keeps only its codes: never the text, which can
    /// name a record.
    @Test func anErrorKeepsCodesNotContents() throws {
        let item = CKError(.quotaExceeded, userInfo: [NSLocalizedDescriptionKey: "Client Pat Doe, 1 Main St"])
        let partial = NSError(domain: CKError.errorDomain, code: CKError.Code.partialFailure.rawValue,
                              userInfo: [CKPartialErrorsByItemIDKey: [CKRecord.ID(recordName: "a"): item],
                                         NSLocalizedDescriptionKey: "Pat Doe"])
        let wrapped = NSError(domain: NSCocoaErrorDomain, code: 134_400, userInfo: [NSUnderlyingErrorKey: partial])
        let kept = SyncError(wrapped)
        #expect(kept.domain == CKError.errorDomain)
        #expect(kept.code == CKError.Code.partialFailure.rawValue)
        #expect(kept.itemCodes == [CKError.Code.quotaExceeded.rawValue])
        let saved = try JSONEncoder().encode(kept)
        let text = String(decoding: saved, as: UTF8.self)
        #expect(!text.contains("Pat"))
        #expect(kept.line == "iCloud is full")
    }

    // MARK: Which failures block

    @Test func iCloudFullBlocksAtOnceEvenInsideAPartialFailure() {
        let now = Self.at(0.1)
        let full = SyncHealth.blockage(of: Self.quota, failingSince: Self.at(0), now: now)
        #expect(full == .full)
        let hidden = SyncError(domain: CKError.errorDomain, code: CKError.Code.partialFailure.rawValue,
                               itemCodes: [CKError.Code.batchRequestFailed.rawValue, CKError.Code.quotaExceeded.rawValue])
        let inside = SyncHealth.blockage(of: hidden, failingSince: Self.at(0), now: now)
        #expect(inside == .full)
    }

    @Test func aLastingCloudKitErrorBlocksAtOnce() {
        let blockage = SyncHealth.blockage(of: Self.badRecord, failingSince: Self.at(0), now: Self.at(0.1))
        #expect(blockage == .notReaching)
    }

    @Test func transientErrorsBlockOnlyAfterADay() {
        let under = SyncHealth.blockage(of: Self.offline, failingSince: Self.at(0), now: Self.at(23.9))
        #expect(under == nil)
        let at = SyncHealth.blockage(of: Self.offline, failingSince: Self.at(0), now: Self.at(24))
        #expect(at == nil)
        let over = SyncHealth.blockage(of: Self.offline, failingSince: Self.at(0), now: Self.at(24.1))
        #expect(over == .notReaching)
        for code in SyncHealth.transientCodes {
            let error = SyncError(domain: CKError.errorDomain, code: code.rawValue)
            let early = SyncHealth.blockage(of: error, failingSince: Self.at(0), now: Self.at(1))
            #expect(early == nil, "\(code)")
        }
        #expect(SyncHealth.transientLimit == 24 * 60 * 60)
    }

    @Test func accountProblemsAreLeftToTheAccountCard() {
        let signedOut = SyncError(domain: CKError.errorDomain, code: CKError.Code.notAuthenticated.rawValue)
        let blockage = SyncHealth.blockage(of: signedOut, failingSince: Self.at(0), now: Self.at(1))
        #expect(blockage == nil)
    }

    /// The codes held back beyond the spec's transient list (account
    /// problems, and what iCloud sync retries by itself): each alone blocks
    /// nothing at once, and blocks once uploads have failed for over a day.
    @Test(arguments: [CKError.Code.notAuthenticated, .accountTemporarilyUnavailable, .serverRecordChanged,
                      .batchRequestFailed, .operationCancelled])
    func aCodeHandledElsewhereBlocksOnlyAfterADay(_ code: CKError.Code) {
        let error = SyncError(domain: CKError.errorDomain, code: code.rawValue)
        #expect(SyncHealth.blockage(of: error, failingSince: Self.at(0), now: Self.at(0.1)) == nil)
        #expect(SyncHealth.blockage(of: error, failingSince: Self.at(0), now: Self.at(23.9)) == nil)
        #expect(SyncHealth.blockage(of: error, failingSince: Self.at(0), now: Self.at(24.1)) == .notReaching)
    }

    /// A partial failure that named no items is judged by its own code.
    @Test func anEmptyPartialFailureBlocksOnlyAfterADay() {
        let error = SyncError(domain: CKError.errorDomain, code: CKError.Code.partialFailure.rawValue)
        #expect(error.itemCodes.isEmpty)
        #expect(SyncHealth.blockage(of: error, failingSince: Self.at(0), now: Self.at(0.1)) == nil)
        #expect(SyncHealth.blockage(of: error, failingSince: Self.at(0), now: Self.at(24.1)) == .notReaching)
    }

    @Test func nothingFailingBlocksNothing() {
        let none = SyncHealth.blockage(of: nil, failingSince: nil, now: Self.at(100))
        #expect(none == nil)
    }

    // MARK: Home and Settings

    @MainActor
    final class Status {
        let h: Health
        var account: CKAccountStatus = .available
        var opened = true
        var now = SyncHealthTests.at(0)
        lazy var status = ICloudStatus(check: { [unowned self] in account },
                                       databaseOpened: { [unowned self] in opened },
                                       health: h.health, defaults: h.defaults, notifications: NotificationCenter(),
                                       now: { [unowned self] in now })
        init() throws { h = try Health() }
    }

    @Test func theRedCardShowsWhileBlockedAndGoesAfterAnUpload() async throws {
        let s = try Status()
        await s.status.refresh()
        #expect(s.status.homeCard == nil)
        s.h.health.record(Self.export(0, ok: false, Self.quota))
        s.now = Self.at(1)
        guard case .blocked(let card) = s.status.homeCard else {
            Issue.record("no red card: \(String(describing: s.status.homeCard))")
            return
        }
        #expect(card.title == "iCloud is full")
        #expect(card.message.contains("since"))
        #expect(card.message.contains("Settings › your name › iCloud"))
        s.h.health.record(Self.export(2, ok: true))
        #expect(s.status.homeCard == nil)
    }

    @Test func noRedCardForATransientErrorUnderADay() async throws {
        let s = try Status()
        await s.status.refresh()
        s.h.health.record(Self.export(0, ok: false, Self.offline))
        s.now = Self.at(23)
        #expect(s.status.homeCard == nil)
        s.now = Self.at(25)
        guard case .blocked(let card) = s.status.homeCard else {
            Issue.record("no red card after a day")
            return
        }
        #expect(card.title == "Changes aren't reaching iCloud")
    }

    /// The account's card wins over the red card, which never shows beside
    /// it: signed out, uploads fail with `notAuthenticated` and would turn
    /// red after a day, with advice about a problem that isn't the one.
    @Test func theAccountCardWinsOverTheRedCard() async throws {
        let s = try Status()
        s.account = .noAccount
        await s.status.refresh()
        let signedOut = SyncError(domain: CKError.errorDomain, code: CKError.Code.notAuthenticated.rawValue)
        s.h.health.record(Self.export(0, ok: false, signedOut))
        s.now = Self.at(25)
        let warning = try #require(s.status.warning)
        #expect(s.status.blocked == nil)
        #expect(s.status.homeCard == .account(warning))
        // Even a full iCloud waits behind the account's card.
        s.h.health.record(Self.export(26, ok: false, Self.quota))
        #expect(s.status.homeCard == .account(warning))
        // Signed back in: the red card, and no account card beside it.
        s.account = .available
        await s.status.refresh()
        let card = s.status.homeCard
        #expect(card.map { if case .blocked = $0 { true } else { false } } == true)
    }

    @Test func noRedCardWithoutTheICloudDatabase() async throws {
        let s = try Status()
        s.h.health.record(Self.export(0, ok: false, Self.quota))
        s.opened = false
        await s.status.refresh()
        #expect(s.status.blocked == nil)
    }

    @Test func settingsSaysBackedUpOnlyAfterAnUploadWithNothingFailedSince() async throws {
        let s = try Status()
        await s.status.refresh()
        let none = s.status.summary
        #expect(none.kind == .unknown)
        #expect(none.title == "Syncing with iCloud")
        s.h.health.record(Self.export(0, ok: true))
        let backedUp = s.status.summary
        #expect(backedUp.kind == .backedUp)
        #expect(backedUp.title == "Data Backed Up to iCloud")
        s.h.health.record(Self.export(1, ok: false, Self.offline))
        s.now = Self.at(2)
        let retrying = s.status.summary
        #expect(retrying.kind == .unknown)
        #expect(retrying.title == "Syncing with iCloud")
        s.h.health.record(Self.export(3, ok: false, Self.quota))
        let blocked = s.status.summary
        #expect(blocked.kind == .problem)
        #expect(blocked.title == "iCloud is full")
        #expect(blocked.title != "Data Backed Up to iCloud")
    }

    @Test func settingsSaysNeverWithNoUpload() {
        #expect(SyncHealth.relative(nil) == "never")
        let now = Self.at(10)
        #expect(SyncHealth.relative(Self.at(9), now: now) != "never")
    }

    // MARK: Delete Everything waits for iCloud

    final class Clock {
        static let saved = Date(timeIntervalSince1970: 1_800_000_000)
        var now = Clock.saved
        var slept: TimeInterval = 0
        /// After this much waiting, an upload that started after the save ends.
        var uploadAt: TimeInterval?
        var upload: SyncEvent?
    }

    func wait(_ clock: Clock) -> ICloudDeleteWait {
        ICloudDeleteWait(latestUpload: { clock.upload }, now: { clock.now }, sleep: { seconds in
            clock.now += seconds
            clock.slept += seconds
            if let at = clock.uploadAt, clock.slept >= at {
                clock.upload = SyncEvent(kind: .exporting, started: Clock.saved.addingTimeInterval(1),
                                         ended: clock.now, succeeded: true)
            }
        })
    }

    @Test func theWaitEndsWhenAnUploadAfterTheSaveWorks() async {
        let clock = Clock()
        // An upload from before the save doesn't count.
        clock.upload = SyncEvent(kind: .exporting, started: Self.at(-1), ended: Self.at(-0.5), succeeded: true)
        clock.uploadAt = 3
        let outcome = await wait(clock).wait(forUploadAfter: Self.at(0))
        #expect(outcome == .confirmed)
        #expect(clock.slept >= 3 && clock.slept < ICloudDeleteWait.limit)
    }

    @Test func theWaitSaysWhenTheUploadFailed() async {
        let clock = Clock()
        clock.upload = SyncEvent(kind: .exporting, started: Self.at(0).addingTimeInterval(2), ended: Self.at(0.01),
                                 succeeded: false, error: Self.quota)
        let outcome = await wait(clock).wait(forUploadAfter: Self.at(0))
        #expect(outcome == .failed)
        #expect(outcome.unconfirmed)
    }

    @Test func theWaitTimesOutAfterAMinute() async {
        let clock = Clock()
        let outcome = await wait(clock).wait(forUploadAfter: Self.at(0))
        #expect(outcome == .timedOut)
        #expect(clock.slept >= ICloudDeleteWait.limit && clock.slept < ICloudDeleteWait.limit + 1)
        #expect(ICloudDeleteWait.limit == 60)
    }

    @Test func noWaitWithSyncOffOrNoICloudDatabase() {
        #expect(ICloudDeleteWait.applies(databaseOpened: true, syncOff: false, account: .available))
        #expect(!ICloudDeleteWait.applies(databaseOpened: true, syncOff: true, account: .available))
        #expect(!ICloudDeleteWait.applies(databaseOpened: false, syncOff: false, account: .available))
    }

    /// The iCloud database opens with no account too: signed out (or not
    /// known yet), there's no upload to wait for, so no wait and no
    /// "iCloud hasn't confirmed".
    @Test func noWaitUnlessTheICloudAccountIsAvailable() async throws {
        let s = try Status()
        for account in [CKAccountStatus.noAccount, .restricted, .temporarilyUnavailable, .couldNotDetermine] {
            s.account = account
            await s.status.refresh()
            #expect(ICloudDeleteWait.forApp(databaseOpened: true, syncOff: false, iCloud: s.status,
                                            health: s.h.health) == nil, "\(account)")
        }
        s.account = .available
        await s.status.refresh()
        #expect(ICloudDeleteWait.forApp(databaseOpened: true, syncOff: false, iCloud: s.status,
                                        health: s.h.health) != nil)
        #expect(ICloudDeleteWait.forApp(databaseOpened: true, syncOff: true, iCloud: s.status,
                                        health: s.h.health) == nil)
    }

    // MARK: A store that can't open

    struct OpenFailed: Error {}

    func open(verdict: StoreArchive.Verdict, archives: Bool = true, reopens: Bool = true,
              protectedData: Bool = true, spaceLow: Bool = false) -> (StoreOpening.Result<String>, archived: Bool) {
        var archived = false
        var localTries = 0
        let result: StoreOpening.Result<String> = StoreOpening.open(
            cloud: { () throws -> String in throw OpenFailed() },
            local: { () throws -> String in
                localTries += 1
                if localTries > 1, archived, reopens { return "new store" }
                throw OpenFailed()
            },
            verdict: { verdict },
            archive: {
                archived = archives
                return archives
            },
            problem: { StoreProblem.reason(for: $0, protectedDataAvailable: protectedData, spaceLow: spaceLow) })
        return (result, archived)
    }

    func problem(_ result: StoreOpening.Result<String>) -> StoreProblem? {
        if case .problem(let problem, _) = result { return problem }
        return nil
    }

    @Test func onlyAStoreThatCantBeMigratedIsArchivedAndReplaced() {
        let migrated = open(verdict: .cannotBeMigrated)
        #expect(migrated.archived)
        if case .opened(let store) = migrated.0 { #expect(store == "new store") } else { Issue.record("not opened") }
        let others: [StoreArchive.Verdict] = [.missing, .unreadable, .matchesModel, .opensWithoutICloud,
                                               .failedForAnotherReason(code: 1)]
        for verdict in others {
            let tried = open(verdict: verdict)
            #expect(!tried.archived, "\(verdict)")
            #expect(problem(tried.0) != nil, "\(verdict)")
        }
    }

    @Test func aFailedArchiveOrReopenIsAProblemNotAnEmptyApp() {
        #expect(problem(open(verdict: .cannotBeMigrated, archives: false).0) == .other)
        #expect(problem(open(verdict: .cannotBeMigrated, reopens: false).0) == .other)
    }

    @Test func eachVerdictGetsItsReason() {
        #expect(problem(open(verdict: .unreadable, protectedData: false).0) == .locked)
        #expect(problem(open(verdict: .failedForAnotherReason(code: NSFileWriteOutOfSpaceError)).0) == .full)
        #expect(problem(open(verdict: .failedForAnotherReason(code: 1), spaceLow: true).0) == .full)
        #expect(problem(open(verdict: .failedForAnotherReason(code: 1)).0) == .other)
        #expect(problem(open(verdict: .matchesModel).0) == .other)
        #expect(StoreProblem.locked.advice.contains("Unlock"))
        #expect(StoreProblem.full.advice.contains("space"))
    }

    @Test func theCloudStoreOpensFirstAndTheLocalOneIsTheFallback() {
        let cloud = StoreOpening.open(cloud: { "cloud" }, local: { "local" }, verdict: { .missing },
                                      archive: { false }, problem: { _ in .other })
        if case .opened(let store) = cloud { #expect(store == "cloud") } else { Issue.record("not opened") }
        let local = StoreOpening.open(cloud: nil, local: { "local" }, verdict: { .missing },
                                      archive: { false }, problem: { _ in .other })
        if case .opened(let store) = local { #expect(store == "local") } else { Issue.record("not opened") }
    }

    /// Try Again opens in place, and the launch work runs once, only then.
    @Test func tryAgainOpensInPlaceAndStartsUpOnce() throws {
        let container = try ModelContainer(for: Client.self,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
        container.mainContext.autosaveEnabled = false
        var opens = false
        var startUps = 0
        let store = OpenedStore(open: { opens ? .opened(container) : .problem(.locked, details: []) },
                                opened: { _ in startUps += 1 })
        store.tryOpening()
        #expect(store.container == nil)
        #expect(store.problem == .locked)
        #expect(startUps == 0)
        opens = true
        store.tryOpening()
        #expect(store.container != nil)
        #expect(store.problem == nil)
        store.tryOpening()
        #expect(startUps == 1)
    }

    /// Unlocking the phone tries again, with no view on screen (a
    /// background launch has none): OpenedStore watches for it itself.
    @Test func unlockingThePhoneOpensTheStoreWithoutAView() throws {
        let container = try ModelContainer(for: Client.self,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
        container.mainContext.autosaveEnabled = false
        let notifications = NotificationCenter()
        var unlocked = false
        var opens = 0
        var startUps = 0
        let store = OpenedStore(open: {
            opens += 1
            return unlocked ? .opened(container) : .problem(.locked, details: [])
        }, opened: { _ in startUps += 1 }, notifications: notifications)
        store.tryOpening()
        #expect(store.problem == .locked)
        unlocked = true
        notifications.post(name: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil)
        #expect(store.container != nil)
        #expect(startUps == 1)
        // Opened: it stops watching.
        notifications.post(name: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil)
        #expect(opens == 2)
    }
}
