import CloudKit
import Foundation
import SwiftData
import Testing
@testable import PlowR

/// Which version of a job the business has: a number on the report and on the
/// receipt, never a time. Files in a temporary folder; nothing reaches iCloud.
@MainActor
struct CrewVersionTests {
    typealias Harness = CrewOutboxTests.Harness
    private static let name = "report-r-s"

    private func membership(_ h: Harness) -> CrewMembership {
        var membership = CrewMembership(zone: h.writer.zone, joinedAt: h.now)
        membership.memberID = h.writer.memberID
        return membership
    }

    private func status(_ h: Harness) -> CrewOutboxEntry.Status? {
        h.outbox.entry(named: Self.name)?.status(on: membership(h), at: h.now)
    }

    private func revision(_ h: Harness) -> Int? { h.outbox.entry(named: Self.name)?.report?.revision }

    /// The receipt's clock is far ahead of this phone's, or far behind.
    private func receipt(_ h: Harness, _ revision: Int, clock: TimeInterval) throws {
        try h.outbox.markReceived(report: Self.name, in: h.writer.zone, revision: revision, importedAt: h.now + clock)
    }

    private func pass(_ h: Harness) -> CrewStopReport {
        var pass = h.report()
        pass.outcome = .belowTrigger
        return pass
    }

    // MARK: The table

    /// The four rows of what a helper is shown, whatever the clocks say and
    /// whether the receipt comes before the change or after it.
    @Test(arguments: [-86_400.0, 0, 86_400], [true, false])
    func aReceiptCoversItsOwnVersionAndOlderOnes(_ clock: TimeInterval, _ comesFirst: Bool) throws {
        let h = Harness()
        defer { h.finish() }
        // Version 1, a pass, sent; receipt 1.
        try h.outbox.save(pass(h), by: h.writer)
        try h.confirm(Self.name)
        #expect(revision(h) == 1 && status(h) == .sent)
        if comesFirst {
            try receipt(h, 1, clock: clock)
            #expect(status(h) == .received)
        }
        // Version 2, done, waiting to send; receipt 1.
        try h.outbox.save(h.report(), by: h.writer)
        if !comesFirst { try receipt(h, 1, clock: clock) }
        #expect(revision(h) == 2 && status(h) == .waiting)
        #expect(!h.outbox.isDoneWithBusiness(Self.name))
        // Sent; receipt 1, read once more.
        try h.confirm(Self.name)
        try receipt(h, 1, clock: clock + 600)
        #expect(status(h) == .sent && !h.outbox.isDoneWithBusiness(Self.name))
        // Receipt 2.
        try receipt(h, 2, clock: -clock)
        #expect(status(h) == .received && h.outbox.isDoneWithBusiness(Self.name))
        // An older one never takes that back.
        try receipt(h, 1, clock: clock + 900)
        #expect(status(h) == .received)
    }

    /// A receipt that says the business couldn't read it: never "received", and
    /// not sent again. Changed, it goes and is received as any other.
    @Test(arguments: [true, false])
    func aReportTheBusinessCouldNotReadIsOnlySent(_ comesFirst: Bool) throws {
        let h = Harness()
        defer { h.finish() }
        func couldNotRead(_ revision: Int) throws {
            try h.outbox.markReceived(report: Self.name, in: h.writer.zone, revision: revision, importedAt: h.now, wasNotRead: true)
        }
        try h.outbox.save(h.report(), by: h.writer)
        if comesFirst { try couldNotRead(1) }
        try h.confirm(Self.name)
        if !comesFirst { try couldNotRead(1) }
        let entry = try #require(h.outbox.entry(named: Self.name))
        #expect(status(h) == .sent && entry.isCovered && !entry.isWithBusiness && !h.outbox.isDoneWithBusiness(Self.name))
        var changed = h.report()
        changed.notes = "Gate open"
        try h.outbox.save(changed, by: h.writer)
        try h.confirm(Self.name)
        #expect(revision(h) == 2 && status(h) == .sent)
        try receipt(h, 2, clock: 0)
        #expect(status(h) == .received && h.outbox.isDoneWithBusiness(Self.name))
        // The same version, taken in after all, stands over an older word.
        try couldNotRead(2)
        #expect(status(h) == .received)
    }

