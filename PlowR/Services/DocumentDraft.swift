import Foundation

/// A proposal or invoice being put together on the builder screen, priced the
/// one way that both the screen's estimate and the saved document use.
///
/// The estimate and the saved lines used to be worked out separately inside the
/// view: the estimate left out tax and custom lines, and a cleared amount was
/// saved without the after-hours multiplier shown beside it. Keeping the pricing
/// here, as plain values, means the two can't drift apart unnoticed: a test
/// builds a document from a draft and checks its total against the estimate.
///
/// `nonisolated`: plain values and arithmetic, used from the view and from tests.
nonisolated struct DocumentDraft {

    /// The Tax field's starting text on a new document: the business's own
    /// sales tax (Business Profile), or empty when it has none or the client
    /// is tax exempt.
    static func startingTaxText(rate: Double?, taxExempt: Bool) -> String {
        let rate = startingTaxRate(rate: rate, taxExempt: taxExempt)
        return rate > 0 ? Proposal.percentText(rate) : ""
    }

    /// Whether a new document's client is tax exempt: the client page's
    /// switch when it opened the builder, saved or not, else the client's.
    static func isTaxExempt(onScreen: Bool?, saved: Bool) -> Bool {
        onScreen ?? saved
    }

    /// A new document's tax rate: the business's, or 0 for a tax-exempt client.
    static func startingTaxRate(rate: Double?, taxExempt: Bool) -> Double {
        taxExempt ? 0 : max(rate ?? 0, 0)
    }

    /// A client's Default Discount, as a percent of a new document's
    /// subtotal: the client page's choices when it opened the builder, saved
    /// or not (`onScreen…`, nil from anywhere else), else the client's. None
    /// for a comped client, whose page hides the choice.
    static func clientDiscountPercent(onScreen: Double?, onScreenComped: Bool?,
                                      saved: Double, savedComped: Bool) -> Double {
        (onScreenComped ?? savedComped) ? 0 : min(max(onScreen ?? saved, 0), 100)
    }

    /// The discount `percent` of `subtotal` gives, to the cent. A new
    /// document starts with it; the Discount field changes it.
    static func clientDiscount(subtotal: Double, percent: Double) -> Double {
        guard percent > 0, subtotal > 0 else { return 0 }
        return InvoiceLines.roundedToCent(subtotal * min(percent, 100) / 100)
    }

    struct Service {
        var id: String
        var name: String
        var unitType: String
        var pricePerUnit: Double
    }

    struct Zone {
        var label: String
        var areaSquareFeet: Double
    }

    struct CustomLine {
        var name: String
        var amount: String
        var notes: String = ""
    }

    struct Line: Equatable {
        var serviceName: String
        var zoneLabel: String
        var quantity: Double
        var unitType: String
        var unitPrice: Double
        var lineTotal: Double
        var notes: String
        var sortOrder: Int
    }

    var services: [Service]
    var zones: [Zone]
    var afterHoursMultiplier: Double = 1
    /// Selected lines, keyed "serviceID|zoneIndex" (zone index -1: the whole property).
    var selections: Set<String> = []
    /// Amounts typed per key.
    var amounts: [String: String] = [:]
    var lineNotes: [String: String] = [:]
    var customLines: [CustomLine] = []
    var discount: String = ""
    var taxRate: String = ""
    /// The client's Default Discount (`clientDiscountPercent`): the discount
    /// while the Discount field is empty, following the subtotal as lines
    /// change. Anything typed, 0 included, replaces it.
    var clientDiscountPercent: Double = 0
    /// Whose decimal separator the fields are typed in (`DecimalText`).
    var locale: Locale = .current

    static func key(serviceID: String, zoneIndex: Int) -> String { "\(serviceID)|\(zoneIndex)" }

    /// What a line costs before anything is typed, to the cent: area × rate for
    /// a zone, the service's price for the whole property, times the after-hours
    /// multiplier. Shown beside the field, pre-filled into it, and used when it's
    /// cleared, all from here.
    func defaultAmount(serviceID: String, zoneIndex: Int) -> Double? {
        guard let service = services.first(where: { $0.id == serviceID }) else { return nil }
        guard zones.indices.contains(zoneIndex) else {
            // The whole property, priced as everywhere else (a per-square-foot
            // service with no zones has nothing to start from).
            return InvoiceLines.propertyPrice(unitType: service.unitType, pricePerUnit: service.pricePerUnit,
                                              zones: [], multiplier: afterHoursMultiplier)
        }
        return InvoiceLines.roundedToCent(zones[zoneIndex].areaSquareFeet * service.pricePerUnit * afterHoursMultiplier)
    }

    /// A selected line's amount: what's typed, or the default if the field is empty or unreadable.
    func amount(forKey key: String) -> Double? {
        guard let (serviceID, zoneIndex) = Self.parse(key),
              let fallback = defaultAmount(serviceID: serviceID, zoneIndex: zoneIndex) else { return nil }
        return InvoiceLines.price(typed: amounts[key], default: fallback, locale: locale)
    }

    var discountAmount: Double {
        if discount.trimmingCharacters(in: .whitespaces).isEmpty { return clientDiscount }
        return max(0, InvoiceLines.price(typed: discount, default: 0, locale: locale))
    }

    /// What the client's Default Discount comes to on these lines.
    var clientDiscount: Double {
        Self.clientDiscount(subtotal: lines().reduce(0) { $0 + $1.lineTotal }, percent: clientDiscountPercent)
    }
    var taxRatePercent: Double { Proposal.taxRate(typed: taxRate) }

    /// The selected keys in the order the builder shows them: by the
    /// service's place in the catalog (`services`), then by zone, the whole
    /// property (-1) first. (They were sorted as text, "serviceID|zone", so
    /// the order followed random IDs and zone 10 came before zone 2.) Keys
    /// for a service no longer in the catalog go last, as text.
    var orderedSelections: [String] {
        let position = Dictionary(services.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        func rank(_ key: String) -> (Int, Int) {
            guard let (serviceID, zoneIndex) = Self.parse(key), let place = position[serviceID] else {
                return (Int.max, Int.max)
            }
            return (place, zoneIndex)
        }
        return selections.sorted { lhs, rhs in
            let left = rank(lhs), right = rank(rhs)
            return left == right ? lhs < rhs : left < right
        }
    }

    /// Every line the document will have, in the order it will have them:
    /// selected services (`orderedSelections`), then custom lines with a name and a positive amount.
    func lines() -> [Line] {
        var result: [Line] = []
        for key in orderedSelections {
            guard let (serviceID, zoneIndex) = Self.parse(key),
                  let service = services.first(where: { $0.id == serviceID }),
                  let amount = amount(forKey: key) else { continue }
            let note = lineNotes[key] ?? ""
            if zones.indices.contains(zoneIndex) {
                let zone = zones[zoneIndex]
                result.append(Line(serviceName: service.name, zoneLabel: zone.label, quantity: zone.areaSquareFeet,
                                   unitType: service.unitType, unitPrice: service.pricePerUnit, lineTotal: amount,
                                   notes: note, sortOrder: result.count))
            } else {
                result.append(Line(serviceName: service.name, zoneLabel: "Property", quantity: 1,
                                   unitType: "flat", unitPrice: service.pricePerUnit, lineTotal: amount,
                                   notes: note, sortOrder: result.count))
            }
        }
        let firstCustom = result.count
        for (i, custom) in customLines.enumerated() {
            guard !custom.name.isEmpty else { continue }
            let amount = InvoiceLines.price(typed: custom.amount, default: 0, locale: locale)
            guard amount > 0 else { continue }
            result.append(Line(serviceName: custom.name, zoneLabel: "", quantity: 1, unitType: "flat",
                               unitPrice: amount, lineTotal: amount, notes: custom.notes,
                               sortOrder: firstCustom + i))
        }
        return result
    }

    /// The fields that can't be read as an amount or a rate (InvoiceLines.isUnreadable,
    /// Proposal.readTaxRate), named as the screen names them. The document
    /// can't be saved until they're fixed: nothing typed is replaced unseen.
    var unreadableFields: [String] {
        var fields: [String] = []
        for key in orderedSelections where InvoiceLines.isUnreadable(amounts[key], locale: locale) {
            guard let (serviceID, zoneIndex) = Self.parse(key),
                  let service = services.first(where: { $0.id == serviceID }) else { continue }
            fields.append(zones.indices.contains(zoneIndex) ? "\(service.name), \(zones[zoneIndex].label)" : service.name)
        }
        for custom in customLines where InvoiceLines.isUnreadable(custom.amount, locale: locale) {
            fields.append(custom.name.isEmpty ? "A custom item" : custom.name)
        }
        if InvoiceLines.isUnreadable(discount, locale: locale) { fields.append("Discount") }
        if taxUnreadable { fields.append("Tax") }
        return fields
    }

    /// The Tax field isn't a rate from 0 to 100.
    var taxUnreadable: Bool { Proposal.readTaxRate(taxRate) == nil }

    /// What the screen says about `fields`: "Can't read Discount, Tax: type a
    /// number such as 1250.50 (a tax rate from 0 to 100)." `taxUnreadable`:
    /// the Tax field is among them (not a line that happens to be named Tax).
    static func unreadableMessage(_ fields: [String], taxUnreadable: Bool = false) -> String {
        let list = fields.joined(separator: ", ")
        if taxUnreadable, fields.count == 1 { return "Can't read \(list): type a rate from 0 to 100, such as 8.25." }
        return "Can't read \(list): type a number such as 1250.50" + (taxUnreadable ? " (a tax rate from 0 to 100)." : ".")
    }

    /// The estimate: the total of the document these lines, discount and tax make.
    var total: Double {
        Proposal.totals(subtotal: lines().reduce(0) { $0 + $1.lineTotal },
                        discount: discountAmount, taxRate: taxRatePercent).total
    }

    private static func parse(_ key: String) -> (String, Int)? {
        let parts = key.split(separator: "|")
        guard parts.count == 2, let zoneIndex = Int(parts[1]) else { return nil }
        return (String(parts[0]), zoneIndex)
    }
}

extension DocumentDraft {
    /// Prices `proposal` from this draft: its discount, tax rate and line items,
    /// grouped by service if asked. The builder previews and saves exactly this,
    /// so the document's total is the estimate.
    @MainActor
    func apply(to proposal: Proposal, grouped: Bool) {
        proposal.discountAmount = discountAmount
        proposal.taxRate = taxRatePercent
        let items = makeLineItems()
        proposal.lineItems = grouped ? ProposalLineItem.grouped(items) : items
    }

    /// The draft's lines as line items for a document. Each keeps its amount.
    @MainActor
    func makeLineItems() -> [ProposalLineItem] {
        lines().map { line in
            let item = ProposalLineItem(serviceName: line.serviceName, zoneLabel: line.zoneLabel,
                                        quantity: line.quantity, unitType: line.unitType,
                                        unitPrice: line.unitPrice, sortOrder: line.sortOrder,
                                        itemNotes: line.notes)
            item.lineTotal = line.lineTotal
            return item
        }
    }
}
