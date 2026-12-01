import Foundation
import SwiftData

/// Client credit: what a business owes a client in kind, to come off a
/// later invoice. One idea covers a refund owed, a goodwill credit, a
/// referral reward and an overpayment kept as credit.
///
/// Credit is never cash. Cash is what came in (Payments.receiptEntries);
/// credit is what the client is owed. Giving credit or using it never
/// counts as money received, and using it pays an invoice after tax, like
/// a payment: the invoice's total, tax and Total never change
/// (`Proposal.totals`); only its balance does.
///
/// A client's available credit = given by hand (`ClientCredit` rows of a
/// given kind) + kept from their payments (`Payment.keptAsCredit`) − used
/// (`applied` rows), rounded once at the end. One function for every
/// screen and the export (`available`).
///
/// **Two devices.** An invoice holds one `applied` row: applying more adds
/// to it. Two devices applying credit to the same invoice before they sync
/// leave two rows, and only the larger counts (`applied`), on the invoice's
/// balance and in the client's credit alike, so the same credit never comes
/// off twice. The next apply or Remove on that invoice folds them into one.
/// Two devices applying the same credit to two different invoices is real
/// use of more than was given: the client's credit goes below zero, and
/// that's said on the client's page and the invoices (`overUsedText`);
/// nothing is removed by itself.
enum ClientCredits {
    /// The credit an invoice's `applied` rows count for: the largest, to the
    /// cent (see the type's note on two devices).
    nonisolated static func applied(_ rows: [ClientCredit]) -> Double {
        InvoiceLines.roundedToCent(rows.map(\.amount).max() ?? 0)
    }

    /// The applied row that counts (`applied`): the largest, and of equal
    /// amounts the one with the lowest `id`, so every device picks the same.
    static func counting(_ rows: [ClientCredit]) -> ClientCredit? {
        rows.min { a, b in
            let x = InvoiceLines.roundedToCent(a.amount), y = InvoiceLines.roundedToCent(b.amount)
            return x != y ? x > y : a.id.uuidString < b.id.uuidString
        }
    }

    // MARK: - What a client has