    /// The receipt can come before iCloud's own answer to the save.
    @Test func aReceiptBeforeTheSavesAnswerCountsOnceItIsSent() throws {
        let h = Harness()
        defer { h.finish() }
        try h.outbox.save(h.report(), by: h.writer)
        try receipt(h, 1, clock: 0)
        #expect(status(h) == .waiting)
        try h.confirm(Self.name)
        #expect(status(h) == .received)
    }

    // MARK: Raising it

    @Test func everyChangeRaisesTheNumberAndNothingElseDoes() throws {
        let h = Harness()
        defer { h.finish() }
        try h.outbox.save(h.report(), by: h.writer)
        #expect(revision(h) == 1)
        let changes: [(inout CrewStopReport) -> Void] = [
            { $0.notes = "Ice" }, { $0.completedServiceIDs = [] }, { $0.quantities = ["2"] }, { $0.customItemNames = ["Raked"] },
            { $0.minutes = 11 }, { $0.leftAt = Date(timeIntervalSince1970: 1_800_000_300) }, { $0.outcome = .cantService }
        ]
        for (index, change) in changes.enumerated() {
            try h.outbox.edit(report: Self.name, by: h.writer, change)
            #expect(revision(h) == index + 2)
            // The same again changes nothing.
            try h.outbox.edit(report: Self.name, by: h.writer, change)
            #expect(revision(h) == index + 2)
        }
        let last = try #require(h.outbox.entry(named: Self.name)?.report)
        try h.confirm(Self.name)
        #expect(revision(h) == 8)
        try h.outbox.save(last, by: h.writer)
        #expect(revision(h) == 8)
        // What a caller says of the number counts for nothing.
        var other = h.report()
        other.revision = 1
        try h.outbox.save(other, by: h.writer)
        #expect(revision(h) == 9)
        #expect(CrewOutbox(files: CrewHelperFiles(root: h.files.root)).entry(named: Self.name)?.report?.revision == 9)
    }

    /// Undo puts the words back, never the number. What iCloud had already is
    /// still sent, goes again, and is nothing anybody could lose.
    @Test(arguments: [true, false])
    func undoRaisesTheNumberToo(_ wasSent: Bool) throws {
        let h = Harness()
        defer { h.finish() }
        try h.outbox.save(pass(h), by: h.writer)
        if wasSent { try h.confirm(Self.name) }
        let before = try h.outbox.save(h.report(), by: h.writer, heldUntil: h.now + 30)
        #expect(revision(h) == 2)
        try h.outbox.withdraw(report: Self.name, restoring: before)
        let entry = try #require(h.outbox.entry(named: Self.name))
        #expect(entry.report?.outcome == .belowTrigger && revision(h) == 3)
        #expect(status(h) == (wasSent ? .sent : .waiting))
        #expect(entry.isUnsentWork == !wasSent && !entry.isUnsentChange)
        #expect(h.outbox.toSend(as: h.writer).map(\.report?.revision) == [3])
        // The receipt for the version Undo put back isn't for this one.
        try receipt(h, 1, clock: 0)
        #expect(status(h) == (wasSent ? .sent : .waiting))
        // Not tidied away before its number has gone.
        h.now += CrewOutbox.keepsSentWork + 1
        h.outbox.tidy()
        #expect(revision(h) == 3)
        try h.confirm(Self.name)
        #expect(h.outbox.toSend(as: h.writer).isEmpty)
        try receipt(h, 3, clock: 0)
        #expect(status(h) == .received)
    }

    /// iCloud's answer to the version before an Undo: it has the words, and
    /// still needs the number.
    @Test func anAnswerForTheSameWordsLeavesTheNumberToSend() throws {
        let h = Harness()
        defer { h.finish() }
        try h.outbox.save(h.report(), by: h.writer)
        let first = try #require(h.outbox.entry(named: Self.name))
        var changed = h.report()
        changed.notes = "Ice"
        let before = try h.outbox.save(changed, by: h.writer, heldUntil: h.now + 30)
        try h.outbox.withdraw(report: Self.name, restoring: before)
        try h.outbox.confirm(first.record.record, systemFields: Data([1]), as: h.writer)
        #expect(status(h) == .sent && h.outbox.toSend(as: h.writer).map(\.report?.revision) == [3])
    }

