import CloudKit
import Foundation
import SwiftData
import Testing
import UIKit
@testable import PlowR

/// Sending what a helper recorded (`CrewHelperSync`, `CrewOutbox`), through
/// `FakeCrewHelperEngine`: nothing here reaches iCloud.
@MainActor
struct CrewHelperSendTests {
    private typealias Sync = CrewHelperSyncTests
    private static let zone = CrewHelperSyncTests.zone
    static let me = CrewWriter(zone: zone, memberID: "_me", memberName: "Mike")

    /// A phone on a crew, with "Monday" (three stops) read, its files and
    /// clock the test's.
    @MainActor
    final class Phone {
        let harness: CrewHelperSyncTests.Harness
        private(set) var sync: CrewHelperSync
        let surfaces = FakeRouteSurfaces()
        var isFull = false
        /// What there is still room for then.
        var fitsWhenFull: (URL) -> Bool = { _ in false }
        /// Undos being waited on, and how to end one.
        private(set) var waits: [Duration] = []
        private var waiting: [CheckedContinuation<Void, Never>] = []

        var engine: FakeCrewHelperEngine { harness.engine }
        var outbox: CrewOutbox { sync.outbox }
        var company: String { sync.activeMembership?.companyName ?? "" }

        init(memberID: String = "_me", _ prepare: (CrewHelperSyncTests.Harness) -> Void = { _ in },
             change: (inout CrewMembership) -> Void = { _ in }) async throws {
            harness = try CrewHelperSyncTests.Harness()
            harness.now = Date(timeIntervalSince1970: 1_800_000_000)
            // iCloud knows who this is; a test may have it say otherwise.
            if !memberID.isEmpty { harness.engine.identity = CrewHelperIdentity(memberID: memberID, memberName: "Mike") }
            prepare(harness)
            sync = harness.sync()
            let write = harness.files.writeWork
            harness.files.writeWork = { [weak self] in
                if let self, self.isFull, !self.fitsWhenFull($1) { throw CocoaError(.fileWriteOutOfSpace) }
                try write($0, $1)
            }
            harness.sleep = { [weak self] duration in
                guard let self else { return }
                self.waits.append(duration)
                await withCheckedContinuation { self.waiting.append($0) }
            }
            let surfaces = self.surfaces
            harness.makeRouteStore = { [weak harness] in
                ActiveRouteStore(defaults: $1, surfaces: surfaces, sites: FakeSiteWatching(), recorder: $0, keys: .crew,
                                 savesAtStart: true, now: { harness?.now ?? .distantPast })
            }
            sync = try await harness.joined {
                $0.memberID = memberID
                $0.memberName = memberID.isEmpty ? "" : "Mike"
                change(&$0)
            }
            sync.start()
            await sync.refresh()
        }

        /// PlowR ended and opened again.
        func relaunch() async {
            reopen()
            await sync.refresh()
        }

        /// The same, with nothing read yet.
        func reopen() {
            sync.openRouteStore?.putAway()
            engine.stop()
            sync = harness.sync()
            sync.start()
        }

