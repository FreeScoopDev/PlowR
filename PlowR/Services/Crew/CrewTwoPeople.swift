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
/// two devices each held one of the two. What day it is depends on the
/// device's time zone, so a hold keeps the day it was placed by, from when to
/// when (`ServiceRecord.holdDays`), and every device goes by that one from then
/// on. A log with no helper's work is never looked at.
enum CrewTwoPeople {
    /// One job, with every copy there is of it (`ServiceLog.jobs`).
    struct Job {
        let records: [ServiceRecord]
        /// Whose work it is: "" for the business's own.
        let who: String
        let moment: Moment
        /// When, whatever the time zone: `moment` has its day on this device.
        let time: Date
        /// Going by the ID alone: the invoice itself may still be on its way,
        /// and one deleted or voided takes the ID off its jobs.
        let isInvoiced: Bool
        /// The owner has said whether to bill it beside the other.
        let isAnswered: Bool
        /// Beside whose, if the answer says (`ServiceRecord.billedBeside`).
        let billedBeside: Set<String>
        /// Waiting for them to.
        var isHeld: Bool { !isAnswered && records.contains { $0.crewReviews.contains(.twoPeople) } }
        /// Held, and not on an invoice, which leaves nothing to ask.
        var isAsked: Bool { isHeld && !isInvoiced }

        var isCrew: Bool { records.contains { !$0.crewReportID.isEmpty } }

        init(_ records: [ServiceRecord], calendar: Calendar) {
            self.records = records
            // The copy that says most: the report's, else a run's.
            let main = records.first { !$0.crewReportID.isEmpty } ?? records.first { !$0.runID.isEmpty }
                ?? ServiceLog.oldest(records) ?? records[0]
            who = main.performer
            time = ServiceLog.matchDay(main.startedAt ?? main.performedAt, main.runDay)
            moment = Moment(place: Place.id(clientID: main.clientID, propertyID: main.propertyID), day: calendar.startOfDay(for: time))
            isInvoiced = records.contains { !$0.invoiceID.isEmpty }
            isAnswered = records.contains { $0.hasAnswered(.twoPeople) }
            billedBeside = records.reduce(into: []) { $0.formUnion($1.billedBeside) }
        }

        /// The day the hold was placed by (`ServiceRecord.holdDays`): more than
        /// one if two devices each placed it. None if it isn't held.
        var holdDays: Set<CrewHoldDay> { isHeld ? records.reduce(into: []) { $0.formUnion($1.holdDays) } : [] }

        /// Whether this one, held, is on one day with `other`, by the day it
        /// was held by. One that doesn't say goes by this device's.
        func isHeldOnTheDay(of other: Job) -> Bool {
            let days = holdDays
            return days.isEmpty ? moment == other.moment : days.contains { $0.has(time, and: other.time) }
        }

