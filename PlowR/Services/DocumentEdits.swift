import Foundation
import SwiftData

/// What a document's Edit screen saves: the line amounts, the discount, the
/// tax rate and, for an invoice, its date and due date.
///
/// The screen saves on swipe-down as well as on Done, and its fields show the
/// stored values rounded: the discount to the cent, the tax rate to three
/// decimals. Saving every field would change an older document that holds a
/// finer value just by opening the screen, and would put back a value another
/// device changed meanwhile. So only the fields the user changed are saved.
///
/// `nonisolated`: plain values, used from the view and from tests.
nonisolated struct DocumentEdits {
    var discountText: String
    var taxRateText: String
    var dueDate: Date
    /// The invoice's date (InvoiceDates), shown for a draft. Saved only when
    /// changed, and then it's set by hand: sending keeps it.
    var invoiceDate: Date
    /// Each line's amount field, by the line's ID: typed as text and read
    /// as the other money fields are (InvoiceLines.price), so what can't be
    /// read is said, not quietly put back, and an amount typed and followed
    /// straight by Done is saved.
    var lineTexts: [String: String]
    /// The user typed in the Discount field (the screen sets it). A client
    /// discount follows the lines only until then.
    var discountTyped = false

    private let openedDiscountText: String
    private let openedTaxRateText: String
    private let openedDueDate: Date
    private let openedInvoiceDate: Date
    private let openedLineTexts: [String: String]
    /// The client's Default Discount percent, when the stored discount is
    /// exactly that percent of the subtotal the screen opened with: then
    /// it follows the lines (`clientDiscount`). Nil otherwise: a discount
    /// someone typed, or one that never matched, is never touched.
    let followedPercent: Double?

    /// `termsDays`: the business's terms (InvoiceTerms.days(for:)).
    /// `lines`: the document's lines (ID and amount); `clientPercent`: its
    /// client's Default Discount (ServiceLog.clientDiscount's percent), 0
    /// for none.
    /// `invoiceDate`: the date the invoice shows (InvoiceDates.date(of:)).
    init(discount: Double, taxRate: Double, dueDate: Date?, termsDays: Int = InvoiceTerms.days, now: Date = Date(),
         lines: [(id: String, amount: Double)] = [], clientPercent: Double = 0, invoiceDate: Date? = nil) {
        openedInvoiceDate = invoiceDate ?? now
        self.invoiceDate = openedInvoiceDate
        openedDiscountText = discount > 0 ? String(format: "%.2f", discount) : ""
        openedTaxRateText = taxRate > 0 ? Proposal.percentText(taxRate) : ""
        // An invoice without a due date shows one on the business's terms,
        // and saving keeps it.
        openedDueDate = dueDate ?? InvoiceTerms.dueDate(from: now, days: termsDays)
        discountText = openedDiscountText
        taxRateText = openedTaxRateText
        self.dueDate = openedDueDate
        // Shown and kept to the cent it's billed and printed at.
        openedLineTexts = Dictionary(lines.map { ($0.id, String(format: "%.2f", InvoiceLines.roundedToCent($0.amount))) },
                                     uniquingKeysWith: { first, _ in first })
        lineTexts = openedLineTexts
        let openedSubtotal = Self.subtotal(lines.map(\.amount))
        let matches = discount > 0 && clientPercent > 0
            && InvoiceLines.cents(DocumentDraft.clientDiscount(subtotal: openedSubtotal, percent: clientPercent))
                == InvoiceLines.cents(discount)
        followedPercent = matches ? clientPercent : nil
    }

    /// As Proposal.subtotal adds its lines: each to the cent.
    private static func subtotal(_ amounts: [Double]) -> Double {
        InvoiceLines.roundedToCent(amounts.reduce(0) { $0 + InvoiceLines.roundedToCent($1) })
    }

    /// The amount typed for line `id`, or nil if its field is as it opened
    /// or can't be read (the stored amount stays). Emptied, it's $0, as the
    /// Discount field reads empty and as its "0.00" placeholder shows: a
    /// line cleared to comp it isn't billed at its old amount.
    func typedLineAmount(_ id: String) -> Double? {
        guard let text = lineTexts[id], text != openedLineTexts[id], !lineUnreadable(id) else { return nil }
        return InvoiceLines.lineAmount(InvoiceLines.price(typed: text, default: 0))
    }

    /// Line `id`'s amount typed can't be read.
    func lineUnreadable(_ id: String) -> Bool {
        guard let text = lineTexts[id], text != openedLineTexts[id] else { return false }
        return InvoiceLines.isUnreadable(text)
    }

    /// The client discount still follows the lines: it matched when the
    /// screen opened, and nothing has been typed in the Discount field.
    var followsLines: Bool { followedPercent != nil && !discountTyped && discountText == openedDiscountText }

    /// The client discount on `subtotal`, while it follows the lines.
    func clientDiscount(on subtotal: Double) -> Double? {
        guard followsLines, let percent = followedPercent else { return nil }
        return DocumentDraft.clientDiscount(subtotal: subtotal, percent: percent)
    }

    /// The discount typed, or nil if the field is as it opened or can't be
    /// read (the stored discount stays; the screen says so).
    var typedDiscount: Double? {
        guard discountText != openedDiscountText, !discountUnreadable else { return nil }
        return max(0, InvoiceLines.price(typed: discountText, default: 0))
    }

    /// The discount typed can't be read.
    var discountUnreadable: Bool { discountText != openedDiscountText && InvoiceLines.isUnreadable(discountText) }
    /// The tax rate typed isn't a rate from 0 to 100.
    var taxUnreadable: Bool { taxRateText != openedTaxRateText && Proposal.readTaxRate(taxRateText) == nil }

    /// The tax rate typed, in percent, or nil if the field is as it opened or
    /// isn't a rate from 0 to 100 (the stored rate stays; the screen says so).
    var typedTaxRate: Double? {
        taxRateText == openedTaxRateText ? nil : Proposal.readTaxRate(taxRateText)
    }

    /// The invoice date was changed on the screen.
    var invoiceDateChanged: Bool { invoiceDate != openedInvoiceDate }

    /// The due date shown falls on a day before the invoice date: the
    /// screen says so, and doesn't stop it.
    func dueBeforeInvoiceDate(calendar: Calendar = .current) -> Bool {
        calendar.startOfDay(for: dueDate) < calendar.startOfDay(for: invoiceDate)
    }

    /// The fields typed that can't be read, as the screen names them. They aren't saved.
    var unreadableFields: [String] {
        (lineTexts.keys.contains { lineUnreadable($0) } ? ["Amount"] : [])
            + (discountUnreadable ? ["Discount"] : []) + (taxUnreadable ? ["Tax"] : [])
    }
}

