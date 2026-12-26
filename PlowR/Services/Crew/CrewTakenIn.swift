import Foundation

/// What of a helper's report a job was made from (`ServiceRecord.crewReportData`):
/// which version, and what it said then. A later version is told apart by
/// number, and what the helper changed from what the owner corrected since by
/// comparing the job with this. A field added later is optional: what is
/// already stored lacks it.
nonisolated struct CrewTakenIn: Codable, Equatable {
    /// `CrewStopReport.revision`.
    var revision: Int
    /// The report's services as lines, whether or not they went on the job,
    /// each at the price it had when it, or its amount, first came.
    var lines: [ServiceRecord.Line] = []
    var notes = ""
    var startedAt: Date?
    var finishedAt: Date?
    var minutes: Double = 0
    /// Those of `lines` the job doesn't have: it already had the services of a
    /// visit ticked off before the report came, the owner had changed them, or
    /// the job was on an invoice.
    var notApplied: [ServiceRecord.Line] = []
    /// Lines still on the job that the helper has since taken off the report.
    var notRemoved: [ServiceRecord.Line]?
    /// The helper changed the times or minutes, and the job kept its own.
    var timesNotApplied: Bool?
    /// The job had a visit's services before the report came: they are the
    /// business's, and no version of the report changes them.
    var keepsVisitsLines: Bool?
    /// The report now says the stop was passed: its outcome, and the reason
    /// or note with it. The rest here is of the last version that said done.
    var passedAs: String?
    var passNote: String?
    /// Whether the job goes on a bill once nothing holds it: it was billable
    /// when it was put on hold, or what the owner has said since.
    var billsOnceAnswered: Bool?
    /// The visit (`ScheduledVisit.id`) the job would have taken when its client
    /// was chosen, left due because the stop was passed: the only one it takes
    /// if it is billed after all (`ServiceLog.takeVisitAfterPass`).
    var visitLeftDue: String?

    /// For a job that lost what it had of its report: every version is later,
    /// and its services are never replaced.
    static let unknown = CrewTakenIn(revision: 0, keepsVisitsLines: true)
}

/// What the owner has to look at on a helper's job.
nonisolated enum CrewReview: String, CaseIterable {
    /// Someone else has a job there that day (`CrewTwoPeople`).
    case twoPeople
    /// Someone other than who made the report changed it last.
    case otherHand
    /// The report said done, and a later version says the stop was passed.
    case undone
    /// The report says something the job doesn't (`CrewTakenIn.notApplied`,
    /// `notRemoved`, `timesNotApplied`).
    case changed
    /// The helper's phone may have the wrong time.
    case clock

    /// Whether the job stays off every bill until the owner answers.
    var holdsBilling: Bool {
        switch self {
        case .twoPeople, .otherHand, .undone: true
        case .changed, .clock: false
        }
    }

    /// How an answered one is kept, so it isn't asked again.
    var answered: String { "answered." + rawValue }
}

/// The day two people's jobs were both on, as the device that put one on hold
/// had it. A device in another time zone has other days, and goes by this one.
/// Kept in `ServiceRecord.crewReviewRaw`.
nonisolated enum CrewHoldDay: Hashable, Comparable {
    /// As older holds have it: seconds from GMT. A day is then always 24
    /// hours, so where the clocks change it takes in an hour of the next one,
    /// or lacks one of its own.
    case offset(Int)
    /// From one instant up to another, in seconds since 1970.
    case span(from: Int, to: Int)

    init(of time: Date, calendar: Calendar) {
        let day = calendar.dateInterval(of: .day, for: time) ?? DateInterval(start: calendar.startOfDay(for: time), duration: 86_400)
        self = .span(from: Int(day.start.timeIntervalSince1970.rounded()), to: Int(day.end.timeIntervalSince1970.rounded()))
    }

    init?(stored: String) {
        let parts = stored.split(separator: ".").map { String($0) }
        if parts.count == 2, parts[0] == "utcOffset", let offset = Int(parts[1]) {
            self = .offset(offset)
        } else if parts.count == 3, parts[0] == "day", let from = Int(parts[1]), let to = Int(parts[2]) {
            self = .span(from: from, to: to)
        } else {
            return nil
        }
    }

    var stored: String {
        switch self {
        case .offset(let offset): "utcOffset.\(offset)"
        case .span(let from, let to): "day.\(from).\(to)"
        }
    }

    /// Whether both times are on it. For an offset, on any one day by it.
    func has(_ time: Date, and other: Date) -> Bool {
        let times = [time.timeIntervalSince1970, other.timeIntervalSince1970]
        switch self {
        case .offset(let offset):
            let days = times.map { (($0 + Double(offset)) / 86_400).rounded(.down) }
            return days[0] == days[1]
        case .span(let from, let to):
            return times.allSatisfy { $0 >= Double(from) && $0 < Double(to) }
        }
    }
}

