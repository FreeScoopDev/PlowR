import Foundation
import SwiftData

/// Two people's jobs at one place on one day, a helper's and someone else's:
/// both are kept, and one of them stays off every bill until the owner has
/// chosen (`CrewReview.twoPeople`).
///
/// It is worked out from the log itself, not from what was just imported, so
/// it comes to the same answer whether both jobs were here when the second
/// came in (`CrewImporter`) or each came from a device that hadn't heard of
/// the other (`keep(in:)`, wherever `ServiceLog.mergeDuplicates` runs). A log
/// with no helper's work is never looked at.
enum CrewTwoPeople {
    /// One job, with every copy there is of it (`ServiceLog.jobs`).
    private struct Job {
        let records: [ServiceRecord]
        /// Whose work it is: "" for the business's own.
        let who: String
        let place: String
        let day: Date
        let isInvoiced: Bool

        var isCrew: Bool { records.contains { !$0.crewReportID.isEmpty } }

        init(_ records: [ServiceRecord], invoiceIDs: Set<String>, calendar: Calendar) {
            self.records = records
            // The copy that says most: the report's, else a run's.
            let main = records.first { !$0.crewReportID.isEmpty } ?? records.first { !$0.runID.isEmpty }
                ?? ServiceLog.oldest(records) ?? records[0]
            who = main.performer
            place = Place.id(clientID: main.clientID, propertyID: main.propertyID)
            day = calendar.startOfDay(for: ServiceLog.matchDay(main.startedAt ?? main.performedAt, main.runDay))
            isInvoiced = records.contains { invoiceIDs.contains($0.invoiceID) }
        }
    }

    /// `settle` for the whole log, saved. For launch, and whenever iCloud has
    /// brought something.
    static func keep(in context: ModelContext, calendar: Calendar = .current) {
        if (try? settle(in: context, calendar: calendar)) == true { try? context.save() }
    }

