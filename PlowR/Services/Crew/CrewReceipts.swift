import Foundation
import SwiftData

/// The business's answer to one report, as its devices keep it: which version
/// is in the records (`CrewReceipt`), or that the owner deleted what was made
/// of it. A photo has one only once the owner has deleted it.
///
/// Kept by the report's (or photo's) record name in `CrewSyncState.receipts`,
/// apart from the owner records in `sent`: publishing deletes whatever of
/// those the routes no longer want, and would take a receipt for one.
nonisolated struct CrewKeptReceipt: Codable, Equatable {
    var receipt: CrewStoredRecord
    /// iCloud's last copy, to save it again from. nil: iCloud hasn't said it
    /// has one.
    var systemFields: Data?
    /// To be sent, until iCloud has it as it is here.
    var isWaiting = false
    /// iCloud has it as it is here, and the business's own account wrote that:
    /// what a delete from the zone goes by (`CrewCleanup`). nil: not known.
    var isConfirmed: Bool?
    /// Whose stop it was: a late photo of a deleted job goes to their gallery.
    /// Known here only, and never in the receipt.
    var clientID: String?
    /// iCloud's copy of the report is gone: nothing more can be made of it.
    var isReportGone: Bool?
    /// The owner asked for the report after it had been deleted or missed.
    var isAskedFor: Bool?

    init(_ receipt: CrewReceipt, clientID: String? = nil, systemFields: Data? = nil, isWaiting: Bool = false) {
        self.receipt = CrewStoredRecord(receipt.record)
        self.clientID = clientID
        self.systemFields = systemFields
        self.isWaiting = isWaiting
    }

    /// The business's own copy, as iCloud has it.
    init(fromICloud receipt: CrewReceipt, systemFields: Data) {
        self.init(receipt, systemFields: systemFields)
        isConfirmed = true
    }

    fileprivate var value: CrewReceipt? { try? CrewReceipt(record: receipt.record) }
    var revision: Int { value?.revision ?? 0 }
    var importedAt: Date { value?.importedAt ?? .distantPast }
    var isRemoved: Bool { value?.isRemoved == true }
    var isUnreadable: Bool { value?.isUnreadable == true }
    var isChangeUnreadable: Bool { value?.problem == CrewReceipt.changeUnreadable }
    /// The job made of it; "" for a passed stop, or nothing.
    var jobID: String { value?.serviceRecordID ?? "" }

    /// How long a receipt is kept once it is written.
    static let keptFor: TimeInterval = 90 * 86_400
    /// How long a job another device took in may be on its way.
    static let waitsAtMost: TimeInterval = 3 * 86_400
}

nonisolated extension CrewReceipt {
    /// `problem` of a report whose job, check, or missed stop the owner has
    /// deleted, and of a photo they have. Its helper still reads "received".
    static let removed = "removed"
    /// `problem` of a report that couldn't be read, once the owner has dismissed
    /// it. Nothing was made of it, so its helper doesn't read "received".
    static let unreadable = "unreadable"
    /// `problem` of a report whose job is in the records, from an earlier version:
    /// the owner has seen that this one can't be read. The business has the job, so
    /// its helper reads "received", and a later version changes it as any would.
    static let changeUnreadable = "changeUnreadable"

    /// Two devices' receipts of one report, at least one of them for a version
    /// that couldn't be read: what both say together, in either order. nil:
    /// neither is, and `CrewSyncState.hear` goes by which is later. A delete
    /// stands. A job taken in from a later version stands, and one from an
    /// earlier version too, with the change noted: unless `jobStands` is false,
    /// as when it is in no records here.
    static func combined(_ one: CrewReceipt, _ other: CrewReceipt, jobStands: Bool) -> CrewReceipt? {
        let pair = [one, other]
        guard pair.contains(where: \.isBroken) else { return nil }
        let revision = max(one.revision, other.revision)
        // The later of two alike, so that both devices keep the same one.
        func last(_ fits: (CrewReceipt) -> Bool) -> CrewReceipt? {
            pair.filter(fits).max { ($0.revision, $0.importedAt, $0.serviceRecordID) < ($1.revision, $1.importedAt, $1.serviceRecordID) }
        }
        let nothing = last(\.isUnreadable), change = last { $0.problem == changeUnreadable }
        let taken = last { !$0.isRemoved && !$0.isBroken }
        var result: CrewReceipt
        if let deleted = last({ $0.problem == removed }) {
            result = deleted
        } else if let taken, taken.revision == revision, pair.allSatisfy({ $0 == taken || $0.revision < revision }) {
            return taken
        } else if let nothing, !jobStands {
            result = nothing
        } else if let named = change ?? taken, !named.serviceRecordID.isEmpty {
            result = named
            result.problem = changeUnreadable
        } else {
            result = nothing ?? one
        }
        result.revision = revision
        if !pair.contains(result) { result.importedAt = max(one.importedAt, other.importedAt) + 0.001 }
        return result
    }

    /// Nothing is to be made of it, or not any more.
    var isRemoved: Bool { problem == Self.removed || isUnreadable }
    var isUnreadable: Bool { problem == Self.unreadable }
    private var isBroken: Bool { isUnreadable || problem == Self.changeUnreadable }
}

