import Foundation
import SwiftData

/// Two people's jobs at one place on one day, a helper's and someone else's:
/// both are kept, and one of them stays off every bill until the owner has
/// chosen (`CrewReview.twoPeople`).
///
/// It is worked out from the log itself, not from what was just imported, so
/// it comes to the same answer whether both jobs were here when the second
/// came in (`CrewImporter`) or each came from a device that hadn't heard of
/// the other (`keep(in:)`, wherever `ServiceLog.mergeDuplicates` runs). A hold
/// goes the same way once nothing asks for it: the other job was deleted, or
/// two devices each held one of the two. A log with no helper's work is never
/// looked at.
enum CrewTwoPeople {
    /// One job, with every copy there is of it (`ServiceLog.jobs`).
    struct Job {
        let records: [ServiceRecord]
        /// Whose work it is: "" for the business's own.
        let who: String
        let moment: Moment
        /// Going by the ID alone: the invoice itself may still be on its way,
        /// and one deleted or voided takes the ID off its jobs.
        let isInvoiced: Bool
        /// The owner has said whether to bill it beside the other.
        let isAnswered: Bool
        /// Waiting for them to.
        let isHeld: Bool

        var isCrew: Bool { records.contains { !$0.crewReportID.isEmpty } }

        init(_ records: [ServiceRecord], calendar: Calendar) {
            self.records = records
            // The copy that says most: the report's, else a run's.
            let main = records.first { !$0.crewReportID.isEmpty } ?? records.first { !$0.runID.isEmpty }
                ?? ServiceLog.oldest(records) ?? records[0]
            who = main.performer
            moment = Moment(place: Place.id(clientID: main.clientID, propertyID: main.propertyID),
                            day: calendar.startOfDay(for: ServiceLog.matchDay(main.startedAt ?? main.performedAt, main.runDay)))
            isInvoiced = records.contains { !$0.invoiceID.isEmpty }
            isAnswered = records.contains { $0.hasAnswered(.twoPeople) }
            isHeld = !isAnswered && records.contains { $0.crewReviews.contains(.twoPeople) }
        }
    }

    /// One place on one day.
    struct Moment: Hashable {
        let place: String
        let day: Date
    }

    /// `settle` for the whole log, saved. For launch, and whenever iCloud has
    /// brought something.
    static func keep(in context: ModelContext, calendar: Calendar = .current) {
        if (try? settle(isAllHere: isAllHere, in: context, calendar: calendar)) == true { try? context.save() }
    }

    /// iCloud's first import since launch has worked, or there is none to wait for.
    private static var isAllHere: Bool {
        PlowRApp.skipsCloudKit || !PlowRApp.isCloudKitAvailable || PlowRApp.isSyncTurnedOff || CloudImportWatch.shared.importSucceeded
    }

