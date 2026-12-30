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
        /// Nothing to compare, or a read that failed, with iCloud's code for why.
        case cantTell(code: Int?)

        static let nothingToCompare = Answer.cantTell(code: nil)

        var text: String {
            switch self {
            case .same: "Same"
            case .different: "Different"
            case .yes: "Yes"
            case .no: "No"
            case .cantTell(let code): code.map { "Can't tell (\($0))" } ?? "Can't tell"
            }
        }
    }

    struct Line: Equatable {
        var question: String
        var answer: Answer
    }

    /// A stop report as the business's device reads it: whose the phone that
    /// wrote it says it is, and whose iCloud says.
    struct Report {
        var claimedBy: String?
        var creator: String?
        var createdAt: Date
    }

    // MARK: The comparisons

    /// Is the account iCloud names as a report's creator the one on the
    /// helper's row? The stand-in for "this account" is nobody's ID: a helper's
    /// row should never have it, so nothing is compared with one that does.
    static func isSameAccount(creator: String?, helper: String?) -> Answer {
        guard let creator, !creator.isEmpty, let helper, !helper.isEmpty, helper != CKCurrentUserDefaultName else {
            return .nothingToCompare
        }
        return creator == helper ? .same : .different
    }

    /// Does iCloud name a record's creator as whoever is signed in here? Only by
    /// the stand-in name, which is what the crew code goes by: the account's own
    /// ID in its place is a No.
    static func isThisAccount(creator: String?) -> Answer {
        guard let creator, !creator.isEmpty else { return .nothingToCompare }
        return creator == CKCurrentUserDefaultName ? .yes : .no
    }

    /// A line for each helper who joined, about their newest report, and one for
    /// reports that are nobody's on the list. A report is found by what its
    /// phone says (`claimedBy`), never by its creator, which would only compare
    /// the creator with itself.
    static func helperLines(_ members: [CrewMember], reports: [Report]) -> [Line] {
        let joined = members.filter(\.hasJoined)
        let lines = joined.map { member in
            let theirs = reports.filter { $0.claimedBy != nil && $0.claimedBy == member.userRecordID }
            let newest = theirs.max { $0.createdAt < $1.createdAt }
            return Line(question: "\(member.name): newest report's author and their row in Helpers",
                        answer: isSameAccount(creator: newest?.creator, helper: member.userRecordID))
        }
        let known = Set(joined.compactMap(\.userRecordID))
        let isAnyNobodys = reports.contains { report in report.claimedBy.map { !known.contains($0) } ?? true }
        return lines + [Line(question: "Reports that match no helper", answer: isAnyNobodys ? .yes : .no)]
    }

    /// Only iCloud's code: its description can name the record and the zone.
    static func failed(_ error: any Error) -> Answer { .cantTell(code: (error as NSError).code) }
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
        let receiptQuestion = "Newest receipt in the crew zone: iCloud names this account as its author"
        let records: [CKRecord]
        do {
            records = try await zoneRecords(container.privateCloudDatabase)
        } catch {
            return [Check.Line(question: "Newest reports' authors and the Helpers list", answer: Check.failed(error)),
                    Check.Line(question: receiptQuestion, answer: Check.failed(error))]
        }
        let reports = records.filter { $0.recordType == CrewRecordType.stopReport.rawValue }.map {
            Check.Report(claimedBy: $0["memberID"] as? String, creator: $0.creatorUserRecordID?.recordName,
                         createdAt: $0.creationDate ?? .distantPast)
        }
        let receipt = records.filter { $0.recordType == CrewRecordType.receipt.rawValue }
            .max { $0.creationDate ?? .distantPast < $1.creationDate ?? .distantPast }
        let receiptLine = Check.Line(question: receiptQuestion,
                                     answer: Check.isThisAccount(creator: receipt?.creatorUserRecordID?.recordName))
        do {
            let people = try await CloudCrewShareStore().fetch()?.participants ?? []
            return Check.helperLines(CrewMembers.list(from: people), reports: reports) + [receiptLine]
        } catch {
            return [Check.Line(question: "Newest reports' authors and the Helpers list", answer: Check.failed(error)), receiptLine]
        }
    }

    /// Everything in the crew zone, apart from the sync engine and what it has
    /// fetched: the one field asked for leaves the photos' pictures in iCloud.
    /// A record that can't be read fails it all, as it may be the newest.
    private static func zoneRecords(_ database: CKDatabase) async throws -> [CKRecord] {
        let zone = CKRecordZone.ID(zoneName: CrewSync.zoneName, ownerName: CKCurrentUserDefaultName)
        var records: [CKRecord] = []
        var token: CKServerChangeToken?
        var isMore = true
        while isMore {
            let page = try await database.recordZoneChanges(inZoneWith: zone, since: token, desiredKeys: ["memberID"])
            for result in page.modificationResultsByID.values { records.append(try result.get().record) }
            token = page.changeToken
            isMore = page.moreComing
        }
        return records
    }

    // MARK: A helper's device

    private static func helperLines(_ membership: CrewMembership, _ container: CKContainer) async -> [CrewIdentityCheck.Line] {
        let database = container.sharedCloudDatabase
        let zone = membership.zone.zoneID
        // Saved from this phone, as this person, and taken by iCloud.
        let newest = CrewHelperSync.shared.outbox.entries()
            .filter {
                $0.report != nil && $0.zone == membership.zone && $0.memberID == membership.memberID
                    && ($0.isConfirmed || $0.systemFields != nil)
            }
            .max { $0.sentAt ?? $0.madeAt < $1.sentAt ?? $1.madeAt }
        var author = CrewIdentityCheck.Answer.nothingToCompare
        if let newest {
            do {
                let record = try await database.record(for: CKRecord.ID(recordName: newest.name, zoneID: zone))
                author = Check.isThisAccount(creator: record.creatorUserRecordID?.recordName)
            } catch {
                author = Check.failed(error)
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
        return [Check.Line(question: "Newest report from this phone: iCloud names this account as its author", answer: author),
                Check.Line(question: "This phone can fetch the crew's share record", answer: share)]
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