/// Something a helper sent that the owner has deleted, or is about to.
nonisolated struct CrewRemoval: Codable, Equatable {
    /// The report's record name, or the photo's.
    var name: String
    var operatorID: String
    /// The version of the report that was in the records.
    var revision = 0
    var clientID = ""
    /// A photo's report.
    var report: String?
}

/// Tells crew sharing of what the owner deletes, so it doesn't come back when
/// iCloud brings its report or picture again. Called where the owner's own
/// delete is done, never where copies are merged or a pass makes way for its
/// job. It may come before the save: `CrewSync` believes a removal only once
/// the records don't have it.
@MainActor
enum CrewRemovals {
    nonisolated static let notification = Notification.Name("CrewRemovals.ownerDeleted")
    nonisolated static let key = "removals"

    static func note(_ job: ServiceRecord, in context: ModelContext) { tell(removals(of: job), in: context) }

    /// With its photos, which are deleted with it.
    static func note(_ check: TriggerCheck, photos: [StopPhoto] = [], in context: ModelContext) {
        let mine = removals(of: check)
        guard !mine.isEmpty else { return }
        tell(mine + removals(of: photos), in: context)
    }

    static func note(_ photos: [StopPhoto], in context: ModelContext) { tell(removals(of: photos), in: context) }

    static func removals(of job: ServiceRecord) -> [CrewRemoval] {
        guard !job.crewReportID.isEmpty else { return [] }
        return [CrewRemoval(name: job.crewReportID, operatorID: job.operatorID, revision: job.takenIn?.revision ?? 0,
                            clientID: job.clientID)]
    }

    /// None of one the business made.
    static func removals(of check: TriggerCheck) -> [CrewRemoval] {
        let isHelpers = check.isFromStop && (!check.performedByName.isEmpty || check.crewReportRevision > 0)
        guard isHelpers else { return [] }
        return [CrewRemoval(name: CrewPass.check(check).reportName, operatorID: check.operatorID,
                            revision: check.crewReportRevision, clientID: check.clientID)]
    }

    static func removals(of missed: MissedStop) -> [CrewRemoval] {
        [CrewRemoval(name: CrewPass.missed(missed).reportName, operatorID: missed.operatorID,
                     revision: missed.crewReportRevision, clientID: missed.clientID)]
    }

    static func removals(of photos: [StopPhoto]) -> [CrewRemoval] {
        photos.filter { !$0.crewReportID.isEmpty }.map {
            CrewRemoval(name: CrewRecordType.photo.name($0.id.uuidString), operatorID: $0.operatorID, clientID: $0.clientID,
                        report: $0.crewReportID)
        }
    }

