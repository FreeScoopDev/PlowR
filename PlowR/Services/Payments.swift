import Foundation
import SwiftData

/// The payments ledger: money received against invoices, in parts or all at
/// once, and the one place that works out what's owed and what came in.
///
/// An invoice used to be paid or not: Mark Paid set `invoicePaidAt`, and
/// every screen that showed money owed added up the unpaid invoices' totals
/// its own way. Now each payment is kept (Payment), an invoice is paid when
/// its payments cover its total (`settle`), and what's owed is each
/// invoice's balance (`Proposal.balanceDue`). `invoicePaidAt` still marks
/// it paid, so a device with an older PlowR agrees on which invoices are.
enum Payments {
    /// Amounts within half a cent are the same amount.
    static let tolerance = 0.005

    /// Whether money came in on `invoice`: a payment, or marked paid. Of two
    /// copies made on two devices, the one to keep (the banners' advice).
    static func hasMoneyIn(_ invoice: Proposal) -> Bool {
        invoice.paymentsTotal > tolerance || invoice.invoicePaidAt != nil
    }

    // MARK: - Recording

    /// What money received above an invoice's balance is, as the business
    /// says each time (Joe): a gratuity, or kept as the client's credit
    /// (ClientCredits). Not TipKit's tips (`Services/Tips`).
    enum Overpayment: String, CaseIterable, Identifiable {
        case tip
        case credit

        var id: String { rawValue }
    }

    /// Whether the extra above a balance can be kept as `invoice`'s client's
    /// credit: only while the client still exists.
    static func canKeepAsCredit(on invoice: Proposal, in context: ModelContext) -> Bool {
        Clients.of(invoice, in: context) != nil
    }

    /// Records `amount` received on `invoice`, never dated in the future.
    /// More than the balance needs `extra`: the payment's `amount` is the
    /// balance, and the rest is its tip or kept as credit. Nil for nothing
    /// (a proposal, an amount not above zero, more than is owed with no
    /// choice for the extra, nothing owed, or credit for a client who's gone).
    @discardableResult
    static func record(_ amount: Double, method: String, note: String = "", receivedAt: Date,
                       extra: Overpayment? = nil,
                       on invoice: Proposal, in context: ModelContext, now: Date = .now) -> Payment? {
        let amount = InvoiceLines.roundedToCent(amount)
        let balance = invoice.balanceDue
        guard invoice.isInvoice, amount > 0, balance > 0 else { return nil }
        var toward = amount
        var tip = 0.0
        var kept = 0.0
        if amount > balance + tolerance {
            guard let extra else { return nil }
            toward = balance
            let rest = InvoiceLines.roundedToCent(amount - balance)
            switch extra {
            case .tip: tip = rest
            case .credit:
                guard canKeepAsCredit(on: invoice, in: context) else { return nil }
                kept = rest
            }
        }
        let payment = Payment(amount: toward, method: method, receivedAt: min(receivedAt, now),
                              operatorID: invoice.operatorID)
        payment.clientID = invoice.clientID
        payment.note = note.trimmingCharacters(in: .whitespacesAndNewlines)
        payment.tipAmount = tip
        payment.keptAsCredit = kept
        context.insert(payment)
        payment.invoice = invoice
        settle(invoice, in: context)
        return payment
    }

    /// Mark Paid: the balance received now, by the client's usual method.
    /// An invoice with nothing owed (a zero total) is simply marked paid.
    /// Returns what it did, for its Undo (MarkedPaid); nil when it did
    /// nothing (not an invoice, or already paid).
    @discardableResult
    static func payInFull(_ invoice: Proposal, in context: ModelContext, now: Date = .now) -> MarkedPaid? {
        guard invoice.isInvoice, invoice.invoicePaidAt == nil else { return nil }
        let client = Clients.of(invoice, in: context)
        let respondedBefore = client?.clientRespondedAt
        let balance = invoice.balanceDue
        guard balance > 0 else {
            DocumentSent.markPaid(invoice, in: context, now: now)
            return MarkedPaid(invoice: invoice, payment: nil, client: client, respondedBefore: respondedBefore)
        }
        guard let payment = record(balance, method: preferredMethod(for: invoice, in: context), receivedAt: now,
                                   on: invoice, in: context, now: now) else { return nil }
        return MarkedPaid(invoice: invoice, payment: payment, client: client, respondedBefore: respondedBefore)
    }