        /// Whether the owner has to choose between this one, which is billed, and `other`,
        /// which they haven't answered for. An answer is about the person it
        /// names: someone else's job that comes later is still asked about.
        func asks(beside other: Job) -> Bool {
            who != other.who && !(isAnswered && (billedBeside.isEmpty || billedBeside.contains(ServiceRecord.beside(other.who))))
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

    static var isAllHere: Bool {
        isAllHere(syncs: !PlowRApp.skipsCloudKit && PlowRApp.isCloudKitAvailable && !PlowRApp.isSyncTurnedOff,
                  importSucceeded: CloudImportWatch.shared.importSucceeded)
    }

    /// Whether every job there is has come, so that a hold may be taken off:
    /// iCloud's first import since launch has worked, or the database opened
    /// without iCloud (`syncs` is false). Signed out of iCloud, it still opens
    /// with it, and no import ever comes: holds then stay until the owner
    /// answers, or signs in.
    nonisolated static func isAllHere(syncs: Bool, importSucceeded: Bool) -> Bool { !syncs || importSucceeded }

    /// Holds the job that has to wait of every two that need it, takes the
    /// hold off one that no longer does, and gives two jobs under one visit's
    /// key a key each. Of `clientID`'s jobs, or everyone's. Changes nothing
    /// the second time, and never a job the owner has answered for or one that
    /// is on an invoice. True if it changed anything; the caller saves.
    ///
    /// Before that, a passed stop's job that is billed after all takes the
    /// visit it left due (`ServiceLog.takeVisitAfterPass`): the client may have
    /// been chosen on one device and the answer given on another.
    ///
    /// `isAllHere`: false while iCloud may still bring the other job a held one
    /// waits for, or the one that has the visit. No hold is taken off, and no
    /// visit taken, until it is true.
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
        var changes = 0
        func change(_ records: [ServiceRecord], _ body: () -> Void) {
            let before = records.map { ServiceRecord.Fields(of: $0) }
            body()
            if zip(records, before).contains(where: { ServiceRecord.Fields(of: $0) != $1 }) { changes += 1 }
        }

        // Something to look at came while it was on an invoice, which is gone.
        for record in marked where record.invoiceID.isEmpty && record.holdBillingIfNeeded() { changes += 1 }

        let clients = Array(Set(marked.map(\.clientID)).subtracting([""]))
        guard !clients.isEmpty else { return changes > 0 }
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
            if isAllHere, theirs.contains(where: { $0.visitLeftDue != nil }) {
                for copies in ServiceLog.jobs(theirs) {
                    change(copies) { ServiceLog.takeVisitAfterPass(for: copies, in: context, calendar: calendar) }
                }
            }
            let jobs = inOrder(ServiceLog.jobs(theirs)
                .filter { $0.contains { $0.source != .beforeLog } }   // never billed
                .map { Job($0, calendar: calendar) })
            for (key, sharing) in byKey(jobs) {
                for (index, job) in sharing.enumerated().dropFirst() where sharing[...index].contains(where: { $0.isCrew }) {
                    change(job.records) { leave(key, job) }
                }
            }
            for job in jobs where job.isAnswered && !job.isInvoiced { change(job.records) { shareAnswer(job) } }
            // Until nothing changes: a job let go may have to wait for another,
            // and one that now waits may have been what another waited for. It
            // ends, as a job is only ever held for one before it, and stays
            // so while that one is billed. The limit is so that a mistake here
            // could never keep the app from opening.
            for _ in 0...2 * jobs.count {
                let before = changes
                for together in togetherOnADay(jobs) where together.count > 1 {
                    for job in try waiting(in: together, chargesNothing: chargesNothing) {
                        change(job.records) { hold(job, by: [CrewHoldDay(of: job.time, calendar: calendar)]) }
                    }
                }
                for there in Dictionary(grouping: jobs, by: \.moment.place).values {
                    for (job, waits) in held(in: there) {
                        if waits {
                            change(job.records) { hold(job, by: job.holdDays) }
                        } else if isAllHere {
                            change(job.records) { job.records.forEach { $0.dropHold(.twoPeople) } }
                        }
                    }
                }
                if changes == before { break }
            }
        }
        return changes > 0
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

    /// Which of `jobs`, at one place on one day and `inOrder`, have to wait and
    /// aren't held yet: those with another person's before them that doesn't,
    /// unless the owner has answered for either of the two. One held already
    /// makes no other wait, so the other isn't held too when an invoice goes
    /// or a job comes in. Nor does one answered for, which goes first.
    private static func waiting(in jobs: [Job], chargesNothing: (ServiceRecord) throws -> Bool) rethrows -> [Job] {
        var billed: [Job] = [], waiting: [Job] = []
        for job in jobs.filter(\.isAnswered) + jobs.filter({ !$0.isAnswered && !$0.isAsked }) {
            if !job.isInvoiced, !job.isAnswered, billed.contains(where: { $0.asks(beside: job) }),
               try !job.records.allSatisfy(chargesNothing) {
                waiting.append(job)
            } else {
                billed.append(job)
            }
        }
        return waiting
    }