    /// All of one delete at once: each telling writes crew sharing's file.
    static func tell(_ removals: [CrewRemoval], in context: ModelContext) {
        guard !removals.isEmpty else { return }
        NotificationCenter.default.post(name: notification, object: context.container, userInfo: [key: removals])
    }

    /// Whether the records, as saved, have nothing of it: no job, check, or
    /// missed stop of the report, from any device; or no copy of the photo.
    static func isGone(_ removal: CrewRemoval, in context: ModelContext) throws -> Bool {
        guard removal.report != nil else { return try CrewPhotos.home(ofReport: removal.name, in: context) == nil }
        guard let id = CrewRecordType.photo.id(fromName: removal.name).flatMap({ UUID(uuidString: $0) }) else { return false }
        return try context.fetchCount(FetchDescriptor<StopPhoto>(predicate: #Predicate { $0.id == id })) == 0
    }

    /// Added to a job's delete question once its helper has been told that the
    /// business has it (`hasReceipt`).
    static func deleteLine(for job: ServiceRecord, hasReceipt: Bool) -> String? {
        guard hasReceipt, !job.performedByName.isEmpty else { return nil }
        return "\(job.performedByName) still sees it as received."
    }
}

nonisolated extension CrewSyncState {
    /// What an import is told of the receipt of the report named `name`.
    func receiptState(of name: String) -> CrewImportRules.Receipt {
        guard let kept = receipts[name] else { return .none }
        return kept.isRemoved ? .removed(kept.revision) : .taken
    }

    /// `report` is in the records, saved, as the record `recordID` ("" for a
    /// passed stop's). Changes nothing if a receipt says so already, or says
    /// the owner deleted it, unless they asked for it (`isAskedFor`).
    mutating func noteTaken(_ report: CrewStopReport, recordID: String, isAskedFor: Bool, at now: Date) {
        let name = report.recordName
        if var old = receipts[name], old.isRemoved ? !isAskedFor : old.revision >= report.revision {
            old.clientID = report.clientID
            // Never confirmed by this zone: "sent if missing".
            if old.systemFields == nil { old.isWaiting = true }
            receipts[name] = old
            return
        }
        write(name, revision: report.revision, recordID: recordID, problem: "", clientID: report.clientID, at: now)
        if isAskedFor { receipts[name]?.isAskedFor = true }
    }

    mutating func noteRemoved(_ removal: CrewRemoval, isUnreadable: Bool = false, at now: Date) {
        write(removal.name, revision: removal.revision, recordID: "",
              problem: isUnreadable ? CrewReceipt.unreadable : CrewReceipt.removed, clientID: removal.clientID, at: now)
        receipts[removal.name]?.isAskedFor = nil
    }

    /// The change in `revision` can't be read, and the owner knows. The job stands.
    mutating func noteChangeUnreadable(_ name: String, revision: Int, jobID: String, at now: Date) {
        write(name, revision: revision, recordID: jobID, problem: CrewReceipt.changeUnreadable, clientID: "", at: now)
    }

    /// Later than the one before it, even if this device's clock went back.
    private mutating func write(_ name: String, revision: Int, recordID: String, problem: String, clientID: String, at now: Date) {
        let old = receipts[name]
        let receipt = CrewReceipt(reportID: name, importedAt: max(now, old.map { $0.importedAt + 0.001 } ?? now),
                                  serviceRecordID: recordID, problem: problem, revision: max(revision, old?.revision ?? 0))
        var kept = old ?? CrewKeptReceipt(receipt)
        kept.receipt = CrewStoredRecord(receipt.record)
        kept.isWaiting = true
        kept.isConfirmed = nil
        if !clientID.isEmpty { kept.clientID = clientID }
        receipts[name] = kept
    }

    /// iCloud's copy of a receipt. It stands if it is of this version or a
    /// later one. Not over a delete, or an answer to one, that hasn't been
    /// sent. And only one the business's own account wrote last counts: every
    /// helper can write to the zone, and a receipt they wrote would hide a job.
    /// One that doesn't is written again from what is here, if `mayRewrite`.
    /// Of a version that couldn't be read, each device may know half
    /// (`CrewReceipt.combined`). `jobIsHere`: in this device's records.
    mutating func hear(_ theirs: CrewReceipt, systemFields: Data, isOwners: Bool, mayRewrite: Bool, jobIsHere: @autoclosure () -> Bool) {
        guard var ours = receipts[theirs.reportID] else {
            if isOwners { receipts[theirs.reportID] = CrewKeptReceipt(fromICloud: theirs, systemFields: systemFields) }
            return
        }
        let isUnsent = ours.isWaiting || ours.systemFields == nil
        let isSameAnswer = theirs.isRemoved ? ours.isAskedFor != true : !ours.isRemoved
        ours.systemFields = systemFields
        ours.isConfirmed = nil
        // Once ours has been sent, whoever wrote theirs had seen it: a receipt alone
        // no longer shows that anyone has the job.
        if isOwners, let mine = ours.value, let both = CrewReceipt.combined(mine, theirs, jobStands: isUnsent || jobIsHere()) {
            // Ours goes on top, but not again to say that a job isn't here: another
            // device may have it, and each would write over the other for good.
            ours.isWaiting = both != theirs && (isUnsent || !both.isUnreadable)
            ours.isConfirmed = both == theirs ? true : nil
            ours.receipt = CrewStoredRecord(both.record)
            ours.isAskedFor = nil
        } else if isOwners, !isUnsent || theirs.revision > ours.revision || theirs.revision == ours.revision && isSameAnswer {
            ours.receipt = CrewStoredRecord(theirs.record)
            ours.isWaiting = false
            ours.isConfirmed = true
            ours.isAskedFor = nil
        } else if isUnsent || mayRewrite {
            ours.isWaiting = true
        }
        receipts[theirs.reportID] = ours
    }

    /// iCloud's copy of the receipt of `report` can't be read as one, or is
    /// about another report: ours goes on top of it, if `mayRewrite` or it
    /// hasn't been sent.
    mutating func hearUnreadable(_ report: String, systemFields: Data, mayRewrite: Bool) {
        guard var ours = receipts[report] else { return }
        if mayRewrite || ours.systemFields == nil { ours.isWaiting = true }
        ours.systemFields = systemFields
        ours.isConfirmed = nil
        receipts[report] = ours
    }

    /// iCloud saved a receipt: sent, unless it says something else by now.
    mutating func receiptWasSaved(_ saved: CrewReceipt, systemFields: Data) {
        guard var ours = receipts[saved.reportID] else { return }
        ours.systemFields = systemFields
        if ours.receipt == CrewStoredRecord(saved.record) {
            ours.isWaiting = false
            ours.isConfirmed = true
            ours.isAskedFor = nil
        }
        receipts[saved.reportID] = ours
    }

    /// Someone deleted a receipt from the zone. One that isn't old goes back:
    /// without it a deleted job would return on a new phone. So does one that
    /// something here still needs.
    mutating func receiptWasDeleted(_ report: String, at now: Date) {
        guard let ours = receipts[report] else { return }
        guard now.timeIntervalSince(ours.importedAt) < CrewKeptReceipt.keptFor || needsReceipt(of: report) else {
            forgetReceipt(of: report)
            return
        }
        receipts[report]?.systemFields = nil
        receipts[report]?.isConfirmed = nil
        receipts[report]?.isWaiting = true
    }

    mutating func forgetReceipt(of report: String) {
        receipts[report] = nil
        savedHere[report] = nil
    }

    /// The zone is gone, or another account's: of its receipts only what the
    /// ones in `kept` say here is still of use, and nothing is to be sent.
    mutating func forgetReceipts(but kept: (String, CrewKeptReceipt) -> Bool) {
        receipts = receipts.filter { kept($0.key, $0.value) }.mapValues {
            var receipt = $0
            (receipt.systemFields, receipt.isWaiting, receipt.isConfirmed) = (nil, false, nil)
            return receipt
        }
        removals = [:]
    }
}
