import Foundation
import SwiftData

/// What the client page and its Edit details sheet decide, kept out of the
/// views so each rule is tested: what the Invoice and Proposal tiles do,
/// Preferred Payment's choices, the typed Default Discount, and whether the
/// sheet has changes to lose.
enum ClientPageRules {

    // MARK: - Invoice and Proposal tiles

    /// What a "new document" button does: open the builder, or first ask
    /// whether to open the draft already started.
    enum NewDocument: Equatable {
        case builder
        case askAbout(Proposal)
    }

    /// The Invoice tile and New Invoice (`invoice`), or the Proposal tile and
    /// New Proposal: both buttons of a pair go through here, so they always
    /// agree. An invoice still edited in place and unpaid
    /// (`InvoiceRecords.canEditInPlace`) is offered first, the newest one;
    /// one that's out is a record, so a sent or paid invoice never is. A
    /// proposal is offered while it hasn't gone out and no contract was made
    /// from it.
    static func newDocument(invoice: Bool, among documents: [Proposal], contracts: [Contract]) -> NewDocument {
        let drafts = documents.filter { document in
            if invoice {
                return document.isInvoice && document.invoicePaidAt == nil && InvoiceRecords.canEditInPlace(document)
            }
            return !document.isInvoice && document.invoiceSentAt == nil && document.voidedAt == nil
                && Contracts.madeFrom(document, among: contracts) == nil
        }
        guard let newest = drafts.max(by: { $0.createdAt < $1.createdAt }) else { return .builder }
        return .askAbout(newest)
    }

    /// The dialog's button that opens the draft: "Open Draft INV-0042".
    static func openDraftTitle(_ document: Proposal) -> String {
        document.isInvoice ? "Open Draft \(document.invoiceNumber)" : "Open Draft Proposal"
    }

    // MARK: - Preferred Payment

    /// One choice in Preferred Payment's picker: what's stored, and what shows.
    struct PaymentChoice: Hashable {
        let tag: String
        let title: String
    }

    /// The business's active payment methods' labels, in Payment Methods'
    /// order (its `sortOrder`), each once.
    static func paymentLabels(_ methods: [PaymentMethod], operatorID: String) -> [String] {
        var seen = Set<String>()
        return methods
            .filter { $0.operatorID == operatorID && $0.isActive }
            .sorted { $0.sortOrder < $1.sortOrder }
            .map(\.label)
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty && seen.insert($0).inserted }
    }

    /// "Not set", the business's methods by label, and the value the client
    /// has stored when it matches none of them (an older choice such as
    /// "cash", or a method since deleted) as its own choice, so opening and
    /// saving never changes it. Matched exactly: an old "zelle" isn't taken
    /// for a method named "Zelle".
    static func paymentChoices(labels: [String], stored: String) -> [PaymentChoice] {
        var choices = [PaymentChoice(tag: "", title: "Not set")]
        choices += labels.map { PaymentChoice(tag: $0, title: $0) }
        if !stored.isEmpty, !labels.contains(stored) {
            choices.append(PaymentChoice(tag: stored, title: paymentTitle(stored)))
        }
        return choices
    }

    /// A stored Preferred Payment as shown: its first letter capitalised
    /// ("cash" → "Cash"), the rest as written ("ACH" stays "ACH").
    static func paymentTitle(_ stored: String) -> String {
        guard let first = stored.first else { return "" }
        return first.uppercased() + stored.dropFirst()
    }

    // MARK: - Default Discount

    /// A typed Default Discount: a percent from 0 to 100, decimals allowed,
    /// a decimal comma read as one ("7,5"); blank is none (0). Nil when it
    /// can't be read, which keeps Save off.
    static func discount(typed text: String) -> Double? {
        if text.trimmingCharacters(in: .whitespaces).isEmpty { return 0 }
        guard let value = DecimalText.number(text, decimalComma: true), (0...100).contains(value) else { return nil }
        return value
    }

    /// The discount as its field shows it: blank for none, else without
    /// trailing zeros (7.5, 10).
    static func discountText(_ percent: Double) -> String {
        percent == 0 ? "" : DecimalText.trimmed(percent)
    }

    // MARK: - Edit details: changes

    /// The sheet differs from the client as saved: a field changed, or the
    /// discount typed isn't the saved one (text that can't be read counts as
    /// a change). Cancel and the swipe close at once only when it doesn't.
    static func hasChanges(_ draft: ClientDraft, saved: ClientDraft, discountText: String) -> Bool {
        guard let typed = discount(typed: discountText) else { return true }
        var edited = draft
        edited.defaultDiscountPercent = typed
        return edited != saved
    }
}
