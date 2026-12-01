import Foundation
import SwiftData

/// Credit a client is owed, given by hand, or credit used on an invoice
/// (ClientCredits). Credit is never cash: giving it or using it never counts
/// as money received.
///
/// `kind` gives the sign: a given kind (refund owed, goodwill, referral
/// reward, other) adds to the client's credit, `applied` takes it off and is
/// linked to the invoice it paid (`invoice`). Amounts are positive, to the
/// cent. Credit kept from an overpayment isn't a row: it rides on its
/// payment (`Payment.keptAsCredit`).
@Model
final class ClientCredit {
    var id: UUID = UUID()
    var operatorID: String = ""
    var clientID: String = ""
    /// A copy of the client's name, so a deleted client's kept records read.
    var clientName: String = ""
    /// A `ClientCredit.Kind` raw value.
    var kind: String = ""
    var amount: Double = 0.0
    var date: Date = Date()
    var note: String = ""
    var createdAt: Date = Date()
    /// The invoice an `applied` row paid; nil for credit given.
    var invoice: Proposal?

    enum Kind: String, CaseIterable, Identifiable {
        case refundOwed, goodwill, referral, other
        case applied

        var id: String { rawValue }

        /// The reasons credit is given by hand (Give Credit).
        static let given: [Kind] = [.refundOwed, .goodwill, .referral, .other]

        var title: String {
            switch self {
            case .refundOwed: "Refund owed"
            case .goodwill: "Goodwill"
            case .referral: "Referral reward"
            case .other: "Other"
            case .applied: "Applied"
            }
        }
    }

    init(kind: Kind, amount: Double, clientID: String, clientName: String, operatorID: String, date: Date) {
        self.kind = kind.rawValue
        self.amount = amount
        self.clientID = clientID
        self.clientName = clientName
        self.operatorID = operatorID
        self.date = date
    }

    /// Its kind; nil for one this version doesn't know (a newer PlowR's).
    var creditKind: Kind? { Kind(rawValue: kind) }
}