    /// The file was lost while iCloud had version 5: the next save goes above it.
    @Test func aPhoneThatLostCountGoesAboveICloudsNumber() throws {
        let h = Harness()
        defer { h.finish() }
        try h.outbox.save(h.report(), by: h.writer)
        var theirs = h.report()
        theirs.revision = 5
        // The same words: only the number is taken over.
        try h.outbox.keepBookkeeping(Data([1]), named: Self.name, in: h.writer.zone, theirs: theirs.record)
        #expect(revision(h) == 5)
        theirs.notes = "Earlier"
        try h.outbox.keepBookkeeping(Data([1]), named: Self.name, in: h.writer.zone, theirs: theirs.record)
        #expect(revision(h) == 6)
        // An older copy says nothing.
        theirs.revision = 2
        try h.outbox.keepBookkeeping(Data([2]), named: Self.name, in: h.writer.zone, theirs: theirs.record)
        #expect(revision(h) == 6 && status(h) == .waiting)
    }

    /// Done, sent, undone, and done again before iCloud answers: its answer
    /// is for other words under the same number.
    @Test func anAnswerForOtherWordsPutsTheNumberAboveIt() throws {
        let h = Harness()
        defer { h.finish() }
        try h.outbox.save(h.report(), by: h.writer)
        let first = try #require(h.outbox.entry(named: Self.name)).record.record
        try h.outbox.withdraw(report: Self.name, restoring: nil)
        var again = h.report()
        again.notes = "Ice"
        try h.outbox.save(again, by: h.writer)
        try #require(revision(h) == 1)
        try h.outbox.confirm(first, systemFields: Data([1]), as: h.writer)
        #expect(revision(h) == 2 && status(h) == .waiting)
        #expect(h.outbox.entry(named: Self.name)?.report?.notes == "Ice")
        // The receipt for what iCloud had isn't for this one.
        try receipt(h, 1, clock: 0)
        try h.confirm(Self.name)
        #expect(revision(h) == 2 && status(h) == .sent)
        try receipt(h, 2, clock: 0)
        #expect(status(h) == .received)
    }

    /// The same, through iCloud's own refusal.
    @Test func aRefusedSaveGoesAgainAboveICloudsNumber() async throws {
        let phone = try await CrewHelperSendTests.Phone()
        defer { phone.finish() }
        try phone.outbox.save(phone.report(), by: CrewHelperSendTests.me)
        var theirs = phone.report()
        theirs.notes = "Earlier"
        theirs.revision = 4
        phone.engine.handler?.handle(.sent(saved: [], failed: [
            CrewHelperFailedSave(name: Self.name, problem: .changedOnServer, serverRecord: CrewHelperSyncTests.ck(theirs.record))
        ]))
        #expect(phone.sync.record(named: Self.name)?["revision"] as? Int == 5)
    }

    /// Through a read: the receipt's number is what counts.
    @Test func aReadReceiptForAnOlderVersionLeavesTheJobSent() async throws {
        let phone = try await CrewHelperSendTests.Phone()
        defer { phone.finish() }
        phone.engine.sends = .saves
        try phone.outbox.save(phone.report(), by: CrewHelperSendTests.me)
        try phone.outbox.edit(report: Self.name, by: CrewHelperSendTests.me) { $0.notes = "Ice" }
        #expect(await phone.sync.sendNow() == .allSent)
        func read(_ revision: Int) {
            phone.engine.handler?.handle(CrewHelperSyncTests.fetched([
                CrewReceipt(reportID: Self.name, importedAt: phone.harness.now + 86_400, serviceRecordID: "x", revision: revision).record
            ]))
        }
        read(1)
        #expect(phone.status(Self.name) == .sent)
        read(2)
        #expect(phone.status(Self.name) == .received)
    }

    // MARK: A late departure

    @Test func aReceivedJobTakesItsDepartureAndNothingElse() throws {
        let h = Harness()
        defer { h.finish() }
        let left = Date(timeIntervalSince1970: 1_800_000_600)
        try h.outbox.save(h.report(), by: h.writer)
        try h.confirm(Self.name)
        try receipt(h, 1, clock: 0)
        func refuses(_ change: (inout CrewStopReport) -> Void) {
            #expect(throws: CrewOutboxRefusal.received) { try h.outbox.edit(report: Self.name, by: h.writer, change) }
        }
        refuses { $0.notes = "Ice" }
        refuses { $0.arrivedAt = left }
        refuses { $0.leftAt = left; $0.minutes = 12 }
        #expect(revision(h) == 1 && status(h) == .received)

        try h.outbox.edit(report: Self.name, by: h.writer) { $0.leftAt = left }
        var expected = h.report()
        expected.leftAt = left
        expected.revision = 2
        #expect(h.outbox.entry(named: Self.name)?.report == expected && status(h) == .waiting)
        // It is a change to a job the business has, which is still its own.
        #expect(h.outbox.entry(named: Self.name)?.isUnsentChange == true && h.outbox.isDoneWithBusiness(Self.name))
        refuses { $0.leftAt = left + 60 }
        refuses { $0.leftAt = nil }
        refuses { $0.notes = "Ice" }
        try h.confirm(Self.name)
        #expect(status(h) == .sent)
        refuses { $0.leftAt = left + 60 }
        try receipt(h, 2, clock: 0)
        #expect(status(h) == .received)
    }

