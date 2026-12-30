#if DEBUG
import CloudKit
import SwiftUI

/// Which iCloud account CloudKit records on shared crew work, for checking on
/// real devices what `CrewRecordOrigin` relies on. Debug builds only.
///
/// It answers, and never says of whom: an account's ID, a record's name, and
/// a zone's owner are compared here and go no further, not even to the log.
nonisolated enum CrewIdentityCheck {
    enum Answer: Equatable {
        case same, different, yes, no
        /// Yes, for this many.
        case count(Int)
        case cantTell(Reason)

        var text: String {
            switch self {
            case .same: "Same"
            case .different: "Different"
            case .yes: "Yes"
            case .no: "No"
            case .count(let count): "Yes, \(count)"
            case .cantTell(let reason): "Can't tell: \(reason.text)"
            }
        }
    }

    enum Reason: Equatable {
        case noReportMatches, nothingSentFromHere, noReceipt
        case helperHasNoAccount, helperReadsAsThisAccount
        case noAuthor, noLastChange
        /// iCloud's code only: its description can name the record and the zone.
        case readFailed(code: Int)

        var text: String {
            switch self {
            case .noReportMatches: "no report matches this helper yet"
            case .nothingSentFromHere: "no report sent from this phone yet"
            case .noReceipt: "no receipt yet"
            case .helperHasNoAccount: "this helper's row has no account"
            case .helperReadsAsThisAccount: "this helper's row reads as this account"
            case .noAuthor: "iCloud doesn't say who created it"
            case .noLastChange: "iCloud doesn't say who last changed it"
            case .readFailed(let code): "read failed (code \(code))"
            }
        }
    }

    struct Line: Equatable {
        var question: String
        var answer: Answer
    }

    /// What the check needs of a record in the crew zone: whose the phone that
    /// wrote it says it is, and whose iCloud says.
    struct Stamp: Equatable {
        var type: String
        var claimedBy: String?
        var creator: String?
        var changer: String?
        var createdAt: Date?
    }

    // MARK: The comparisons

    /// Is the account iCloud names (`person`) the one on the helper's row? The
    /// stand-in for "this account" is nobody's ID: a helper's row should never
    /// have it, so nothing is compared with one that does.
    static func isSameAccount(_ person: String?, helper: String?, unnamed: Reason) -> Answer {
        guard let helper, !helper.isEmpty else { return .cantTell(.helperHasNoAccount) }
        guard helper != CKCurrentUserDefaultName else { return .cantTell(.helperReadsAsThisAccount) }
        guard let person, !person.isEmpty else { return .cantTell(unnamed) }
        return person == helper ? .same : .different
    }

    /// Does iCloud name whoever is signed in here? Only by the stand-in name,
    /// which is what the crew code goes by: the account's own ID in its place
    /// is a No.
    static func isThisAccount(_ person: String?, unnamed: Reason) -> Answer {
        guard let person, !person.isEmpty else { return .cantTell(unnamed) }
        return person == CKCurrentUserDefaultName ? .yes : .no
    }

    static func failed(_ error: any Error) -> Answer { .cantTell(.readFailed(code: (error as NSError).code)) }

    // MARK: Which record

    static func newestReceipt(in stamps: [Stamp]) -> Stamp? {
        newest(stamps.filter { $0.type == CrewRecordType.receipt.rawValue })
    }

    /// Found by what the phone that wrote it says (`claimedBy`), never by its
    /// author, which would only compare the author with itself.
    static func newestReport(of helper: String?, in stamps: [Stamp]) -> Stamp? {
        guard let helper, !helper.isEmpty else { return nil }
        return newest(stamps.filter { $0.type == CrewRecordType.stopReport.rawValue && $0.claimedBy == helper })
    }

    private static func newest(_ stamps: [Stamp]) -> Stamp? {
        stamps.max { $0.createdAt ?? .distantPast < $1.createdAt ?? .distantPast }
    }

    /// The newest report made on this phone, for this crew and as this person,
    /// that iCloud has taken (in an older version, perhaps).
    static func newestSentReport(in entries: [CrewOutboxEntry], for membership: CrewMembership) -> CrewOutboxEntry? {
        entries.filter {
            $0.report != nil && $0.zone == membership.zone && $0.memberID == membership.memberID
                && ($0.isConfirmed || $0.systemFields != nil)
        }
        .max { $0.madeAt < $1.madeAt }
    }

    // MARK: The lines

    /// For each helper who joined, their newest report: who created it, which
    /// says whose it is (`CrewImportRules.performer`), then who last changed it,
    /// which only has a job looked at if it was someone else (`isByAnotherHand`).
    /// Then how many reports are nobody's on the list: a helper's newest may be
    /// among them, and an older one compared above.
    static func helperLines(_ members: [CrewMember], stamps: [Stamp]) -> [Line] {
        let joined = members.filter(\.hasJoined)
        let lines = joined.flatMap { member in
            let helper = member.userRecordID
            let report = newestReport(of: helper, in: stamps)
            return [Line(question: "\(member.name): newest matching report created by the account on their row",
                         answer: isSameAccount(report?.creator, helper: helper, unnamed: report == nil ? .noReportMatches : .noAuthor)),
                    Line(question: "\(member.name): that report last changed by the account on their row",
                         answer: isSameAccount(report?.changer, helper: helper, unnamed: report == nil ? .noReportMatches : .noLastChange))]
        }
        let known = Set(joined.compactMap(\.userRecordID))
        let nobodys = stamps.filter { stamp in
            stamp.type == CrewRecordType.stopReport.rawValue && stamp.claimedBy.map { !known.contains($0) } ?? true
        }
        return lines + [Line(question: "Reports that match no helper", answer: nobodys.isEmpty ? .no : .count(nobodys.count))]
    }

    /// Who last changed it comes first: a receipt counts only if that was the
    /// business's own account (`CrewSync`, `CrewCleanup`), whoever created it.
    static func receiptLines(_ stamps: [Stamp]) -> [Line] {
        let receipt = newestReceipt(in: stamps)
        return receiptLines(changed: isThisAccount(receipt?.changer, unnamed: receipt == nil ? .noReceipt : .noLastChange),
                            created: isThisAccount(receipt?.creator, unnamed: receipt == nil ? .noReceipt : .noAuthor))
    }

    static func receiptLines(changed: Answer, created: Answer) -> [Line] {
        [Line(question: "Newest receipt in the crew zone: last changed by this account", answer: changed),
         Line(question: "Newest receipt in the crew zone: created by this account", answer: created)]
    }

    /// As the business reads it: who created a report says whose it is.
    static func ownReportLines(created: Answer, changed: Answer) -> [Line] {
        [Line(question: "Newest report sent from this phone: created by this account", answer: created),
         Line(question: "Newest report sent from this phone: last changed by this account", answer: changed)]
    }
}

