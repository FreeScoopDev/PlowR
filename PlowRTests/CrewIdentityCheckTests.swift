#if DEBUG
import CloudKit
import Foundation
import Testing
@testable import PlowR

/// The Debug row's comparisons, on plain values: nothing here asks iCloud.
struct CrewIdentityCheckTests {
    private typealias Check = CrewIdentityCheck
    private static let me = CKCurrentUserDefaultName

    @Test(arguments: [
        ("_mike", "_mike", Check.Answer.same),
        ("_dana", "_mike", .different),
        (me, "_mike", .different),
        (nil, "_mike", .cantTell(code: nil)),
        ("", "_mike", .cantTell(code: nil)),
        ("_mike", nil, .cantTell(code: nil)),
        ("", "", .cantTell(code: nil)),
        (nil, nil, .cantTell(code: nil)),
        (me, me, .cantTell(code: nil))
    ] as [(String?, String?, CrewIdentityCheck.Answer)])
    func aReportsAuthorAndTheHelpersRow(creator: String?, helper: String?, answer: CrewIdentityCheck.Answer) {
        #expect(Check.isSameAccount(creator: creator, helper: helper) == answer)
    }

    @Test(arguments: [
        (me, Check.Answer.yes), ("_mike", .no), ("", .cantTell(code: nil)), (nil, .cantTell(code: nil))
    ] as [(String?, CrewIdentityCheck.Answer)])
    func whetherTheAuthorIsThisAccount(creator: String?, answer: CrewIdentityCheck.Answer) {
        #expect(Check.isThisAccount(creator: creator) == answer)
    }

    @Test(arguments: [
        (Check.Answer.same, "Same"), (.different, "Different"), (.yes, "Yes"), (.no, "No"),
        (.cantTell(code: nil), "Can't tell"), (.cantTell(code: 11), "Can't tell (11)")
    ] as [(CrewIdentityCheck.Answer, String)])
    func whatTheRowSays(answer: CrewIdentityCheck.Answer, text: String) {
        #expect(answer.text == text)
    }

    /// iCloud's own text can name a record, a zone, and its owner.
    @Test func aFailureSaysOnlyItsCode() {
        let error = CKError(.unknownItem, userInfo: [NSLocalizedDescriptionKey: "_mike"])
        #expect(Check.failed(error).text == "Can't tell (11)")
    }

    private func member(_ name: String, _ id: String?, hasJoined: Bool = true) -> CrewMember {
        CrewMember(id: "p-\(name)", name: name, hasJoined: hasJoined, userRecordID: id)
    }

    private func report(_ claimed: String?, by creator: String?, at time: TimeInterval = 0) -> CrewIdentityCheck.Report {
        CrewIdentityCheck.Report(claimedBy: claimed, creator: creator, createdAt: Date(timeIntervalSince1970: time))
    }

    @Test func eachHelpersNewestReportIsTheOneCompared() {
        let members = [member("Mike", "_mike"), member("Dana", "_dana"), member("Lee", "_lee"), member("Pat", nil, hasJoined: false)]
        let reports = [report("_mike", by: "_mike", at: 2), report("_mike", by: "_dana", at: 1),
                       report("_dana", by: "_dana", at: 1), report("_dana", by: "_mike", at: 2)]
        // Lee has sent nothing, and Pat, who hasn't joined, has no line.
        #expect(Check.helperLines(members, reports: reports).map(\.answer) == [.same, .different, .cantTell(code: nil), .no])
    }

    /// A report is never put down to the helper its author is: it would only
    /// ever read Same.
    @Test(arguments: ["_someone", nil] as [String?])
    func aReportThatMatchesNoHelperIsSaid(claimed: String?) {
        let lines = Check.helperLines([member("Mike", "_mike"), member("Dana", nil)], reports: [report(claimed, by: "_mike")])
        #expect(lines.map(\.answer) == [.cantTell(code: nil), .cantTell(code: nil), .yes])
    }

    @Test func noLineHoldsAnID() {
        let lines = Check.helperLines([member("Mike", "_id-1")], reports: [report("_id-1", by: "_id-2"), report("_id-3", by: "_id-3")])
        for line in lines { #expect(!(line.question + line.answer.text).contains("_id")) }
    }
}
#endif
