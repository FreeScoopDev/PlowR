//
//  AccountEraseTests.swift
//  PlowRTests
//

import Foundation
import SwiftData
import Testing
@testable import PlowR

/// Delete Everything as the app runs it (AccountErase): from the moment
/// it's chosen until it has signed out, or for the rest of the launch if
/// it ended with something left, the tabs are covered (`coversApp`), so no
/// screen can read a deleted record. A screen that did stopped the app on
/// a real phone, while the erase waited for iCloud.
@MainActor
struct AccountEraseTests {
    typealias Account = AccountEraserTests.Account

    /// Whether the calendar step fails, changeable between tries.
    final class Calendar {
        var fails = false
    }

    private func job(_ account: Account, calendar: Calendar = Calendar(), wait: ICloudDeleteWait?,
                     signedOut: @escaping () -> Void) -> AccountErase.Job {
        var eraser = account.eraser()
        eraser.eraseCalendar = {
            if calendar.fails { throw CocoaError(.featureUnsupported) }
        }
        return AccountErase.Job(eraser: eraser, wait: { wait }, signOut: signedOut)
    }

    private func records(in account: Account) throws -> Int {
        try account.context.fetchCount(FetchDescriptor<Client>())
            + account.context.fetchCount(FetchDescriptor<Proposal>())
    }

    /// A wait that confirms on its first look after `looked` has run.
    private func confirmingWait(looked: @escaping () -> Void) -> ICloudDeleteWait {
        var uploads = SyncHealth.Uploads()
        return ICloudDeleteWait(uploads: { uploads }, sleep: { _ in
            looked()
            let now = Date()
            uploads.ended = [SyncEvent(kind: .exporting, started: now, ended: now, succeeded: true)]
        })
    }

    // Chosen: covered at once, and nothing is deleted until the cover is
    // up, however many turns the main actor takes; the cover's appearing
    // (`coverShown`) is what starts it.
    @Test func nothingIsDeletedBeforeTheCoverIsUp() async throws {
        let account = try Account()
        defer { account.removeFiles() }
        let erase = AccountErase()
        let before = try records(in: account)
        try #require(before > 0, "nothing to delete, so this test checks nothing")
        erase.start(job(account, wait: nil, signedOut: {}))
        #expect(erase.coversApp)
        for _ in 0..<10 { await Task.yield() }
        #expect(erase.running == nil)
        #expect(erase.phase == .starting)
        #expect(try records(in: account) == before)

        erase.coverShown()
        let running = try #require(erase.running)
        await running.value
        #expect(try records(in: account) == 0)
    }

    // The crash: covered all through the wait for iCloud, then signed out
    // and uncovered, for the sign-in screen.
    @Test func coveredThroughTheWaitForICloudUntilSignedOut() async throws {
        let account = try Account()
        defer { account.removeFiles() }
        let erase = AccountErase()
        var coveredWhileWaiting: Bool?
        var phaseWhileWaiting: AccountErase.Phase?
        var recordsWhileWaiting: Int?
        let wait = confirmingWait {
            coveredWhileWaiting = erase.coversApp
            phaseWhileWaiting = erase.phase
            recordsWhileWaiting = try? records(in: account)
        }
        var signedOut = false
        erase.start(job(account, wait: wait, signedOut: { signedOut = true }))
        erase.coverShown()
        let running = try #require(erase.running)
        await running.value
        #expect(recordsWhileWaiting == 0)
        #expect(coveredWhileWaiting == true)
        #expect(phaseWhileWaiting == .removingFromICloud)
        #expect(signedOut)
        #expect(erase.phase == .idle)
        #expect(!erase.coversApp)
    }

    // Something left: still signed in, and the tabs stay covered, saying
    // what's left, until Try Again works.
    @Test func aPartFinishedEraseStaysCoveredUntilARetryWorks() async throws {
        let account = try Account()
        defer { account.removeFiles() }
        let erase = AccountErase()
        let calendar = Calendar()
        calendar.fails = true
        var signedOut = false
        erase.start(job(account, calendar: calendar, wait: nil, signedOut: { signedOut = true }))
        erase.coverShown()
        await erase.running?.value
        let steps = erase.phase.failedSteps
        #expect(steps == [AccountEraser.calendarStep])
        #expect(erase.coversApp)
        #expect(!signedOut)
        #expect(account.defaults.object(forKey: "userRole") != nil)

        calendar.fails = false
        erase.retry()
        await erase.running?.value
        #expect(signedOut)
        #expect(erase.phase == .idle)
        #expect(!erase.coversApp)
    }