extension DocumentEdits {
    /// The Edit screen's fields for `proposal`, on its business's terms
    /// (its profile found by BusinessProfiles.current in its own context).
    @MainActor
    init(editing proposal: Proposal, now: Date = Date()) {
        let profiles = (try? proposal.modelContext?.fetch(FetchDescriptor<BusinessProfile>())) ?? []
        let client = UUID(uuidString: proposal.clientID).flatMap { id in
            (try? proposal.modelContext?.fetch(FetchDescriptor<Client>(predicate: #Predicate { $0.id == id })))?.first
        }
        self.init(editing: proposal, termsDays: Self.termsDays(for: proposal, profiles: profiles), client: client, now: now)
    }

    /// The Edit screen's fields for `proposal` on terms of `termsDays`
    /// (`termsDays(for:profiles:)`): no database read, so the screen's init,
    /// run on every redraw of the screen that shows it, stays cheap.
    @MainActor
    /// `client`: the document's client, as the screen showing it has them
    /// (nil when deleted): their Default Discount may follow the lines.
    init(editing proposal: Proposal, termsDays: Int, client: Client? = nil, now: Date = Date()) {
        self.init(discount: proposal.discountAmount, taxRate: proposal.taxRate, dueDate: proposal.invoiceDueDate,
                  termsDays: termsDays, now: now,
                  lines: proposal.sortedLineItems.map { ($0.id.uuidString, $0.lineTotal) },
                  clientPercent: Self.clientPercent(of: client), invoiceDate: InvoiceDates.date(of: proposal))
    }

    /// The client's Default Discount percent as a new document takes it
    /// (none for a comped client), 0 for none.
    @MainActor
    static func clientPercent(of client: Client?) -> Double {
        client.map {
            DocumentDraft.clientDiscountPercent(onScreen: nil, onScreenComped: nil,
                                                saved: $0.defaultDiscountPercent, savedComped: $0.isComped)
        } ?? 0
    }

    /// `proposal`'s business's terms, its profile found among `profiles`
    /// (BusinessProfiles.current), as the screen showing it already has them.
    @MainActor
    static func termsDays(for proposal: Proposal, profiles: [BusinessProfile]) -> Int {
        InvoiceTerms.days(for: BusinessProfiles.current(profiles, operatorID: proposal.operatorID))
    }

    /// The subtotal `proposal` will have once these edits are saved.
    @MainActor
    func subtotal(of proposal: Proposal) -> Double {
        Self.subtotal((proposal.lineItems ?? []).map { typedLineAmount($0.id.uuidString) ?? $0.lineTotal })
    }

    /// The discount `proposal` will have once these edits are saved.
    @MainActor
    func discount(of proposal: Proposal) -> Double {
        typedDiscount ?? clientDiscount(on: subtotal(of: proposal)) ?? proposal.discountAmount
    }

    /// The total `proposal` will have once these edits are saved.
    @MainActor
    func total(of proposal: Proposal) -> Double {
        Proposal.totals(subtotal: subtotal(of: proposal),
                        discount: discount(of: proposal),
                        taxRate: typedTaxRate ?? proposal.taxRate).total
    }

    /// Saves the fields the user changed into `proposal`. An invoice without a
    /// due date also gets the one the screen showed. A client discount that
    /// follows the lines is saved only when it comes to another cent.
    @MainActor
    func apply(to proposal: Proposal) {
        for item in proposal.lineItems ?? [] {
            if let amount = typedLineAmount(item.id.uuidString), item.lineTotal != amount { item.lineTotal = amount }
        }
        if let discount = typedDiscount, proposal.discountAmount != discount {
            proposal.discountAmount = discount
        } else if typedDiscount == nil, let followed = clientDiscount(on: proposal.subtotal),
                  InvoiceLines.cents(followed) != InvoiceLines.cents(proposal.discountAmount) {
            proposal.discountAmount = followed
        }
        if let rate = typedTaxRate, proposal.taxRate != rate { proposal.taxRate = rate }
        if proposal.isInvoice, proposal.invoiceDueDate != dueDate,
           dueDate != openedDueDate || proposal.invoiceDueDate == nil {
            proposal.invoiceDueDate = dueDate
        }
        // Only a date the user changed, and only on an invoice still edited
        // in place: a sent invoice's date changes by Revise alone.
        if proposal.isInvoice, InvoiceRecords.canEditInPlace(proposal), invoiceDateChanged,
           proposal.invoiceDate != invoiceDate {
            proposal.invoiceDate = invoiceDate
            proposal.invoiceDateSetByHand = true
        }
    }

    /// Saves them, and the invoice's payments are weighed against its new
    /// total (Payments.settle): edited down to what's been paid, it's paid;
    /// its line amounts, changed on the same screen, count too.
    @MainActor
    func apply(to proposal: Proposal, in context: ModelContext) {
        apply(to: proposal)
        Payments.settle(proposal, in: context)
    }
}