extension ServiceRecord {
    var takenIn: CrewTakenIn? {
        get { Self.takenIn(crewReportData) }
        set { crewReportData = newValue.flatMap { try? JSONEncoder().encode($0) } ?? Data() }
    }

    static func takenIn(_ data: Data) -> CrewTakenIn? { try? JSONDecoder().decode(CrewTakenIn.self, from: data) }

    /// `CrewTakenIn.visitLeftDue`. A job with no report has none.
    var visitLeftDue: String? { crewReportData.isEmpty ? nil : takenIn?.visitLeftDue }

    func setVisitLeftDue(_ id: String?) {
        guard var taken = takenIn, taken.visitLeftDue != id else { return }
        taken.visitLeftDue = id
        takenIn = taken
    }

    // MARK: Who did it

    /// Whose work it is, to tell people apart: "" for the business's own. A
    /// helper's always has a name (`CrewImportRules.performer`).
    var performer: String {
        guard !performedByName.isEmpty else { return "" }
        return performedByID.isEmpty ? "name:" + performedByName : performedByID
    }

    /// The helper inside a sentence: "Mike", "a helper".
    var performerNameInside: String {
        performedByName == CrewImportRules.unnamedHelper ? performedByName.lowercased() : performedByName
    }

    /// "Done by Mike", on the business's own screens and never on anything a
    /// client is given. nil for the business's own work.
    var doneByText: String? { performedByName.isEmpty ? nil : "Done by \(performerNameInside)" }

    // MARK: What the owner has to look at

    /// As stored: a later PlowR's reasons are kept, though this one has no
    /// case for them.
    private var reviewValues: [String] {
        get { crewReviewRaw.split(separator: ",").map { String($0) } }
        set {
            let all = Set(newValue).sorted().joined(separator: ",")
            if crewReviewRaw != all { crewReviewRaw = all }
        }
    }

    /// Not answered yet.
    var crewReviews: Set<CrewReview> { Set(reviewValues.compactMap { CrewReview(rawValue: $0) }) }

    func hasAnswered(_ reason: CrewReview) -> Bool { reviewValues.contains(reason.answered) }

    /// Whose job the owner said to bill this one beside (`performer`). Empty
    /// for an answer that doesn't say, or that this one is no charge, whatever
    /// else it is held for since: it is about everyone's.
    var billedBeside: Set<String> {
        isBillable || hasOpenHold && wasBillable ? Set(reviewValues.filter { $0.hasPrefix("beside.") }) : []
    }

    func nameAnswer(beside performer: String?) {
        guard let performer, hasAnswered(.twoPeople) else { return }
        reviewValues += [Self.beside(performer)]
    }

    /// As kept in `crewReviewRaw`, where a name's comma would split it.
    static func beside(_ performer: String) -> String { "beside." + Data(performer.utf8).base64EncodedString() }

    /// The day a hold for `twoPeople` was placed by, on which the two jobs are
    /// (`CrewTwoPeople`). Two if two devices each held a copy.
    var holdDays: Set<CrewHoldDay> { Set(reviewValues.compactMap { CrewHoldDay(stored: $0) }) }

    /// The reasons in `crewReviewRaw` that hold the job until they are answered.
    static func openHolds(_ raw: String) -> Set<CrewReview> {
        Set(raw.split(separator: ",").compactMap { CrewReview(rawValue: String($0)) }.filter(\.holdsBilling))
    }

    private var hasOpenHold: Bool { !Self.openHolds(crewReviewRaw).isEmpty }

    /// Of a job on hold: whether it is billed once nothing holds it. One made
    /// from a report says so (`billsOnceAnswered`). Any other is:
    /// `CrewTwoPeople` holds none that wasn't.
    private var wasBillable: Bool { takenIn.map { $0.billsOnceAnswered == true } ?? true }

    /// Off every bill until the owner has looked at it.
    var isOnHold: Bool { !isBillable && hasOpenHold }

