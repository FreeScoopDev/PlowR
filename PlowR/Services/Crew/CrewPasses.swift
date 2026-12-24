import Foundation
import SwiftData

/// A stop a helper passed, as it is kept here: checked and below trigger, or
/// not serviced.
enum CrewPass {
    case check(TriggerCheck)
    case missed(MissedStop)

    /// The helper's report it came from.
    var reportName: String {
        switch self {
        case .check(let check): CrewStopReport.recordName(runID: check.runID, stopID: check.stopID)
        case .missed(let missed): CrewStopReport.recordName(runID: missed.runID, stopID: missed.stopID)
        }
    }

    /// When the helper said so.
    var time: Date {
        switch self {
        case .check(let check): check.checkedAt
        case .missed(let missed): missed.reportedAt
        }
    }

    var id: UUID {
        switch self {
        case .check(let check): check.id
        case .missed(let missed): missed.id
        }
    }

    /// The version of the report it says, as `CrewTakenIn.revision` is a job's.
    /// 0: it isn't known, and any other is later.
    var revision: Int {
        switch self {
        case .check(let check): check.crewReportRevision
        case .missed(let missed): missed.crewReportRevision
        }
    }

    /// The report has a later version that says the same.
    func takeRevision(_ revision: Int) {
        guard revision > self.revision else { return }
        switch self {
        case .check(let check): check.crewReportRevision = revision
        case .missed(let missed): missed.crewReportRevision = revision
        }
    }

    /// Whether `report`, of the same stop, says nothing else than this has.
    func says(_ report: CrewStopReport) -> Bool {
        guard CrewJobChange.isSame(time, report.finishedAt) else { return false }
        switch self {
        case .check(let check):
            return report.outcome == .belowTrigger && check.note == report.notes
                && CrewJobChange.isSame(check.arrivedAt, report.arrivedAt)
        case .missed(let missed):
            return report.outcome == .cantService && missed.note == report.notes && missed.reason == report.cantServiceReason
                && CrewJobChange.isSame(missed.arrivedAt, report.arrivedAt)
        }
    }

    /// The order of two of one report: by version, then by when the helper said
    /// so. It must come out the same on every device, or each would delete the
    /// one the other keeps: iCloud rounds a time, so two that close are the
    /// same one.
    fileprivate func isEarlier(than other: CrewPass) -> Bool {
        if revision != other.revision { return revision < other.revision }
        if !CrewJobChange.isSame(time, other.time) { return time < other.time }
        if !CrewJobChange.isSame(createdAt, other.createdAt) { return createdAt < other.createdAt }
        return id.uuidString < other.id.uuidString
    }

    private var createdAt: Date {
        switch self {
        case .check(let check): check.createdAt
        case .missed(let missed): missed.createdAt
        }
    }
}

