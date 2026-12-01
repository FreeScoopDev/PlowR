import Foundation
import SwiftData

@Model
final class BusinessProfile {
    var id: UUID = UUID()
    var operatorID: String = ""
    var companyName: String = ""
    var phone: String = ""
    var email: String = ""
    var tagline: String = ""
    var licenseNumber: String = ""
    /// The business's tax number, printed as "Tax ID" on its invoices
    /// (never on proposals). Empty prints nothing.
    var taxNumber: String = ""
    /// Where the business takes mail: printed on its documents, and beside
    /// "Make check payable to" on an invoice. Free text, one or more lines.
    var address: String = ""
    /// Days a new invoice gives to pay (InvoiceTerms.choices; 0 is due on
    /// receipt). nil: never chosen, which reads as 30, the rule before
    /// there was a choice, so a record from an older build behaves as it did.
    var paymentTermsDays: Int?
    var logoData: Data?
    var defaultDisclaimer: String = ""
    /// Sales tax, percent, put on every new invoice and proposal (0 = none);
    /// each document can still change its own (pre-launch review, 2026-10-10).
    var defaultTaxRate: Double = 0
    var accentColorHex: String = PlowRColor.navyHex
    var colorPDFs: Bool = true
    var compactHeader: Bool = false   // smaller document title in PDF output
    var customVisitReasons: [String] = []  // operator-defined reasons shown in Schedule Visit
    /// The Request Service link (RequestLinkSettings): the services its
    /// form offers, once chosen (until then, the catalog's), and a welcome
    /// line at the top.
    var requestServices: [String] = []
    var requestServicesChosen: Bool = false
    var requestWelcome: String = ""
    /// The month the business's season starts, 1 (January) to 12, for
    /// season totals of expenses; 0 when not set (Business Profile's Season
    /// Starts).
    var seasonStartMonth: Int = 0

    init(operatorID: String) {
        self.operatorID = operatorID
    }
}
