import Foundation
import SwiftData

/// Billing work in bulk: for a period, each client's jobs in the Service Log
/// that aren't billed yet, and one draft invoice per client for them, a line
/// per service done with the day and the address under it. This is how
/// seasonal and weekly work is usually billed: once a month, not a job at a
/// time.
enum WorkBilling {
    /// The period to bill.
    enum Period: String, CaseIterable, Identifiable {
        case thisMonth = "This Month"
        case lastMonth = "Last Month"
        case everything = "All Unbilled"

        var id: String { rawValue }

        /// Its start and end (end excluded), or nil for all work up to now.
        func range(now: Date, calendar: Calendar = .current) -> Range<Date>? {
            guard self != .everything,
                  let thisMonth = calendar.dateInterval(of: .month, for: now) else { return nil }
            if self == .thisMonth { return thisMonth.start..<thisMonth.end }
            guard let start = calendar.date(byAdding: .month, value: -1, to: thisMonth.start) else { return nil }
            return start..<thisMonth.start
        }
    }

    /// A client's work to bill.
    struct ClientWork: Identifiable {
        let client: Client
        /// One per job, oldest first, as the invoice lists them.
        let records: [ServiceRecord]
        /// What each job charges (ServiceLog.charge): under a per-visit
        /// contract, its price; services a contract covers, nothing.
        var charges: [UUID: [ServiceRecord.Line]] = [:]
        var id: UUID { client.id }
        /// Jobs with a service priced by the square foot at $0: done at a
        /// place with no measured area, recorded from a route or the
        /// Schedule without a price (InvoiceLines.needsPrice). Pointed out,
        /// so a $0 line doesn't go on an invoice unseen.
        var jobsNeedingAPrice: Int {
            records.filter { record in
                (charges[record.id] ?? record.lines).contains { $0.unitType == "perSqFt" && $0.price <= 0 }
            }.count
        }
        /// What the invoice will come to before tax: the work, less the
        /// client's Default Discount, worked out as the invoice works it out.
        var total: Double {
            Proposal.totals(subtotal: subtotal, discount: ServiceLog.clientDiscount(for: client, discountable: discountable),
                            taxRate: 0).discounted
        }
        /// The work's charges, before any discount.
        var subtotal: Double {
            InvoiceLines.roundedToCent(records.reduce(0) { sum, record in
                sum + (charges[record.id] ?? record.lines).reduce(0) { $0 + $1.price }
            })
        }
        /// The subtotal less any per-visit contract's own price.
        var discountable: Double {
            max(0, subtotal - records.reduce(0) { sum, record in
                sum + ServiceLog.contractVisitCharge(in: charges[record.id] ?? record.lines, of: record)
            })
        }
    }