nonisolated extension CrewIdentityCheck.Stamp {
    init(_ ck: CKRecord) {
        let origin = CrewRecordOrigin(ck)
        self.init(type: ck.recordType, claimedBy: ck["memberID"] as? String, creator: origin.createdBy,
                  changer: origin.changedBy, createdAt: ck.creationDate)
    }
}

/// What the check reads from iCloud: it only ever fetches.
@MainActor
enum CrewIdentityReader {
    private typealias Check = CrewIdentityCheck

    static func run() async -> [CrewIdentityCheck.Line] {
        let isBusiness = CrewSync.shared.knowsZone
        let membership = CrewHelperSync.shared.activeMembership
        guard isBusiness || membership != nil else {
            return [Check.Line(question: "This device shares or is on a crew", answer: .no)]
        }
        // Never under tests or in the offline demo.
        guard CrewSync.shared.mayUseICloud else {
            return [Check.Line(question: "This launch may ask iCloud", answer: .no)]
        }
        let container = CKContainer(identifier: CrewSync.containerID)
        var lines: [Check.Line] = []
        if isBusiness { lines += await businessLines(container) }
        if let membership { lines += await helperLines(membership, container) }
        return lines
    }

    // MARK: The business's device

    private static func businessLines(_ container: CKContainer) async -> [CrewIdentityCheck.Line] {
        let helpers = "Helpers' newest reports and the accounts on their rows"
        let stamps: [Check.Stamp]
        do {
            stamps = try await zoneStamps(container.privateCloudDatabase)
        } catch {
            let failed = Check.failed(error)
            return [Check.Line(question: helpers, answer: failed)] + Check.receiptLines(changed: failed, created: failed)
        }
        do {
            let people = try await CloudCrewShareStore().fetch()?.participants ?? []
            return Check.helperLines(CrewMembers.list(from: people), stamps: stamps) + Check.receiptLines(stamps)
        } catch {
            return [Check.Line(question: helpers, answer: Check.failed(error))] + Check.receiptLines(stamps)
        }
    }