    /// Takes a payment back (recorded by mistake). What it paid is owed
    /// again, if the payments were what made it paid: one marked paid in
    /// full some other way (Mark Paid on an older PlowR) stays paid. Its tip
    /// and kept credit go with it. Refused (false, nothing touched) when
    /// the credit it kept has been used (`ClientCredits.whyNotDelete` says where).
    @discardableResult
    static func delete(_ payment: Payment, in context: ModelContext) -> Bool {
        guard ClientCredits.whyNotDelete(payment, in: context) == nil else { return false }
        let invoice = payment.invoice
        let paidByPayments = invoice.map { covered($0) } ?? false
        payment.invoice = nil
        context.delete(payment)
        if let invoice { afterTakingBack(invoice, paidByCovered: paidByPayments, in: context) }
        return true
    }

    /// After a payment or credit was taken off `invoice`: owed again, if its
    /// payments and credit were what made it paid (`paidByCovered`, before);
    /// one marked paid in full some other way stays paid.
    static func afterTakingBack(_ invoice: Proposal, paidByCovered: Bool, in context: ModelContext) {
        guard invoice.invoicePaidAt == nil || paidByCovered else { return }
        if live(invoice).isEmpty && invoice.liveCreditUses.isEmpty {
            invoice.invoicePaidAt = nil
        } else {
            settle(invoice, in: context)
        }
    }

    /// Paid once its payments and the credit used on it cover its total,
    /// on the day the last of them came; owed again if they no longer do (a
    /// payment or credit taken back, the invoice edited up). An invoice with
    /// neither is left as it is: one marked paid before payments were kept
    /// stays paid.
    static func settle(_ invoice: Proposal, in context: ModelContext) {
        let payments = live(invoice)
        let credits = invoice.liveCreditUses
        guard invoice.isInvoice,
              let last = (payments.map(\.receivedAt) + credits.map(\.date)).max() else { return }
        let paid = InvoiceLines.roundedToCent(payments.reduce(0) { $0 + $1.amount } + invoice.creditApplied)
        if paid + tolerance >= invoice.total {
            if invoice.invoicePaidAt == nil, !payments.isEmpty {
                // A payment is the client's response (DocumentSent.markPaid);
                // credit used alone is the business's doing, not theirs.
                DocumentSent.markPaid(invoice, in: context, now: last)
            } else {
                invoice.invoicePaidAt = last
            }
        } else {
            invoice.invoicePaidAt = nil
        }
    }