    // iCloud hasn't confirmed: said while still covered, and only then the
    // preferences step and the sign-out.
    @Test func unconfirmedIsSaidBeforeTheSignOut() async throws {
        let account = try Account()
        defer { account.removeFiles() }
        let erase = AccountErase()
        let wait = ICloudDeleteWait(uploads: { SyncHealth.Uploads() }, account: .couldNotDetermine, sleep: { _ in })
        var signedOut = false
        erase.start(job(account, wait: wait, signedOut: { signedOut = true }))
        erase.coverShown()
        await erase.running?.value
        #expect(erase.phase == .unconfirmed)
        #expect(erase.coversApp)
        #expect(!signedOut)
        erase.acknowledgeUnconfirmed()
        #expect(signedOut)
        #expect(!erase.coversApp)
    }

    // iCloud's data isn't here yet. That's only said with the store empty
    // (ICloudDeleteWait.notArrivedYet), so there are no records to count:
    // what's checked is that no step of the erase ran and no one was signed
    // out. After OK the tabs come back.
    @Test func notArrivedRunsNoStepAndUncovers() async throws {
        let account = try Account()
        defer { account.removeFiles() }
        let empty = try ModelContainer(for: Schema(PlowRApp.models),
                                       configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
        empty.mainContext.autosaveEnabled = false   // see ActiveRouteStoreTests.Harness
        var signedOut = false
        var job = job(account, wait: ICloudDeleteWait(uploads: { SyncHealth.Uploads() },
                                                      importSucceeded: { false }, sleep: { _ in }),
                      signedOut: { signedOut = true })
        job.eraser.context = empty.mainContext
        let erase = AccountErase()
        erase.start(job)
        erase.coverShown()
        await erase.running?.value
        #expect(erase.phase == .notArrived)
        #expect(erase.coversApp)
        #expect(account.crew.zoneDeletes == 0)
        #expect(!account.widgetCleared && !account.importPinsStopped)   // nothing ran
        #expect(account.defaults.object(forKey: "userRole") != nil)
        #expect(!signedOut)
        erase.acknowledgeNotArrived()
        #expect(erase.phase == .idle)
        #expect(!erase.coversApp)
    }

    // A retry after a part-finished erase that finds the store empty before
    // iCloud's data arrived doesn't bring the tabs back: the first try
    // deleted, and what it left is shown again.
    @Test func notArrivedOnARetryStaysCovered() async throws {
        let account = try Account()
        defer { account.removeFiles() }
        let calendar = Calendar()
        calendar.fails = true
        var imported = true
        var eraser = account.eraser()
        eraser.eraseCalendar = { if calendar.fails { throw CocoaError(.featureUnsupported) } }
        let erase = AccountErase()
        // The first try has no iCloud to wait for; the retry has one whose
        // data hasn't arrived.
        erase.start(AccountErase.Job(eraser: eraser, wait: {
            imported ? nil : ICloudDeleteWait(uploads: { SyncHealth.Uploads() }, importSucceeded: { false },
                                              sleep: { _ in })
        }, signOut: {}))
        erase.coverShown()
        await erase.running?.value
        #expect(erase.phase.failedSteps == [AccountEraser.calendarStep])

        imported = false
        erase.retry()
        await erase.running?.value
        #expect(erase.phase == .notArrived)
        erase.acknowledgeNotArrived()
        #expect(erase.phase.failedSteps == [AccountEraser.calendarStep])
        #expect(erase.coversApp)
    }

    // A second Delete Everything while one runs is ignored.
    @Test func oneEraseAtATime() async throws {
        let account = try Account()
        defer { account.removeFiles() }
        let erase = AccountErase()
        var first = 0
        var second = 0
        erase.start(job(account, wait: nil, signedOut: { first += 1 }))
        erase.start(job(account, wait: nil, signedOut: { second += 1 }))
        #expect(erase.phase == .starting)
        erase.coverShown()
        let running = try #require(erase.running)
        erase.coverShown()
        #expect(erase.running == running)
        // Ended before the test lets its store go.
        await running.value
        #expect(first == 1)
        #expect(second == 0)
    }
}

private extension AccountErase.Phase {
    /// The steps a failed erase left, or nil.
    var failedSteps: [String]? {
        if case .failed(let failures) = self { return failures.map(\.step) }
        return nil
    }
}
