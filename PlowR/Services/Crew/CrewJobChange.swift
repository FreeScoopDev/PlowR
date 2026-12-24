import Foundation
import SwiftData

/// What a later version of a helper's report does to the job made from an
/// earlier one: only what the helper changed is written, and only where the
/// owner hasn't changed it since. What isn't written is kept and pointed out
/// (`CrewTakenIn`, `CrewReview.changed`).
enum CrewJobChange {
    struct Lines: Equatable {
        /// The job's.
        var job: [ServiceRecord.Line]
        /// The report's, a service that stays at the price it first came with.
        var report: [ServiceRecord.Line] = []
        /// Of the report's, what this version added or changed and the job didn't take.
        var refused: [ServiceRecord.Line] = []
        /// Of the job's, what this version took off and the job kept.
        var kept: [ServiceRecord.Line] = []
    }

    /// `job`'s lines after the report's went from `old` to `new`. `isFixed`:
    /// the job's stay as they are, whatever the report says.
    static func lines(of job: [ServiceRecord.Line], from old: [ServiceRecord.Line], to new: [ServiceRecord.Line],
                      isFixed: Bool) -> Lines {
        var result = Lines(job: [])
        var job = keyed(job)
        let old = keyed(old), new = keyed(new)
        for (key, line) in new {
            let index = job.firstIndex { $0.key == key }
            let isThere = index.map { job[$0].line.quantity == line.quantity } ?? false
            guard let before = old.first(where: { $0.key == key })?.line else {
                result.report.append(line)
                if isThere { continue }   // the owner had added it
                if isFixed || index != nil { result.refused.append(line) } else { job.append((key, line)) }
                continue
            }
            guard before.quantity != line.quantity else {
                result.report.append(before)
                continue
            }
            result.report.append(line)
            if isThere { continue }
            if let index, !isFixed, isUntouched(job[index].line, since: before) {
                job[index].line = line
            } else {
                result.refused.append(line)
            }
        }
        for (key, before) in old where !new.contains(where: { $0.key == key }) {
            guard let index = job.firstIndex(where: { $0.key == key }) else { continue }
            if !isFixed && isUntouched(job[index].line, since: before) {
                job.remove(at: index)
            } else {
                result.kept.append(job[index].line)
            }
        }
        result.job = job.map(\.line)
        return result
    }

    /// Each line with what it is of: its service, or its name when it has
    /// none, and which of those it is.
    private static func keyed(_ lines: [ServiceRecord.Line]) -> [(key: String, line: ServiceRecord.Line)] {
        var seen: [String: Int] = [:]
        return lines.map { line in
            let of = WorkLog.ServiceKey(line).raw, count = seen[of, default: 0]
            seen[of] = count + 1
            return ("\(count) \(of)", line)
        }
    }

    /// The owner hasn't changed it: saving a job's page can reorder lines and
    /// name a service as the catalog does now, and neither is a change.
    private static func isUntouched(_ line: ServiceRecord.Line, since old: ServiceRecord.Line) -> Bool {
        line.price == old.price && (line.needsPrice ?? false) == (old.needsPrice ?? false) && line.quantity == old.quantity
    }

    /// iCloud keeps a time to the millisecond.
    static func isSame(_ a: Date?, _ b: Date?) -> Bool {
        guard let a, let b else { return a == nil && b == nil }
        return abs(a.timeIntervalSince(b)) < 0.01
    }
}