    /// Why it is on hold, for the owner.
    var holdText: String {
        let reasons = crewReviews
        return [CrewReview.twoPeople, .otherHand, .undone].filter { reasons.contains($0) }.map(holdText).joined(separator: " ")
    }

    /// Why `reason` holds it.
    func holdText(for reason: CrewReview) -> String {
        switch reason {
        case .twoPeople:
            return CrewTwoPeople.text(for: self)
        case .otherHand:
            return "This job was recorded by \(performer.isEmpty ? "you" : performerNameInside) and changed from "
                + "someone else's phone. Check it before you bill it."
        case .undone:
            return "\(performer.isEmpty ? "You" : performedByName) changed this job to \(passText). "
                + "It won't be billed until you choose."
        case .changed, .clock:
            return ""
        }
    }

    /// What the report now says of a stop that was done.
    var passText: String {
        takenIn?.passedAs == CrewStopReport.Outcome.cantService.rawValue ? "couldn't service" : "below trigger"
    }

    /// Adds `reasons` to what the owner has to look at: asked again, if one
    /// was answered before.
    func addReviews(_ reasons: [String]) {
        let answered = reasons.compactMap { CrewReview(rawValue: $0)?.answered }
        reviewValues = reviewValues.filter { !answered.contains($0) } + reasons
    }

    /// Off every bill while the owner has something to look at first. Turned
    /// back on only by their answer, by the helper's (`isDoneAgain`), or once
    /// the reason is gone (`dropHold`). A line with no price doesn't come into
    /// it: that job is as billable as the client, once it has one
    /// (`ServiceLog.BillingStatus.needsPrice`). True if it was put on hold now.
    @discardableResult
    func holdBillingIfNeeded() -> Bool {
        guard isBillable && hasOpenHold else { return false }
        isBillable = false
        setBillsOnceAnswered(true)
        return true
    }

    /// `reason` isn't there any more, and the owner never answered it: the job
    /// is as billable as it was (`wasBillable`), once nothing else holds it.
    func dropHold(_ reason: CrewReview) {
        guard crewReviews.contains(reason) else { return }
        reviewValues = reviewValues.filter {
            $0 != reason.rawValue && !(reason == .twoPeople && CrewHoldDay(stored: $0) != nil)
        }
        if !isBillable, !hasOpenHold, wasBillable { isBillable = true }
    }

    func setBillsOnceAnswered(_ bills: Bool) {
        guard var taken = takenIn, taken.billsOnceAnswered != bills else { return }
        taken.billsOnceAnswered = bills
        takenIn = taken
    }

    /// The owner said to bill the job whatever `reason` says. Billed once
    /// nothing else holds it.
    func answerToBill(_ reason: CrewReview) {
        reviewValues = reviewValues.map { $0 == reason.rawValue ? reason.answered : $0 }
        if !hasOpenHold { isBillable = true } else { setBillsOnceAnswered(true) }
    }

    /// The owner looked at what `reason` points out, and it is right: the job
    /// is as billable as it was, once nothing else holds it.
    func confirm(_ reason: CrewReview) {
        guard crewReviews.contains(reason) else { return }
        reviewValues = reviewValues.map { $0 == reason.rawValue ? reason.answered : $0 }
        if !isBillable, !hasOpenHold, wasBillable { isBillable = true }
    }

    /// The owner has seen what the helper's phone may have wrong, or what the
    /// report has and the job doesn't, and the job stays as it is.
    func dismiss(_ reason: CrewReview) {
        reviewValues = reviewValues.filter { $0 != reason.rawValue }
        guard reason == .changed, var taken = takenIn else { return }
        (taken.notApplied, taken.notRemoved, taken.timesNotApplied) = ([], nil, nil)
        if taken != takenIn { takenIn = taken }
    }

    private static let needsNoClientValue = "answered.noClient"

    /// The owner knows that the job has no client on file.
    func needsNoClient() { reviewValues += [Self.needsNoClientValue] }

    var isKnownToHaveNoClient: Bool { reviewValues.contains(Self.needsNoClientValue) }

    /// The owner said whether to bill the job, whatever held it.
    func answerAll(bill: Bool) {
        reviewValues = reviewValues.map { value in
            CrewReview(rawValue: value).flatMap { $0.holdsBilling ? $0.answered : nil } ?? value
        }
        setBillsOnceAnswered(bill)
        if isBillable != bill { isBillable = bill }
    }