    /// Every sent invoice not marked paid whose payments now cover it: the
    /// parts recorded on two devices, each short of the total, meet here
    /// once iCloud brings them together, and no screen settled them. Run at
    /// launch, when iCloud brings changes, and when the app comes back.
    /// A draft is left alone: an older PlowR's Reset to Draft keeps its
    /// payments, and marking it paid would undo that. Saves only if one
    /// changed.
    static func settleAll(in context: ModelContext) {
        guard let invoices = try? context.fetch(FetchDescriptor<Proposal>(
            predicate: #Predicate { $0.invoicePaidAt == nil && $0.invoiceSentAt != nil })) else { return }
        var changed = false
        for invoice in invoices where invoice.isInvoice
            && (!live(invoice).isEmpty || !invoice.liveCreditUses.isEmpty) {
            settle(invoice, in: context)
            changed = changed || invoice.invoicePaidAt != nil
        }
        if changed { try? context.save() }
    }

    static func live(_ invoice: Proposal) -> [Payment] {
        (invoice.payments ?? []).filter { !$0.isDeleted && $0.modelContext != nil }
    }

    /// Its payments and credit used (some of either) cover its total.
    static func covered(_ invoice: Proposal) -> Bool {
        let payments = live(invoice)
        guard !payments.isEmpty || !invoice.liveCreditUses.isEmpty else { return false }
        return InvoiceLines.roundedToCent(payments.reduce(0) { $0 + $1.amount } + invoice.creditApplied) + tolerance
            >= invoice.total
    }

    // MARK: - Methods

    /// What a payment can be recorded as: the usual ones, then the
    /// business's own payment methods (Venmo, PayPal...), then Other.
    static func methods(_ paymentMethods: [PaymentMethod]) -> [String] {
        let own = paymentMethods.filter(\.isActive).sorted { $0.sortOrder < $1.sortOrder }.map(\.label)
        var seen = Set<String>()
        return (["Cash", "Check", "Card", "Zelle"] + own + ["Bank Transfer", "Other"]).filter {
            let key = $0.trimmingCharacters(in: .whitespaces).lowercased()
            return !key.isEmpty && seen.insert(key).inserted
        }
    }

    /// How the invoice's client usually pays, as a method's name: one of
    /// the business's current methods (`methods`), or "" (not recorded).
    static func preferredMethod(for invoice: Proposal, in context: ModelContext) -> String {
        let preferred = Clients.of(invoice, in: context)?.preferredPayment ?? ""
        let operatorID = invoice.operatorID
        let own = (try? context.fetch(FetchDescriptor<PaymentMethod>(
            predicate: #Predicate { $0.operatorID == operatorID }))) ?? []
        return method(forPreferred: preferred, among: methods(own))
    }

    /// The client's Preferred Payment (Edit details) as a method's name: an
    /// older choice ("cash") named, or a payment method's label as chosen
    /// when it's still one of `listed` (Paid By's choices). A method since
    /// deleted or turned off is "" (not recorded), Paid By's default, so
    /// the picker never starts on a choice it doesn't list.
    static func method(forPreferred preferred: String, among listed: [String]) -> String {
        switch preferred {
        case "cash": return "Cash"
        case "check": return "Check"
        case "zelle": return "Zelle"
        case "card": return "Card"
        default:
            let trimmed = preferred.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { return "" }
            return listed.first { $0 == preferred || $0 == trimmed } ?? ""
        }
    }

    // MARK: - Money owed and received

    /// Invoices whose payments come to more than their total, the oldest
    /// first: most likely one payment recorded on two devices before they
    /// synced (the app refuses an overpayment on one device). Their extra
    /// counts as received until it's removed, so the Dashboard points to them.
    static func overpaid(_ documents: [Proposal]) -> [Proposal] {
        documents.filter { $0.isInvoice && $0.voidedAt == nil && $0.overpaid > 0 }
            .sorted { $0.createdAt < $1.createdAt }
    }


    /// Whether `invoice` is money owed: a balance, on an invoice the client
    /// has been billed. That's one that went out (InvoiceRecords.isIssued),
    /// or a revision, which replaces one that did: its original is void the
    /// moment it's made, and the client still owes it. A draft nobody has
    /// seen isn't owed yet: it counted, so the Dashboard, the client list and
    /// a client's page said money was owed that had never been billed
    /// (pre-launch review, 2026-10-10). The one rule for every owed figure.
    static func isOwed(_ invoice: Proposal) -> Bool {
        // balanceDue is 0 for a void invoice, so isBilled's void check
        // changes nothing here: one rule for "billed".
        invoice.balanceDue > 0 && InvoiceRecords.isBilled(invoice)
    }

    /// What's owed across `documents` (`isOwed`).
    static func owed(_ documents: [Proposal]) -> Double {
        balance(of: documents.filter { isOwed($0) })
    }

    /// What `documents` come to, every balance, billed or not: for a list
    /// whose own count is shown with it (drafts ready to send).
    static func balance(of documents: [Proposal]) -> Double {
        InvoiceLines.roundedToCent(documents.reduce(0) { $0 + $1.balanceDue })
    }

    /// What's been received across `documents`: every receipt, so it's
    /// the same money the months add up to.
    static func received(_ documents: [Proposal]) -> Double {
        InvoiceLines.roundedToCent(receipts(documents).reduce(0) { $0 + $1.amount })
    }

    /// What came in during `period` (from its start, up to but not including
    /// its end): the Season Report's figure, the same receipts as `received`.
    static func received(_ documents: [Proposal], in period: DateInterval) -> Double {
        InvoiceLines.roundedToCent(receipts(documents, in: period).reduce(0) { $0 + $1.amount })
    }

    /// What came in during `period`, month by month (months with any), newest first.
    static func receivedByMonth(_ documents: [Proposal], in period: DateInterval,
                                calendar: Calendar = .current) -> [(start: Date, amount: Double)] {
        var months: [Date: Double] = [:]
        for receipt in receipts(documents, in: period) {
            months[calendar.dateInterval(of: .month, for: receipt.date)?.start ?? receipt.date, default: 0] += receipt.amount
        }
        return months.map { (start: $0.key, amount: InvoiceLines.roundedToCent($0.value)) }.sorted { $0.start > $1.start }
    }

    /// `receipts` from the start of `period` up to, not including, its end.
    static func receipts(_ documents: [Proposal], in period: DateInterval) -> [(date: Date, amount: Double)] {
        receipts(documents).filter { $0.date >= period.start && $0.date < period.end }
    }

    /// Money received, each amount on the day it came: every payment, and a
    /// paid invoice's rest on the day it was marked paid (all of it, for
    /// one paid before payments were kept). For money in by month.
    static func receipts(_ documents: [Proposal]) -> [(date: Date, amount: Double)] {
        receiptEntries(documents).map { (date: $0.date, amount: $0.amount) }
    }

    /// One amount received, with where it came from: a payment, or (with no
    /// `payment`) the rest of an invoice marked paid without one. `amount`
    /// is the cash that came in: what went toward the invoice, its tip and
    /// what was kept as credit. Credit applied is never a receipt; only the
    /// sales tax rule lists it, as an entry with no cash (`credit`).
    struct Receipt {
        let date: Date
        let amount: Double
        let invoice: Proposal
        let payment: Payment?
        /// The client credit used on the invoice, for the tax entry
        /// `taxedReceipts` adds for it (`amount` is 0: no cash came in).
        /// Nil for money received.
        var credit: Double?
        /// What went toward the invoice's balance (the payment's `amount`,
        /// or the credit used).
        var towardInvoice: Double {
            credit ?? payment.map { InvoiceLines.roundedToCent($0.amount) } ?? amount
        }
        var tip: Double { payment.map { InvoiceLines.roundedToCent($0.tipAmount) } ?? 0 }
        var keptAsCredit: Double { payment.map { InvoiceLines.roundedToCent($0.keptAsCredit) } ?? 0 }
    }

    /// `receipts`, each with its invoice and payment: the bookkeeping export
    /// lists the same money the reports count. Each payment once, as the
    /// cash it brought (`Payment.cashReceived`).
    static func receiptEntries(_ documents: [Proposal]) -> [Receipt] {
        documents.filter(\.isInvoice).flatMap { invoice -> [Receipt] in
            let payments = invoice.sortedPayments
            var receipts = payments.map {
                Receipt(date: $0.receivedAt, amount: $0.cashReceived, invoice: invoice, payment: $0)
            }
            // A voided invoice's "paid" went to its revision as a payment
            // (ServiceLog.movePayments): only its own payments count here.
            // Credit used on it paid that part, not money.
            if let paidAt = invoice.invoicePaidAt, invoice.voidedAt == nil {
                let rest = InvoiceLines.roundedToCent(invoice.total - invoice.creditApplied
                                                      - payments.reduce(0) { $0 + $1.amount })
                if rest > tolerance { receipts.append(Receipt(date: paidAt, amount: rest, invoice: invoice, payment: nil)) }
            }
            return receipts
        }
    }

    /// Each invoice's client credit used, as an entry with no cash
    /// (`Receipt.credit`), dated by the applied row that counts
    /// (`ClientCredits.counting`): only for the tax it carries
    /// (`taxedReceipts`). Never in `receiptEntries`: credit isn't money in.
    static func creditEntries(_ documents: [Proposal]) -> [Receipt] {
        documents.filter(\.isInvoice).compactMap { invoice -> Receipt? in
            let credit = invoice.creditApplied
            guard credit > tolerance, let row = ClientCredits.counting(invoice.liveCreditUses) else { return nil }
            return Receipt(date: row.date, amount: 0, invoice: invoice, payment: nil, credit: credit)
        }
    }

    /// The tips received during `period` (start included, end not): the
    /// Season Report's Tips, from the same receipts as `received`.
    static func tips(_ documents: [Proposal], in period: DateInterval) -> Double {
        InvoiceLines.roundedToCent(receiptEntries(documents)
            .filter { $0.date >= period.start && $0.date < period.end }
            .reduce(0) { $0 + $1.tip })
    }

    /// `receiptEntries` and `creditEntries`, each with the sales tax in it:
    /// the one rule for the tax collected (Expenses' Sales Tax Collected and
    /// Net before tax, the Payments file's Sales Tax). An invoice's entries,
    /// its credit first, then its receipts in the order listed, take it in
    /// turn: with `S` what has gone toward the invoice so far (never above
    /// its total), an entry's tax is `R(S after) − R(S before)`, `R(x)`
    /// being `x × taxAmount / total` to the cent. So the parts always add up
    /// to the tax on what's been paid, and an invoice paid in full carries
    /// exactly its `taxAmount`, however it was split between cash and
    /// credit. An overpayment's extra carries none; so does a zero total.
    /// Only what went toward the invoice counts: a tip and credit kept carry
    /// none. Client credit used on it is not money received, but its share
    /// of the tax was charged: that share is collected on the applied row's
    /// date, in an entry with no cash (`Receipt.credit`).
    static func taxedReceipts(_ documents: [Proposal]) -> [(receipt: Receipt, tax: Double)] {
        var paidSoFar: [UUID: Double] = [:]
        return (creditEntries(documents) + receiptEntries(documents)).map { receipt in
            let invoice = receipt.invoice
            let total = invoice.total
            let taxAmount = invoice.taxAmount
            guard total > 0, taxAmount > 0 else { return (receipt, 0) }
            func taxOn(_ paid: Double) -> Double { InvoiceLines.roundedToCent(paid * taxAmount / total) }
            let before = paidSoFar[invoice.id] ?? 0
            let after = min(total, before + receipt.towardInvoice)
            paidSoFar[invoice.id] = after
            return (receipt, InvoiceLines.roundedToCent(taxOn(after) - taxOn(before)))
        }
    }

    /// The sales tax in the money received during `period` (start included,
    /// end not): the same receipts as `received(_:in:)`.
    static func salesTax(_ documents: [Proposal], in period: DateInterval) -> Double {
        InvoiceLines.roundedToCent(taxedReceipts(documents)
            .filter { $0.receipt.date >= period.start && $0.receipt.date < period.end }
            .reduce(0) { $0 + $1.tax })
    }

    /// A month's money: what came in during it, and what's still owed on
    /// invoices sent (or made) in it.
    struct Month: Equatable {
        let start: Date
        var received: Double = 0
        var owed: Double = 0
    }

    /// The last `limit` months with any money, newest first. Money counts in
    /// the month it came, so an invoice paid in parts adds to each month a
    /// part came in. (It used to count whole invoices in the month they were
    /// paid, and a partly paid one as owed in full.)
    static func byMonth(_ documents: [Proposal], limit: Int = 12, calendar: Calendar = .current) -> [Month] {
        var months: [Date: Month] = [:]
        func start(_ date: Date) -> Date { calendar.dateInterval(of: .month, for: date)?.start ?? date }
        for receipt in receipts(documents) {
            let key = start(receipt.date)
            months[key, default: Month(start: key)].received += receipt.amount
        }
        for invoice in documents where isOwed(invoice) {
            let key = start(invoice.invoiceSentAt ?? invoice.createdAt)
            months[key, default: Month(start: key)].owed += invoice.balanceDue
        }
        return months.values
            .map { Month(start: $0.start, received: InvoiceLines.roundedToCent($0.received),
                         owed: InvoiceLines.roundedToCent($0.owed)) }
            .sorted { $0.start > $1.start }
            .prefix(limit).map { $0 }
    }
}