extension ServiceRecord {
    /// Takes in the done report `next`, of which the job has `old`. On an
    /// invoice (`isBilled`) its services, times, and minutes stay.
    func takeWork(_ next: CrewTakenIn, over old: CrewTakenIn, isBilled: Bool) {
        let keepsVisitsLines = next.keepsVisitsLines ?? old.keepsVisitsLines
        let result = CrewJobChange.lines(of: lines, from: old.lines, to: next.lines, isFixed: isBilled || keepsVisitsLines == true)
        if result.job != lines { lines = result.job }

        if next.notes != old.notes, notes != next.notes {
            if notes == old.notes {
                notes = next.notes
            } else if !next.notes.isEmpty {
                notes = notes.isEmpty ? next.notes : notes + "\n" + next.notes
            }
        }

        var refusedTimes = false
        func take(_ path: ReferenceWritableKeyPath<ServiceRecord, Date>, _ was: Date?, _ now: Date?) {
            guard let now, !CrewJobChange.isSame(was, now), !CrewJobChange.isSame(self[keyPath: path], now) else { return }
            if !isBilled && CrewJobChange.isSame(self[keyPath: path], was) { self[keyPath: path] = now } else { refusedTimes = true }
        }
        take(\.performedAt, old.finishedAt, next.finishedAt)
        // The owner can't change the start.
        if let start = next.startedAt, !CrewJobChange.isSame(start, old.startedAt), !CrewJobChange.isSame(start, startedAt) {
            if isBilled { refusedTimes = true } else { startedAt = start }
        }
        if next.minutes != old.minutes, minutes != next.minutes {
            if !isBilled && minutes == old.minutes { minutes = next.minutes } else { refusedTimes = true }
        }

        var taken = next
        taken.lines = result.report
        taken.notApplied = result.refused + old.notApplied.filter { line in
            result.report.contains(line) && !result.refused.contains(line) && !CrewImportRules.missing([line], from: lines).isEmpty
        }
        let kept = result.kept + (old.notRemoved ?? []).filter { line in
            !result.kept.contains(line) && lines.contains(line) && !CrewImportRules.missing([line], from: result.report).isEmpty
        }
        taken.notRemoved = kept.isEmpty ? nil : kept
        taken.timesNotApplied = refusedTimes || old.timesNotApplied == true ? true : nil
        taken.keepsVisitsLines = keepsVisitsLines
        // The job's own first: the owner may have just said.
        taken.billsOnceAnswered = takenIn?.billsOnceAnswered ?? next.billsOnceAnswered ?? old.billsOnceAnswered
        // No report says it, and an older version may name one since taken.
        taken.visitLeftDue = takenIn?.visitLeftDue
        takenIn = taken
        if !result.refused.isEmpty || !result.kept.isEmpty || refusedTimes { addReviews([CrewReview.changed.rawValue]) }
    }

    /// The report now says the stop was passed. The job is kept as it is, off
    /// every bill until the owner has answered, or on the bill it is on.
    func takePass(_ outcome: CrewStopReport.Outcome, reason: String, note: String, revision: Int, over old: CrewTakenIn) {
        var taken = old
        taken.revision = max(old.revision, revision)
        taken.passedAs = outcome.rawValue
        let said = [reason, note].filter { !$0.isEmpty }.joined(separator: "\n")
        taken.passNote = said.isEmpty ? nil : said
        takenIn = taken
        // Asked once for each time it stops being done.
        if old.passedAs == nil { addReviews([CrewReview.undone.rawValue]) }
    }

    // MARK: The job's page

    /// The versions of the report between the page opening (`opened`) and now:
    /// what the job had then, and what it has. nil when none came. The page's
    /// fields are of the older one, so saving them puts it back, and the newer
    /// has to be taken in again over them (`ServiceLog.update`).
    func reportTakenIn(since opened: Fields) -> (old: CrewTakenIn, new: CrewTakenIn)? {
        guard !crewReportID.isEmpty, let new = takenIn else { return nil }
        // Opened before the first came, on a visit already ticked off.
        let old = Self.takenIn(opened.crewReportData)
            ?? CrewTakenIn(revision: -1, startedAt: opened.startedAt, finishedAt: opened.performedAt, minutes: opened.minutes)
        return new.revision > old.revision ? (old, new) : nil
    }

    /// Whether the job is billable once the page is saved, given its switch.
    /// One the owner didn't touch leaves the job as it is now, which may have
    /// been put on hold meanwhile. One turned on answers only what they could
    /// see when the page opened: not a hold that came since.
    func isBillable(chosen: Bool, opened: Fields) -> Bool {
        if crewReportID.isEmpty && crewReviewRaw.isEmpty { return chosen }
        if chosen == opened.isBillable || chosen && hasUnseenHold(since: opened) { return isBillable }
        return chosen
    }

    /// Whether something holds it now that didn't when a screen `opened` it.
    func hasUnseenHold(since opened: Fields) -> Bool {
        !Self.openHolds(crewReviewRaw).isSubset(of: Self.openHolds(opened.crewReviewRaw))
    }
}
