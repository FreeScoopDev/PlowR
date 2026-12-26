import CloudKit
import Foundation
import SwiftData

/// What may be deleted from the business's zone in iCloud. Helpers' reports and
/// photos there use the business's storage, and every helper's phone downloads
/// them; but until this device's records are in iCloud too, the zone has the
/// only other copy. So the answer is no unless everything here says yes:
///
/// - **A report**: its receipt is a week old, iCloud has that receipt as it is
///   here, and the business's own account wrote it last. This device has what
///   was made of the report, of that version or a later one, or the receipt says
///   the owner deleted it. And an upload of the app's own records that started
///   after that was saved here has succeeded.
/// - **A photo**: the same of its report, whether that is still there or not,
///   and the photo itself is in the records, with such an upload after its own
///   save. Or the owner deleted it, by its own receipt.
/// - **A run**: a week after it ended, with none of its reports left; or a month
///   after its last change.
/// - **A receipt**: after `CrewKeptReceipt.keptFor`, once its report is gone.
///
/// Never anything that waits here, couldn't be read, or is being deleted by the
/// owner. It only looks. `CrewSync` asks iCloud whether
/// it still has the same (`stillTrue`) before anything is deleted.
@MainActor
struct CrewCleanup {
    let state: CrewSyncState
    /// The records as saved: a context of its own, with nothing changed in it.
    let records: ModelContext
    let now: Date
    /// When the last upload of the app's own records that worked began.
    let uploadBegan: Date?

    /// How long a report, its photos, and a run that has ended stay: late
    /// photos and departures come, and the helper's phone keeps its copy as long.
    /// Seven days, but in a Debug launch that asks for less.
    nonisolated static let keepsWork = CrewFeature.keepsWork(arguments: ProcessInfo.processInfo.arguments)
    /// How long a run that was never ended stays.
    nonisolated static let keepsOpenRun: TimeInterval = 30 * 86_400

    struct Found {
        /// The records to delete, by name, each with the name of the receipt it
        /// goes by ("" for a run).
        var deletes: [String: String] = [:]
        /// In the records, and not known here since when: from now, then.
        var firstSeen: Set<String> = []
        /// The reports looked at so far: each photo asks again.
        fileprivate var isDoneWith: [String: Bool] = [:]
    }

    /// Whether `name` is a record that is deleted only by these rules. The
    /// business's own are the routes' (`CrewDiff`).
    nonisolated static func covers(_ name: String) -> Bool {
        [CrewRecordType.stopReport, .photo, .run, .receipt].contains { $0.id(fromName: name) != nil }
    }

    /// Throws if the records can't be read: then nothing is known of any.
    func look() throws -> Found {
        var found = Found()
        let receipt = CrewRecordType.receipt
        let reports = state.receipts.filter { CrewRecordType.stopReport.id(fromName: $0.key) != nil }
        for (name, kept) in reports where kept.isReportGone != true {
            if try isDoneWith(report: name, &found) { found.deletes[name] = receipt.name(name) }
        }

        let reportOfPhoto = try reportsOfPhotos()
        for name in state.photosTaken where state.receipts[name]?.isRemoved != true && !state.isWaiting(name) {
            guard let report = reportOfPhoto[name], try isDoneWith(report: report, &found), isUploaded(name, &found) else { continue }
            found.deletes[name] = receipt.name(report)
        }
        for (name, kept) in state.receipts where CrewRecordType.photo.id(fromName: name) != nil {
            guard kept.isRemoved, kept.isReportGone != true, stands(kept, for: Self.keepsWork), !state.isWaiting(name),
                  isUploaded(name, &found) else { continue }
            found.deletes[name] = receipt.name(name)
        }

        let waiting = state.reportsWaiting
        for name in state.inbox.keys where isOver(run: name, reportsWaiting: waiting) { found.deletes[name] = "" }

        // A late photo of a deleted job is known by its report's receipt.
        let needed = waiting.union(state.photosTaken.compactMap { reportOfPhoto[$0] })
        for (name, kept) in state.receipts where kept.isReportGone == true && !needed.contains(name) && !state.isWaiting(name) {
            if stands(kept, for: CrewKeptReceipt.keptFor) { found.deletes[receipt.name(name)] = receipt.name(name) }
        }
        return found
    }

