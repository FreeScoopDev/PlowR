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

    /// A helper's line with no price yet.
    var hasUnpricedLines: Bool { lines.contains { $0.needsPrice == true } }

    /// Adds `reasons` to what the owner has to look at.
    func addReviews(_ reasons: [String]) {
        let all = Set(reviewValues).union(reasons).sorted().joined(separator: ",")
        if crewReviewRaw != all { crewReviewRaw = all }
    }

    /// Off every bill while it is held, or while a line has no price: a $0
    /// line must never be billed as if it had been priced. Never turned back
    /// on here.
    func holdBillingIfNeeded() {
        if isBillable && (hasUnpricedLines || crewReviews.contains { $0.holdsBilling }) { isBillable = false }
    }

    /// A copy of the same job is being merged into this one
    /// (`ServiceLog.mergeDuplicates`): what the later version of the report
    /// said stands, and so does anything either copy is held for.
    func takeCrewWork(from copy: ServiceRecord) {
        guard !copy.crewReportID.isEmpty else { return }
        if crewReportID.isEmpty || (copy.takenIn?.revision ?? 0) > (takenIn?.revision ?? 0) {
            performedByID = copy.performedByID
            performedByName = copy.performedByName
            crewReportID = copy.crewReportID
            crewReportData = copy.crewReportData
        }
        addReviews(copy.reviewValues)
        holdBillingIfNeeded()
    }
}