    /// The report said the stop was passed, and says done again: that is
    /// nothing to look at any more. If the owner had already taken the job off
    /// the bill for it, they are told. Also on an invoice: the job is as
    /// billable as it was once that is voided.
    func isDoneAgain() {
        let wasAnswered = hasAnswered(.undone)
        reviewValues = reviewValues.filter { $0 != CrewReview.undone.rawValue && $0 != CrewReview.undone.answered }
        billAgain(takenIn?.billsOnceAnswered == true, wasAnswered: wasAnswered)
    }

    private func billAgain(_ bills: Bool, wasAnswered: Bool) {
        guard !isBillable, !hasOpenHold else { return }
        if bills { isBillable = true } else if wasAnswered { addReviews([CrewReview.changed.rawValue]) }
    }

    /// Whether the job is billed now, or once nothing holds it.
    private var isToBeBilled: Bool { isBillable || hasOpenHold && wasBillable }

    /// The helper's last word is that nobody did it, and the owner hasn't said
    /// to bill it anyway: it is no visit's work (`ServiceLog.takeVisit`).
    var isPassedAndNotBilled: Bool { takenIn?.passedAs != nil && !(hasAnswered(.undone) && isToBeBilled) }

    /// A copy's reasons, with this one's. Where one copy still asks what the
    /// other has the owner's answer to, the answer stands, unless the question
    /// is of a later version of the report. Whether the stop was passed is as
    /// the later version says; if that is done again, the job is billed only if
    /// the owner has taken neither copy off the bill (`isDoneAgain`). `mine` and
    /// `wasToBeBilled`: this one's version, and `isToBeBilled`, before a merge
    /// took anything from the copy.
    func takeReviews(from copy: ServiceRecord, mineIs mine: Int? = nil, wasToBeBilled: Bool? = nil, isBilled: Bool = false) {
        let mine = mine ?? takenIn?.revision ?? 0, theirs = copy.takenIn?.revision ?? 0
        let bills = (wasToBeBilled ?? isToBeBilled) && copy.isToBeBilled
        let here = Set(reviewValues), there = Set(copy.reviewValues)
        var all = here.union(there), takesAnswer = false, passBefore: Set<String> = []
        for reason in CrewReview.allCases where reason.holdsBilling {
            let states = [reason.rawValue, reason.answered]
            let ours = here.intersection(states), copys = there.intersection(states)
            guard ours != copys else { continue }
            let copyAsks = copys.contains(reason.rawValue)
            let copyStands: Bool
            if reason == .undone && mine != theirs {
                copyStands = theirs > mine
                if (copyStands ? copys : ours).isEmpty { passBefore = copyStands ? ours : copys }
            } else if ours.isEmpty || copys.isEmpty {
                copyStands = ours.isEmpty
            } else {
                let isAskedAgain = reason != .twoPeople && (copyAsks ? theirs > mine : mine > theirs)
                copyStands = isAskedAgain == copyAsks
            }
            all.subtract(states)
            all.formUnion(copyStands ? copys : ours)
            if copyStands && !copyAsks { takesAnswer = true }
        }
        reviewValues = Array(all)
        guard passBefore.isEmpty else {
            setBillsOnceAnswered(bills)
            // Their answer goes with the pass, so they are told, also on an
            // invoice, where nothing else shows that it was ever given.
            if !bills && passBefore.contains(CrewReview.undone.answered) { addReviews([CrewReview.changed.rawValue]) }
            if !bills && !isBilled { isBillable = false }
            return billAgain(bills, wasAnswered: false)
        }
        if takesAnswer, !isBilled, !hasOpenHold, isBillable != copy.isBillable { isBillable = copy.isBillable }
    }

    // MARK: Two copies of one job

    /// Whether there is anything here from sharing work with a crew: a
    /// helper's job, or one the owner has had to look at beside one.
    var hasCrewData: Bool { !crewReportID.isEmpty || !crewReviewRaw.isEmpty }