    /// Each of this operator's clients with work not billed yet in `range`,
    /// by client name. Not billed yet is ServiceLog's rule (billable, not on
    /// an invoice, not from before the log). A job with no services has
    /// nothing to bill, and work whose client is gone has no one to bill.
    ///
    /// The same job recorded on two devices before they synced (two records,
    /// until ServiceLog.mergeDuplicates merges them a day later) is one job:
    /// the oldest record stands for it, and if any copy is already on an
    /// invoice, or on hold, the job is left out, so it's never billed twice.
    /// Which records are copies is ServiceLog.jobs' rule, not the source key
    /// alone: two people's jobs can share a visit's key, and each is its own.
    /// If the copies' services differ (the office ticked the visit off with
    /// its usual services, the crew recorded what was done), the job waits
    /// for the merge, which keeps the recorded ones: billing either copy now
    /// could bill the wrong services.
    static func unbilledWork(in range: Range<Date>?, operatorID: String, clientID: String? = nil,
                             in context: ModelContext) -> [ClientWork] {
        guard let all = try? context.fetch(FetchDescriptor<ServiceRecord>()),
              let clients = try? context.fetch(FetchDescriptor<Client>()) else { return [] }
        let invoiceIDs = ServiceLog.invoiceIDs(in: context)
        let contracts = Contracts.all(in: context)
        let byID = Dictionary(clients.map { ($0.id.uuidString, $0) }, uniquingKeysWith: { first, _ in first })
        let mine = all.filter { $0.operatorID == operatorID && (clientID == nil || $0.clientID == clientID) }
        let jobs = oneRecordPerJob(mine, invoiceIDs: invoiceIDs)
        // Cheapest checks first: decoding a record's services comes last. A
        // job a contract covers entirely charges nothing, and isn't billed.
        var charges: [UUID: [ServiceRecord.Line]] = [:]
        let toBill = jobs.filter { record in
            guard range?.contains(record.performedAt) ?? true else { return false }
            let charge = ServiceLog.charge(of: record, contracts: contracts)
            charges[record.id] = charge
            return ServiceLog.billingStatus(of: record, invoiced: invoiceIDs.contains(record.invoiceID),
                                            charge: charge) == .notBilled && !charge.isEmpty
        }
        return Dictionary(grouping: toBill, by: \.clientID)
            .compactMap { clientID, records in
                byID[clientID].map {
                    ClientWork(client: $0, records: records.sorted { $0.performedAt < $1.performedAt },
                               charges: charges.filter { id, _ in records.contains { $0.id == id } })
                }
            }
            .sorted { ClientSearch.byName($0.client, $1.client) }
    }

    /// Jobs done in `range` with no services recorded, oldest first: nothing
    /// to bill on them, so Bill Unbilled Work lists them apart ("N jobs need
    /// services"), each opening the job to record what was done. They used
    /// to be left out unseen. Never billed by themselves. The same rule as
    /// `unbilledWork` otherwise: not on an invoice, billable, not from before
    /// the log, one record per job, the client still on file.
    static func jobsNeedingServices(in range: Range<Date>?, operatorID: String, clientID: String? = nil,
                                    in context: ModelContext) -> [ServiceRecord] {
        guard let all = try? context.fetch(FetchDescriptor<ServiceRecord>()),
              let clients = try? context.fetch(FetchDescriptor<Client>()) else { return [] }
        let invoiceIDs = ServiceLog.invoiceIDs(in: context)
        let onFile = Set(clients.map(\.id.uuidString))
        let mine = all.filter { $0.operatorID == operatorID && (clientID == nil || $0.clientID == clientID) }
        return oneRecordPerJob(mine, invoiceIDs: invoiceIDs)
            .filter { record in
                (range?.contains(record.performedAt) ?? true) && onFile.contains(record.clientID)
                    && ServiceLog.billingStatus(of: record, invoiced: invoiceIDs.contains(record.invoiceID),
                                                covered: false) == .notBilled
                    && record.lines.isEmpty
            }
            .sorted { $0.performedAt < $1.performedAt }
    }

    /// Jobs done in `range` that can't be billed until a helper's service on
    /// them has a price (`ServiceLog.BillingStatus.needsPrice`), oldest first.
    /// Listed apart like `jobsNeedingServices`, by the same rule otherwise,
    /// and in no total.
    static func jobsAwaitingAPrice(in range: Range<Date>?, operatorID: String, clientID: String? = nil,
                                   in context: ModelContext) -> [ServiceRecord] {
        guard let all = try? context.fetch(FetchDescriptor<ServiceRecord>()),
              let clients = try? context.fetch(FetchDescriptor<Client>()) else { return [] }
        let invoiceIDs = ServiceLog.invoiceIDs(in: context)
        let contracts = Contracts.all(in: context)
        let onFile = Set(clients.map(\.id.uuidString))
        let mine = all.filter { $0.operatorID == operatorID && (clientID == nil || $0.clientID == clientID) }
        return oneRecordPerJob(mine, invoiceIDs: invoiceIDs)
            .filter { record in
                (range?.contains(record.performedAt) ?? true) && onFile.contains(record.clientID)
                    && ServiceLog.billingStatus(of: record, invoiced: invoiceIDs.contains(record.invoiceID),
                                                charge: ServiceLog.charge(of: record, contracts: contracts)) == .needsPrice
            }
            .sorted { $0.performedAt < $1.performedAt }
    }