    /// iCloud no longer has the record, and the business has the job: what
    /// waits is the change, and the job is never said to be unsent.
    @Test func aReceivedJobGoneFromICloudIsStillOnlyAChange() throws {
        let h = Harness()
        defer { h.finish() }
        try h.outbox.save(h.report(), by: h.writer)
        try h.confirm(Self.name)
        try receipt(h, 1, clock: 0)
        try h.outbox.edit(report: Self.name, by: h.writer) { $0.leftAt = h.now + 600 }
        try h.outbox.keepBookkeeping(nil, named: Self.name, in: h.writer.zone)
        let entry = try #require(h.outbox.entry(named: Self.name))
        try #require(entry.systemFields == nil && status(h) == .waiting)
        #expect(entry.isUnsentChange)
        let counts = CrewJobCounts([entry], outbox: h.outbox, membership: membership(h), isSignedOut: false)
        #expect(counts.waiting == 1 && counts.changesWaiting == 1)
        // The crew ended.
        let names = CrewWorkNames(zone: h.writer.zone, companyName: "Pat's", memberID: h.writer.memberID)
        let work = try #require(CrewUnsentWork.groups([entry], membership: nil, names: [names]).first)
        #expect(work.jobs == 0 && work.changes == ["Pat"] && work.count == 1)
        #expect(CrewUnsentCopy.title(work) == "1 job change didn't reach Pat's")
        #expect(CrewUnsentCopy.text(work).hasPrefix("The last change to the job at Pat hasn't been sent, but the job was."))
        #expect(CrewWorkSummary(work, among: [entry], names: names, files: h.files).text.contains("This job was sent"))
    }

