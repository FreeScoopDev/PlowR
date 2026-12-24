import Foundation

/// What Record Services has on screen for a stop, priced the one way that
/// both the Service Log record and the invoice use.
///
/// The sheet used to price only the invoice, and saved nothing but the
/// services' IDs on the stop: the log re-priced them from the catalog and
/// left out custom items, so it disagreed with the invoice whenever the
/// driver typed a price.
///
/// `nonisolated`: plain values and arithmetic, used from the view and from tests.
nonisolated struct StopRecording {

    struct Service {
        var id: String
        var name: String
        var unitType: String
        var pricePerUnit: Double
    }

    struct CustomItem: Identifiable {
        var id = UUID()
        var name: String
        var price: String
        /// The record's own line this shows, when that is a helper's still
        /// without a price (`ServiceRecord.Line.needsPrice`) or one recorded
        /// at $0. It is kept as it was until a price is typed.
        var stored: ServiceRecord.Line?
    }

    /// The catalog's services, in its order.
    var services: [Service]
    var zones: [InvoiceLines.Zone]
    var selectedIDs: Set<String> = []
    /// Prices typed per service ID.
    var typedPrices: [String: String] = [:]
    var customItems: [CustomItem] = []
    /// The record's own line of a ticked service, by service ID, when a
    /// helper recorded it with an amount, or it has no price yet. Its name
    /// ("Salt (3 bags)") and amount are kept, and one with no price stays
    /// so until a price is typed: an empty field isn't the catalog's price.
    var storedLines: [String: ServiceRecord.Line] = [:]
    /// Lines already recorded for services no longer in the active catalog
    /// (switched off or deleted): kept as they were, since the sheet can't
    /// show them as services to tick.
    var keptLines: [ServiceRecord.Line] = []

    /// The invoice's lines: each selected service's whole-property figure (or
    /// the typed price), split across zones as InvoiceLines does, then the
    /// custom items with a name and a price above zero.
    var invoiceLines: [InvoiceLines.Line] { invoiceLines(under: nil) }

    /// How many lines here would be billed under `contract` and have no price
    /// yet: with any, nothing here can go on an invoice.
    func unpricedCount(under contract: Contract?) -> Int {
        Contracts.charge(of: recordLines, under: contract).filter { $0.needsPrice == true }.count
    }

    /// A ticked service's line when it can't be worked out from the catalog
    /// (`storedLines`): as it was, or at the price typed.
    private func storedLine(for service: Service) -> ServiceRecord.Line? {
        guard var line = storedLines[service.id] else { return nil }
        let typed = (typedPrices[service.id] ?? "").trimmingCharacters(in: .whitespaces)
        guard !typed.isEmpty else { return line }
        line.price = InvoiceLines.price(typed: typed, default: line.price)
        line.needsPrice = nil
        return line
    }

    /// The invoice's lines under `contract` (Contracts.charge): services a
    /// season or monthly contract covers aren't on it; under a per-visit
    /// one they're one line at its price. The rest as `invoiceLines`. None
    /// at all while one of them needs a price: an invoice made without it
    /// would leave that work unbilled for good.
    func invoiceLines(under contract: Contract?) -> [InvoiceLines.Line] {
        guard unpricedCount(under: contract) == 0 else { return [] }
        let covered = Set(contract?.serviceIDs ?? [])
        var lines: [InvoiceLines.Line] = []
        if let contract, contractCharge(under: contract) > 0 {
            lines.append(InvoiceLines.Line(serviceName: "\(contract.name): visit", zoneLabel: "", quantity: 1,
                                           unitType: "flat", unitPrice: contract.price, lineTotal: contract.price))
        }
        for service in services where selectedIDs.contains(service.id) && !covered.contains(service.id) {
            if let stored = storedLine(for: service) {
                lines.append(InvoiceLines.Line(serviceName: stored.name, zoneLabel: "", quantity: 1,
                                               unitType: "flat", unitPrice: stored.price, lineTotal: stored.price))
                continue
            }
            lines += InvoiceLines.lines(serviceName: service.name, unitType: service.unitType,
                                        pricePerUnit: service.pricePerUnit, zones: zones,
                                        typedPrice: typedPrices[service.id])
        }
        for kept in keptLines where kept.serviceID.isEmpty || !covered.contains(kept.serviceID) {
            lines.append(InvoiceLines.Line(serviceName: kept.name, zoneLabel: "", quantity: 1,
                                           unitType: "flat", unitPrice: kept.price, lineTotal: kept.price))
        }
        for custom in customLines where custom.price > 0 && (custom.serviceID.isEmpty || !covered.contains(custom.serviceID)) {
            lines.append(InvoiceLines.Line(serviceName: custom.name, zoneLabel: "", quantity: 1,
                                           unitType: "flat", unitPrice: custom.price, lineTotal: custom.price))
        }
        return lines
    }

    /// A per-visit contract's own price on the invoice `invoiceLines(under:)`
    /// makes (0 when it adds no visit line): the price the contract agreed,
    /// which the client's Default Discount doesn't come off.
    func contractCharge(under contract: Contract?) -> Double {
        guard let contract, Contracts.pricing(of: contract) == .perVisit else { return 0 }
        let covered = Set(contract.serviceIDs)
        let anyCovered = services.contains { selectedIDs.contains($0.id) && covered.contains($0.id) }
            || keptLines.contains { covered.contains($0.serviceID) }
            || customLines.contains { covered.contains($0.serviceID) }
        return anyCovered ? contract.price : 0
    }

    /// The Service Log's lines: one per service, priced at what its invoice
    /// lines add up to, then the custom items. Same total as the invoice.
    var recordLines: [ServiceRecord.Line] {
        var lines: [ServiceRecord.Line] = []
        for service in services where selectedIDs.contains(service.id) {
            if let stored = storedLine(for: service) {
                lines.append(stored)
                continue
            }
            let split = InvoiceLines.lines(serviceName: service.name, unitType: service.unitType,
                                           pricePerUnit: service.pricePerUnit, zones: zones,
                                           typedPrice: typedPrices[service.id])
            let total = InvoiceLines.roundedToCent(split.reduce(0) { $0 + $1.lineTotal })
            lines.append(ServiceRecord.Line(serviceID: service.id, name: service.name,
                                            unitType: service.unitType, price: total))
        }
        return lines + keptLines + customLines
    }

    /// The sheet for a record's `lines`: each catalog service on it selected
    /// at its recorded price, custom items as custom items, and any other
    /// service kept as it is: one no longer in the catalog, or renamed since
    /// (history keeps the name the work was done under). Reopening and
    /// saving then changes nothing.
    static func loading(_ lines: [ServiceRecord.Line], services: [Service], zones: [InvoiceLines.Zone]) -> StopRecording {
        let shown = Dictionary(services.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var recording = StopRecording(services: services, zones: zones)
        for line in lines {
            if line.needsPrice == true || line.quantity != nil, !recording.selectedIDs.contains(line.serviceID),
               let service = shown[line.serviceID], service.unitType == line.unitType,
               line.name == service.name || line.quantity != nil && line.name.hasPrefix(service.name + " (") {
                // A helper's: the catalog's own row, ticked, never one beside
                // it that is still to tick.
                recording.selectedIDs.insert(line.serviceID)
                recording.typedPrices[line.serviceID] = line.needsPrice == true ? "" : money(line.price)
                recording.storedLines[line.serviceID] = line
            } else if line.needsPrice == true {
                // An empty price field, never $0.00: nobody has priced it.
                recording.customItems.append(CustomItem(name: line.name, price: "", stored: line))
            } else if line.serviceID.isEmpty {
                recording.customItems.append(CustomItem(name: line.name, price: money(line.price),
                                                       stored: line.price == 0 ? line : nil))
            } else if let service = shown[line.serviceID], service.name == line.name,
                      service.unitType == line.unitType {
                recording.selectedIDs.insert(line.serviceID)
                recording.typedPrices[line.serviceID] = money(line.price)
            } else {
                recording.keptLines.append(line)
            }
        }
        return recording
    }

    /// The price fields typed that can't be read (InvoiceLines.isUnreadable),
    /// by name. Nothing is saved until they're fixed: an unreadable price
    /// used to record the catalog's, and a custom item was left off. None
    /// when `locked` (on an invoice): the fields can't change and aren't
    /// saved, and an older record can hold a price this wouldn't read (a
    /// negative one), which mustn't stop its photos and notes saving.
    func unreadableFields(locked: Bool = false) -> [String] {
        guard !locked else { return [] }
        return services.filter { selectedIDs.contains($0.id) && InvoiceLines.isUnreadable(typedPrices[$0.id]) }.map(\.name)
            + customItems.filter { InvoiceLines.isUnreadable($0.price) }
                .map { $0.name.trimmingCharacters(in: .whitespaces).isEmpty ? "A custom item" : $0.name }
    }

    /// An amount as a price field shows it.
    static func money(_ amount: Double) -> String { String(format: "%.2f", InvoiceLines.roundedToCent(amount)) }

    /// The custom items kept: named, with a readable price above zero. A
    /// line the record already has with no price yet, or at $0, stays as it is
    /// with the field left alone, so saving a job's page never drops it, and
    /// takes any price typed.
    private var customLines: [ServiceRecord.Line] {
        customItems.compactMap { item in
            let name = item.name.trimmingCharacters(in: .whitespaces)
            let price = InvoiceLines.price(typed: item.price, default: 0)
            guard var line = item.stored else {
                return name.isEmpty || price <= 0 ? nil
                    : ServiceRecord.Line(serviceID: "", name: name, unitType: "flat", price: price)
            }
            if !name.isEmpty { line.name = name }
            guard !item.price.trimmingCharacters(in: .whitespaces).isEmpty else { return line }
            line.price = price
            line.needsPrice = nil
            return line
        }
    }
}
