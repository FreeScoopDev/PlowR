import Foundation
import SwiftData

/// Money received against an invoice: how much, when, and how it was paid.
/// An invoice can be paid in parts; it's paid once its payments cover its
/// total (Payments.settle).
///
/// One payment is one deposit. `amount` is what went toward the invoice,
/// never more than the balance it paid; money above that is a gratuity
/// (`tipAmount`) or kept as the client's credit (`keptAsCredit`), as the
/// business chose when recording it. Cash received is all three
/// (`cashReceived`).
@Model
final class Payment {
    var id: UUID = UUID()
    var operatorID: String = ""
    /// A copy of the invoice's client, so a client's payments can be listed
    /// without going through their invoices.
    var clientID: String = ""
    var amount: Double = 0.0
    var receivedAt: Date = Date()
    /// How it was paid, as the business calls it: "Cash", "Check", "Venmo"...
    var method: String = ""
    /// A check number, a reference, anything worth keeping.
    var note: String = ""
    var createdAt: Date = Date()
    /// Money above the balance the client meant as a gratuity: income, never
    /// toward the invoice, never taxed (Payments.taxedReceipts).
    var tipAmount: Double = 0.0
    /// Money above the balance kept as the client's credit (ClientCredits),
    /// to come off a later invoice.
    var keptAsCredit: Double = 0.0
    var invoice: Proposal?

    /// What came in with this payment: toward the invoice, the tip, and
    /// what was kept as credit, to the cent.
    var cashReceived: Double {
        InvoiceLines.roundedToCent(amount + tipAmount + keptAsCredit)
    }

    init(amount: Double, method: String, receivedAt: Date, operatorID: String) {
        self.amount = amount
        self.method = method
        self.receivedAt = receivedAt
        self.operatorID = operatorID
    }
}