    /// Holds the job that has to wait of every two that need it, takes the
    /// hold off one that no longer does, and gives two jobs under one visit's
    /// key a key each. Of `clientID`'s jobs, or everyone's. Changes nothing
    /// the second time, and never a job the owner has answered for or one that
    /// is on an invoice. True if it changed anything; the caller saves.
    ///
    /// `isAllHere`: false while iCloud may still bring the other job a held one
    /// waits for. No hold is taken off until it is true.
    @discardableResult
    static func settle(clientID: String? = nil, isAllHere: Bool = true, in context: ModelContext,
                       calendar: Calendar = .current) throws -> Bool {
        // A helper's jobs, and any still held beside one since deleted.
        let marked: [ServiceRecord]
        if let clientID {
            marked = try context.fetch(FetchDescriptor(predicate: #Predicate {
                $0.clientID == clientID && ($0.crewReportID != "" || $0.crewReviewRaw != "")
            }))
        } else {
            marked = try context.fetch(FetchDescriptor(predicate: #Predicate { $0.crewReportID != "" || $0.crewReviewRaw != "" }))
        }
        guard !marked.isEmpty else { return false }
        var hasChanged = false
        func change(_ records: [ServiceRecord], _ body: () -> Void) {
            let before = records.map { ServiceRecord.Fields(of: $0) }
            body()
            if zip(records, before).contains(where: { ServiceRecord.Fields(of: $0) != $1 }) { hasChanged = true }
        }

        // Something to look at came while it was on an invoice, which is gone.
        for record in marked where record.invoiceID.isEmpty && record.holdBillingIfNeeded() { hasChanged = true }

        let clients = Array(Set(marked.map(\.clientID)).subtracting([""]))
        guard !clients.isEmpty else { return hasChanged }
        let records = try context.fetch(FetchDescriptor<ServiceRecord>(predicate: #Predicate { clients.contains($0.clientID) }))

        // Read only once a job would have to wait.
        var known: (contracts: [Contract], comped: Set<String>)?
        func chargesNothing(_ record: ServiceRecord) throws -> Bool {
            let (contracts, comped) = try known
                ?? (context.fetch(FetchDescriptor<Contract>()),
                    Set(context.fetch(FetchDescriptor<Client>()).filter(\.isComped).map(\.id.uuidString)))
            known = (contracts, comped)
            guard record.isBillable || record.isOnHold && !comped.contains(record.clientID) else { return true }
            return ServiceLog.isCovered(record, contracts: contracts)
        }

        for (_, theirs) in Dictionary(grouping: records, by: \.clientID) {
            let jobs = inOrder(ServiceLog.jobs(theirs)
                .filter { $0.contains { $0.source != .beforeLog } }   // never billed
                .map { Job($0, calendar: calendar) })
            for (key, sharing) in byKey(jobs) {
                for (index, job) in sharing.enumerated().dropFirst() where sharing[...index].contains(where: { $0.isCrew }) {
                    change(job.records) { leave(key, job) }
                }
            }
            for together in togetherOnADay(jobs) where together.count > 1 || together[0].isHeld || together[0].isAnswered {
                let waiting = try waiting(of: together, chargesNothing: chargesNothing)
                for (job, waits) in zip(together, waiting) where !job.isInvoiced {
                    if job.isAnswered {
                        change(job.records) { shareAnswer(job) }
                    } else if waits {
                        change(job.records) { hold(job) }
                    } else if job.isHeld && isAllHere {
                        change(job.records) { job.records.forEach { $0.dropHold(.twoPeople) } }
                    }
                }
            }
        }
        return hasChanged
    }

    /// Who comes first, the same on every device: a job on an invoice, then
    /// the business's own, then the one that came in first.
    private static func inOrder(_ jobs: [Job]) -> [Job] {
        let byAge = ServiceLog.byAge(jobs, \.records)
        return byAge.filter(\.isInvoiced) + byAge.filter { !$0.isInvoiced && $0.who.isEmpty }
            + byAge.filter { !$0.isInvoiced && !$0.who.isEmpty }
    }

    /// The jobs that are at one place on one day. Only these are ever compared.
    static func togetherOnADay(_ jobs: [Job]) -> [[Job]] {
        Array(Dictionary(grouping: jobs, by: \.moment).values)
    }

    private static func byKey(_ jobs: [Job]) -> [String: [Job]] {
        var all: [String: [Job]] = [:]
        for job in jobs {
            for key in Set(job.records.map(\.sourceKey)) where !key.isEmpty { all[key, default: []].append(job) }
        }
        return all.filter { $0.value.count > 1 }
    }

    /// Which of `jobs`, at one place on one day and `inOrder`, wait: those with
    /// another person's before them that doesn't, unless the owner has
    /// answered for either of the two.
    ///
    /// One held already goes last, so what has been asked stays asked, and
    /// the other isn't held too when an invoice goes or a job comes in. Two
    /// held apart on two devices are again in the one order, which goes by
    /// nothing but what iCloud brings both, so both keep the same one held.
    private static func waiting(of jobs: [Job], chargesNothing: (ServiceRecord) throws -> Bool) rethrows -> [Bool] {
        var waits = jobs.map { _ in false }
        let asked = jobs.indices.filter { jobs[$0].isHeld && !jobs[$0].isInvoiced }
        var billed: [Job] = []
        for index in jobs.indices.filter({ !asked.contains($0) }) + asked {
            let job = jobs[index]
            if !job.isInvoiced, !job.isAnswered, billed.contains(where: { !$0.isAnswered && $0.who != job.who }) {
                waits[index] = try job.isHeld || !job.records.allSatisfy(chargesNothing)
            }
            if !waits[index] { billed.append(job) }
        }
        return waits
    }

    /// Two devices can each give the day's visit to another job. The visit
    /// stays with one, and the other goes under its own stop, as when both
    /// are recorded on one device.
    private static func leave(_ key: String, _ job: Job) {
        for record in job.records where record.sourceKey == key && !record.runID.isEmpty && !record.stopID.isEmpty {
            record.sourceKey = "stop:\(record.runID):\(record.stopID)"
            record.visitID = ""
        }
    }

    /// For the copies that came from a device the answer hadn't reached.
    private static func shareAnswer(_ job: Job) {
        guard let answered = job.records.first(where: { $0.hasAnswered(.twoPeople) }) else { return }
        for copy in job.records where !copy.hasAnswered(.twoPeople) { copy.takeReviews(from: answered) }
    }

    /// A record that isn't of a report can't say whether it was billable
    /// before (`CrewTakenIn.billsOnceAnswered`), so only one that is gets
    /// held: being held says that it was (`ServiceRecord.dropHold`).
    private static func hold(_ job: Job) {
        for record in job.records where record.takenIn != nil || record.isBillable {
            if !record.crewReviews.contains(.twoPeople) { record.addReviews([CrewReview.twoPeople.rawValue]) }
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
        let all = ServiceLog.jobs(ServiceLog.records(ofClient: record.clientID, in: context))
        guard let own = all.first(where: { $0.contains { $0.id == record.id } }) else { return [] }
        let mine = Job(own, calendar: calendar)
        let theirs = all.filter { job in job.contains { $0.source != .beforeLog } }
            .map { Job($0, calendar: calendar) }
            .filter { $0.who != mine.who && $0.moment == mine.moment }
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
