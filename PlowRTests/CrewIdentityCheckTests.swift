#if DEBUG
import CloudKit
import Foundation
import Testing
@testable import PlowR

/// The Debug row's comparisons, and which records it picks, on plain values:
/// nothing here asks iCloud.
struct CrewIdentityCheckTests {
    private typealias Check = CrewIdentityCheck
    private static let me = CKCurrentUserDefaultName
    private static let report = CrewRecordType.stopReport.rawValue
    private static let receipt = CrewRecordType.receipt.rawValue

    @Test(arguments: [
        ("_mike", "_mike", Check.Answer.same),
        ("_dana", "_mike", .different),
        ("_Mike", "_mike", .different),
        ("_mike", "_MIKE", .different),
        (me, "_mike", .different),
        (nil, "_mike", .cantTell(.noAuthor)),
        ("", "_mike", .cantTell(.noAuthor)),
        ("_mike", nil, .cantTell(.helperHasNoAccount)),
        ("", "", .cantTell(.helperHasNoAccount)),
        (nil, nil, .cantTell(.helperHasNoAccount)),
        (me, me, .cantTell(.helperReadsAsThisAccount))
    ] as [(String?, String?, CrewIdentityCheck.Answer)])
    func whoICloudNamesAndTheHelpersRow(person: String?, helper: String?, answer: CrewIdentityCheck.Answer) {
        #expect(Check.isSameAccount(person, helper: helper, unnamed: .noAuthor) == answer)
    }

    @Test(arguments: [
        (me, Check.Answer.yes), (me.uppercased(), .no), (me.lowercased(), .no), ("_mike", .no),
        ("", .cantTell(.noLastChange)), (nil, .cantTell(.noLastChange))
    ] as [(String?, CrewIdentityCheck.Answer)])
    func whetherItIsThisAccount(person: String?, answer: CrewIdentityCheck.Answer) {
        #expect(Check.isThisAccount(person, unnamed: .noLastChange) == answer)
    }

    @Test(arguments: [
        (Check.Answer.same, "Same"), (.different, "Different"), (.yes, "Yes"), (.no, "No"), (.count(2), "Yes, 2"),
        (.cantTell(.noReportMatches), "Can't tell: no report matches this helper yet"),
        (.cantTell(.nothingSentFromHere), "Can't tell: no report sent from this phone yet"),
        (.cantTell(.noReceipt), "Can't tell: no receipt yet"),
        (.cantTell(.helperHasNoAccount), "Can't tell: this helper's row has no account"),
        (.cantTell(.helperReadsAsThisAccount), "Can't tell: this helper's row reads as this account"),
        (.cantTell(.noAuthor), "Can't tell: iCloud doesn't say who created it"),
        (.cantTell(.noLastChange), "Can't tell: iCloud doesn't say who last changed it"),
        (.cantTell(.readFailed(code: 11)), "Can't tell: read failed (code 11)")
    ] as [(CrewIdentityCheck.Answer, String)])
    func whatTheRowSays(answer: CrewIdentityCheck.Answer, text: String) {
        #expect(answer.text == text)
    }

    /// iCloud's own text can name a record, a zone, and its owner.
    @Test func aFailureSaysOnlyItsCode() {
        let error = CKError(.unknownItem, userInfo: [NSLocalizedDescriptionKey: "_mike"])
        #expect(Check.failed(error).text == "Can't tell: read failed (code 11)")
    }

    // MARK: Which record

    private static func stamp(_ type: String, _ claimed: String? = nil, by creator: String? = nil, changedBy changer: String? = nil,
                              at time: TimeInterval? = 0) -> CrewIdentityCheck.Stamp {
        CrewIdentityCheck.Stamp(type: type, claimedBy: claimed, creator: creator, changer: changer,
                                createdAt: time.map { Date(timeIntervalSince1970: $0) })
    }

    /// The one to pick is the one `me` made.
    @Test(arguments: [
        ([], false),
        ([stamp(report, by: me, at: 9)], false),
        ([stamp(receipt, by: me)], true),
        ([stamp(receipt, by: me, at: 2), stamp(receipt, by: "_x", at: 1)], true),
        ([stamp(receipt, by: "_x", at: 1), stamp(receipt, by: me, at: 2)], true),
        ([stamp(receipt, by: me, at: 1), stamp(report, by: "_x", at: 9)], true),
        ([stamp(receipt, by: "_x", at: nil), stamp(receipt, by: me, at: 1)], true),
        ([stamp(receipt, by: me, at: 1), stamp(receipt, by: "_x", at: nil)], true)
    ] as [([CrewIdentityCheck.Stamp], Bool)])
    func theNewestReceipt(stamps: [CrewIdentityCheck.Stamp], isThere: Bool) {
        #expect(Check.newestReceipt(in: stamps)?.creator == (isThere ? Self.me : nil))
    }

    enum Change: CaseIterable {
        case none, received, changedSince, neverSent, anotherCrew, anotherPerson, sameLettersOtherCase, aRun
    }