    /// The held ones of `jobs`, at one place and `inOrder`, and whether each
    /// still waits: while another person's that doesn't is on its day. That is
    /// the day it was held by (`isHeldOnTheDay`), not this device's: one in
    /// another time zone may have held it for a job this one has on the day
    /// before, and the two would undo each other forever. Held by two days, it
    /// waits while either has such a job.
    ///
    /// Two held apart on two devices are in the one order, which goes by
    /// nothing but what iCloud brings both, so both keep the same one held.
    private static func held(in jobs: [Job]) -> [(job: Job, waits: Bool)] {
        var billed = jobs.filter { !$0.isAsked }
        return jobs.filter(\.isAsked).map { job in
            let waits = billed.contains { job.isHeldOnTheDay(of: $0) && $0.asks(beside: job) }
            if !waits { billed.append(job) }
            return (job, waits)
        }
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
    private static func hold(_ job: Job, by days: Set<CrewHoldDay>) {
        for record in job.records where record.takenIn != nil || record.isBillable {
            if !record.crewReviews.contains(.twoPeople) {
                record.addReviews([CrewReview.twoPeople.rawValue] + days.map(\.stored))
            }
            record.holdBillingIfNeeded()
        }
    }

    // MARK: Whose jobs, and the owner's answer

    /// The jobs other people did at `record`'s place that day, one record
    /// each, the business's own first.
    static func others(of record: ServiceRecord, in context: ModelContext, calendar: Calendar = .current) -> [ServiceRecord] {
        jobs(besides: record, in: context, calendar: calendar).compactMap { ServiceLog.oldest($0.records) }
    }

    /// Those on the same day: for a held job the day it was held by, so every
    /// device names the same one. Held by two, it is about the first of them
    /// that has any, never about jobs of both.
    private static func jobs(besides record: ServiceRecord, in context: ModelContext, calendar: Calendar) -> [Job] {
        guard !record.clientID.isEmpty else { return [] }
        let all = ServiceLog.jobs(ServiceLog.records(ofClient: record.clientID, in: context))
        guard let own = all.first(where: { $0.contains { $0.id == record.id } }) else { return [] }
        let mine = Job(own, calendar: calendar)
        let theirs = all.filter { job in job.contains { $0.source != .beforeLog } }
            .map { Job($0, calendar: calendar) }
            .filter { $0.who != mine.who && $0.moment.place == mine.moment.place }
        let days = mine.holdDays.sorted()
        let found = days.isEmpty ? theirs.filter { $0.moment == mine.moment }
            : days.lazy.map { day in theirs.filter { day.has(mine.time, and: $0.time) } }.first { !$0.isEmpty } ?? []
        let inOrder = ServiceLog.byAge(found, \.records)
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
    /// Nor when copies held on two devices make it about two days: it is asked
    /// about one of them (`jobs(besides:)`), and the other day's job would be
    /// billed too, with nothing said.
    static func answers(for record: ServiceRecord, in context: ModelContext, calendar: Calendar = .current) -> [Answer] {
        let copies = CrewWork.copies(of: record, in: context)
        let isOfTwoDays = Job(copies, calendar: calendar).holdDays.count > 1
        return isOfTwoDays || jobs(besides: record, in: context, calendar: calendar).contains(where: \.isInvoiced)
            ? [.billToo, .dontBill] : Answer.allCases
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
        let others = jobs(besides: record, in: context, calendar: calendar)
        if answer == .billInstead { others.flatMap(\.records).forEach { $0.answerAll(bill: false) } }
        for copy in copies {
            if answer == .dontBill { copy.answerAll(bill: false) } else { copy.answerToBill(.twoPeople) }
            copy.nameAnswer(beside: others.first?.who)
        }
        return true
    }

    /// Whose job the owner is asked about beside `record`'s: the one `text` names.
    static func other(than record: ServiceRecord, in context: ModelContext) -> String? {
        jobs(besides: record, in: context, calendar: .current).first?.who
    }

    /// "You and Mike both recorded Pat Smith on Dec 22. Mike's job won't be
    /// billed until you choose." And "Yours is on invoice 1042.", if it is.
    static func text(for record: ServiceRecord, now: Date = .now) -> String {
        let choose = record.performer.isEmpty ? "Your job won't be billed until you choose."
            : "\(record.performedByName)'s job won't be billed until you choose."
        guard let context = record.modelContext, let other = others(of: record, in: context).first else { return choose }
        let first = other.performer.isEmpty || !record.performer.isEmpty ? other : record
        let second = first === other ? record : other
        let day = WorkBilling.day(first.runDay ?? first.startedAt ?? first.performedAt, now: now)
        return "\(first.performer.isEmpty ? "You" : first.performedByName) and \(second.performerNameInside) both recorded "
            + "\(record.clientName) on \(day). \(choose)" + invoicedLine(for: record, in: context)
    }

    /// Of the job `text` names, or of any other there that day.
    private static func invoicedLine(for record: ServiceRecord, in context: ModelContext) -> String {
        for job in jobs(besides: record, in: context, calendar: .current) {
            guard let invoice = job.records.lazy.compactMap({ ServiceLog.invoice(of: $0, in: context) }).first else { continue }
            let whose = job.who.isEmpty ? "Yours" : "\(job.records.first { !$0.performedByName.isEmpty }?.performedByName ?? "")'s"
            return " \(whose) is on invoice \(invoice.invoiceNumber)."
        }
        return ""
    }
}