    /// Holds the job that has to wait of every two that need it, and gives two
    /// jobs under one visit's key a key each. Of `clientID`'s jobs, or
    /// everyone's. Changes nothing the second time, and never a job the owner
    /// has answered for or one that is on an invoice. True if it changed
    /// anything; the caller saves.
    @discardableResult
    static func settle(clientID: String? = nil, in context: ModelContext, calendar: Calendar = .current) throws -> Bool {
        let crew = try context.fetch(FetchDescriptor<ServiceRecord>(predicate: #Predicate { $0.crewReportID != "" }))
            .filter { clientID == nil || $0.clientID == clientID }
        guard !crew.isEmpty else { return false }
        let invoiceIDs = Set(try context.fetch(FetchDescriptor<Proposal>()).filter(\.isInvoice).map(\.id.uuidString))
        let contracts = try context.fetch(FetchDescriptor<Contract>())
        let comped = Set(try context.fetch(FetchDescriptor<Client>()).filter(\.isComped).map(\.id.uuidString))
        let clients = Set(crew.map(\.clientID)).subtracting([""])
        let records = try context.fetch(FetchDescriptor<ServiceRecord>()).filter { clients.contains($0.clientID) }
        let before = records.map { ServiceRecord.Fields(of: $0) }

        // Something to look at came while it was on an invoice, which is gone.
        for record in crew where !invoiceIDs.contains(record.invoiceID) { record.holdBillingIfNeeded() }

        for (_, theirs) in Dictionary(grouping: records, by: \.clientID) {
            let jobs = ServiceLog.jobs(theirs)
                .filter { $0.contains { $0.source != .beforeLog } }   // never billed
                .map { Job($0, invoiceIDs: invoiceIDs, calendar: calendar) }
            let inOrder = ServiceLog.byAge(jobs, \.records)
            for (index, later) in inOrder.enumerated() {
                for earlier in inOrder[..<index] where earlier.isCrew || later.isCrew {
                    let waiting = waits(earlier, later)
                    separateKeys(of: waiting, from: waiting.records.first === later.records.first ? earlier : later)
                    if earlier.who != later.who, earlier.place == later.place, earlier.day == later.day {
                        hold(waiting, contracts: contracts, comped: comped)
                    }
                }
            }
        }
        return zip(records, before).contains { ServiceRecord.Fields(of: $0) != $1 }
    }

    /// Which of two jobs waits: never one on an invoice beside one that isn't,
    /// then a helper's rather than the business's own, then the later.
    private static func waits(_ earlier: Job, _ later: Job) -> Job {
        if earlier.isInvoiced != later.isInvoiced { return earlier.isInvoiced ? later : earlier }
        if earlier.who.isEmpty != later.who.isEmpty { return earlier.who.isEmpty ? later : earlier }
        return later
    }

    /// Two devices can each give the day's visit to another job. The visit
    /// stays with one, and the other goes under its own stop, as when both
    /// are recorded on one device.
    private static func separateKeys(of job: Job, from other: Job) {
        let taken = Set(other.records.map(\.sourceKey)).subtracting([""])
        for record in job.records where taken.contains(record.sourceKey) && !record.runID.isEmpty && !record.stopID.isEmpty {
            record.sourceKey = "stop:\(record.runID):\(record.stopID)"
            record.visitID = ""
        }
    }

    private static func hold(_ job: Job, contracts: [Contract], comped: Set<String>) {
        guard !job.isInvoiced else { return }
        if let answered = job.records.first(where: { $0.hasAnswered(.twoPeople) }) {
            // A copy that came from a device the answer hadn't reached.
            for copy in job.records where !copy.hasAnswered(.twoPeople) { copy.takeReviews(from: answered) }
            return
        }
        func chargesNothing(_ record: ServiceRecord) -> Bool {
            guard record.isBillable || record.isOnHold && !comped.contains(record.clientID) else { return true }
            return ServiceLog.isCovered(record, contracts: contracts)
        }
        guard !job.records.allSatisfy({ chargesNothing($0) }) else { return }
        for record in job.records where !record.crewReviews.contains(.twoPeople) {
            record.addReviews([CrewReview.twoPeople.rawValue])
            record.holdBillingIfNeeded()
        }
    }

    // MARK: Whose jobs, and the owner's answer

    /// The jobs other people did at `record`'s place that day, one record
    /// each, the business's own first.
    static func others(of record: ServiceRecord, in context: ModelContext, calendar: Calendar = .current) -> [ServiceRecord] {
        jobs(besides: record, in: context, calendar: calendar).compactMap { ServiceLog.oldest($0.records) }
    }

    private static func jobs(besides record: ServiceRecord, in context: ModelContext, calendar: Calendar) -> [Job] {
        guard !record.clientID.isEmpty else { return [] }
        let invoiceIDs = ServiceLog.invoiceIDs(in: context)
        let all = ServiceLog.jobs(ServiceLog.records(ofClient: record.clientID, in: context))
        guard let own = all.first(where: { $0.contains { $0.id == record.id } }) else { return [] }
        let mine = Job(own, invoiceIDs: invoiceIDs, calendar: calendar)
        let theirs = all.filter { job in job.contains { $0.source != .beforeLog } }
            .map { Job($0, invoiceIDs: invoiceIDs, calendar: calendar) }
            .filter { $0.who != mine.who && $0.place == mine.place && $0.day == mine.day }
        let inOrder = ServiceLog.byAge(theirs, \.records)
        return inOrder.filter { $0.who.isEmpty } + inOrder.filter { !$0.who.isEmpty }
    }

    enum Answer: CaseIterable {
        /// Both are billed.
        case billToo
        /// This one is no charge.
        case dontBill
        /// This one is billed, and the others are no charge.
        case billInstead
    }

    /// What the owner may answer for `record`'s job: not Bill This One Instead
    /// when another is on an invoice, which it would have to change.
    static func answers(for record: ServiceRecord, in context: ModelContext, calendar: Calendar = .current) -> [Answer] {
        jobs(besides: record, in: context, calendar: calendar).contains(where: \.isInvoiced) ? [.billToo, .dontBill] : Answer.allCases
    }

    /// The owner's answer, on every copy of the job; the caller saves. False,
    /// with nothing changed, when it can't be given (any more).
    @discardableResult
    static func answer(_ answer: Answer, for record: ServiceRecord, in context: ModelContext,
                       calendar: Calendar = .current) -> Bool {
        let copies = ServiceLog.jobs(ServiceLog.records(ofClient: record.clientID, in: context))
            .first { $0.contains { $0.id == record.id } } ?? [record]
        guard copies.allSatisfy({ ServiceLog.invoice(of: $0, in: context) == nil }),
              answers(for: record, in: context, calendar: calendar).contains(answer) else { return false }
        if answer == .billInstead {
            for other in jobs(besides: record, in: context, calendar: calendar).flatMap(\.records) { other.answerAll(bill: false) }
        }
        for copy in copies {
            if answer == .dontBill { copy.answerAll(bill: false) } else { copy.answerToBill(.twoPeople) }
        }
        return true
    }

    /// "You and Mike both recorded Pat Smith on Dec 22. Mike's job won't be
    /// billed until you choose."
    static func text(for record: ServiceRecord, now: Date = .now) -> String {
        let choose = record.performer.isEmpty ? "Your job won't be billed until you choose."
            : "\(record.performedByName)'s job won't be billed until you choose."
        guard let context = record.modelContext, let other = others(of: record, in: context).first else { return choose }
        let first = other.performer.isEmpty || !record.performer.isEmpty ? other : record
        let second = first === other ? record : other
        let day = WorkBilling.day(first.runDay ?? first.startedAt ?? first.performedAt, now: now)
        return "\(first.performer.isEmpty ? "You" : first.performedByName) and \(second.performerNameInside) both recorded "
            + "\(record.clientName) on \(day). \(choose)"
    }
}