    /// Made later than another that was sent: it is picked only if iCloud has
    /// one of it, and it is this person's report for this crew.
    @Test(arguments: Change.allCases)
    func theNewestReportSentFromHere(change: Change) throws {
        let zone = CrewZoneIdentity(name: CrewSync.zoneName, ownerName: "_test-owner")
        var membership = CrewMembership(zone: zone, joinedAt: Date(timeIntervalSince1970: 0))
        membership.memberID = "_mike"
        var old = CrewRecordTests.report, new = CrewRecordTests.report
        (old.stopID, new.stopID) = ("old", "new")
        // Sent again since, so sent last: still not the newest.
        let sent = try entry(old.record, at: 1, sentAt: 50, zone: zone)
        var later = try entry(new.record, at: 2, sentAt: 3, zone: zone)
        switch change {
        case .none: break
        case .received: later.state = .received
        case .changedSince: (later.state, later.sentAt, later.systemFields) = (.waiting, nil, Data([1]))
        case .neverSent: (later.state, later.sentAt) = (.waiting, nil)
        case .anotherCrew: later.zone = CrewZoneIdentity(name: CrewSync.zoneName, ownerName: "_other-owner")
        case .anotherPerson: later.memberID = "_dana"
        case .sameLettersOtherCase: later.memberID = "_Mike"
        case .aRun: later.record = CrewStoredRecord(CrewRun(runID: "r", routeID: "route", memberID: "_mike", memberName: "Mike",
                                                            startedAt: .now, updatedAt: .now).record)
        }
        let isPicked = [.none, .received, .changedSince].contains(change)
        for entries in [[sent, later], [later, sent]] {
            #expect(Check.newestSentReport(in: entries, for: membership)?.name == (isPicked ? new : old).recordName)
        }
        #expect(Check.newestSentReport(in: [], for: membership) == nil)
    }

    private func entry(_ record: CrewRecord, at made: TimeInterval, sentAt: TimeInterval,
                       zone: CrewZoneIdentity) throws -> CrewOutboxEntry {
        CrewOutboxEntry(record: CrewStoredRecord(record), state: .sent, zone: zone, memberID: "_mike",
                        madeAt: Date(timeIntervalSince1970: made), sentAt: Date(timeIntervalSince1970: sentAt))
    }

    // MARK: The lines

    private func member(_ name: String, _ id: String?, hasJoined: Bool = true) -> CrewMember {
        CrewMember(id: "p-\(name)", name: name, hasJoined: hasJoined, userRecordID: id)
    }

    @Test func eachHelpersNewestMatchingReportIsTheOneCompared() {
        let members = [member("Mike", "_mike"), member("Dana", "_dana"), member("Lee", "_lee"), member("Kim", nil),
                       member("Pat", nil, hasJoined: false)]
        let stamps = [Self.stamp(Self.report, "_mike", by: "_mike", changedBy: "_dana", at: 2),
                      Self.stamp(Self.report, "_mike", by: "_dana", changedBy: "_mike", at: 1),
                      Self.stamp(Self.report, "_dana", by: "_dana", changedBy: "_dana", at: 1),
                      Self.stamp(Self.report, "_dana", by: "_mike", changedBy: nil, at: 2),
                      Self.stamp(Self.receipt, by: Self.me, changedBy: Self.me, at: 9)]
        // Pat, who hasn't joined, has no line, and a receipt is no report.
        #expect(Check.helperLines(members, stamps: stamps).map(\.answer) == [
            .same, .different, .different, .cantTell(.noLastChange), .cantTell(.noReportMatches), .cantTell(.noReportMatches),
            .cantTell(.helperHasNoAccount), .cantTell(.helperHasNoAccount), .no
        ])
    }

    /// The older report still reads Same, and the newer ones that don't carry
    /// their ID are counted: never put down to them by who made them.
    @Test func reportsThatMatchNoHelperAreCounted() {
        let stamps = [Self.stamp(Self.report, "_mike", by: "_mike", changedBy: "_mike", at: 1),
                      Self.stamp(Self.report, "_Mike", by: "_mike", changedBy: "_mike", at: 2),
                      Self.stamp(Self.report, nil, by: "_mike", changedBy: "_mike", at: 3)]
        #expect(Check.helperLines([member("Mike", "_mike")], stamps: stamps).map(\.answer) == [.same, .same, .count(2)])
    }

    /// Who last changed a receipt is what counts, and comes first.
    @Test(arguments: [
        (me, "_mike", [Check.Answer.yes, .no]), ("_mike", me, [.no, .yes]), (nil, nil, [.cantTell(.noLastChange), .cantTell(.noAuthor)])
    ] as [(String?, String?, [CrewIdentityCheck.Answer])])
    func theReceiptsLines(changer: String?, creator: String?, answers: [CrewIdentityCheck.Answer]) throws {
        let lines = Check.receiptLines([Self.stamp(Self.receipt, by: creator, changedBy: changer)])
        #expect(lines.map(\.answer) == answers)
        #expect(try #require(lines.first).question.contains("last changed"))
        #expect(Check.receiptLines([]).map(\.answer) == [.cantTell(.noReceipt), .cantTell(.noReceipt)])
    }

    @Test func noLineHoldsAnID() {
        let stamps = [Self.stamp(Self.report, "_id-1", by: "_id-2", changedBy: "_id-3"), Self.stamp(Self.report, "_id-3", by: "_id-3"),
                      Self.stamp(Self.receipt, by: "_id-4", changedBy: "_id-5")]
        for line in Check.helperLines([member("Mike", "_id-1")], stamps: stamps) + Check.receiptLines(stamps) {
            #expect(!(line.question + line.answer.text).contains("_id"))
        }
    }
}
#endif