        var store: ActiveRouteStore { get throws { try #require(sync.openRouteStore) } }

        @discardableResult
        func startRoute() throws -> ActiveRouteStore {
            let context = try #require(sync.container?.mainContext)
            let route = try #require(try context.fetch(FetchDescriptor<PlowRoute>()).first { $0.name == "Monday" })
            for i in 0..<3 where route.sortedStops.count < 3 {
                let stop = RouteStop(order: i, customName: "Lot \(i)")
                context.insert(stop)
                stop.route = route
            }
            try context.save()
            let store = try self.store
            #expect(store.start(route))
            return store
        }

        /// Undo's 30 seconds pass, and every wait for them ends, one only
        /// just begun included.
        func undoRunsOut() async {
            await waitUntil("an Undo waited on") { !self.waiting.isEmpty }
            harness.now += 31
            for _ in 0..<40 {
                endWaits()
                try? await Task.sleep(for: .milliseconds(2))
            }
        }

        private func endWaits() {
            for one in waiting { one.resume() }
            waiting = []
        }

        func report(_ stop: String = "s", run: String = "r", member: String = "_me",
                    outcome: CrewStopReport.Outcome = .done, arrivedAt: Date? = nil, leftAt: Date? = nil) -> CrewStopReport {
            CrewStopReport(runID: run, stopID: stop, routeID: "route", clientID: "c", clientName: "Pat", address: "1 Main St",
                           outcome: outcome, finishedAt: harness.now, arrivedAt: arrivedAt, leftAt: leftAt, notes: "", memberID: member, memberName: "Mike",
                           appVersion: "2.2.0", revision: 1)
        }

        func state(_ name: String) -> CrewOutboxEntry.State? { outbox.entry(named: name)?.state }
        func status(_ name: String) -> CrewOutboxEntry.Status? {
            outbox.entry(named: name)?.status(on: sync.membership, at: harness.now)
        }

        func finish() {
            endWaits()
            harness.finish()
        }
    }

    /// Waits, at most some seconds, until something asked for elsewhere holds.
    static func until(_ what: String, _ holds: () -> Bool, _ location: SourceLocation = #_sourceLocation) async {
        for _ in 0..<4_000 where !holds() { try? await Task.sleep(for: .milliseconds(2)) }
        #expect(holds(), "\(what)", sourceLocation: location)
    }

    /// Long enough for anything already asked for to have happened.
    private static func settle() async { try? await Task.sleep(for: .milliseconds(80)) }

    private static func run(_ id: String, by member: String, ended: Bool = false) -> CrewRecord {
        let start = Date(timeIntervalSince1970: 1_799_999_000)
        return CrewRun(runID: id, routeID: "route", routeName: "Monday", memberID: member, memberName: "Pat",
                       startedAt: start, endedAt: ended ? start + 60 : nil, updatedAt: start).record
    }

    private static func receipt(_ report: String, at time: TimeInterval = 1_800_000_100, revision: Int = 1) -> CrewRecord {
        CrewReceipt(reportID: report, importedAt: Date(timeIntervalSince1970: time), serviceRecordID: "x",
                    problem: "changed after invoicing", revision: revision).record
    }

    // MARK: The last check, and the order

    @Test func theLastCheckLetsOutOnlyAHelpersOwnKinds() {
        func id(_ name: String, in zone: CrewZoneIdentity = Self.zone) -> CKRecord.ID {
            CKRecord.ID(recordName: name, zoneID: zone.zoneID)
        }
        for name in ["run-a", "report-a-b", "photo-a"] {
            #expect(CrewHelperOutgoing.allows(.saveRecord(id(name)), in: Self.zone))
            #expect(!CrewHelperOutgoing.allows(.deleteRecord(id(name)), in: Self.zone))
            // The same zone name under another owner is another crew's.
            #expect(!CrewHelperOutgoing.allows(.saveRecord(id(name, in: Sync.otherZone)), in: Self.zone))
        }
        for name in ["route-a", "stop-a", "service-a", "receipt-report-a-b", "business", "run-", "run", CKRecordNameZoneWideShare] {
            #expect(!CrewHelperOutgoing.allows(.saveRecord(id(name)), in: Self.zone), "\(name)")
        }
        for type in CrewRecordType.allCases {
            let own = CKRecord(recordType: type.rawValue, recordID: id(type.name("a")))
            #expect(CrewHelperOutgoing.allows(own, in: Self.zone) == [.run, .stopReport, .photo].contains(type), "\(type)")
            #expect(!CrewHelperOutgoing.allows(own, in: Sync.otherZone))
        }
        // A route under a run's name, and a run under a report's.
        #expect(!CrewHelperOutgoing.allows(CKRecord(recordType: "CrewRoute", recordID: id("run-a")), in: Self.zone))
        #expect(!CrewHelperOutgoing.allows(CKRecord(recordType: "CrewRun", recordID: id("report-a-b")), in: Self.zone))
    }

    @Test func photosWaitForEveryRunAndReportAndGoAFewAtATime() {
        let photos = (0..<5).map { "photo-\($0)" }
        #expect(CrewHelperOutgoing.next(of: photos + ["run-a", "report-a-b"]) == ["run-a", "report-a-b"])
        #expect(CrewHelperOutgoing.next(of: photos) == ["photo-0", "photo-1", "photo-2"])
        #expect(CrewHelperOutgoing.next(of: []).isEmpty)
    }

    @Test func iCloudsCodesAreReadAsWhatToDo() {
        let expected: [(CKError.Code, CrewHelperSendProblem)] = [
            (.networkFailure, .couldNotReach), (.networkUnavailable, .couldNotReach), (.serviceUnavailable, .couldNotReach),
            (.requestRateLimited, .couldNotReach), (.zoneBusy, .couldNotReach),
            (.accountTemporarilyUnavailable, .couldNotReach), (.notAuthenticated, .notSignedIn),
            (.serverRecordChanged, .changedOnServer), (.quotaExceeded, .ownersICloudFull),
            (.permissionFailure, .notPermitted), (.zoneNotFound, .zoneNotThere), (.userDeletedZone, .zoneNotThere),
            (.unknownItem, .recordNotThere), (.limitExceeded, .tooLarge), (.serverResponseLost, .answerLost),
            (.serverRejectedRequest, .other(code: CKError.Code.serverRejectedRequest.rawValue))
        ]
        for (code, problem) in expected { #expect(CrewHelperSendProblem(CKError(code)) == problem, "\(code.rawValue)") }
        #expect(CrewHelperSendProblem(CocoaError(.fileNoSuchFile)) == .other(code: CocoaError.fileNoSuchFile.rawValue))
    }

    // MARK: A run, sent

    /// Join, a whole run, an edit, and leaving: only a helper's three kinds
    /// go, only to the joined crew, and a held report never.
    @Test func aWholeRunSendsOnlyThisPhonesWork() async throws {
        let phone = try await Phone()
        defer { phone.finish() }
        phone.engine.sends = .saves
        let store = try phone.startRoute()
        await Self.until("the run queued") { phone.engine.queued.contains { $0.hasPrefix("run-") } }
        #expect(await phone.sync.sendNow() == .allSent)
        store.completeShownStop()
        #expect(await phone.sync.sendNow() == .allSent)
        #expect(!phone.engine.everQueued.contains { $0.hasPrefix("report-") })
        await phone.undoRunsOut()
        await Self.until("the report queued") { phone.engine.queued.contains { $0.hasPrefix("report-") } }
        #expect(await phone.sync.sendNow() == .allSent)
        let report = try #require(phone.outbox.entries().first { $0.report != nil })
        #expect(report.state == .sent && report.sentAt == phone.harness.now)
        try phone.outbox.add(CrewPhoto(photoID: "p", reportID: report.name, isBefore: true, takenAt: phone.harness.now),
                             picture: Data([9]), by: Self.me)
        try phone.outbox.edit(report: report.name, by: Self.me) { $0.notes = "Ice" }
        store.completeShownStop()
        store.completeShownStop()
        store.end()
        #expect(await phone.sync.sendNow() == .allSent)
        #expect(phone.outbox.entries().count == 5 && phone.outbox.entries().allSatisfy { $0.state == .sent })
        let before = phone.engine.batches.count
        #expect(await phone.sync.leave() == .left)
        await Self.settle()
        #expect(phone.engine.batches.count == before)

        let sent = phone.engine.batches.flatMap { $0 }
        #expect(Set(sent.map(\.recordType)) == ["CrewRun", "CrewStopReport", "CrewPhoto"])
        #expect(sent.allSatisfy { CrewHelperOutgoing.allows($0, in: Self.zone) })
        #expect(sent.allSatisfy { $0["memberID"] as? String == "_me" || $0.recordType == "CrewPhoto" })
        #expect(sent.last { $0.recordID.recordName == report.name }?["notes"] as? String == "Ice")
        #expect(sent.first { $0.recordType == "CrewPhoto" }?["image"] is CKAsset)
        for batch in phone.engine.sentNames {
            #expect(Set(batch.map { CrewHelperOutgoing.isPhoto($0) }).count == 1, "photos go by themselves")
        }
    }

    @Test func reportsGoBeforePhotos() async throws {
        let phone = try await Phone()
        defer { phone.finish() }
        phone.engine.sends = .saves
        try phone.outbox.save(phone.report("a"), by: Self.me)
        for id in 0..<4 {
            try phone.outbox.add(CrewPhoto(photoID: "\(id)", reportID: "report-r-a", isBefore: true, takenAt: phone.harness.now),
                                 picture: Data([9]), by: Self.me)
        }
        phone.harness.now += 1
        try phone.outbox.save(phone.report("b"), by: Self.me)
        #expect(await phone.sync.sendNow() == .allSent)
        #expect(phone.engine.sentNames.map(\.count) == [2, 3, 1])
        #expect(phone.engine.sentNames.first == ["report-r-a", "report-r-b"])
    }

    @Test func onlyICloudsAnswerMakesItSent() async throws {
        let phone = try await Phone()
        defer { phone.finish() }
        try phone.outbox.save(phone.report(), by: Self.me)
        #expect(await phone.sync.sendNow() == .stillWaiting)
        #expect(phone.state("report-r-s") == .waiting)
        // Back in a read: it says nothing about this version being saved.
        let back = Sync.ck(phone.report().record)
        phone.engine.handler?.handle(.fetched(records: [back], deletions: []))
        #expect(phone.state("report-r-s") == .waiting)
        #expect(phone.outbox.entry(named: "report-r-s")?.systemFields == CrewCloudRecord.systemFields(of: back))
        // Another crew's record of the same name is nothing of this one's.
        phone.engine.handler?.handle(.sent(saved: [Sync.ck(phone.report().record, in: Sync.otherZone)], failed: []))
        #expect(phone.state("report-r-s") == .waiting)
        phone.engine.handler?.handle(.sent(saved: [back], failed: []))
        #expect(phone.state("report-r-s") == .sent)
    }

    /// An edit made while the save was on its way goes too.
    @Test func workChangedWhileItWasSentIsSentAgain() async throws {
        let phone = try await Phone()
        defer { phone.finish() }
        phone.engine.sends = .saves
        try phone.outbox.save(phone.report(), by: Self.me)
        phone.engine.whileSending = {
            phone.engine.whileSending = nil
            try? phone.outbox.edit(report: "report-r-s", by: Self.me) { $0.notes = "Ice" }
        }
        #expect(await phone.sync.sendNow() == .allSent)
        #expect(phone.engine.batches.compactMap { $0.first?["notes"] as? String } == ["", "Ice"])
    }

    /// iCloud keeping a record differently must not send it for ever.
    @Test func aRecordICloudKeepsDifferentlyIsNotSentInALoop() async throws {
        let phone = try await Phone()
        defer { phone.finish() }
        phone.engine.sends = .saves
        try phone.outbox.save(phone.report(), by: Self.me)
        _ = phone.sync.record(named: "report-r-s")
        let kept = Sync.ck(phone.report().record)
        kept["notes"] = "Something else"
        phone.engine.handler?.handle(.sent(saved: [kept], failed: []))
        #expect(phone.outbox.entry(named: "report-r-s")?.problem == .couldNotSend)
        #expect(phone.state("report-r-s") == .waiting)
    }

    /// Work of another crew, another person, or Debug's stand-in.
    @Test func onlyTheMembershipsOwnWorkIsQueued() async throws {
        let phone = try await Phone()
        defer { phone.finish() }
        let others = [CrewWriter(zone: Sync.otherZone, memberID: "_me", memberName: ""),
                      CrewWriter(zone: Self.zone, memberID: "_you", memberName: ""),
                      CrewWriter(zone: Self.zone, memberID: CrewHelperSync.debugMemberID, memberName: "")]
        for (i, writer) in others.enumerated() {
            try phone.outbox.save(phone.report("\(i)", member: writer.memberID), by: writer)
        }
        try phone.outbox.save(phone.report("mine"), by: Self.me)
        await phone.sync.refresh()
        #expect(await phone.sync.sendNow() == .stillWaiting)
        #expect(Set(phone.engine.everQueued) == ["report-r-mine"])
        for i in 0..<3 { #expect(phone.sync.record(named: "report-r-\(i)") == nil) }
        #expect(phone.sync.record(named: "report-r-mine") != nil)
        #expect(phone.sync.record(named: "route-x") == nil)
    }

    /// Before iCloud has said who this is, Debug's stand-in records, and
    /// nothing of it is ever queued.
    @Test func theDebugStandInIsNeverTheSender() async throws {
        let phone = try await Phone(memberID: "")
        defer { phone.finish() }
        phone.sync.recordWithoutMemberID()
        try phone.startRoute().completeShownStop()
        phone.harness.now += 60
        #expect(phone.outbox.entries().count == 2)
        #expect(await phone.sync.sendNow() == .stillWaiting)
        #expect(phone.engine.everQueued.isEmpty)
    }

    /// The business's plan, and a version this one is too old for, stop a
    /// route from starting, never finished work from going.
    @Test func workIsSentWhateverTheBusinesssPlanOrVersion() async throws {
        let phone = try await Phone(change: {
            $0.crewActive = false
            $0.minimumAppVersion = "99.0"
        })
        defer { phone.finish() }
        #expect(phone.sync.status == .needsUpdate)
        phone.engine.sends = .saves
        try phone.outbox.save(phone.report(), by: Self.me)
        #expect(await phone.sync.sendNow() == .allSent)
        #expect(phone.state("report-r-s") == .sent)
    }

    // MARK: When it sends

    /// Nothing but the hold running out asks for this send.
    @Test func aReportIsQueuedWhenItsUndoRunsOut() async throws {
        let phone = try await Phone()
        defer { phone.finish() }
        let store = try phone.startRoute()
        store.completeShownStop()
        await Self.until("an Undo waited on") { !phone.waits.isEmpty }
        #expect(try #require(phone.waits.last) > .seconds(30) && #require(phone.waits.last) < .seconds(31))
        #expect(!phone.engine.everQueued.contains { $0.hasPrefix("report-") })
        await phone.undoRunsOut()
        await Self.until("the report queued") { phone.engine.queued.contains { $0.hasPrefix("report-") } }
    }

    @Test func anUndoneReportIsNeverSent() async throws {
        let phone = try await Phone()
        defer { phone.finish() }
        phone.engine.sends = .saves
        let store = try phone.startRoute()
        let stop = try #require(store.currentStopID)
        store.completeShownStop()
        await Self.until("an Undo waited on") { !phone.waits.isEmpty }
        #expect(store.undoLastCompletion(expecting: stop) == .undone)
        phone.harness.now += 31
        #expect(await phone.sync.sendNow() == .allSent)
        #expect(!phone.engine.everQueued.contains { $0.hasPrefix("report-") })
    }

    enum Start: CaseIterable { case relaunch, invitedAgain, fromNothing }

    /// Nothing relies on what the engine remembers.
    @Test(arguments: Start.allCases)
    func whatWaitsIsQueuedAgainAtEveryStart(_ start: Start) async throws {
        let phone = try await Phone()
        defer { phone.finish() }
        try phone.outbox.save(phone.report(), by: Self.me)
        await Self.until("queued") { phone.engine.queued == ["report-r-s"] }
        let starts = phone.engine.startedWith.count
        switch start {
        case .relaunch: await phone.relaunch()
        case .invitedAgain:
            phone.sync.received(Sync.invite())
            #expect(await phone.sync.join() == .joined)
            await phone.sync.refresh()
        case .fromNothing:
            phone.engine.fetches = [.events([.zoneDeleted(Self.zone)]), .events(Sync.fullRead())]
            await phone.sync.refresh()
        }
        #expect(phone.engine.startedWith.count == starts + 1)
        // The fake forgets its queue when stopped. Queued by the start
        // itself, not only once the read is over.
        #expect(phone.engine.queuedByFirstFetch.last == ["report-r-s"])
        #expect(phone.engine.queued == ["report-r-s"])
    }

    enum Next: CaseIterable { case holdEnds, nextStop }

    /// Done with PlowR in the background: iOS is asked for a moment, and the
    /// run goes in it. The report is held for Undo, and goes in the moment
    /// asked for when the hold ends, or at the next stop.
    @Test(arguments: Next.allCases)
    func aJobRecordedInTheBackgroundIsSentInTheTimeGiven(_ next: Next) async throws {
        let phone = try await Phone()
        defer { phone.finish() }
        phone.engine.sends = .saves
        let store = try phone.startRoute()
        #expect(await phone.sync.sendNow() == .allSent)
        var given = 0, returned = 0
        phone.harness.extraTime = {
            given += 1
            return { returned += 1 }
        }
        store.completeShownStop()
        let report = try #require(phone.outbox.entries().first { $0.report != nil }).name
        let run = try #require(phone.outbox.entries().first { $0.run != nil }).name
        await Self.until("the run sent, and the time returned") { phone.state(run) == .sent && returned > 0 && given == returned }
        #expect(phone.state(report) == .held)
        #expect(!phone.engine.everQueued.contains(report))
        let before = given
        switch next {
        case .holdEnds: await phone.undoRunsOut()
        case .nextStop: store.completeShownStop()
        }
        await Self.until("the report sent, and the time returned") { phone.state(report) == .sent && given == returned }
        #expect(given > before)
    }

    enum NotHeld: CaseIterable { case pass, lastStop }

    /// Nothing holds these: they go in the time given.
    @Test(arguments: NotHeld.allCases)
    func aReportNotHeldIsSentInTheTimeGiven(_ kind: NotHeld) async throws {
        let phone = try await Phone()
        defer { phone.finish() }
        phone.engine.sends = .saves
        let store = try phone.startRoute()
        if kind == .lastStop {
            store.completeShownStop()
            store.completeShownStop()
        }
        #expect(await phone.sync.sendNow() == .allSent)
        var given = 0, returned = 0
        phone.harness.extraTime = {
            given += 1
            return { returned += 1 }
        }
        switch kind {
        case .pass: _ = store.passCurrentStop(expecting: try #require(store.currentStopID))
        case .lastStop: store.completeShownStop()
        }
        await Self.until("everything sent, and the time returned") {
            returned > 0 && given == returned && phone.outbox.entries().allSatisfy { $0.state == .sent }
        }
        #expect(phone.outbox.entries().filter { $0.report != nil }.count == (kind == .pass ? 1 : 3))
    }

    @Test func comingToTheFrontAndReadingSendWhatWaits() async throws {
        let phone = try await Phone()
        defer { phone.finish() }
        try phone.outbox.save(phone.report(), by: Self.me)
        await Self.settle()
        phone.engine.sends = .saves
        phone.sync.appBecameActive()
        await Self.until("sent") { phone.state("report-r-s") == .sent }
        phone.harness.now += 1
        try phone.outbox.save(phone.report("t"), by: Self.me)
        await phone.sync.refresh()
        await Self.until("sent") { phone.state("report-r-t") == .sent }
    }

    // MARK: Send Now

    @Test func sendNowEndsWhateverICloudDoes() async throws {
        let phone = try await Phone { $0.timeout = .milliseconds(200) }
        defer { phone.finish() }
        try phone.outbox.save(phone.report(), by: Self.me)
        phone.engine.sends = .saves
        phone.engine.holdsSend = true
        #expect(await phone.sync.sendNow() == .stillWaiting)
        #expect(phone.state("report-r-s") == .waiting)
        // Not cancelled: its answer still counts.
        #expect(phone.engine.isRunning && phone.engine.isHolding)
        phone.engine.holdsSend = false
        phone.engine.release()
        await Self.until("sent") { phone.state("report-r-s") == .sent }
    }

    @Test func sendNowOnNoCrewIsNothing() async throws {
        let harness = try CrewHelperSyncTests.Harness()
        defer { harness.finish() }
        #expect(await harness.sync().sendNow() == .notAMember)
        #expect(harness.enginesMade == 0)
    }

    // MARK: After a read that took too long

    /// Recorded after it, with nothing else asked for: the engine starts
    /// again, once the last one has ended, while the read still hangs.
    @Test func workRecordedAfterAReadThatTookTooLongIsSent() async throws {
        let phone = try await Phone { $0.timeout = .milliseconds(300) }
        defer { phone.finish() }
        phone.engine.sends = .saves
        phone.engine.holdsFetch = true
        await phone.sync.refresh()
        #expect(!phone.engine.isRunning)
        let reads = phone.engine.fetchCount, starts = phone.engine.startedWith.count, waits = phone.engine.stopWaits
        try phone.outbox.save(phone.report(), by: Self.me)
        await Self.until("sent") { phone.state("report-r-s") == .sent }
        #expect(phone.engine.fetchCount == reads)
        #expect(phone.engine.startedWith.count == starts + 1 && phone.engine.startedWith.last == .some(Data([7])))
        #expect(phone.engine.stopWaits > waits)
        phone.engine.release()
    }

    /// Work that waited before it goes too: the read's own turn sees to it.
    @Test func workThatWaitedDuringAReadThatTookTooLongIsSent() async throws {
        let phone = try await Phone { $0.timeout = .milliseconds(300) }
        defer { phone.finish() }
        try phone.outbox.save(phone.report(), by: Self.me)
        await Self.until("queued") { phone.engine.queued == ["report-r-s"] }
        phone.engine.sends = .saves
        phone.engine.holdsFetch = true
        await phone.sync.refresh()
        #expect(phone.engine.isRunning)
        await Self.until("sent") { phone.state("report-r-s") == .sent }
        phone.engine.release()
    }

    /// An upload under way when the read's time runs out ends with the
    /// engine: it is tried again on the next one.
    @Test func anUploadEndedByAReadThatTookTooLongIsTriedAgain() async throws {
        // Long enough that a slow machine still saves the report well before the read's time runs out.
        let phone = try await Phone { $0.timeout = .seconds(3) }
        defer { phone.finish() }
        phone.engine.sends = .saves
        phone.engine.holdsFetch = true
        phone.engine.holdsSend = true
        phone.harness.extraTime = { {} }
        let starts = phone.engine.startedWith.count, sends = phone.engine.sendCount
        let read = Task { await phone.sync.refresh() }
        await Self.until("reading") { phone.engine.isHolding }
        try? await Task.sleep(for: .milliseconds(150))
        try phone.outbox.save(phone.report(), by: Self.me)
        await Self.until("uploading") { phone.engine.sendCount > sends }
        phone.engine.holdsSend = false
        await read.value
        #expect(phone.engine.startedWith.count == starts + 1)
        await Self.until("sent") { phone.state("report-r-s") == .sent }
        phone.engine.release()
    }

    @Test func sendNowSendsAfterAReadThatTookTooLong() async throws {
        // Send Now's own wait uses the same limit, so it is long enough for a slow machine.
        let phone = try await Phone { $0.timeout = .seconds(2) }
        defer { phone.finish() }
        phone.engine.sends = .saves
        phone.engine.holdsFetch = true
        await phone.sync.refresh()
        #expect(!phone.engine.isRunning)
        try phone.outbox.save(phone.report(), by: Self.me)
        let fetches = phone.engine.fetchCount
        #expect(await phone.sync.sendNow() == .allSent)
        #expect(phone.state("report-r-s") == .sent)
        // It asked for no read, which might hang again.
        #expect(phone.engine.fetchCount == fetches)
        phone.engine.release()
    }

    /// A send under way when the crew is left goes on with the engine of the
    /// crew joined since, not the one it began with.
    @Test func aSendGoesOnWithTheEngineThereIsNow() async throws {
        let phone = try await Phone()
        defer { phone.finish() }
        let first = phone.engine
        first.sends = .saves
        first.holdsSend = true
        phone.harness.extraTime = { {} }
        try phone.outbox.save(phone.report(), by: Self.me)
        await Self.until("sending") { first.isHolding }
        #expect(await phone.sync.leave(leavingJobs: true) == .left)

        let second = FakeCrewHelperEngine()
        second.identity = CrewHelperIdentity(memberID: "_me", memberName: "Mike")
        second.fetches = [.events(CrewHelperSyncTests.fullRead())]
        second.sends = .saves
        phone.harness.engine = second
        phone.sync.received(Sync.invite())
        #expect(await phone.sync.join() == .joined)
        await phone.sync.refresh()
        #expect(second.sendCount == 0)
        let before = first.sendCount
        first.release()
        await Self.until("sent") { phone.state("report-r-s") == .sent }
        #expect(second.sendCount > 0 && first.sendCount == before)
    }

    /// Handed to iCloud, with no answer yet: taken off now, it could stay
    /// there with nothing on the phone to say so.
    @Test func aPhotoOnItsWayCantBeTakenOff() async throws {
        let phone = try await Phone()
        defer { phone.finish() }
        phone.engine.sends = .saves
        try phone.outbox.save(phone.report(), by: Self.me)
        for id in ["p", "q"] {
            try phone.outbox.add(CrewPhoto(photoID: id, reportID: "report-r-s", isBefore: true, takenAt: phone.harness.now),
                                 picture: Data([9]), by: Self.me)
        }
        try phone.outbox.removePhoto("q", by: Self.me)
        #expect(phone.outbox.entry(named: "photo-q") == nil)
        var refusal: CrewOutboxRefusal?
        phone.engine.whileSending = { [outbox = phone.outbox, weak engine = phone.engine] in
            guard engine?.sentNames.last == ["photo-p"] else { return }
            do { try outbox.removePhoto("p", by: Self.me) } catch { refusal = error as? CrewOutboxRefusal }
        }
        phone.engine.refuses = ["photo-p": [.other(code: 1)]]
        _ = await phone.sync.sendNow()
        #expect(refusal == .alreadySent)
        // Refused by iCloud: not there, so it may go.
        phone.engine.whileSending = nil
        try phone.outbox.removePhoto("p", by: Self.me)
        #expect(phone.outbox.entry(named: "photo-p") == nil)
    }

    /// PlowR is ended with a photo on its way: opened again, it may be in
    /// iCloud, so it still can't be taken off, until iCloud says it isn't.
    @Test(arguments: [true, false])
    func aPhotoOnItsWayAtAKillCantBeTakenOff(_ isRefusedLater: Bool) async throws {
        let phone = try await Phone()
        defer { phone.finish() }
        phone.engine.sends = .saves
        phone.engine.refuses = ["photo-p": [.answerLost, .answerLost, .answerLost, .answerLost, .answerLost]]
        try phone.outbox.save(phone.report(), by: Self.me)
        try phone.outbox.add(CrewPhoto(photoID: "p", reportID: "report-r-s", isBefore: true, takenAt: phone.harness.now),
                             picture: Data([9]), by: Self.me)
        _ = await phone.sync.sendNow()
        #expect(phone.outbox.entry(named: "photo-p")?.isHandedOver == true)
        // What the next launch finds on file, with nothing in memory.
        let reopened = CrewOutbox(files: phone.outbox.files, now: { phone.harness.now })
        #expect(reopened.standing(of: try #require(reopened.jobPhotos(of: "report-r-s").first)) == .onItsWay)
        #expect(throws: CrewOutboxRefusal.alreadySent) { try reopened.removePhoto("p", by: Self.me) }
        #expect(throws: CrewOutboxRefusal.alreadySent) { try reopened.setLabel("Ice", ofPhoto: "p", by: Self.me) }
        phone.engine.refuses = isRefusedLater ? ["photo-p": [.other(code: 1)]] : [:]
        _ = await phone.sync.sendNow()
        #expect(phone.outbox.entry(named: "photo-p")?.isHandedOver == false)
        #expect((phone.state("photo-p") == .sent) == !isRefusedLater)
        if isRefusedLater { try phone.outbox.removePhoto("p", by: Self.me) }
    }

    /// No room to write down that it goes: it isn't sent, as nothing would
    /// say so after a kill.
    @Test func aPhotoThatCantBeMarkedIsNotSent() async throws {
        let phone = try await Phone()
        defer { phone.finish() }
        phone.engine.sends = .saves
        try phone.outbox.save(phone.report(), by: Self.me)
        #expect(await phone.sync.sendNow() == .allSent)
        try phone.outbox.add(CrewPhoto(photoID: "p", reportID: "report-r-s", isBefore: true, takenAt: phone.harness.now),
                             picture: Data([9]), by: Self.me)
        phone.isFull = true
        _ = await phone.sync.sendNow()
        #expect(phone.engine.inICloud["photo-p"] == nil)
        phone.isFull = false
        #expect(await phone.sync.sendNow() == .allSent)
        #expect(phone.engine.inICloud["photo-p"] != nil)
    }

    // MARK: What iCloud answers

    /// A stop that couldn't be serviced, sent with its times, then done on
    /// the way back with no arrival caught: iCloud keeps none of the pass.
    @Test func aDoneReportLeavesNothingOfThePassInICloud() async throws {
        let phone = try await Phone()
        defer { phone.finish() }
        phone.engine.sends = .saves
        let now = phone.harness.now
        try phone.outbox.save(phone.report(outcome: .cantService, arrivedAt: now - 600, leftAt: now - 60), by: Self.me)
        #expect(await phone.sync.sendNow() == .allSent)
        #expect(phone.engine.inICloud["report-r-s"]?["arrivedAt"] as? Date == now - 600)
        try phone.outbox.save(phone.report(), by: Self.me)
        #expect(await phone.sync.sendNow() == .allSent)
        let kept = try #require(phone.engine.inICloud["report-r-s"])
        #expect(kept["outcome"] as? String == CrewStopReport.Outcome.done.rawValue)
        #expect(kept["arrivedAt"] == nil && kept["leftAt"] == nil)
        #expect(phone.state("report-r-s") == .sent)
    }

    /// Saved or not, nobody knows: sent again, a few times at most.
    @Test(arguments: [1, 50])
    func aLostAnswerIsTriedAgain(_ times: Int) async throws {
        let phone = try await Phone()
        defer { phone.finish() }
        phone.engine.sends = .saves
        phone.engine.refuses = ["report-r-s": Array(repeating: .answerLost, count: times)]
        try phone.outbox.save(phone.report(), by: Self.me)
        #expect(await phone.sync.sendNow() == (times == 1 ? .allSent : .stillWaiting))
        #expect(phone.engine.batches.count == (times == 1 ? 2 : 4))
        #expect(phone.outbox.entry(named: "report-r-s")?.problem == nil)
    }

    @Test func aSaveThatGoesThroughEndsNotSignedIn() async throws {
        let phone = try await Phone()
        defer { phone.finish() }
        phone.engine.sends = .saves
        phone.engine.refuses = ["report-r-s": [.notSignedIn]]
        try phone.outbox.save(phone.report(), by: Self.me)
        _ = await phone.sync.sendNow()
        #expect(phone.sync.status == .needsICloud)
        let reads = phone.engine.fetchCount
        // The engine's own next try.
        try await phone.engine.sendNow()
        #expect(phone.state("report-r-s") == .sent)
        #expect(phone.sync.status == .upToDate(asOf: phone.harness.now))
        #expect(phone.engine.fetchCount == reads)
    }

    @Test func noConnectionLeavesItWaitingAndTheEngineTriesAgain() async throws {
        let phone = try await Phone()
        defer { phone.finish() }
        phone.engine.sends = .saves
        phone.engine.refuses = ["report-r-s": [.couldNotReach]]
        try phone.outbox.save(phone.report(), by: Self.me)
        #expect(await phone.sync.sendNow() == .stillWaiting)
        #expect(phone.status("report-r-s") == .waiting)
        #expect(phone.outbox.entry(named: "report-r-s")?.problem == nil)
        #expect(await phone.sync.sendNow() == .allSent)
    }

    /// iCloud's bookkeeping, this phone's fields.
    @Test func aRecordChangedInICloudIsSentAgainAsThisPhoneHasIt() async throws {
        let phone = try await Phone()
        defer { phone.finish() }
        phone.engine.sends = .saves
        let server = Sync.ck(phone.report().record)
        server["notes"] = "Someone else's"
        phone.engine.refuses = ["report-r-s": [.changedOnServer]]
        phone.engine.serverCopies = ["report-r-s": server]
        try phone.outbox.save(phone.report(), by: Self.me)
        #expect(await phone.sync.sendNow() == .allSent)
        #expect(phone.engine.sentNames == [["report-r-s"], ["report-r-s"]])
        #expect(phone.engine.batches.last?.first?["notes"] as? String == "")
        // Numbered above iCloud's copy, which said something else.
        var mine = phone.report()
        mine.revision = 2
        #expect(phone.outbox.entry(named: "report-r-s")?.report == mine)
    }

    @Test func aRecordAlwaysSaidToHaveChangedIsNotSentForEver() async throws {
        let phone = try await Phone()
        defer { phone.finish() }
        phone.engine.sends = .saves
        phone.engine.refuses = ["report-r-s": Array(repeating: .changedOnServer, count: 50)]
        phone.engine.serverCopies = ["report-r-s": Sync.ck(phone.report().record)]
        try phone.outbox.save(phone.report(), by: Self.me)
        #expect(await phone.sync.sendNow() == .stillWaiting)
        #expect(phone.engine.batches.count == 4)
        #expect(phone.outbox.entry(named: "report-r-s")?.problem == .couldNotSend)
    }

    /// Its bookkeeping can't be written: trying at once would never end.
    @Test func aFullDiskDoesNotSendTheSameThingForEver() async throws {
        let phone = try await Phone()
        defer { phone.finish() }
        phone.engine.sends = .saves
        try phone.outbox.save(phone.report(), by: Self.me)
        phone.engine.refuses = ["report-r-s": [.changedOnServer]]
        phone.engine.serverCopies = ["report-r-s": Sync.ck(phone.report().record)]
        phone.isFull = true
        #expect(await phone.sync.sendNow() == .stillWaiting)
        #expect(phone.engine.batches.count == 1)
        #expect(await phone.sync.sendNow() == .stillWaiting)   // saved, and not written down
        #expect(phone.engine.batches.count == 2)
        phone.isFull = false
        #expect(await phone.sync.sendNow() == .allSent)
        #expect(phone.state("report-r-s") == .sent)
    }

    /// Waiting, with why, tried again when PlowR is opened and not at every
    /// change made here.
    @Test(arguments: [(CrewHelperSendProblem.ownersICloudFull, CrewOutboxEntry.Problem.ownersICloudFull),
                      (.notPermitted, .notPermitted), (.other(code: 15), .couldNotSend), (.tooLarge, .couldNotSend)])
    func aRefusalWaitsForTheNextOpening(_ said: CrewHelperSendProblem, _ kept: CrewOutboxEntry.Problem) async throws {
        let phone = try await Phone()
        defer { phone.finish() }
        phone.engine.sends = .saves
        phone.engine.refuses = ["report-r-s": [said]]
        try phone.outbox.save(phone.report(), by: Self.me)
        #expect(await phone.sync.sendNow() == .stillWaiting)
        #expect(phone.outbox.entry(named: "report-r-s")?.problem == kept)
        #expect(phone.status("report-r-s") == .waiting)
        try phone.outbox.save(phone.report("t"), by: Self.me)
        await Self.until("the other queued") { phone.engine.queued.contains("report-r-t") }
        #expect(!phone.engine.queued.contains("report-r-s"))
        phone.sync.appBecameActive()
        await Self.until("sent") { phone.state("report-r-s") == .sent }
        #expect(phone.outbox.entry(named: "report-r-s")?.problem == nil)
        #expect(phone.engine.looks.isEmpty)
    }

    @Test func notSignedInSaysSo() async throws {
        let phone = try await Phone()
        defer { phone.finish() }
        phone.engine.sends = .saves
        phone.engine.refuses = ["report-r-s": [.notSignedIn]]
        try phone.outbox.save(phone.report(), by: Self.me)
        #expect(await phone.sync.sendNow() == .stillWaiting)
        #expect(phone.sync.status == .needsICloud)
        #expect(phone.status("report-r-s") == .waiting)
    }

    @Test(arguments: [CrewHelperSendProblem.zoneNotThere, .recordNotThere])
    func notThereAndTheCrewIsSendsItAgain(_ said: CrewHelperSendProblem) async throws {
        let phone = try await Phone()
        defer { phone.finish() }
        phone.engine.sends = .saves
        phone.engine.fetches = [.events(Sync.fullRead())]
        try phone.outbox.save(phone.report(), by: Self.me)
        try phone.outbox.keepBookkeeping(Data([1]), named: "report-r-s", in: Self.zone)
        phone.engine.refuses = ["report-r-s": [said]]
        _ = await phone.sync.sendNow()
        await Self.until("sent") { phone.state("report-r-s") == .sent }
        #expect(phone.engine.looks == [Self.zone])
        #expect(phone.sync.membership?.zoneCheck == nil)
    }

    /// iCloud saying "there" and still refusing asks once, not for ever.
    @Test func notThereAgainAndAgainAsksOnce() async throws {
        let phone = try await Phone()
        defer { phone.finish() }
        phone.engine.sends = .saves
        phone.engine.fetches = [.events(Sync.fullRead())]
        phone.engine.refuses = ["report-r-s": Array(repeating: .zoneNotThere, count: 50)]
        try phone.outbox.save(phone.report(), by: Self.me)
        await phone.sync.refresh()
        await Self.until("asked") { phone.engine.batches.count >= 2 }
        await Self.settle()
        #expect(phone.engine.looks.count == 1)
        #expect(phone.engine.batches.count < 5)
        #expect(phone.status("report-r-s") == .waiting)
    }

    @Test func notThereAndTheCrewIsGoneEndsItAndKeepsTheWork() async throws {
        let phone = try await Phone()
        defer { phone.finish() }
        phone.engine.sends = .saves
        phone.engine.look = .notThere
        phone.engine.refuses = ["report-r-s": [.zoneNotThere]]
        try phone.outbox.save(phone.report(), by: Self.me)
        _ = await phone.sync.sendNow()
        await Self.until("ended") { phone.sync.membership == nil }
        #expect(phone.sync.ending?.reason == .ended)
        #expect(phone.status("report-r-s") == .notSent)
    }

    @Test func notThereAndICloudCantSayChangesNothing() async throws {
        let phone = try await Phone()
        defer { phone.finish() }
        phone.engine.sends = .saves
        phone.engine.look = .couldNotAsk
        phone.engine.refuses = ["report-r-s": Array(repeating: .zoneNotThere, count: 20)]
        try phone.outbox.save(phone.report(), by: Self.me)
        _ = await phone.sync.sendNow()
        await Self.until("asked") { !phone.engine.looks.isEmpty }
        await Self.settle()
        #expect(phone.sync.membership?.zoneCheck == .owed)
        #expect(phone.status("report-r-s") == .waiting)
    }

    // MARK: Photos iCloud won't take

    private func picture(_ side: CGFloat) throws -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: side, height: side / 2), format: format).image { context in
            for i in 0..<40 {
                UIColor(hue: CGFloat(i) / 40, saturation: 1, brightness: 1, alpha: 1).setFill()
                context.fill(CGRect(x: CGFloat(i) * side / 40, y: 0, width: side / 40, height: side / 2))
            }
        }
        return try #require(image.jpegData(compressionQuality: 0.95))
    }

    @Test(arguments: [1, 2])
    func aPhotoTooLargeIsMadeSmallerOnce(_ refusals: Int) async throws {
        let phone = try await Phone()
        defer { phone.finish() }
        phone.engine.sends = .saves
        let picture = try picture(2_000)
        try phone.outbox.save(phone.report(), by: Self.me)
        try phone.outbox.add(CrewPhoto(photoID: "p", reportID: "report-r-s", isBefore: true, takenAt: phone.harness.now),
                             picture: picture, by: Self.me)
        phone.engine.refuses = ["photo-p": Array(repeating: .tooLarge, count: refusals)]
        // Given up on, it isn't waiting any more.
        #expect(await phone.sync.sendNow() == .allSent)
        let file = try Data(contentsOf: phone.harness.files.pictureFile(photoID: "p"))
        #expect(file.count < picture.count)
        #expect(PhotoSize.pixelSize(of: file) == CGSize(width: 1_200, height: 600))
        #expect(phone.engine.sentNames.filter { $0 == ["photo-p"] }.count == 2)
        #expect(phone.status("photo-p") == (refusals == 1 ? .sent : .notSent))
        #expect(phone.status("report-r-s") == .sent)
        await phone.relaunch()
        #expect(!phone.engine.queued.contains("photo-p"))
    }

    /// A photo's picture is gone: nothing goes without it.
    @Test func aPhotoWithNoPictureIsNotSent() async throws {
        let phone = try await Phone()
        defer { phone.finish() }
        try phone.outbox.save(phone.report(), by: Self.me)
        try phone.outbox.add(CrewPhoto(photoID: "p", reportID: "report-r-s", isBefore: true, takenAt: phone.harness.now),
                             picture: Data([9]), by: Self.me)
        #expect(phone.sync.record(named: "photo-p") != nil)
        try FileManager.default.removeItem(at: phone.harness.files.pictureFile(photoID: "p"))
        #expect(phone.sync.record(named: "photo-p") == nil)
        #expect(phone.outbox.entry(named: "photo-p")?.problem == .couldNotSend)
        // It never can be: it isn't waiting any more, after a relaunch either.
        phone.engine.sends = .saves
        #expect(await phone.sync.sendNow() == .allSent)
        #expect(phone.status("photo-p") == .notSent && phone.status("report-r-s") == .sent)
        await phone.relaunch()
        #expect(!phone.engine.queued.contains("photo-p"))
    }

    /// Its report's file is damaged: the list and the last look agree.
    @Test func aPhotoWhoseReportCantBeReadIsNotListed() async throws {
        let phone = try await Phone()
        defer { phone.finish() }
        try phone.outbox.save(phone.report(), by: Self.me)
        try phone.outbox.add(CrewPhoto(photoID: "p", reportID: "report-r-s", isBefore: true, takenAt: phone.harness.now),
                             picture: Data([9]), by: Self.me)
        #expect(phone.outbox.toSend(as: Self.me).map(\.name) == ["report-r-s", "photo-p"])
        try Data("{".utf8).write(to: phone.harness.files.outboxFolder.appending(path: "report-r-s.json"))
        #expect(phone.outbox.toSend(as: Self.me).isEmpty)
        #expect(phone.outbox.toSend(named: "photo-p", as: Self.me) == nil)
        // Recorded again, both go.
        try phone.outbox.save(phone.report(), by: Self.me)
        #expect(phone.outbox.toSend(as: Self.me).count == 2)
        #expect(phone.outbox.toSend(named: "photo-p", as: Self.me) != nil)
    }

    // MARK: What a read brings back

    @Test func aReceiptMarksItsJobReceivedAndNothingElse() async throws {
        let phone = try await Phone()
        defer { phone.finish() }
        phone.engine.sends = .saves
        try phone.outbox.save(phone.report(), by: Self.me)
        try phone.outbox.save(phone.report("t"), by: Self.me)
        #expect(await phone.sync.sendNow() == .allSent)
        phone.engine.handler?.handle(Sync.fetched([
            Self.receipt("report-r-s"), Self.receipt("report-x-y"), Self.receipt("report-../x"), Self.receipt("run-r"),
            phone.report("z", member: "_you").record,
            CrewPhoto(photoID: "q", reportID: "report-r-z", isBefore: true, takenAt: phone.harness.now).record
        ]))
        #expect(phone.status("report-r-s") == .received && phone.status("report-r-t") == .sent)
        #expect(phone.outbox.entries().count == 2)
        #expect(phone.sync.status != .stale(asOf: phone.harness.now, .couldNotStore))
        // The business's own note on it is on no helper's phone.
        let text = try String(decoding: Data(contentsOf: phone.harness.files.outboxFolder.appending(path: "report-r-s.json")),
                              as: UTF8.self)
        #expect(!text.contains("invoicing"))
    }

    /// The owner deleted the job, and one of its photos: here it still reads as
    /// received, and the photo as it did.
    @Test func whatTheBusinessDeletedStillReadsAsReceived() async throws {
        let phone = try await Phone()
        defer { phone.finish() }
        phone.engine.sends = .saves
        try phone.outbox.save(phone.report(), by: Self.me)
        try phone.outbox.add(CrewPhoto(photoID: "p", reportID: "report-r-s", isBefore: true, takenAt: phone.harness.now),
                             picture: Data("p".utf8), by: Self.me)
        #expect(await phone.sync.sendNow() == .allSent)
        let photo = try #require(phone.outbox.entry(named: "photo-p"))
        phone.engine.handler?.handle(Sync.fetched(["report-r-s", "photo-p"].map {
            CrewReceipt(reportID: $0, importedAt: phone.harness.now, serviceRecordID: "", problem: CrewReceipt.removed, revision: 1).record
        }))
        #expect(phone.status("report-r-s") == .received && phone.outbox.entry(named: "photo-p") == photo)
    }

    /// A device that knew of no job dismissed a later version it couldn't read: that
    /// is only sent. The receipt of the version the business has stands over that,
    /// whichever is heard first.
    @Test(arguments: [true, false])
    func aDismissedVersionIsNeverReceived(_ jobIsHeardFirst: Bool) async throws {
        let phone = try await Phone()
        defer { phone.finish() }
        phone.engine.sends = .saves
        try phone.outbox.save(phone.report(), by: Self.me)
        #expect(await phone.sync.sendNow() == .allSent)
        func hear(_ problem: String, _ revision: Int) {
            phone.engine.handler?.handle(Sync.fetched([
                CrewReceipt(reportID: "report-r-s", importedAt: phone.harness.now, serviceRecordID: problem.isEmpty ? "x" : "",
                            problem: problem, revision: revision).record
            ]))
        }
        if jobIsHeardFirst { hear("", 1) }
        hear(CrewReceipt.unreadable, 2)
        #expect(phone.status("report-r-s") == (jobIsHeardFirst ? .received : .sent))
        hear("", 1)
        #expect(phone.status("report-r-s") == .received && phone.outbox.entry(named: "report-r-s")?.isWithBusiness == true)
    }

    /// The zone lost a report the business hasn't said it has: this phone's copy
    /// goes again, by itself, and once only.
    @Test func aReportGoneWithNoReceiptIsSentAgain() async throws {
        let phone = try await Phone()
        defer { phone.finish() }
        let name = "report-r-s"
        phone.engine.sends = .saves
        var report = phone.report()
        report.revision = 2
        try phone.outbox.save(report, by: Self.me)
        #expect(await phone.sync.sendNow() == .allSent)
        func timesSent() -> Int { phone.engine.sentNames.joined().filter { $0 == name }.count }
        let version = try #require(phone.outbox.entry(named: name)?.report?.revision)
        // The business has only the version before this one.
        phone.engine.handler?.handle(Sync.fetched([Self.receipt(name, revision: version - 1)], deleted: [name]))
        phone.engine.handler?.handle(Sync.ended)
        #expect(phone.state(name) == .waiting && phone.outbox.entry(named: name)?.systemFields == nil)
        await Self.until("it is queued by itself") { phone.engine.queued == [name] }
        #expect(await phone.sync.sendNow() == .allSent)
        #expect(phone.state(name) == .sent && timesSent() == 2 && phone.outbox.entry(named: name)?.report?.revision == version)
        // Gone again with nothing said: not in this launch, and it isn't forgotten.
        phone.engine.handler?.handle(Sync.fetched([], deleted: [name, "report-../x", "report-r-other"]))
        phone.engine.handler?.handle(Sync.ended)
        await Self.settle()
        #expect(phone.state(name) == .sent && phone.engine.queued.isEmpty && phone.sync.membership?.reportsGone == [name])
        // Nor tidied, however long PlowR stays open.
        phone.harness.now += 8 * 24 * 60 * 60
        phone.engine.handler?.handle(Sync.ended)
        #expect(phone.state(name) == .sent)
        // iCloud doesn't tell of it twice: a read that ends well is enough.
        phone.engine.fetches = [.events([Sync.ended]), .events([])]
        await phone.relaunch()
        await Self.until("it goes after a relaunch") { timesSent() == 3 }
        #expect(phone.sync.membership?.reportsGone == [])
    }

    /// The business has it, said before or in the same read: that is how a
    /// report leaves the zone.
    @Test(arguments: [false, true])
    func aReportGoneWithItsReceiptStays(_ isSaidBefore: Bool) async throws {
        let phone = try await Phone()
        defer { phone.finish() }
        let name = "report-r-s"
        phone.engine.sends = .saves
        try phone.outbox.save(phone.report(), by: Self.me)
        #expect(await phone.sync.sendNow() == .allSent)
        if isSaidBefore { phone.engine.handler?.handle(Sync.fetched([Self.receipt(name)])) }
        phone.engine.handler?.handle(Sync.fetched(isSaidBefore ? [] : [Self.receipt(name)], deleted: [name]))
        // Nothing to decide: nothing is kept.
        #expect(phone.sync.membership?.reportsGone == [])
        phone.engine.handler?.handle(Sync.ended)
        await Self.settle()
        #expect(phone.engine.queued.isEmpty)
        #expect(phone.state(name) == .received && phone.engine.sentNames.joined().filter { $0 == name }.count == 1)
    }

    enum Away: CaseIterable { case ended, asleep }

    /// Away for over a week, PlowR ended or only asleep: the report isn't tidied
    /// before the read that says it is gone.
    @Test(arguments: Away.allCases)
    func aReportGoneWhileAwayIsSentAgain(_ away: Away) async throws {
        let phone = try await Phone()
        defer { phone.finish() }
        let name = "report-r-s"
        phone.engine.sends = .saves
        try phone.outbox.save(phone.report(), by: Self.me)
        #expect(await phone.sync.sendNow() == .allSent)
        phone.harness.now += 8 * 24 * 60 * 60
        phone.engine.fetches = [.events([Sync.fetched([], deleted: [name]), Sync.ended]), .events([])]
        if away == .ended { phone.reopen() }
        phone.sync.appBecameActive()
        #expect(phone.state(name) == .sent)
        await Self.until("it is sent again") { phone.engine.sentNames.joined().filter { $0 == name }.count == 2 }
        #expect(phone.state(name) == .sent)
    }

    /// iCloud was read, and said nothing of its going: it is tidied as ever. A
    /// read that failed says nothing either way.
    @Test func aReportStillThereIsTidiedAfterARead() async throws {
        let phone = try await Phone()
        defer { phone.finish() }
        let name = "report-r-s"
        phone.engine.sends = .saves
        try phone.outbox.save(phone.report(), by: Self.me)
        #expect(await phone.sync.sendNow() == .allSent)
        phone.harness.now += 8 * 24 * 60 * 60
        phone.engine.fetches = [.fails(.couldNotReach, after: [])]
        phone.sync.appBecameActive()
        await phone.sync.refresh()
        #expect(phone.state(name) == .sent)
        phone.engine.fetches = [.events([Sync.ended])]
        await phone.sync.refresh()
        #expect(phone.outbox.entries().isEmpty)
    }

    enum ReceiptGone: CaseIterable { case together, after, before }

    /// Off for months: the report and its receipt were both deleted meanwhile, and
    /// this phone never saw the receipt. The business had it.
    @Test(arguments: ReceiptGone.allCases, [false, true])
    func aReportWhoseReceiptIsGoneTooStays(_ order: ReceiptGone, _ isReopened: Bool) async throws {
        let phone = try await Phone()
        defer { phone.finish() }
        let name = "report-r-s", receipt = "receipt-report-r-s"
        phone.engine.sends = .saves
        try phone.outbox.save(phone.report(), by: Self.me)
        try phone.outbox.save(phone.report("t"), by: Self.me)
        #expect(await phone.sync.sendNow() == .allSent)
        let deletions = switch order {
        case .together: [[name, receipt, "report-r-t"]]
        case .after: [[name, "report-r-t"], [receipt]]
        case .before: [[receipt], [name, "report-r-t"]]
        }
        let events = deletions.map { Sync.fetched([], deleted: $0) } + [Sync.ended]
        phone.engine.handler?.handle(events[0])
        if isReopened {
            // PlowR ended between the two: iCloud goes on from there.
            phone.engine.handler?.handle(.stateUpdate(Data([2])))
            phone.engine.sends = .nothing
            phone.engine.fetches = [.events(Array(events.dropFirst())), .events([])]
            await phone.relaunch()
            #expect(phone.engine.startedWith.last == .some(Data([2])))
        } else {
            for event in events.dropFirst() { phone.engine.handler?.handle(event) }
        }
        // The other one's receipt wasn't said to be gone.
        await Self.until("the other is queued") { phone.engine.queued == ["report-r-t"] }
        #expect(phone.state(name) == .sent)
    }

    /// The receipt's going was said in one read, and the report's in the next: the
    /// business had it all the same, and nothing is left to decide.
    @Test func aReportGoneAReadAfterItsReceiptStays() async throws {
        let phone = try await Phone()
        defer { phone.finish() }
        let name = "report-r-s"
        phone.engine.sends = .saves
        try phone.outbox.save(phone.report(), by: Self.me)
        #expect(await phone.sync.sendNow() == .allSent)
        for gone in ["receipt-" + name, name] {
            phone.engine.handler?.handle(Sync.fetched([], deleted: [gone]))
            phone.engine.handler?.handle(Sync.ended)
        }
        await Self.settle()
        #expect(phone.state(name) == .sent && phone.engine.queued.isEmpty && phone.sync.membership?.reportsGone == [])
    }

    /// A change the business never had goes, whatever became of the receipt for
    /// the version before it.
    @Test func aChangeStillGoesWhenItsReceiptIsGone() async throws {
        let phone = try await Phone()
        defer { phone.finish() }
        let name = "report-r-s"
        phone.engine.sends = .saves
        try phone.outbox.save(phone.report(), by: Self.me)
        #expect(await phone.sync.sendNow() == .allSent)
        var changed = phone.report()
        changed.notes = "Gate locked"
        try phone.outbox.save(changed, by: Self.me)
        phone.engine.handler?.handle(Sync.fetched([], deleted: [name, "receipt-" + name]))
        phone.engine.handler?.handle(Sync.ended)
        #expect(await phone.sync.sendNow() == .allSent)
        #expect(phone.engine.sentNames.joined().filter { $0 == name }.count == 2)
        // That one lost as well: its receipt was never heard of.
        phone.engine.handler?.handle(Sync.fetched([], deleted: [name]))
        phone.engine.handler?.handle(Sync.ended)
        #expect(phone.state(name) == .waiting)
    }

    enum CutShort: CaseIterable { case tookTooLong, ended }

    /// A read says a report is gone, and is cut short, by its time or with PlowR:
    /// the next goes on from where it was, and the report is still sent again, but
    /// only once a read has ended well.
    @Test(arguments: CutShort.allCases)
    func aReadCutShortGoesOnAndAReportGoneIsStillSentAgain(_ cut: CutShort) async throws {
        let phone = try await Phone { $0.timeout = .milliseconds(300) }
        defer { phone.finish() }
        let name = "report-r-s"
        func kept() -> CrewMembership? { phone.harness.files.readMembership().membership }
        func timesSent() -> Int { phone.engine.sentNames.joined().filter { $0 == name }.count }
        phone.engine.sends = .saves
        try phone.outbox.save(phone.report(), by: Self.me)
        #expect(await phone.sync.sendNow() == .allSent)
        phone.engine.holdsFetch = true
        let sync = phone.sync
        let read = Task { await sync.refresh() }
        await Self.until("reading") { phone.engine.isHolding }
        // Another helper's isn't this phone's to decide.
        phone.engine.handler?.handle(Sync.fetched([], deleted: [name, "report-r-other"]))
        #expect(kept()?.reportsGone == [name] && kept()?.engineState != Data([2]))
        phone.engine.handler?.handle(.stateUpdate(Data([2])))
        #expect(kept()?.reportsGone == [name] && kept()?.engineState == Data([2]))
        phone.engine.holdsFetch = false
        if cut == .ended {
            // Nothing more of it, so that the last PlowR writes nothing over the next one's.
            phone.engine.fetches = [.fails(.couldNotReach)]
            phone.engine.release()
        }
        await read.value
        phone.engine.release()
        await Self.settle()
        #expect(phone.engine.isRunning == (cut == .ended) && phone.state(name) == .sent)
        phone.engine.fetches = [.fails(.couldNotReach, after: [.stateUpdate(Data([3]))]), .events([Sync.ended]), .events([])]
        if cut == .ended { phone.reopen() }
        await phone.sync.refresh()
        #expect(phone.engine.startedWith.last == .some(Data([2])))
        await phone.sync.refresh()
        await Self.until("it is sent again") { timesSent() == 2 }
        #expect(phone.state(name) == .sent && kept()?.reportsGone == [] && kept()?.engineState == Data([3]))
    }

    /// Not decided by a read that failed.
    @Test func aReportGoneWaitsForAReadThatEndsWell() async throws {
        let phone = try await Phone()
        defer { phone.finish() }
        let name = "report-r-s"
        phone.engine.sends = .saves
        try phone.outbox.save(phone.report(), by: Self.me)
        #expect(await phone.sync.sendNow() == .allSent)
        phone.engine.fetches = [.fails(.couldNotReach, after: [Sync.fetched([], deleted: [name])]), .events([Sync.ended])]
        await phone.sync.refresh()
        #expect(phone.state(name) == .sent && phone.sync.membership?.reportsGone == [name])
        await phone.sync.refresh()
        await Self.until("it is sent again") { phone.engine.sentNames.joined().filter { $0 == name }.count == 2 }
    }

    /// Everything must be read again meanwhile, or the invite is accepted again:
    /// that read says nothing of what was deleted before.
    @Test(arguments: [false, true])
    func aReportGoneIsRememberedThroughAReadFromNothing(_ joinsAgain: Bool) async throws {
        let phone = try await Phone()
        defer { phone.finish() }
        let name = "report-r-s"
        phone.engine.sends = .saves
        try phone.outbox.save(phone.report(), by: Self.me)
        #expect(await phone.sync.sendNow() == .allSent)
        phone.engine.handler?.handle(Sync.fetched([], deleted: [name]))
        phone.engine.fetches = [.events(Sync.fullRead())]
        if joinsAgain {
            phone.sync.received(Sync.invite())
            #expect(await phone.sync.join() == .joined)
        } else {
            phone.harness.writesFail = true
            phone.engine.handler?.handle(Sync.fetched([Sync.business()]))
            phone.harness.writesFail = false
        }
        await phone.sync.refresh()
        #expect(phone.engine.startedWith.last == .some(nil))
        await Self.until("it is sent again") { phone.engine.sentNames.joined().filter { $0 == name }.count == 2 }
    }

    enum Back: CaseIterable { case read, saved }

    /// Deleted, and then in the zone again: read there, or saved from here.
    @Test(arguments: Back.allCases)
    func aReportThatComesBackIsNotSentAgain(_ back: Back) async throws {
        let phone = try await Phone()
        defer { phone.finish() }
        let name = "report-r-s"
        phone.engine.sends = .saves
        try phone.outbox.save(phone.report(), by: Self.me)
        #expect(await phone.sync.sendNow() == .allSent)
        phone.engine.handler?.handle(Sync.fetched([], deleted: [name]))
        #expect(phone.sync.membership?.reportsGone == [name])
        switch back {
        case .read: phone.engine.handler?.handle(Sync.fetched([phone.report().record]))
        case .saved:
            var changed = phone.report()
            changed.notes = "Gate locked"
            try phone.outbox.save(changed, by: Self.me)
            #expect(await phone.sync.sendNow() == .allSent)
        }
        #expect(phone.sync.membership?.reportsGone == [])
        phone.engine.handler?.handle(Sync.ended)
        await Self.settle()
        #expect(phone.state(name) == .sent && phone.engine.queued.isEmpty)
    }

    enum GoneEnding: CaseIterable { case removed, leaving, leftAnyway, signedOut, otherAccount }

    /// Heard to be gone, and the crew ends, or the Apple Account goes, before a
    /// read has ended well: it may be the last copy, so it stays and is named. On a
    /// full phone too, once there is room.
    @Test(arguments: GoneEnding.allCases, [false, true])
    func aReportGoneBeforeAnEndingIsKeptAndNamed(_ ending: GoneEnding, _ isFull: Bool) async throws {
        let phone = try await Phone()
        defer { phone.finish() }
        let name = "report-r-s"
        phone.engine.sends = .saves
        try phone.outbox.save(phone.report(), by: Self.me)
        #expect(await phone.sync.sendNow() == .allSent)
        phone.engine.sends = .nothing
        phone.engine.handler?.handle(Sync.fetched([], deleted: [name]))
        #expect(phone.state(name) == .sent && !phone.sync.isWorkWaiting)
        phone.isFull = isFull
        phone.engine.fetches = [.fails(.couldNotReach)]
        switch ending {
        case .removed:
            phone.engine.look = .notThere
            phone.engine.handler?.handle(.zoneDeleted(Self.zone))
            await Self.until("ended") { phone.sync.activeMembership == nil }
        case .leaving:
            if !isFull {
                guard case .jobsWaiting(let left) = await phone.sync.leave() else { return #expect(Bool(false), "asked") }
                #expect(left.jobs == 1)
            }
            #expect(await phone.sync.leave(leavingJobs: !isFull) == (isFull ? .couldNotRemove : .left))
        case .leftAnyway: #expect(await phone.sync.leave(leavingJobs: true) == (isFull ? .couldNotRemove : .left))
        case .signedOut, .otherAccount:
            phone.engine.identity = ending == .signedOut ? nil : CrewHelperIdentity(memberID: "_you", memberName: "Robin")
            phone.engine.handler?.handle(ending == .signedOut ? .signedOut : .switchedAccounts)
        }
        if isFull {
            #expect(phone.state(name) == .sent)
            phone.isFull = false
            phone.engine.fetches = [.events(Sync.fullRead())]
            phone.sync.appBecameActive()
            await phone.sync.refresh()
        }
        #expect(phone.state(name) == .waiting)
        switch ending {
        case .removed, .leaving, .leftAnyway:
            #expect(phone.sync.membership == nil && phone.sync.unsent.map(\.jobs) == [1])
        case .signedOut, .otherAccount:
            if ending == .otherAccount {
                await phone.sync.refresh()
                await Self.until("asked about") { phone.sync.unsent.map(\.jobs) == [1] }
            }
        }
    }

    /// It can't be written: everything is read again, but no deletion is, so this
    /// phone remembers.
    @Test func aReportGoneOnAFullDiskIsSentLater() async throws {
        let phone = try await Phone()
        defer { phone.finish() }
        let name = "report-r-s"
        phone.engine.sends = .saves
        try phone.outbox.save(phone.report(), by: Self.me)
        #expect(await phone.sync.sendNow() == .allSent)
        phone.engine.fetches = [.events(Sync.fullRead() + [Sync.ended])]
        phone.isFull = true
        phone.engine.handler?.handle(Sync.fetched([], deleted: [name]))
        phone.engine.handler?.handle(Sync.ended)
        #expect(phone.state(name) == .sent)
        phone.isFull = false
        await phone.sync.refresh()
        await phone.sync.refresh()
        await Self.until("it is sent again") { phone.engine.sentNames.joined().filter { $0 == name }.count == 2 }
    }

    /// Another person's, recorded on this phone before: it isn't this one's to send,
    /// and may be the last copy. It is asked about, as theirs.
    @Test func anothersReportGoneIsAskedAboutAndNotSent() async throws {
        let phone = try await Phone()
        defer { phone.finish() }
        let you = CrewWriter(zone: Self.zone, memberID: "_you", memberName: "Pat")
        try phone.outbox.save(phone.report(member: "_you"), by: you)
        try phone.outbox.confirm(phone.report(member: "_you").record, systemFields: Data([1]), as: you)
        phone.engine.sends = .saves
        phone.engine.handler?.handle(Sync.fetched([], deleted: ["report-r-s"]))
        #expect(phone.sync.workAtRisk.jobs == [.init(companyName: phone.company, count: 1, whose: .another)])
        phone.engine.handler?.handle(Sync.ended)
        #expect(phone.outbox.entry(named: "report-r-s")?.memberID == "_you" && phone.status("report-r-s") == .notSent)
        #expect(phone.sync.unsent.map(\.whose) == [.another] && phone.sync.unsent.map(\.jobs) == [1])
        #expect(phone.sync.workAtRisk.jobs == [.init(companyName: phone.company, count: 1, whose: .another)])
        _ = await phone.sync.sendNow()
        #expect(!phone.engine.everQueued.contains("report-r-s") && phone.engine.sentNames.joined().isEmpty)
    }

    /// Heard to be gone, and no read has ended since: a delete would take what may be
    /// the last copy, so its screen counts it. Not one the business had.
    @Test func aReportGoneAndUndecidedIsAtRisk() async throws {
        let phone = try await Phone()
        defer { phone.finish() }
        phone.engine.sends = .saves
        try phone.outbox.save(phone.report(), by: Self.me)
        try phone.outbox.save(phone.report("t"), by: Self.me)
        #expect(await phone.sync.sendNow() == .allSent)
        #expect(phone.sync.workAtRisk == CrewWorkAtRisk())
        phone.engine.handler?.handle(Sync.fetched([], deleted: ["report-r-s", "report-r-t", "receipt-report-r-t"]))
        #expect(phone.sync.membership?.reportsGone.count == 2)
        #expect(phone.sync.workAtRisk == CrewWorkAtRisk(jobs: [.init(companyName: phone.company, count: 1)]))
        // Asking changed nothing.
        #expect(phone.state("report-r-s") == .sent && !phone.sync.isWorkWaiting)
        // The last try before a delete sends it.
        await phone.sync.trySendingFirst()
        #expect(phone.engine.sentNames.joined().filter { $0 == "report-r-s" }.count == 2)
        #expect(phone.sync.workAtRisk == CrewWorkAtRisk())
    }

    /// The Apple Account goes: what was heard is settled then, and not kept.
    @Test func nothingIsLeftGoneOnceTheAccountHasGone() async throws {
        let phone = try await Phone()
        defer { phone.finish() }
        phone.engine.sends = .saves
        try phone.outbox.save(phone.report(), by: Self.me)
        #expect(await phone.sync.sendNow() == .allSent)
        phone.engine.handler?.handle(Sync.fetched([], deleted: ["report-r-s"]))
        phone.engine.identity = nil
        phone.engine.handler?.handle(.signedOut)
        #expect(phone.sync.membership?.accountChanged == true && phone.sync.membership?.reportsGone == [])
        #expect(phone.state("report-r-s") == .waiting)
    }

    /// Another Apple Account, and the phone still full through a whole read as the
    /// next person: it is named once there is room.
    @Test func anothersReportGoneOnAFullPhoneIsNamedOnceThereIsRoom() async throws {
        let phone = try await Phone()
        defer { phone.finish() }
        let name = "report-r-s"
        phone.engine.sends = .saves
        try phone.outbox.save(phone.report(), by: Self.me)
        #expect(await phone.sync.sendNow() == .allSent)
        phone.engine.handler?.handle(Sync.fetched([], deleted: [name]))
        phone.isFull = true
        phone.engine.identity = CrewHelperIdentity(memberID: "_you", memberName: "Robin")
        phone.engine.fetches = [.events(Sync.fullRead() + [Sync.ended]), .events(Sync.fullRead() + [Sync.ended])]
        phone.engine.handler?.handle(.switchedAccounts)
        await phone.sync.refresh()
        await phone.sync.refresh()
        #expect(phone.state(name) == .sent && phone.sync.membership?.reportsGone == [name])
        phone.isFull = false
        phone.engine.fetches = [.events(Sync.fullRead() + [Sync.ended])]
        phone.sync.appBecameActive()
        await phone.sync.refresh()
        await Self.until("asked about") { phone.sync.unsent.map(\.whose) == [.another] }
        #expect(phone.outbox.entry(named: name)?.memberID == "_me" && phone.status(name) == .notSent)
        #expect(phone.engine.sentNames.joined().filter { $0 == name }.count == 1)
    }

    /// The first read brings the receipts before iCloud has said who this is.
    @Test func aReceiptCountsBeforeThisPersonIsKnown() async throws {
        let phone = try await Phone(memberID: "")
        defer { phone.finish() }
        try phone.outbox.save(phone.report(), by: Self.me)
        try phone.outbox.confirm(phone.report().record, systemFields: Data([1]), as: Self.me)
        phone.engine.handler?.handle(Sync.fetched([Self.receipt("report-r-s")]))
        #expect(phone.state("report-r-s") == .received)
    }

    /// It can't be written: it is read again, never lost.
    @Test func aReceiptThatCantBeKeptIsReadAgain() async throws {
        let phone = try await Phone()
        defer { phone.finish() }
        phone.engine.sends = .saves
        try phone.outbox.save(phone.report(), by: Self.me)
        #expect(await phone.sync.sendNow() == .allSent)
        let everything = Sync.fullRead() + [Sync.fetched([Self.receipt("report-r-s")])]
        phone.engine.fetches = [.events([Sync.fetched([Self.receipt("report-r-s")]), Sync.ended]), .events(everything)]
        phone.isFull = true
        phone.engine.handler?.handle(Sync.fetched([Self.receipt("report-r-s")]))
        #expect(phone.state("report-r-s") == .sent)
        phone.isFull = false
        await phone.sync.refresh()
        await phone.sync.refresh()
        #expect(phone.state("report-r-s") == .received)
        #expect(phone.engine.startedWith.last == .some(nil))
    }

    @Test func othersOpenRunsAreKeptWhileTheyLast() async throws {
        let phone = try await Phone()
        defer { phone.finish() }
        let own = try phone.startRoute()
        let ownRun = try #require(phone.outbox.entries().first { $0.run != nil }).record.record
        #expect(own.isActive)
        phone.engine.handler?.handle(Sync.fetched([
            Self.run("a", by: "_you"), Self.run("b", by: "_you"), Self.run("c", by: "_them", ended: true),
            Self.run("d", by: "_me"), ownRun
        ]))
        #expect(phone.sync.openRuns().others.map(\.runID).sorted() == ["a", "b"])
        // This person's on another device, never this phone's own.
        #expect(phone.sync.openRuns().ownElsewhere.map(\.runID) == ["d"])
        phone.engine.handler?.handle(Sync.fetched([Self.run("a", by: "_you", ended: true)], deleted: ["run-b", "run-zz"]))
        #expect(phone.sync.openRuns().others.isEmpty)
        #expect(phone.sync.openRuns().ownElsewhere.count == 1)
        // A read from nothing says no deletions: what it doesn't bring is over.
        phone.engine.fetches = [.events([.zoneDeleted(Self.zone)]),
                                .events([Sync.fetched([Self.run("e", by: "_you")])] + Sync.fullRead())]
        await phone.sync.refresh()
        #expect(phone.sync.openRuns().others.map(\.runID) == ["e"] && phone.sync.openRuns().ownElsewhere.isEmpty)
        own.end()
        #expect(await phone.sync.leave(leavingJobs: true) == .left)
        #expect(!FileManager.default.fileExists(atPath: phone.harness.files.runsFile.path))
    }

    // MARK: Who this is

    @Test func whoThisIsIsAskedAfterJoiningAndKept() async throws {
        let harness = try CrewHelperSyncTests.Harness()
        defer { harness.finish() }
        harness.engine.fetches = [.events(Sync.fullRead())]
        let sync = harness.sync()
        sync.received(Sync.invite())
        #expect(await sync.join() == .joined)
        await sync.refresh()
        #expect(harness.engine.whoAsked == Array(repeating: Self.zone, count: harness.engine.whoAsked.count))
        #expect(!harness.engine.whoAsked.isEmpty && sync.membership?.memberID == "")
        // It couldn't say: asked again, until it can.
        let asked = harness.engine.whoAsked.count
        harness.engine.identity = CrewHelperIdentity(memberID: "_me", memberName: "Mike")
        await sync.refresh()
        #expect(harness.engine.whoAsked.count == asked + 1)
        #expect(harness.files.readMembership().membership?.memberID == "_me")
        #expect(harness.files.readMembership().membership?.memberName == "Mike")
        await sync.refresh()
        #expect(harness.engine.whoAsked.count == asked + 1)
    }

    /// The Apple Account switched while nothing here could hear of it, then
    /// the crew joined again: the work is the first person's, and doesn't go
    /// out as anyone else, or before iCloud has said who this is.
    @Test func joiningAgainAsAnotherPersonIsAnAccountChange() async throws {
        let phone = try await Phone()
        defer { phone.finish() }
        try phone.outbox.save(phone.report(), by: Self.me)
        await Self.until("queued") { phone.engine.queued == ["report-r-s"] }
        phone.engine.sends = .saves
        phone.engine.identity = CrewHelperIdentity(memberID: "_you", memberName: "Pat")
        phone.engine.fetches = [.events(Sync.fullRead())]
        phone.engine.holdsWho = true
        phone.sync.received(Sync.invite())
        #expect(await phone.sync.join() == .joined)
        await Self.until("asked") { phone.engine.isHolding }
        // As iCloud's engine may at any time by itself.
        try await phone.engine.sendNow()
        #expect(phone.engine.batches.isEmpty)
        let looks = phone.engine.looks.count
        phone.engine.holdsWho = false
        phone.engine.release()
        await Self.until("the other person known") { phone.sync.membership?.memberID == "_you" }
        await phone.sync.refresh()
        #expect(phone.engine.looks.count > looks, "the account change's own check")
        #expect(phone.status("report-r-s") == .notSent)
        #expect(phone.outbox.entry(named: "report-r-s")?.memberID == "_me")
        try phone.outbox.save(phone.report("t", member: "_you"), by: CrewWriter(zone: Self.zone, memberID: "_you", memberName: "Pat"))
        #expect(await phone.sync.sendNow() == .allSent)
        #expect(phone.engine.sentNames == [["report-r-t"]])
    }

    /// The same person again: asked, and the work goes. An answer that
    /// didn't come the first time is asked for when there is work.
    @Test func joiningAgainAsTheSamePersonSendsOnceICloudSaysSo() async throws {
        let phone = try await Phone()
        defer { phone.finish() }
        phone.engine.sends = .saves
        phone.engine.identity = nil
        phone.sync.received(Sync.invite())
        #expect(await phone.sync.join() == .joined)
        await phone.sync.refresh()
        #expect(phone.sync.membership?.memberID == "_me")
        #expect(phone.harness.files.readMembership().membership?.asksWhoThisIs == true)
        phone.engine.identity = CrewHelperIdentity(memberID: "_me", memberName: "")
        try phone.outbox.save(phone.report(), by: Self.me)
        await Self.until("sent") { phone.state("report-r-s") == .sent }
        #expect(phone.sync.membership?.memberName == "Mike")
        #expect(phone.harness.files.readMembership().membership?.asksWhoThisIs == false)
    }

    /// The name couldn't be read when iCloud said who this is: work goes
    /// all the same, and the name is asked for again.
    @Test func aNameThatCouldntBeReadIsAskedForAgain() async throws {
        let phone = try await Phone { $0.engine.identity = CrewHelperIdentity(memberID: "_me", memberName: nil) }
            change: { $0.memberID = ""; $0.memberName = ""; $0.asksWhoThisIs = true }
        defer { phone.finish() }
        #expect(phone.sync.membership?.memberID == "_me" && phone.sync.membership?.memberName == "")
        #expect(phone.sync.knowsWho)
        phone.engine.identity = CrewHelperIdentity(memberID: "_me", memberName: "Mike")
        await phone.sync.refresh()
        #expect(phone.sync.membership?.memberName == "Mike")
        let asked = phone.engine.whoAsked.count
        await phone.sync.refresh()
        #expect(phone.engine.whoAsked.count == asked)
    }

    /// iCloud has no name for them: known, so not asked for at every read.
    @Test func anEmptyNameIsNotAskedForAgain() async throws {
        let phone = try await Phone { $0.engine.identity = CrewHelperIdentity(memberID: "_me", memberName: "") }
            change: { $0.memberID = ""; $0.memberName = ""; $0.asksWhoThisIs = true }
        defer { phone.finish() }
        let asked = phone.engine.whoAsked.count
        await phone.sync.refresh()
        #expect(phone.engine.whoAsked.count == asked)
    }

    /// A saved run waits for iCloud to say who is signed in: said, not a
    /// route that is simply gone.
    @Test func aRunWaitingForWhoIsSaid() async throws {
        let phone = try await Phone()
        defer { phone.finish() }
        try phone.startRoute()
        #expect(!phone.sync.isRunWaitingForWho)
        phone.sync.openRouteStore?.putAway()
        phone.engine.stop()
        var membership = try #require(phone.harness.files.readMembership().membership)
        membership.memberID = ""
        try phone.harness.files.save(membership)
        phone.engine.identity = nil
        await phone.relaunch()
        #expect(phone.sync.isRunWaitingForWho && phone.sync.openRouteStore == nil)
        #expect(phone.sync.startFacts(stopCount: 3, startsAnyway: false).knowsWho == false)
        phone.engine.identity = CrewHelperIdentity(memberID: "_me", memberName: "Mike")
        await phone.sync.refresh()
        #expect(!phone.sync.isRunWaitingForWho)
        #expect(try phone.store.isActive)
    }

    /// PlowR closed, the account switched, and no engine state to tell by, or
    /// one that can't be used.
    @Test(arguments: [true, false])
    func aStartWithNoStateAsksWhoThisIs(_ isUnusable: Bool) async throws {
        let phone = try await Phone()
        defer { phone.finish() }
        try phone.outbox.save(phone.report(), by: Self.me)
        phone.engine.stop()
        var membership = try #require(phone.harness.files.readMembership().membership)
        #expect(!membership.asksWhoThisIs)
        if !isUnusable { membership.engineState = nil }
        phone.engine.takesState = !isUnusable
        try phone.harness.files.save(membership)
        phone.engine.identity = CrewHelperIdentity(memberID: "_you", memberName: "")
        phone.engine.fetches = [.events(Sync.fullRead())]
        phone.engine.sends = .saves
        await phone.relaunch()
        await Self.until("the other person known") { phone.sync.membership?.memberID == "_you" }
        #expect(phone.engine.batches.isEmpty && phone.status("report-r-s") == .notSent)
    }

    /// An answer that never comes holds nothing up, and one that comes for
    /// the account before is dropped.
    @Test func anAnswerForThePreviousAccountIsDropped() async throws {
        let phone = try await Phone(memberID: "")
        defer { phone.finish() }
        phone.engine.identity = CrewHelperIdentity(memberID: "_before", memberName: "")
        phone.engine.holdsWho = true
        let read = Task { await phone.sync.refresh() }
        await Self.until("asked") { phone.engine.isHolding }
        let handler = phone.engine.handler
        phone.engine.account = .none
        handler?.handle(.switchedAccounts)
        phone.engine.holdsWho = false
        phone.engine.release()
        await read.value
        await phone.sync.refresh()
        #expect(phone.sync.membership?.memberID == "")
    }

    @Test func askingWhoThisIsEndsAtTheTimeout() async throws {
        let phone = try await Phone(memberID: "") { $0.timeout = .milliseconds(150) }
        defer { phone.finish() }
        phone.engine.holdsWho = true
        await phone.sync.refresh()
        #expect(phone.engine.isHolding && phone.sync.membership?.memberID == "")
        phone.engine.release()
    }

    // MARK: Whose run it is

    /// Another account, then this one's again: the run waits, saved, until
    /// it is known who is there, and only its own person gets it back.
    @Test(arguments: ["_me", "_you"])
    func aSavedRunComesBackOnlyForWhoStartedIt(_ next: String) async throws {
        let phone = try await Phone()
        defer { phone.finish() }
        let store = try phone.startRoute()
        store.completeShownStop()
        let runID = try #require(store.runID)
        phone.engine.fetches = [.events(Sync.fullRead())]
        let moved = phone.harness.now
        phone.engine.identity = nil
        phone.engine.handler?.handle(.switchedAccounts)
        await phone.sync.refresh()
        #expect(phone.sync.membership?.firstFetchDone == true && phone.sync.membership?.memberID == "")
        #expect(phone.sync.openRouteStore == nil && store.hasRun)
        let reads = phone.engine.whoAsked.count
        #expect(reads > 0)

        phone.harness.now += 60
        phone.engine.identity = CrewHelperIdentity(memberID: next, memberName: "")
        await phone.sync.refresh()
        #expect(phone.engine.whoAsked.count == reads + 1)
        let reopened = try phone.store
        let run = try #require(phone.outbox.entries().first { $0.run != nil })
        #expect(run.run?.runID == runID.uuidString && run.memberID == "_me" && run.run?.memberID == "_me")
        if next == "_me" {
            #expect(reopened.isActive && reopened.runID == runID)
            #expect(run.run?.endedAt == nil)
        } else {
            #expect(!reopened.isActive && !reopened.hasRun)
            // When it was last known to be going, not when that came out.
            #expect(run.run?.endedAt == moved)
            // The one before's work is kept, and not sent as anyone else's.
            #expect(run.status(on: phone.sync.membership, at: phone.harness.now) == .notSent)
        }
    }

    /// iCloud says who this is while the stand-in's run is going.
    @Test func aRealIDEndsTheStandInsRunAndItsUse() async throws {
        let phone = try await Phone(memberID: "")
        defer { phone.finish() }
        phone.sync.recordWithoutMemberID()
        let store = try phone.startRoute()
        store.completeShownStop()
        phone.engine.identity = CrewHelperIdentity(memberID: "_me", memberName: "Mike")
        await phone.sync.refresh()
        #expect(phone.harness.defaults.object(forKey: CrewHelperSync.debugWriterKey) == nil)
        #expect(!store.isActive && !store.hasRun && store.isOpen)
        #expect(phone.surfaces.calls.contains("clear"))
        #expect(phone.outbox.entries().compactMap(\.run).allSatisfy { $0.endedAt != nil })
        phone.sync.recordWithoutMemberID()
        #expect(phone.harness.defaults.object(forKey: CrewHelperSync.debugWriterKey) == nil)
        try phone.startRoute()
        #expect(phone.outbox.entries().filter { $0.memberID == "_me" }.count == 1)
    }

    /// The crew ends while nobody knows who is signed in: the run is ended
    /// all the same, as its own person's. It is here for its unsent job.
    @Test func aRunIsEndedAsItsOwnPersonsAfterAnAccountChange() async throws {
        let phone = try await Phone()
        defer { phone.finish() }
        try phone.startRoute().completeShownStop()
        phone.engine.look = .notThere
        phone.engine.handler?.handle(.switchedAccounts)
        await Self.until("ended") { phone.sync.membership == nil }
        let run = try #require(phone.outbox.entries().first { $0.run != nil })
        #expect(run.run?.endedAt == phone.harness.now && run.memberID == "_me")
    }

    /// A test that ends with a route running leaves nothing on its database,
    /// the sync before a relaunch included.
    @Test func finishingLetsGoOfTheDatabaseFirst() async throws {
        let phone = try await Phone()
        try phone.startRoute()
        let before = phone.sync
        await phone.relaunch()
        let store = try phone.store
        #expect(store.isActive)
        phone.finish()
        #expect(!store.isActive && !store.isOpen)
        #expect(before.container == nil && phone.sync.container == nil && phone.sync.membership == nil)
        #expect(!FileManager.default.fileExists(atPath: phone.harness.files.root.path))
    }

    // MARK: A run's last write

    enum Retry: CaseIterable { case nextWrite, opened, relaunched }

    @Test(arguments: Retry.allCases)
    func aRunsLastWriteIsTriedAgain(_ retry: Retry) async throws {
        let phone = try await Phone()
        defer { phone.finish() }
        let store = try phone.startRoute()
        phone.harness.now += 60
        store.completeShownStop()
        let moved = phone.harness.now
        phone.harness.now += 60
        phone.isFull = true
        store.end()
        let ended = phone.harness.now
        func run() -> CrewRun? { phone.outbox.entries().compactMap(\.run).first }
        #expect(run()?.endedAt == nil)
        phone.isFull = false
        phone.harness.now += 600
        switch retry {
        case .nextWrite:
            try phone.outbox.save(phone.report(), by: Self.me)
            #expect(run()?.endedAt == ended)
        case .opened:
            phone.sync.appBecameActive()
            #expect(run()?.endedAt == ended)
        case .relaunched:
            // When it ended went with the app: when it was last known.
            await phone.relaunch()
            #expect(run()?.endedAt == moved)
        }
        #expect(phone.outbox.toSend(as: Self.me).contains { $0.run != nil })
    }

    /// A run still going, or saved and waiting, isn't one left open.
    @Test func aRunGoingIsNotEndedByARelaunch() async throws {
        let phone = try await Phone()
        defer { phone.finish() }
        let runID = try phone.startRoute().runID
        phone.sync.appBecameActive()
        await phone.relaunch()
        #expect(try phone.store.runID == runID)
        #expect(phone.outbox.entries().compactMap(\.run).first?.endedAt == nil)
    }

    /// A newer write of the same run is never undone by one that was owed.
    @Test func anOwedRunNeverReplacesANewerOne() async throws {
        let phone = try await Phone()
        defer { phone.finish() }
        var run = try CrewRun(record: Self.run("r", by: "_me"))
        phone.isFull = true
        phone.outbox.keep(run, by: Self.me)
        phone.isFull = false
        run.completedCount = 2
        phone.outbox.keep(run, by: Self.me)
        phone.outbox.keepOwedRuns()
        #expect(phone.outbox.entry(named: "run-r")?.run?.completedCount == 2)
    }

    @Test func anOwedRunIsNotWrittenBackAfterAnErase() async throws {
        let phone = try await Phone()
        defer { phone.finish() }
        try phone.startRoute()
        phone.isFull = true
        try phone.sync.eraseAll()
        phone.isFull = false
        phone.sync.appBecameActive()
        #expect(!FileManager.default.fileExists(atPath: phone.harness.files.root.path))
    }
}

@MainActor
private func waitUntil(_ what: String, _ holds: () -> Bool) async {
    for _ in 0..<4_000 where !holds() { try? await Task.sleep(for: .milliseconds(2)) }
    #expect(holds(), "\(what)")
}