    /// Nobody left a stop that was passed.
    @Test func aReceivedPassTakesNoDeparture() throws {
        let h = Harness()
        defer { h.finish() }
        try h.outbox.save(pass(h), by: h.writer)
        try h.confirm(Self.name)
        try receipt(h, 1, clock: 0)
        #expect(throws: CrewOutboxRefusal.received) {
            try h.outbox.edit(report: Self.name, by: h.writer) { $0.leftAt = h.now }
        }
    }

    // MARK: Files from before

    private func rewrite(_ h: Harness, _ change: (inout [String: Any]) -> Void) throws {
        let file = h.workFile(Self.name)
        var entry = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        for key in ["receivedRevision", "passRevision", "isRenumbered"] { entry[key] = nil }
        var record = try #require(entry["record"] as? [String: Any])
        var fields = try #require(record["fields"] as? [String: Any])
        for key in ["revision", "serviceNames"] { fields[key] = nil }
        record["fields"] = fields
        entry["record"] = record
        change(&entry)
        try JSONSerialization.data(withJSONObject: entry).write(to: file)
    }

    /// Written with times and no numbers.
    @Test func anOutboxFileFromBeforeVersionsStillReads() throws {
        let h = Harness()
        defer { h.finish() }
        let time = h.now.timeIntervalSinceReferenceDate
        try h.outbox.save(h.report(), by: h.writer)
        // Waiting, never sent: a job, with no number yet.
        try rewrite(h) { _ in }
        var unnumbered = h.report()
        unnumbered.revision = 0
        #expect(h.outbox.entry(named: Self.name)?.report == unnumbered && status(h) == .waiting)
        // Received.
        try rewrite(h) { $0["state"] = "received"; $0["receivedAt"] = time }
        #expect(status(h) == .received && h.outbox.isDoneWithBusiness(Self.name) && revision(h) == 0)
        // Changed since a receipt: that one isn't for the change.
        try rewrite(h) { $0["state"] = "waiting"; $0["receivedAt"] = time }
        #expect(status(h) == .waiting && h.outbox.isDoneWithBusiness(Self.name) && revision(h) == 1)
        try h.confirm(Self.name)
        #expect(status(h) == .sent)
        // Done in place of a pass the business had: sent, and to go again with its number.
        try rewrite(h) { $0["state"] = "sent"; $0["receivedAt"] = nil; $0["passReceivedAt"] = time }
        #expect(status(h) == .sent && !h.outbox.isDoneWithBusiness(Self.name))
        #expect(h.outbox.toSend(as: h.writer).map(\.report?.revision) == [1])
        // The same, whose receipt hasn't come: one with no number is the pass's.
        try rewrite(h) { $0["state"] = "waiting"; $0["passReceivedAt"] = nil; $0["replacesPass"] = true }
        try receipt(h, 0, clock: 0)
        #expect(status(h) == .waiting && !h.outbox.isDoneWithBusiness(Self.name))
    }

    /// As a PlowR that counted no versions wrote it: iCloud has an older copy,
    /// and a change waits. No receipt, and no pass before it.
    private static let oldChangedFile = """
    {
      "record": {
        "type": "CrewStopReport",
        "name": "report-r-s",
        "fields": {
          "runID": {"text": {"_0": "r"}},
          "stopID": {"text": {"_0": "s"}},
          "routeID": {"text": {"_0": "route"}},
          "clientID": {"text": {"_0": "c"}},
          "propertyID": {"text": {"_0": ""}},
          "clientName": {"text": {"_0": "Pat"}},
          "address": {"text": {"_0": "1 Main St"}},
          "outcome": {"text": {"_0": "done"}},
          "cantServiceReason": {"text": {"_0": ""}},
          "finishedAt": {"date": {"_0": 821692800}},
          "minutes": {"whole": {"_0": 10}},
          "completedServiceIDs": {"textList": {"_0": ["a"]}},
          "quantities": {"textList": {"_0": [""]}},
          "customItemNames": {"textList": {"_0": []}},
          "notes": {"text": {"_0": "Ice"}},
          "memberID": {"text": {"_0": "_me"}},
          "memberName": {"text": {"_0": "Mike"}},
          "appVersion": {"text": {"_0": "2.2.0"}}
        }
      },
      "state": "STATE",
      "zone": {"name": "PlowRCrew", "ownerName": "_test-owner"},
      "memberID": "_me",
      "madeAt": 821692800,
      "systemFields": "AQ==",
      "tooLargeCount": 0,
      "pictureIsGone": false,
      "replacesPass": false,
      "isToldNotSent": false,
      "isHandedOver": false
    }
    """

    /// Its change goes above iCloud's copy, which had no number. Also one
    /// Undo could still take back when PlowR was updated.
    @Test(arguments: ["waiting", "held"])
    func anOldFileWithAChangeWaitingGoesAboveICloudsCopy(_ state: String) throws {
        let h = Harness()
        defer { h.finish() }
        try h.files.prepareOutbox()
        try Data(Self.oldChangedFile.replacing("STATE", with: state).utf8).write(to: h.workFile(Self.name))
        var expected = h.report()
        expected.notes = "Ice"
        let entry = try #require(h.outbox.entry(named: Self.name))
        #expect(entry.report == expected && status(h) == .waiting)
        #expect(entry.passRevision == nil && entry.receivedRevision == nil && entry.isUnsentChange)
        #expect(h.outbox.toSend(as: h.writer).map(\.report?.revision) == [1])
        // A receipt with no number is for iCloud's older copy.
        try h.confirm(Self.name)
        try receipt(h, 0, clock: 0)
        #expect(status(h) == .sent)
        try receipt(h, 1, clock: 0)
        #expect(status(h) == .received)
    }

    // MARK: Service names

    @Test func aReportKeepsTheNamesOfItsServices() {
        var report = CrewRecordTests.report
        report.completedServiceIDs = ["a", "b"]
        report.serviceNames = ["Mowing", ""]
        let listed: [CrewJobForm.Service] = [.init(id: "a", name: "Mowing 2", unitLabel: nil), .init(id: "c", name: "Edging", unitLabel: nil)]
        CrewJobForm(services: listed, report: report).apply(to: &report)
        // Nothing changed, so the catalog's new name doesn't either.
        #expect(report.serviceNames == ["Mowing", ""])
        CrewJobForm(services: listed, ticked: ["c", "a", "b"], quantities: [:], customItemNames: [], notes: "").apply(to: &report)
        #expect(report.completedServiceIDs == ["c", "a", "b"] && report.serviceNames == ["Edging", "Mowing", ""])
    }
}