    /// Those of `deletes` that iCloud, asked now, has as they are known here:
    /// a helper may have changed a report, or written over a receipt, that this
    /// device hasn't fetched yet. One iCloud didn't answer for isn't among them.
    func stillTrue(_ deletes: [String: String], by answer: CrewRecordsAgain) -> Set<String> {
        let theirs = Dictionary(answer.records.map { ($0.recordID.recordName, $0) }, uniquingKeysWith: { first, _ in first })
        let gone = Set(answer.gone)
        func isReceiptSame(_ name: String) -> Bool {
            guard let report = CrewRecordType.receipt.id(fromName: name), let ours = state.receipts[report],
                  let ck = theirs[name], CrewRecordOrigin(ck).changedBy == CKCurrentUserDefaultName,
                  let receipt = CrewCloudRecord.crewRecord(from: ck).flatMap({ try? CrewReceipt(record: $0.record) }) else { return false }
            return ours.receipt.record.matchesServerCopy(receipt.record)
        }
        func isRecordSame(_ name: String) -> Bool {
            // What a photo is never changes, and asking would download it.
            if CrewRecordType.photo.id(fromName: name) != nil || CrewRecordType.receipt.id(fromName: name) != nil { return true }
            if gone.contains(name) { return true }
            guard let record = theirs[name].flatMap({ CrewCloudRecord.crewRecord(from: $0)?.record }) else { return false }
            if let kept = state.receipts[name] {
                let report = try? CrewStopReport(record: record)
                // Dismissed as it couldn't be read, and this one can be.
                if kept.isUnreadable, let report, !CrewImportRules.isUnusable(report) { return false }
                // One that can't be read has at most its number.
                let revision = report?.revision ?? (kept.isRemoved ? record.whole("revision") ?? 0 : nil)
                return revision.map { $0 <= kept.revision } ?? false
            }
            return state.inbox[name]?.record.matchesServerCopy(record) ?? false
        }
        return Set(deletes.filter { name, receipt in (receipt.isEmpty || isReceiptSame(receipt)) && isRecordSame(name) }.keys)
    }

    /// What `stillTrue` needs of iCloud.
    static func names(toAskFor deletes: [String: String]) -> [String] {
        Set(deletes.keys.filter { CrewRecordType.photo.id(fromName: $0) == nil } + deletes.values.filter { !$0.isEmpty }).sorted()
    }

    // MARK: Each condition

    private func isDoneWith(report name: String, _ found: inout Found) throws -> Bool {
        if let known = found.isDoneWith[name] { return known }
        var isDone = false
        if let kept = state.receipts[name], stands(kept, for: Self.keepsWork), !state.isWaiting(name),
           try kept.isRemoved || hasRecord(ofReport: name, revision: kept.revision) {
            isDone = isUploaded(name, &found)
        }
        found.isDoneWith[name] = isDone
        return isDone
    }

    /// iCloud has the receipt as it is here, by the business's own account, and
    /// it was written that long ago.
    private func stands(_ kept: CrewKeptReceipt, for age: TimeInterval) -> Bool {
        kept.isConfirmed == true && !kept.isWaiting && kept.systemFields != nil && kept.importedAt > .distantPast
            && now.timeIntervalSince(kept.importedAt) >= age
    }

    /// One that doesn't say which version it is of may be from an older backup.
    private func hasRecord(ofReport name: String, revision: Int) throws -> Bool {
        switch try CrewPhotos.home(ofReport: name, in: records) {
        case .job(let job): (job.takenIn?.revision ?? -1) >= revision
        case .pass(let pass): pass.revision >= revision
        case nil: false
        }
    }