    /// Every credit row for `clientID`, given and applied.
    static func rows(clientID: String, in context: ModelContext) -> [ClientCredit] {
        guard !clientID.isEmpty else { return [] }
        return ((try? context.fetch(FetchDescriptor<ClientCredit>(predicate: #Predicate { $0.clientID == clientID })))
            ?? []).filter { !$0.isDeleted }
    }

    /// The client's payments that kept some credit.
    static func keptPayments(clientID: String, in context: ModelContext) -> [Payment] {
        guard !clientID.isEmpty else { return [] }
        return ((try? context.fetch(FetchDescriptor<Payment>(
            predicate: #Predicate { $0.clientID == clientID && $0.keptAsCredit > 0 }))) ?? [])
            .filter { !$0.isDeleted && $0.modelContext != nil }
    }

    /// The client's credit now: given + kept − used, rounded once.
    static func available(clientID: String, in context: ModelContext) -> Double {
        available(rows: rows(clientID: clientID, in: context), kept: keptPayments(clientID: clientID, in: context))
    }

    /// The one rule (`available(clientID:in:)` gives it the client's records).
    /// Used credit counts per invoice, the larger of two devices' rows; a
    /// row whose invoice is gone or void used nothing (voiding gives credit
    /// back).
    static func available(rows: [ClientCredit], kept: [Payment]) -> Double {
        let given = rows.filter { $0.creditKind.map { ClientCredit.Kind.given.contains($0) } ?? false }
            .reduce(0) { $0 + $1.amount }
        let keptTotal = kept.reduce(0) { $0 + max(0, $1.keptAsCredit) }
        return InvoiceLines.roundedToCent(given + keptTotal - used(rows))
    }

    /// Credit used across `rows`: each invoice's applied rows count once.
    static func used(_ rows: [ClientCredit]) -> Double {
        usedByInvoice(rows).reduce(0) { $0 + $1.amount }
    }

    /// Each invoice credit was used on, with what counts for it, newest first.
    static func usedByInvoice(_ rows: [ClientCredit]) -> [(invoice: Proposal, amount: Double, date: Date)] {
        var byInvoice: [PersistentIdentifier: (invoice: Proposal, rows: [ClientCredit])] = [:]
        for row in rows where row.creditKind == .applied && !row.isDeleted {
            guard let invoice = row.invoice, !invoice.isDeleted, invoice.modelContext != nil,
                  invoice.voidedAt == nil else { continue }
            byInvoice[invoice.persistentModelID, default: (invoice, [])].rows.append(row)
        }
        var uses: [(invoice: Proposal, amount: Double, date: Date)] = []
        for group in byInvoice.values {
            let latest: Date = group.rows.map(\.date).max() ?? .distantPast
            let amount: Double = applied(group.rows)
            uses.append((invoice: group.invoice, amount: amount, date: latest))
        }
        return uses.sorted { a, b in
            a.date != b.date ? a.date > b.date : a.invoice.id.uuidString < b.invoice.id.uuidString
        }
    }

    // MARK: - The ledger

    /// One line of a client's credit: given, kept from a payment, or used.
    enum EntrySource: Equatable {
        case given(ClientCredit.Kind)
        case kept
        case applied
    }

    struct Entry: Identifiable, Equatable {
        typealias Source = EntrySource

        let id: String
        let date: Date
        let source: Source
        /// Signed: + given or kept, − used.
        let amount: Double
        let invoiceNumber: String
        /// The invoice it was kept from or used on.
        var invoiceID: UUID?
        let note: String
        let clientName: String
        /// The row behind a given entry (removed by a swipe).
        let credit: ClientCredit?

        var title: String {
            switch source {
            case .given(let kind): kind.title
            case .kept: "Kept from payment"
            case .applied: "Applied"
            }
        }

        static func == (a: Entry, b: Entry) -> Bool {
            a.id == b.id && a.date == b.date && a.source == b.source && a.amount == b.amount
                && a.invoiceNumber == b.invoiceNumber && a.invoiceID == b.invoiceID && a.note == b.note && a.clientName == b.clientName
        }
    }

    /// Every entry, newest first. They add up to `available` (amounts are
    /// to the cent, so adding the rounded entries is rounding once).
    static func entries(rows: [ClientCredit], kept: [Payment]) -> [Entry] {
        var entries: [Entry] = []
        for row in rows where !row.isDeleted {
            guard let kind = row.creditKind, ClientCredit.Kind.given.contains(kind) else { continue }
            entries.append(Entry(id: "credit-\(row.id)", date: row.date, source: .given(kind),
                                 amount: InvoiceLines.roundedToCent(row.amount), invoiceNumber: "", invoiceID: nil,
                                 note: row.note, clientName: row.clientName, credit: row))
        }
        for payment in kept where payment.keptAsCredit > 0 {
            entries.append(Entry(id: "kept-\(payment.id)", date: payment.receivedAt, source: .kept,
                                 amount: InvoiceLines.roundedToCent(payment.keptAsCredit),
                                 invoiceNumber: payment.invoice?.invoiceNumber ?? "",
                                 invoiceID: payment.invoice?.id,
                                 note: payment.note, clientName: payment.invoice?.clientName ?? "", credit: nil))
        }
        for use in usedByInvoice(rows) {
            entries.append(Entry(id: "applied-\(use.invoice.id)", date: use.date, source: .applied,
                                 amount: -use.amount, invoiceNumber: use.invoice.invoiceNumber,
                                 invoiceID: use.invoice.id, note: "",
                                 clientName: use.invoice.clientName, credit: nil))
        }
        return entries.sorted { $0.date != $1.date ? $0.date > $1.date : $0.id < $1.id }
    }

    /// The client's entries (`entries`).
    static func entries(clientID: String, in context: ModelContext) -> [Entry] {
        entries(rows: rows(clientID: clientID, in: context), kept: keptPayments(clientID: clientID, in: context))
    }

    /// Credit used beyond what was given, said: "$15.00 more used than
    /// given". Nil while the client's credit is zero or more.
    static func overUsedText(_ available: Double) -> String? {
        available < -Payments.tolerance ? "\(Money.text(-available)) more used than given" : nil
    }

    /// The invoice that most recently used `clientID`'s credit, for "used on
    /// INV-0007" when a credit can't be taken away.
    static func lastUse(clientID: String, in context: ModelContext) -> Proposal? {
        usedByInvoice(rows(clientID: clientID, in: context)).first?.invoice
    }

    // MARK: - Giving

    /// Gives `client` credit by hand. Nil for an amount not above zero or a
    /// kind that isn't given.
    @discardableResult
    static func give(_ amount: Double, kind: ClientCredit.Kind, note: String = "", date: Date, to client: Client,
                     in context: ModelContext, now: Date = .now) -> ClientCredit? {
        let amount = InvoiceLines.roundedToCent(amount)
        guard amount > 0, ClientCredit.Kind.given.contains(kind) else { return nil }
        let row = ClientCredit(kind: kind, amount: amount, clientID: client.id.uuidString, clientName: client.name,
                               operatorID: client.operatorID, date: min(date, now))
        row.note = note.trimmingCharacters(in: .whitespacesAndNewlines)
        context.insert(row)
        return row
    }

    /// Why a given entry can't be removed: its credit was used, and taking
    /// it away would leave the client's credit below zero. Nil when it can.
    static func whyNotRemove(_ row: ClientCredit, in context: ModelContext) -> String? {
        guard let kind = row.creditKind, ClientCredit.Kind.given.contains(kind) else { return nil }
        let left = InvoiceLines.roundedToCent(available(clientID: row.clientID, in: context) - row.amount)
        return left < -Payments.tolerance ? usedMessage(clientID: row.clientID, in: context) : nil
    }

    /// Takes away credit given by mistake, when `whyNotRemove` allows.
    @discardableResult
    static func removeGiven(_ row: ClientCredit, in context: ModelContext) -> Bool {
        guard whyNotRemove(row, in: context) == nil, let kind = row.creditKind,
              ClientCredit.Kind.given.contains(kind) else { return false }
        context.delete(row)
        return true
    }

    /// Why a payment can't be taken back: it kept credit that has since
    /// been used. Nil when it can.
    static func whyNotDelete(_ payment: Payment, in context: ModelContext) -> String? {
        guard payment.keptAsCredit > Payments.tolerance else { return nil }
        let left = InvoiceLines.roundedToCent(available(clientID: payment.clientID, in: context) - payment.keptAsCredit)
        return left < -Payments.tolerance ? usedMessage(clientID: payment.clientID, in: context) : nil
    }

    private static func usedMessage(clientID: String, in context: ModelContext) -> String {
        if let invoice = lastUse(clientID: clientID, in: context), !invoice.invoiceNumber.isEmpty {
            return "This credit was used on \(invoice.invoiceNumber). Remove the credit from that invoice first."
        }
        return "This credit was used on an invoice. Remove the credit from that invoice first."
    }

    // MARK: - Using it on an invoice

    /// Whether credit can be used on `invoice`: an invoice that isn't void
    /// or paid, with a balance.
    static func canApply(to invoice: Proposal) -> Bool {
        invoice.isInvoice && invoice.voidedAt == nil && invoice.invoicePaidAt == nil && invoice.balanceDue > 0
    }

    /// The most that can be used on `invoice`: the client's credit, never
    /// more than the balance. Zero when there's none to use.
    static func mostToApply(to invoice: Proposal, in context: ModelContext) -> Double {
        guard canApply(to: invoice) else { return 0 }
        return max(0, InvoiceLines.roundedToCent(min(available(clientID: invoice.clientID, in: context),
                                                     invoice.balanceDue)))
    }

    /// What applying did, for its Undo: the invoice's row, its amount before
    /// (nil: the row is new) and after.
    struct Applied {
        let invoice: Proposal
        let row: ClientCredit
        let amountBefore: Double?
        let amountAfter: Double
        let dateBefore: Date?
        let paidAtBefore: Date?
        let paidAtAfter: Date?
        /// The toast's words: "Applied $20.00 credit to INV-0007".
        var title: String {
            let name = invoice.invoiceNumber.isEmpty ? "the invoice" : invoice.invoiceNumber
            return "Applied \(Money.text(amountAfter - (amountBefore ?? 0))) credit to \(name)"
        }
    }

    /// Uses `amount` of the client's credit on `invoice`: never above the
    /// credit or the balance (`mostToApply`). Paid in full by it, the
    /// invoice is marked paid (Payments.settle), dated by the row. Nil when
    /// nothing was applied. Only ever on the user's tap.
    @discardableResult
    static func apply(_ amount: Double, to invoice: Proposal, in context: ModelContext, now: Date = .now) -> Applied? {
        let amount = InvoiceLines.roundedToCent(amount)
        guard amount > 0, amount <= mostToApply(to: invoice, in: context) + Payments.tolerance else { return nil }
        let paidAtBefore = invoice.invoicePaidAt
        let rows = invoice.liveCreditUses
        let row: ClientCredit
        let before: Double?
        let dateBefore: Date?
        if let kept = counting(rows) {
            // One row per invoice: two devices' rows fold into the one that
            // counted, the same one on each device (`counting`).
            before = kept.amount
            dateBefore = kept.date
            kept.amount = InvoiceLines.roundedToCent(kept.amount + amount)
            kept.date = now
            for other in rows where other !== kept { delete(other, in: context) }
            row = kept
        } else {
            before = nil
            dateBefore = nil
            row = ClientCredit(kind: .applied, amount: amount, clientID: invoice.clientID,
                               clientName: invoice.clientName, operatorID: invoice.operatorID, date: now)
            context.insert(row)
            row.invoice = invoice
        }
        Payments.settle(invoice, in: context)
        return Applied(invoice: invoice, row: row, amountBefore: before, amountAfter: row.amount, dateBefore: dateBefore,
                       paidAtBefore: paidAtBefore, paidAtAfter: invoice.invoicePaidAt)
    }

    /// Takes the credit off `invoice` (Remove): it's the client's again,
    /// and what it paid is owed again, by `Payments.delete`'s rule: an
    /// invoice marked paid some other way stays paid.
    static func remove(from invoice: Proposal, in context: ModelContext) {
        let rows = invoice.liveCreditUses
        guard !rows.isEmpty else { return }
        let paidByCovered = Payments.covered(invoice)
        for row in rows { delete(row, in: context) }
        Payments.afterTakingBack(invoice, paidByCovered: paidByCovered, in: context)
    }

    /// Takes back one Apply, if nothing changed since.
    static func undo(_ applied: Applied, in context: ModelContext) -> UndoCenter.Result {
        let invoice = applied.invoice
        let row = applied.row
        guard !invoice.isGone, !row.isGone, row.invoice === invoice, row.amount == applied.amountAfter,
              invoice.invoicePaidAt == applied.paidAtAfter, invoice.liveCreditUses.count == 1 else { return .changed }
        if let before = applied.amountBefore {
            let paidByCovered = Payments.covered(invoice)
            row.amount = before
            if let date = applied.dateBefore { row.date = date }
            Payments.afterTakingBack(invoice, paidByCovered: paidByCovered, in: context)
        } else {
            remove(from: invoice, in: context)
        }
        try? context.save()
        return .undone
    }

    /// Voiding `invoice` gives its credit back (InvoiceRecords.void).
    static func release(_ invoice: Proposal, in context: ModelContext) {
        for row in invoice.liveCreditUses { delete(row, in: context) }
    }

    /// A revision takes over the credit used on its original
    /// (ServiceLog.movePayments), and a draft revision taken back hands it
    /// back (ServiceLog.delete).
    static func move(from source: Proposal, to target: Proposal) {
        for row in source.liveCreditUses { row.invoice = target }
    }

    private static func delete(_ row: ClientCredit, in context: ModelContext) {
        row.invoice = nil
        context.delete(row)
    }

    // MARK: - Asked before sending

    /// What to ask before `invoice` goes out: "Apply Dana's $20.00 credit
    /// first?", when it has a balance and its client has credit to use.
    /// The one check for every way an invoice is sent.
    struct SendOffer: Identifiable {
        let invoice: Proposal
        let amount: Double
        let clientName: String
        var id: PersistentIdentifier { invoice.persistentModelID }

        var question: String {
            clientName.isEmpty ? "Apply the client's \(Money.text(amount)) credit first?"
                : "Apply \(clientName)'s \(Money.text(amount)) credit first?"
        }
    }

    static func offerBeforeSending(_ invoice: Proposal, in context: ModelContext) -> SendOffer? {
        guard invoice.isInvoice, Clients.of(invoice, in: context) != nil else { return nil }
        let amount = mostToApply(to: invoice, in: context)
        guard amount > Payments.tolerance else { return nil }
        return SendOffer(invoice: invoice, amount: amount, clientName: invoice.clientName)
    }
}