    /// Jobs done in `range` that wait for the owner to say whether to bill them
    /// (`ServiceRecord.isOnHold`), oldest first. Listed apart, and in no total.
    static func jobsOnHold(in range: Range<Date>?, operatorID: String, clientID: String? = nil,
                           in context: ModelContext) -> [ServiceRecord] {
        guard let all = try? context.fetch(FetchDescriptor<ServiceRecord>(predicate: #Predicate {
            $0.operatorID == operatorID && $0.crewReviewRaw != "" && !$0.isBillable
        })), !all.isEmpty, let clients = try? context.fetch(FetchDescriptor<Client>()) else { return [] }
        let invoiceIDs = ServiceLog.invoiceIDs(in: context)
        let onFile = Set(clients.map(\.id.uuidString))
        return ServiceLog.jobs(all.filter { clientID == nil || $0.clientID == clientID })
            .compactMap { copies in
                copies.contains { invoiceIDs.contains($0.invoiceID) } ? nil : ServiceLog.oldest(copies.filter(\.isOnHold))
            }
            .filter { (range?.contains($0.performedAt) ?? true) && onFile.contains($0.clientID) }
            .sorted { $0.performedAt < $1.performedAt }
    }

    /// Whether any of `works`' invoices will charge sales tax: each starts
    /// at the business's rate unless its client is tax exempt
    /// (ServiceLog.newDraftInvoice). The bulk button then says its total is
    /// before tax.
    static func chargesTax(_ works: [ClientWork], defaultTaxRate: Double?) -> Bool {
        works.contains { DocumentDraft.startingTaxRate(rate: defaultTaxRate, taxExempt: $0.client.taxExempt) > 0 }
    }

    /// What `works`' invoices will come to before tax, all together: each
    /// client's total (after their discount), added up and rounded once. The
    /// bulk button's figure, and Home's and the route recap's (`summary`), so
    /// they can't disagree.
    static func total(of works: [ClientWork]) -> Double {
        InvoiceLines.roundedToCent(works.reduce(0) { $0 + $1.total })
    }

    /// All the work not billed yet, in one line: Home's Needs You row and the
    /// route recap's offer, both opening Bill Unbilled Work.
    struct Summary: Equatable {
        /// Clients with work to bill (Bill Unbilled Work's rows).
        var clients = 0
        /// Their jobs.
        var jobs = 0
        /// What Bill Unbilled Work's button says for All Unbilled with every
        /// client ticked (`total(of:)`).
        var amount: Double = 0
        /// Any of those invoices will charge tax (`chargesTax`).
        var beforeTax = false
        /// Jobs done with nothing recorded (`jobsNeedingServices`): nothing
        /// in the amount, pointed out apart.
        var jobsNeedingServices = 0

        /// Worth showing: money waiting to be billed.
        var hasWork: Bool { amount > 0 }

        /// "6 clients", "1 client".
        var clientsText: String { clients == 1 ? "1 client" : "\(clients) clients" }

        /// "2 jobs need services", or nil with none.
        var needsServicesText: String? {
            switch jobsNeedingServices {
            case ...0: nil
            case 1: "1 job needs services"
            default: "\(jobsNeedingServices) jobs need services"
            }
        }

        /// The route recap's button: "Bill Unbilled Work · $1,240.00 · 6 clients".
        var recapButtonTitle: String {
            "Bill Unbilled Work · " + Money.text(amount) + " · " + clientsText
        }
    }

    /// The summary of `works` (the All Unbilled list).
    static func summary(of works: [ClientWork], jobsNeedingServices: Int = 0,
                        defaultTaxRate: Double?) -> Summary {
        Summary(clients: works.count, jobs: works.reduce(0) { $0 + $1.records.count },
                amount: total(of: works), beforeTax: chargesTax(works, defaultTaxRate: defaultTaxRate),
                jobsNeedingServices: jobsNeedingServices)
    }

    /// All of this business's work not billed yet, as Bill Unbilled Work
    /// lists it for All Unbilled, with the business's tax rate deciding
    /// "before tax" as its button does. Fetches every job: work it out off
    /// the body (UnbilledWorkSummary).
    static func summary(operatorID: String, now: Date = .now, in context: ModelContext) -> Summary {
        let range = Period.everything.range(now: now)
        let works = unbilledWork(in: range, operatorID: operatorID, in: context)
        let needing = jobsNeedingServices(in: range, operatorID: operatorID, in: context).count
        let profiles = (try? context.fetch(FetchDescriptor<BusinessProfile>())) ?? []
        let rate = BusinessProfiles.current(profiles, operatorID: operatorID)?.defaultTaxRate
        return summary(of: works, jobsNeedingServices: needing, defaultTaxRate: rate)
    }

    /// The bulk button: "Create 5 Draft Invoices · $1,200.00", with "before
    /// tax" when any of them will charge tax.
    static func createTitle(count: Int, total: Double, beforeTax: Bool) -> String {
        guard count > 0 else { return "Choose Clients to Bill" }
        return "Create \(count) Draft Invoice\(count == 1 ? "" : "s") · " + Money.text(total)
            + (beforeTax ? " before tax" : "")
    }

    /// One record per job: its copies (ServiceLog.jobs) are stood for by the
    /// oldest. None of it if any copy is already invoiced or on hold, or if
    /// the copies' services differ (waiting for the merge). One whose services
    /// the owner has priced stands for a copy that lacks only the prices, as it
    /// will once they are merged.
    private static func oneRecordPerJob(_ records: [ServiceRecord], invoiceIDs: Set<String>) -> [ServiceRecord] {
        ServiceLog.jobs(records)
            .compactMap { copies in
                if copies.contains(where: { invoiceIDs.contains($0.invoiceID) || $0.isOnHold }) { return nil }
                // Compared as services, not as the saved JSON, whose key order varies.
                let lines = copies.map(\.lines)
                if let first = lines.first, lines.allSatisfy({ $0 == first }) { return ServiceLog.oldest(copies) }
                let priced = zip(copies, lines).filter { !$1.contains { $0.needsPrice == true } }
                guard let said = priced.first?.1, priced.allSatisfy({ $0.1 == said }),
                      lines.allSatisfy({ lacksOnlyPrices($0, of: said) }) else { return nil }
                return ServiceLog.oldest(priced.map(\.0))
            }
    }

    /// Whether `lines` are `priced` in all but the price of those that have none.
    private static func lacksOnlyPrices(_ lines: [ServiceRecord.Line], of priced: [ServiceRecord.Line]) -> Bool {
        guard lines.count == priced.count else { return false }
        return zip(lines, priced).allSatisfy { (line: ServiceRecord.Line, other: ServiceRecord.Line) -> Bool in
            if line == other { return true }
            guard line.needsPrice == true, line.serviceID == other.serviceID, line.quantity == other.quantity else { return false }
            return !line.serviceID.isEmpty || line.name == other.name
        }
    }

    /// A draft invoice for `work` (ServiceLog.newDraftInvoice): a line per
    /// service done, oldest job first, each with its day (and the address,
    /// when it isn't the client's) under it. Checked again now: a job billed
    /// since the list was made (on this screen, from Record Services, from
    /// another device) is left off, and with none left there's no invoice.
    /// Every copy of each job is billed on it, and a scheduled visit among
    /// them is linked to it, so the Schedule doesn't offer to invoice it again.
    @discardableResult
    static func invoice(_ work: ClientWork, operatorID: String, now: Date = .now, calendar: Calendar = .current,
                        in context: ModelContext) -> Proposal? {
        let invoiceIDs = ServiceLog.invoiceIDs(in: context)
        let all = (try? context.fetch(FetchDescriptor<ServiceRecord>())) ?? []
        // The records as they are now: one deleted since (here or on another
        // device) isn't among them, and isn't billed.
        let live = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let copiesByID = Dictionary(ServiceLog.jobs(all).flatMap { job in job.map { ($0.id, job) } },
                                    uniquingKeysWith: { first, _ in first })
        func copies(of record: ServiceRecord) -> [ServiceRecord] { copiesByID[record.id] ?? [record] }
        // What each charges now: a contract signed or cancelled since counts.
        let contracts = Contracts.all(in: context)
        let charges = Dictionary(uniqueKeysWithValues: work.records.compactMap { live[$0.id] }.map {
            ($0.id, ServiceLog.charge(of: $0, contracts: contracts))
        })
        let jobs = work.records.compactMap { live[$0.id] }.filter { record in
            // A contract signed since the list was made counts: covered now, left off.
            ServiceLog.billingStatus(of: record, invoiced: false,
                                     charge: charges[record.id] ?? []) == .notBilled
                && !(charges[record.id] ?? []).isEmpty
                && !copies(of: record).contains { invoiceIDs.contains($0.invoiceID) || $0.isOnHold }
        }
        guard !jobs.isEmpty else { return nil }

        var items: [ProposalLineItem] = []
        for record in jobs {
            var note = day(record.performedAt, now: now, calendar: calendar)
            if !record.propertyAddress.isEmpty, record.propertyAddress != work.client.address {
                note += " · \(record.propertyAddress)"
            }
            for line in charges[record.id] ?? record.lines {
                let item = ProposalLineItem(serviceName: line.name, zoneLabel: "", quantity: 1, unitType: "flat",
                                            unitPrice: line.price, sortOrder: items.count, itemNotes: note)
                item.lineTotal = line.price
                items.append(item)
            }
        }
        // The client's Default Discount, but not off a per-visit contract's price.
        let contractCharge = jobs.reduce(0) {
            $0 + ServiceLog.contractVisitCharge(in: charges[$1.id] ?? $1.lines, of: $1)
        }
        let subtotal = items.reduce(0) { $0 + $1.lineTotal }
        let proposal = ServiceLog.newDraftInvoice(for: work.client, items: items, operatorID: operatorID,
                                                  discountableSubtotal: max(0, subtotal - contractCharge),
                                                  now: now, in: context)
        let visits = (try? context.fetch(FetchDescriptor<ScheduledVisit>())) ?? []
        for record in jobs {
            for copy in copies(of: record) { copy.invoiceID = proposal.id.uuidString }
            if let visit = visits.first(where: { $0.id.uuidString == record.visitID }) {
                ServiceLog.link(visit, to: proposal, in: context)
            }
        }
        return proposal
    }

    /// "Sep 12", with the year when it isn't this year's: an invoice sent to
    /// a client can cover more than twelve months.
    static func day(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        calendar.isDate(date, equalTo: now, toGranularity: .year)
            ? date.formatted(.dateTime.month(.abbreviated).day())
            : date.formatted(.dateTime.month(.abbreviated).day().year())
    }

    /// What billing several clients made: the invoices, and whether it
    /// stopped short because one couldn't be saved.
    struct Outcome {
        var invoices: [Proposal] = []
        var stoppedShort = false
    }

    /// Draft invoices for each of `works`, each saved as it's made. If one
    /// can't be saved it's undone and billing stops there; the ones before it
    /// stay made. Each takes the next invoice number. (Undoing rolls back the
    /// whole context: anything else unsaved in it goes too. Autosave leaves
    /// little pending, and a save that fails usually fails on that.)
    static func invoiceAll(_ works: [ClientWork], operatorID: String, now: Date = .now,
                           in context: ModelContext) -> Outcome {
        var outcome = Outcome()
        for work in works {
            guard let proposal = invoice(work, operatorID: operatorID, now: now, in: context) else { continue }
            do {
                try context.save()
                outcome.invoices.append(proposal)
            } catch {
                context.rollback()
                outcome.stoppedShort = true
                break
            }
        }
        return outcome
    }
}