/// The stops helpers passed (`TriggerCheck`, `MissedStop`). A report is one of
/// them or a job, never both: what it says now replaces what it said before
/// (`CrewImporter`), and `settle` does the same for two devices that each took
/// in another version. Photos are never deleted with a pass; they move to what
/// takes its place.
enum CrewPasses {
    /// What was made of the report of `stop` on `run` when it was passed.
    static func of(run: UUID, stop: UUID, in context: ModelContext) throws -> [CrewPass] {
        let run = run.uuidString, stop = stop.uuidString
        let checks = try context.fetch(FetchDescriptor<TriggerCheck>(predicate: #Predicate {
            $0.runID == run && $0.stopID == stop && $0.sourceRaw == "stop"
        }))
        let missed = try context.fetch(FetchDescriptor<MissedStop>(predicate: #Predicate { $0.runID == run && $0.stopID == stop }))
        return checks.map(CrewPass.check) + missed.map(CrewPass.missed)
    }

    /// The one of a report's `passes` that is kept, by `settle` and by an
    /// import alike: if each chose its own, two devices could each delete the
    /// one the other kept. One gap is left: a device can write a later version
    /// into this one while another, which has only seen what it said before,
    /// deletes it for one that came after that.
    static func latest(of passes: [CrewPass]) -> CrewPass? { passes.max { $0.isEarlier(than: $1) } }

    static func missedStops(ofClient clientID: String, in context: ModelContext) -> [MissedStop] {
        (try? context.fetch(FetchDescriptor<MissedStop>(predicate: #Predicate { $0.clientID == clientID }))) ?? []
    }

    /// What a passed stop's photos go to.
    enum Successor {
        case job(ServiceRecord)
        case pass(CrewPass)

        /// Puts `photo`, of the report named `report`, with it.
        func take(_ photo: StopPhoto, of report: String) {
            switch self {
            case .job(let job): (photo.recordID, photo.checkID) = (job.id.uuidString, "")
            case .pass(.check(let check)): photo.checkID = check.id.uuidString
            // It has only the report's name to be known by.
            case .pass(.missed): (photo.checkID, photo.crewReportID) = ("", report)
            }
        }
    }

    /// Deletes `passes`, all of the report named `report`, once their photos
    /// are with `successor`. The caller saves.
    static func replace(_ passes: [CrewPass], of report: String, with successor: Successor, in context: ModelContext) throws {
        guard !passes.isEmpty else { return }
        let checks = passes.compactMap { if case .check(let check) = $0 { check.id.uuidString } else { nil } }
        // A missed stop's have only the report's name.
        let photos = try context.fetch(FetchDescriptor<StopPhoto>(predicate: #Predicate {
            checks.contains($0.checkID) || ($0.crewReportID == report && $0.recordID == "")
        }))
        for photo in photos { successor.take(photo, of: report) }
        for pass in passes {
            switch pass {
            case .check(let check): context.delete(check)
            case .missed(let missed): context.delete(missed)
            }
        }
    }

    /// `settle`, saved. For launch, and whenever iCloud has brought something.
    static func keep(in context: ModelContext) {
        if (try? settle(in: context)) == true { try? context.save() }
    }

    /// Two devices can each take a report in before hearing of the other: of
    /// two passes the later is kept, and none beside the report's job. A job
    /// that hasn't heard of a later pass takes it in first, as it does from an
    /// import: off every bill until the owner has looked (`CrewReview.undone`).
    /// True if anything changed. Without a helper's pass it reads nothing more.
    @discardableResult
    static func settle(in context: ModelContext) throws -> Bool {
        let checks = try context.fetch(FetchDescriptor<TriggerCheck>(predicate: #Predicate {
            $0.performedByName != "" && $0.sourceRaw == "stop"
        }))
        let missed = try context.fetch(FetchDescriptor<MissedStop>())
        let byReport = Dictionary(grouping: checks.map(CrewPass.check) + missed.map(CrewPass.missed), by: \.reportName)
        guard !byReport.isEmpty else { return false }
        let names = Array(byReport.keys)
        let jobs = Dictionary(grouping: try context.fetch(FetchDescriptor<ServiceRecord>(predicate: #Predicate {
            names.contains($0.crewReportID)
        })), by: \.crewReportID)
        var changed = false
        for (name, passes) in byReport {
            guard let last = latest(of: passes) else { continue }
            if let copies = jobs[name], let job = ServiceLog.oldest(copies) {
                if !copies.contains(where: { hasHeard($0, of: last) }) { tell(copies, of: last) }
                try replace(passes, of: name, with: .job(job), in: context)
                changed = true
            } else if passes.count > 1 {
                try replace(passes.filter { $0.id != last.id }, of: name, with: .pass(last), in: context)
                changed = true
            }
        }
        return changed
    }

    private static func hasHeard(_ job: ServiceRecord, of pass: CrewPass) -> Bool {
        guard let taken = job.takenIn else { return false }
        if pass.revision > 0 { return taken.revision >= pass.revision }
        guard taken.passedAs == nil, let finishedAt = taken.finishedAt else { return true }
        return pass.time <= finishedAt || CrewJobChange.isSame(pass.time, finishedAt)
    }

    /// Takes `pass` into every copy of its report's job, as an import does
    /// (`CrewImporter`): held, or on the bill it is on.
    private static func tell(_ jobs: [ServiceRecord], of pass: CrewPass) {
        let isBilled = jobs.contains { !$0.invoiceID.isEmpty }
        for job in jobs {
            let old = job.takenIn ?? .unknown
            switch pass {
            case .check(let check):
                job.takePass(.belowTrigger, reason: "", note: check.note, revision: pass.revision, over: old)
            case .missed(let missed):
                job.takePass(.cantService, reason: missed.reason, note: missed.note, revision: pass.revision, over: old)
            }
            if !isBilled { job.holdBillingIfNeeded() }
        }
    }
}