    /// Everything in the crew zone, apart from the sync engine and what it has
    /// fetched: the one field asked for leaves the photos' pictures in iCloud.
    /// A record that can't be read fails it all, as it may be the newest.
    private static func zoneStamps(_ database: CKDatabase) async throws -> [CrewIdentityCheck.Stamp] {
        let zone = CKRecordZone.ID(zoneName: CrewSync.zoneName, ownerName: CKCurrentUserDefaultName)
        var stamps: [Check.Stamp] = []
        var token: CKServerChangeToken?
        var isMore = true
        while isMore {
            let page = try await database.recordZoneChanges(inZoneWith: zone, since: token, desiredKeys: ["memberID"])
            for result in page.modificationResultsByID.values { stamps.append(Check.Stamp(try result.get().record)) }
            token = page.changeToken
            isMore = page.moreComing
        }
        return stamps
    }

    // MARK: A helper's device

    private static func helperLines(_ membership: CrewMembership, _ container: CKContainer) async -> [CrewIdentityCheck.Line] {
        let database = container.sharedCloudDatabase
        let zone = membership.zone.zoneID
        var created = CrewIdentityCheck.Answer.cantTell(.nothingSentFromHere), changed = created
        if let newest = Check.newestSentReport(in: CrewHelperSync.shared.outbox.entries(), for: membership) {
            do {
                let stamp = Check.Stamp(try await database.record(for: CKRecord.ID(recordName: newest.name, zoneID: zone)))
                created = Check.isThisAccount(stamp.creator, unnamed: .noAuthor)
                changed = Check.isThisAccount(stamp.changer, unnamed: .noLastChange)
            } catch {
                created = Check.failed(error)
                changed = created
            }
        }
        var share: CrewIdentityCheck.Answer
        do {
            let record = try await database.record(for: CKRecord.ID(recordName: CKRecordNameZoneWideShare, zoneID: zone))
            share = record is CKShare ? .yes : .no
        } catch let error as CKError where error.code == .unknownItem {
            share = .no
        } catch {
            share = Check.failed(error)
        }
        return Check.ownReportLines(created: created, changed: changed)
            + [Check.Line(question: "This phone can fetch the crew's share record", answer: share)]
    }
}

/// Settings > Developer: runs the check when tapped, and shows its answers.
struct CrewIdentityCheckRow: View {
    @State private var lines: [CrewIdentityCheck.Line] = []
    @State private var isRunning = false

    var body: some View {
        Button {
            isRunning = true
            lines = []
            Task {
                lines = await CrewIdentityReader.run()
                isRunning = false
            }
        } label: {
            Label(isRunning ? "Checking…" : "Identity Check", systemImage: "person.crop.circle.badge.questionmark")
        }
        .disabled(isRunning)
        ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
            LabeledContent(line.question, value: line.answer.text)
        }
    }
}
#endif