    /// A copy of the same job is being merged into this one
    /// (`ServiceLog.mergeDuplicates`): what the later version of the report
    /// said stands, and so does anything either copy is held for. `before`:
    /// this job's lines until the merge chose between the two copies'.
    func takeCrewWork(from copy: ServiceRecord, having before: [Line], isBilled: Bool) {
        guard !crewReportID.isEmpty || !copy.crewReportID.isEmpty else {
            // The business's own work, which a helper's job may have been held beside.
            if hasCrewData || copy.hasCrewData { takeOwnReviews(from: copy, isBilled: isBilled) }
            return
        }
        let had = takenIn, wasToBeBilled = isToBeBilled
        let leftDue = visitID.isEmpty ? had?.visitLeftDue ?? copy.visitLeftDue : nil
        let isOfAReport = !crewReportID.isEmpty, hasCopysLines = lines != before
        let takesReport = !copy.crewReportID.isEmpty
            && (!isOfAReport || (copy.takenIn?.revision ?? 0) > (had?.revision ?? 0))
        if takesReport {
            performedByID = copy.performedByID
            performedByName = copy.performedByName
            crewReportID = copy.crewReportID
            if isOfAReport {
                takeLaterVersion(from: copy, over: had, hasCopysLines: hasCopysLines, isBilled: isBilled)
            } else {
                crewReportData = copy.crewReportData
            }
        }
        setVisitLeftDue(leftDue)
        takeReviews(from: copy, mineIs: had?.revision ?? 0, wasToBeBilled: wasToBeBilled, isBilled: isBilled)
        if !isBilled { takePrices(from: before + copy.lines) }
        pointOutMissingWork(lackedAlready: takesReport && (!isOfAReport || hasCopysLines) ? copy.lines : before)
        if !isBilled { holdBillingIfNeeded() }
    }

    /// The owner chose a client on the copy (`CrewWork.chooseClient`), and this job
    /// has none: it is theirs, at that place, at the prices worked out for it
    /// there, and off the bill if the copy is. Their totals have it already.
    /// After `takeCrewWork`, which has taken the prices of the lines.
    func takeClient(from copy: ServiceRecord, isBilled: Bool) {
        (clientID, clientName, propertyID) = (copy.clientID, copy.clientName, copy.propertyID)
        if !copy.propertyAddress.isEmpty { propertyAddress = copy.propertyAddress }
        // At the same prices, or what the helper changes next would be taken for
        // something the owner had set.
        if var taken = takenIn, let theirs = copy.takenIn {
            let known = theirs.lines + theirs.notApplied
            (taken.lines, taken.notApplied) = (Self.priced(taken.lines, from: known), Self.priced(taken.notApplied, from: known))
            if taken != takenIn { takenIn = taken }
        }
        if !isBilled, !copy.isToBeBilled { answerAll(bill: false) }
    }

    /// The owner's answer on either copy stands for both, and so does a hold.
    /// But a hold says that the job was billable (`dropHold`), so one that is
    /// no charge here doesn't take it.
    private func takeOwnReviews(from copy: ServiceRecord, isBilled: Bool) {
        if !isBillable && !hasOpenHold && copy.hasOpenHold { return }
        takeReviews(from: copy, isBilled: isBilled)
        if !isBilled { holdBillingIfNeeded() }
    }

    /// The copy is of a later version of the report, which this job never
    /// took: it does so now, by the rules of an import (`CrewImporter`).
    /// `hasCopysLines`: the merge chose the copy's services, which have taken
    /// it already, and what is left is the notes and the times.
    private func takeLaterVersion(from copy: ServiceRecord, over had: CrewTakenIn?, hasCopysLines: Bool, isBilled: Bool) {
        guard var next = copy.takenIn else { return }
        var old = had ?? .unknown
        if hasCopysLines {
            (old.lines, old.notApplied, old.notRemoved) = (next.lines, next.notApplied, next.notRemoved)
        } else {
            next.keepsVisitsLines = nil   // whose services these are, this job knows
        }
        takeWork(next, over: old, isBilled: isBilled)
        if let left = copy.leftAt { leftAt = left }
        if let arrived = copy.arrivedAt, !isBilled || arrivedAt == nil { arrivedAt = arrived }
    }

    /// A line with no price here takes the one the other copy has for it.
    private func takePrices(from known: [Line]) {
        guard lines.contains(where: { $0.needsPrice == true }) else { return }
        lines = Self.priced(lines, from: known)
    }

    private static func priced(_ lines: [Line], from known: [Line]) -> [Line] {
        lines.map { line in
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
    /// nowhere else. `lackedAlready`: the lines of the copy the report is as
    /// taken into. What those didn't have either, the owner took off, or it
    /// is listed already.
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
