import Foundation

/// What of a helper's report a job was made from (`ServiceRecord.crewReportData`):
/// which version, and what it said then. A later version is told apart by
/// number, and what the helper changed from what the owner corrected since by
/// comparing the job with this.
nonisolated struct CrewTakenIn: Codable, Equatable {
    /// `CrewStopReport.revision`.
    var revision: Int
    /// The report's services as lines, whether or not they went on the job.
    var lines: [ServiceRecord.Line] = []
    var notes = ""
    var startedAt: Date?
    var finishedAt: Date?
    var minutes: Double = 0
    /// Those of `lines` the job doesn't have: it already had the services of a
    /// visit ticked off before the report came.
    var notApplied: [ServiceRecord.Line] = []
}

/// What the owner has to look at on a helper's job.
nonisolated enum CrewReview: String, CaseIterable {
    /// Someone other than who made the report changed it last.
    case otherHand
    /// The report says something the job doesn't (`CrewTakenIn.notApplied`).
    case changed

    /// Whether the job stays off every bill until the owner answers.
    var holdsBilling: Bool { self == .otherHand }
}

extension ServiceRecord {
    var takenIn: CrewTakenIn? {
        get { try? JSONDecoder().decode(CrewTakenIn.self, from: crewReportData) }
        set { crewReportData = newValue.flatMap { try? JSONEncoder().encode($0) } ?? Data() }
    }

    /// As stored: a later PlowR's reasons are kept, though this one has no
    /// case for them.
    private var reviewValues: [String] { crewReviewRaw.split(separator: ",").map { String($0) } }

    var crewReviews: Set<CrewReview> { Set(reviewValues.compactMap { CrewReview(rawValue: $0) }) }

    /// Off every bill until the owner has looked at it.
    var isOnHold: Bool { !isBillable && crewReviews.contains { $0.holdsBilling } }

    /// Why it is on hold, for the owner.
    var holdText: String {
        let performer = switch performedByName {
        case "": "you"
        case CrewImportRules.unnamedHelper: CrewImportRules.unnamedHelper.lowercased()   // mid-sentence
        default: performedByName
        }
        return "This job was recorded by \(performer) and changed from someone else's phone. "
            + "Check it before you bill it."
    }

    /// Adds `reasons` to what the owner has to look at.
    func addReviews(_ reasons: [String]) {
        let all = Set(reviewValues).union(reasons).sorted().joined(separator: ",")
        if crewReviewRaw != all { crewReviewRaw = all }
    }

    /// Off every bill while the owner has something to look at first. Never
    /// turned back on here. A line with no price doesn't come into it: that
    /// job is as billable as the client, once it has one
    /// (`ServiceLog.BillingStatus.needsPrice`).
    func holdBillingIfNeeded() {
        if isBillable && crewReviews.contains(where: { $0.holdsBilling }) { isBillable = false }
    }

    /// A copy of the same job is being merged into this one
    /// (`ServiceLog.mergeDuplicates`): what the later version of the report
    /// said stands, and so does anything either copy is held for. `before`:
    /// this job's lines until the merge chose between the two copies'.
    func takeCrewWork(from copy: ServiceRecord, having before: [Line], isBilled: Bool) {
        guard !crewReportID.isEmpty || !copy.crewReportID.isEmpty else { return }
        let takesReport = !copy.crewReportID.isEmpty
            && (crewReportID.isEmpty || (copy.takenIn?.revision ?? 0) > (takenIn?.revision ?? 0))
        if takesReport {
            performedByID = copy.performedByID
            performedByName = copy.performedByName
            crewReportID = copy.crewReportID
            crewReportData = copy.crewReportData
        }
        addReviews(copy.reviewValues)
        if !isBilled { takePrices(from: before + copy.lines) }
        pointOutMissingWork(lackedAlready: takesReport ? copy.lines : before)
        holdBillingIfNeeded()
    }

    /// A line with no price here takes the one the other copy has for it.
    private func takePrices(from known: [Line]) {
        guard lines.contains(where: { $0.needsPrice == true }) else { return }
        lines = lines.map { line in
            guard line.needsPrice == true, let priced = known.first(where: {
                $0.needsPrice != true && $0.price > 0 && $0.quantity == line.quantity && $0.serviceID == line.serviceID
                    && (!line.serviceID.isEmpty || $0.name == line.name)
            }) else { return line }
            var line = line
            (line.price, line.needsPrice) = (priced.price, nil)
            return line
        }
    }

    /// Work the report has and the job doesn't, now that one copy's lines
    /// stand for both, is listed (`notApplied`) and pointed out: it would be
    /// nowhere else. `lackedAlready`: the lines of the copy the report came
    /// with. What those didn't have either, the owner took off, or it is
    /// listed already.
    private func pointOutMissingWork(lackedAlready had: [Line]) {
        guard var taken = takenIn else { return }
        let old = CrewImportRules.missing(taken.lines, from: had)
        let missing = CrewImportRules.missing(taken.lines, from: lines)
            .filter { taken.notApplied.contains($0) || !old.contains($0) }
        guard missing != taken.notApplied else { return }
        if missing.contains(where: { !taken.notApplied.contains($0) }) { addReviews([CrewReview.changed.rawValue]) }
        taken.notApplied = missing
        takenIn = taken
    }
}