    private func isUploaded(_ name: String, _ found: inout Found) -> Bool {
        guard let saved = state.savedHere[name] else {
            found.firstSeen.insert(name)
            return false
        }
        return uploadBegan.map { $0 > saved } ?? false
    }

    /// The photos in the records that came with a report, with its name.
    private func reportsOfPhotos() throws -> [String: String] {
        guard !state.photosTaken.isEmpty else { return [:] }
        var fetch = FetchDescriptor<StopPhoto>(predicate: #Predicate { $0.crewReportID != "" })
        fetch.propertiesToFetch = [\.id, \.crewReportID]
        return Dictionary(try records.fetch(fetch).map { (CrewRecordType.photo.name($0.id.uuidString), $0.crewReportID) },
                          uniquingKeysWith: { first, _ in first })
    }

    /// By the helper's clock and iCloud's, whichever is later: a phone's may be
    /// years behind.
    private func isOver(run name: String, reportsWaiting: Set<String>) -> Bool {
        guard state.unread[name] == nil, let item = state.inbox[name], let run = try? CrewRun(record: item.record),
              let saved = item.origin.savedAt else { return false }
        let reports = CrewStopReport.recordName(runID: run.runID, stopID: "")
        guard !reportsWaiting.contains(where: { $0.hasPrefix(reports) }) else { return false }
        if now.timeIntervalSince(max(run.updatedAt, run.endedAt ?? .distantPast, saved)) >= Self.keepsOpenRun { return true }
        guard let endedAt = run.endedAt, now.timeIntervalSince(max(endedAt, saved)) >= Self.keepsWork else { return false }
        return !state.receipts.contains { $0.value.isReportGone != true && $0.key.hasPrefix(reports) }
    }
}

nonisolated extension CrewSyncState {
    /// What was made of a report, or a photo, was saved here just now, or first
    /// seen here. Never before the latest upload began, over or still running:
    /// this phone's clock may have gone back since, and that upload would seem
    /// to have had it.
    mutating func noteSavedHere(_ name: String, at now: Date, latestUploadBegan: Date?) {
        savedHere[name] = max(now, latestUploadBegan.map { $0 + 0.001 } ?? now)
    }

    /// Not in the records yet, not readable, or being deleted by the owner.
    func isWaiting(_ name: String) -> Bool {
        inbox[name] != nil || unread[name] != nil || removals[name] != nil
    }

    /// The reports that wait here, with those a photo here waits for.
    var reportsWaiting: Set<String> {
        let waiting = inbox.flatMap { [$0.key, $0.value.record.text("reportID") ?? ""] }
            + unread.flatMap { [$0.key, $0.value.report ?? ""] } + removals.keys
        return Set(waiting.filter { CrewRecordType.stopReport.id(fromName: $0) != nil })
    }

    /// Something here still goes by the receipt of `name`, a report or a photo,
    /// or may yet: without it, a report would be made a job again.
    func needsReceipt(of name: String) -> Bool {
        receipts[name]?.isReportGone != true || isWaiting(name) || reportsWaiting.contains(name)
    }

    /// `run` leaves the inbox. A report of it may still come.
    mutating func keepWhatsLeft(of run: CrewRun, at now: Date) {
        runsGone = runsGone.filter { now.timeIntervalSince($0.value.goneAt) < CrewRunGone.keptFor }
        runsGone[run.runID] = CrewRunGone(startedAt: run.startedAt, routeName: run.routeName, goneAt: now)
    }

    /// iCloud no longer has `name`, a report or a photo.
    mutating func recordIsGone(_ name: String) {
        receipts[name]?.isReportGone = true
        guard CrewRecordType.photo.id(fromName: name) != nil else { return }
        photosTaken.remove(name)
        if receipts[name] == nil { savedHere[name] = nil }
    }
}
