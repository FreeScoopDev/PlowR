import Foundation
import SwiftData
import Testing
@testable import PlowR

/// What a helper's job is charged at: the business's own prices, worked out
/// here when the report comes in, through to an invoice's total. A service
/// the catalog can't price keeps the job off every bill until the owner has.
@MainActor
struct CrewImportPricingTests {
    private typealias Crew = CrewImporterTests.Crew
    private typealias Zone = InvoiceLines.Zone

    private func item(_ name: String, _ unitType: String, _ price: Double, unit: String = "") -> ServiceItem {
        let item = ServiceItem(name: name, category: "custom", unitType: unitType, pricePerUnit: price, operatorID: "op")
        item.unitLabel = unit
        return item
    }

    /// "name|price", or "name|?" for a line that needs one.
    private func lines(_ item: ServiceItem?, _ amount: String = "", zones: [Zone] = [], named: String = "",
                       region: String = "en_US") -> [String] {
        var report = CrewRecordTests.report
        report.completedServiceIDs = [item?.id.uuidString ?? "gone"]
        report.quantities = [amount]
        report.serviceNames = [named]
        report.customItemNames = []
        return CrewImportRules.lines(of: report, catalog: item.map { [$0] } ?? [], zones: zones, locale: Locale(identifier: region))
            .map { $0.needsPrice == true ? "\($0.name)|?\($0.price == 0 ? "" : "!")" : "\($0.name)|\($0.price)" }
    }

    // MARK: Each kind of service

    @Test func eachServiceHasItsLineAndPrice() {
        let zones = [Zone(label: "Front", areaSquareFeet: 1_000), Zone(label: "Back", areaSquareFeet: 555)]
        #expect(lines(item("Mowing", "flat", 45.5)) == ["Mowing|45.5"])
        #expect(lines(item("Mowing", "flat", 45.5), zones: zones) == ["Mowing|45.5"])
        #expect(lines(item("Feeding", "perSqFt", 0.031), zones: zones) == ["Feeding|48.21"])   // 48.205
        #expect(lines(item("Feeding", "perSqFt", 0.031)) == ["Feeding|?"])
        #expect(lines(item("Feeding", "perSqFt", 0)) == ["Feeding|?"])
        let salt = item("Salt", "perUnit", 12.35, unit: "bags")
        #expect(lines(salt, "3") == ["Salt (3 bags)|37.05"])
        #expect(lines(salt, " 0.5 ") == ["Salt (0.5 bags)|6.18"])   // 6.175
        let off = item("Edging", "flat", 30)
        off.isActive = false
        #expect(lines(off) == ["Edging|30.0"])
        #expect(lines(nil, named: "Hauling") == ["Hauling|?"])
        #expect(lines(nil) == ["A service no longer on your list|?"])
        #expect(lines(nil, "3", named: "Salt") == ["Salt (3)|?"])
        var typed = CrewRecordTests.report
        (typed.completedServiceIDs, typed.customItemNames) = ([], ["Raked leaves"])
        #expect(CrewImportRules.lines(of: typed, catalog: [salt], zones: zones)
                == [ServiceRecord.Line(serviceID: "", name: "Raked leaves", unitType: "flat", price: 0, needsPrice: true)])
        // Charged once, however many were entered: it isn't priced by the unit.
        #expect(lines(item("Mowing", "flat", 40), "2") == ["Mowing (2)|40.0"])
    }

    /// What isn't a number above zero is kept as typed, and needs a price.
    @Test func anAmountThatCantBeReadNeedsAPrice() {
        let salt = item("Salt", "perUnit", 10, unit: "bags")
        #expect(lines(salt) == ["Salt|?"])
        #expect(lines(salt, "a few bags") == ["Salt (a few bags)|?"])
        #expect(lines(salt, "0") == ["Salt (0 bags)|?"])
        #expect(lines(salt, "-2") == ["Salt (-2 bags)|?"])
        #expect(lines(salt, "nan") == ["Salt (nan)|?"])
        // Read in the owner's region.
        #expect(lines(salt, "1,5") == ["Salt (1,5)|?"])
        #expect(lines(salt, "1,5", region: "de_DE") == ["Salt (1,5 bags)|15.0"])
        // Never $0.00 for work that has a price.
        #expect(lines(salt, "0.0001") == ["Salt (0.0001 bags)|?"])
        #expect(lines(salt, "9e12") == ["Salt (9e12 bags)|?"])
        #expect(lines(item("Check", "perUnit", 0), "2") == ["Check (2 units)|0.0"])   // free, as the business set it
    }

    /// The area is that of the place the work was at. A property, or one since
    /// removed, has none, and never the main address's.
    @Test(arguments: ["main", "rental", "removed"])
    func anAreaIsThePlacesOwn(_ place: String) async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let context = crew.harness.context
        let zone = PropertyZone(label: "Front")
        zone.areaSquareFeet = 2_000
        context.insert(zone)
        zone.client = crew.pat
        let rental = Property(label: "Rental", address: "2 Rental Road", operatorID: "op")
        context.insert(rental)
        rental.client = crew.pat
        crew.mowing.unitType = "perSqFt"
        crew.mowing.pricePerUnit = 0.02
        try context.save()
        await crew.arrive([crew.report {
            $0.propertyID = ["main": "", "rental": rental.id.uuidString][place] ?? "removed"
        }])
        let line = try #require(try crew.job().lines.first)
        #expect(line.price == (place == "main" ? 40 : 0) && line.needsPrice == (place == "main" ? nil : true))
        #expect(try ServiceLog.billingStatus(of: crew.job(), in: crew.fresh()) == (place == "main" ? .notBilled : .needsPrice))
    }

    /// What the helper's phone knew never sets a price: the catalog now does.
    @Test func thePriceIsTodays() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        crew.mowing.pricePerUnit = 55
        try crew.harness.context.save()
        await crew.arrive([crew.report()])
        let job = try crew.job()
        #expect(job.lines == [ServiceRecord.Line(serviceID: crew.mowing.id.uuidString, name: "Mowing", unitType: "flat", price: 55)])
        #expect(job.isBillable && WorkBilling.unbilledWork(in: nil, operatorID: "op", in: crew.fresh()).map(\.total) == [55])
    }

    // MARK: Until it has a price

    /// Not billed, not in any total, said, and listed apart. Not a client's
    /// who is comped, whose work is never billed.
    @Test(arguments: [false, true])
    func aJobThatNeedsAPriceIsntBilled(_ isComped: Bool) async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        crew.pat.isComped = isComped
        try crew.harness.context.save()
        await crew.arrive([crew.report { $0.customItemNames = ["Raked", "Hauled"] }])
        let context = crew.fresh()
        let job = try #require(try context.fetch(FetchDescriptor<ServiceRecord>()).first)
        #expect(job.isBillable == !isComped)
        #expect(ServiceLog.billingStatus(of: job, in: context) == (isComped ? .noCharge : .needsPrice))
        #expect(WorkBilling.unbilledWork(in: nil, operatorID: "op", in: context).isEmpty)
        #expect(WorkBilling.summary(operatorID: "op", in: context) == WorkBilling.Summary())
        #expect(WorkBilling.jobsNeedingServices(in: nil, operatorID: "op", in: context).isEmpty)
        let waiting = WorkBilling.jobsAwaitingAPrice(in: nil, operatorID: "op", in: context)
        #expect(waiting.map(\.id) == (isComped ? [] : [job.id]))
        #expect(WorkBilling.jobsAwaitingAPrice(in: nil, operatorID: "op", clientID: "someone", in: context).isEmpty)
        #expect(WorkBilling.jobsAwaitingAPrice(in: crew.start - 500 ..< crew.start, operatorID: "op", in: context).isEmpty)
        // One listed as billable before is asked again when the invoice is made.
        let work = WorkBilling.ClientWork(client: try crew.client(), records: [job])
        #expect(WorkBilling.invoice(work, operatorID: "op", in: context) == nil && job.invoiceID.isEmpty)
        #expect(CSVExport.serviceHistory([job], operatorID: "op", in: context).contains(isComped ? "No Charge" : "Needs a price"))
        #expect(WorkLog.status(of: job, invoiceIDs: [], contracts: []) == (isComped ? .noCharge : .needsPrice))
    }

    /// Pricing every line is all it takes. Until then Bill for This Work stays
    /// as the owner has it, on or off.
    @Test func pricingEveryLineMakesItBillable() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        await crew.arrive([crew.report { $0.customItemNames = ["Raked", "Hauled"] }])
        let context = crew.fresh()
        let job = try #require(try context.fetch(FetchDescriptor<ServiceRecord>()).first)
        let services = ServiceLog.activeServices([crew.mowing], operatorID: "op")
        func save(_ page: StopRecording, billable: Bool = true) {
            ServiceLog.update(job, lines: page.recordLines, notes: "", performedAt: job.performedAt, minutes: 10,
                              isBillable: billable, in: context)
        }
        var page = StopRecording.loading(job.lines, services: services, zones: [])
        #expect(page.unpricedCount(under: nil) == 2 && page.invoiceLines.isEmpty)
        page.customItems[0].price = "80"
        save(page)
        #expect(job.isBillable && ServiceLog.billingStatus(of: job, in: context) == .needsPrice)
        #expect(page.unpricedCount(under: nil) == 1 && page.invoiceLines.isEmpty)
        // $0 typed is a price.
        page.customItems[1].price = "0"
        save(page, billable: false)
        #expect(ServiceLog.billingStatus(of: job, in: context) == .noCharge)
        save(page)
        #expect(ServiceLog.billingStatus(of: job, in: context) == .notBilled)
        #expect(job.lines.map(\.price) == [40, 80, 0] && job.lines.allSatisfy { $0.needsPrice == nil })
        #expect(WorkBilling.unbilledWork(in: nil, operatorID: "op", in: context).map(\.total) == [120])
        #expect(page.invoiceLines.map(\.lineTotal) == [40, 80])
    }

    /// A visit's Record Services can't invoice the priced part and leave the
    /// rest behind.
    @Test func noInvoiceLeavesAnUnpricedServiceBehind() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        let due = try crew.visit()
        await crew.arrive([crew.report { $0.customItemNames = ["Raked"] }])
        let context = crew.fresh()
        let job = try #require(try context.fetch(FetchDescriptor<ServiceRecord>()).first)
        let visit = try #require(try context.fetch(FetchDescriptor<ScheduledVisit>()).first { $0.id == due.id })
        let client = try #require(try context.fetch(FetchDescriptor<Client>()).first { $0.name == "Pat Doe" })
        let facts = VisitActions.facts(for: visit, client: client, canEdit: true, in: context)
        #expect(!VisitActions(facts).actions.contains(.invoiceWork))
        #expect(VisitActions(facts).reasons == ["1 service needs a price before this job can be billed."])
        #expect(ServiceLog.needsPriceText(2) == "2 services need a price before this job can be billed.")

        var page = StopRecording.loading(job.lines, services: ServiceLog.activeServices([crew.mowing], operatorID: "op"), zones: [])
        let unpriced = StopRecordingSave.saveVisit(page, notes: "", photos: [], invoice: .draft, contract: nil, for: visit,
                                                   of: client, operatorID: "op", in: context)
        #expect(unpriced.invoice == nil && unpriced.nothingToBill && job.invoiceID.isEmpty && job.lines.count == 2)
        page.customItems[0].price = "15"
        let priced = StopRecordingSave.saveVisit(page, notes: "", photos: [], invoice: .draft, contract: nil, for: visit,
                                                 of: client, operatorID: "op", in: context)
        #expect(priced.invoice?.total == 55)
    }

    /// Held for the owner to look at: said so, not "no charge".
    @Test func aHeldJobSaysWhy() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        _ = try crew.visit()
        await crew.arrive([crew.report()], changedBy: "_dana")
        let context = crew.fresh()
        let job = try #require(try context.fetch(FetchDescriptor<ServiceRecord>()).first)
        #expect(job.isOnHold && ServiceLog.billingStatus(of: job, in: context) == .onHold)
        #expect(WorkBilling.unbilledWork(in: nil, operatorID: "op", in: context).isEmpty)
        #expect(CSVExport.serviceHistory([job], operatorID: "op", in: context).contains("On hold"))
        let visit = try #require(try context.fetch(FetchDescriptor<ScheduledVisit>()).first)
        #expect(VisitActions(VisitActions.facts(for: visit, client: try crew.client(), canEdit: true, in: context)).reasons
                == ["This job was recorded by Mike and changed from someone else's phone. Check it before you bill it."])
        // The owner turned Bill for This Work on: they have looked.
        ServiceLog.update(job, lines: job.lines, notes: "", performedAt: job.performedAt, minutes: 10, isBillable: true, in: context)
        #expect(ServiceLog.billingStatus(of: job, in: context) == .notBilled)
    }

    /// The stand-in for a name nobody knows reads as part of the sentence. A
    /// real name stays as written.
    @Test func aHeldJobNamesWhoRecordedIt() async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        await crew.arrive([crew.report()], changedBy: "_dana")
        let context = crew.fresh()
        let job = try #require(try context.fetch(FetchDescriptor<ServiceRecord>()).first)
        var unnamed = CrewRecordTests.report
        unnamed.memberName = ""
        let standIn = CrewImportRules.performer(of: unnamed, origin: CrewRecordOrigin(createdBy: "_mike"), names: [:]).name
        for (name, said) in [(standIn, "a helper"), ("Al Moss", "Al Moss"), ("", "you")] {
            job.performedByName = name
            #expect(job.holdText == "This job was recorded by \(said) and changed from someone else's phone. Check it before you bill it.")
        }
    }

    // MARK: The job's page

    /// A helper's service is the catalog's own row, ticked, with its amount:
    /// never a second row beside one still to tick. Saved as it opened,
    /// nothing changes.
    @Test func aHelpersServiceIsTheCatalogsRow() {
        let mowing = item("Mowing", "flat", 40), salt = item("Salt", "perUnit", 12, unit: "bags")
        let sand = item("Sand", "perUnit", 9, unit: "bags"), feeding = item("Feeding", "perSqFt", 0.02)
        let catalog = [mowing, salt, sand, feeding]
        var report = CrewRecordTests.report
        report.completedServiceIDs = catalog.map(\.id.uuidString) + ["gone"]
        (report.quantities, report.serviceNames, report.customItemNames) = (["", "3", "a few", "", ""], ["", "", "", "", "Hauling"], ["Raked"])
        let made = CrewImportRules.lines(of: report, catalog: catalog, zones: [])
        #expect(made.map(\.needsPrice) == [nil, nil, true, true, true, true])

        let services = catalog.map { StopRecording.Service(id: $0.id.uuidString, name: $0.name, unitType: $0.unitType, pricePerUnit: $0.pricePerUnit) }
        var page = StopRecording.loading(made, services: services, zones: [])
        #expect(page.selectedIDs == Set(catalog.map(\.id.uuidString)))
        #expect(page.customItems.map(\.name) == ["Hauling", "Raked"] && page.keptLines.isEmpty)
        // An empty field, never a price nobody set.
        #expect(catalog.map { page.typedPrices[$0.id.uuidString] } == ["40.00", "36.00", "", ""])
        #expect(page.recordLines == made && page.unreadableFields().isEmpty && page.unpricedCount(under: nil) == 4)

        page.typedPrices[sand.id.uuidString] = "20"
        page.typedPrices[feeding.id.uuidString] = "18"
        page.customItems[0].price = "5"
        page.customItems[1].price = "6"
        #expect(page.recordLines.map(\.name) == ["Mowing", "Salt (3 bags)", "Sand (a few)", "Feeding", "Hauling", "Raked"])
        #expect(page.recordLines.map(\.price) == [40, 36, 20, 18, 5, 6] && page.recordLines[2].quantity == "a few")
        #expect(page.invoiceLines.map(\.serviceName) == page.recordLines.map(\.name))
        #expect(page.invoiceLines.map(\.lineTotal) == [40, 36, 20, 18, 5, 6])
        let again = StopRecording.loading(page.recordLines, services: services, zones: [])
        #expect(again.recordLines.map(\.price) == [40, 36, 20, 18, 5, 6] && again.recordLines[1].name == "Salt (3 bags)")
        // An emptied field is the price it had, not one bag's.
        page.typedPrices[salt.id.uuidString] = ""
        #expect(page.recordLines[1].price == 36)
        // Unticked is taken off, as any service is.
        page.selectedIDs.remove(sand.id.uuidString)
        #expect(page.recordLines.count == 5)
    }

    /// A custom item once priced, then changed to $0, goes as the business's
    /// own do. One saved at $0 from the start stays.
    @Test func aPricedItemChangedToNothingGoesAsTheBusinesssOwn() {
        let helpers = ServiceRecord.Line(serviceID: "", name: "Raked", unitType: "flat", price: 0, needsPrice: true)
        var page = StopRecording.loading([helpers], services: [], zones: [])
        page.customItems[0].price = "80"
        let own = StopRecording.CustomItem(name: "Raked", price: "80")
        #expect(page.recordLines == StopRecording(services: [], zones: [], customItems: [own]).recordLines)
        var priced = StopRecording.loading(page.recordLines, services: [], zones: [])
        priced.customItems[0].price = "0"
        #expect(priced.recordLines.isEmpty)
        page.customItems[0].price = "0"
        #expect(page.recordLines.map(\.price) == [0] && page.recordLines[0].needsPrice == nil)
    }

    // MARK: Contracts, discount, and tax

    private func contract(_ pricing: String, _ crew: Crew) throws {
        let contract = Contract(name: "Season", startDate: crew.start - 86_400, endDate: crew.start + 86_400, operatorID: "op")
        contract.clientID = crew.pat.id.uuidString
        contract.placeIDs = [crew.pat.id.uuidString]
        contract.pricingRaw = pricing
        contract.price = 75
        contract.serviceIDs = [crew.mowing.id.uuidString]
        contract.signedAt = crew.start - 86_400
        crew.harness.context.insert(contract)
        try crew.harness.context.save()
    }

    /// The covered service needs no price of its own. One outside it does.
    @Test(arguments: ["season", "monthly", "perVisit"])
    func aContractCoversTheJob(_ pricing: String) async throws {
        let crew = try await Crew()
        defer { crew.finish() }
        try contract(pricing, crew)
        crew.mowing.unitType = "perSqFt"   // and nothing measured: it has no price
        let edging = crew.harness.service("Edging")
        edging.pricePerUnit = 20
        try crew.harness.context.save()
        await crew.arrive([crew.report(),
                           crew.report(after: 20) { $0.completedServiceIDs.append(edging.id.uuidString); $0.quantities = [] },
                           crew.report(after: 40) { $0.customItemNames = ["Raked"] }])
        let context = crew.fresh(), jobs = try crew.jobs()
        try #require(jobs.count == 3)
        let once = pricing == "perVisit"
        #expect(jobs.map { ServiceLog.billingStatus(of: $0, in: context) } == [once ? .notBilled : .covered, .notBilled, .needsPrice])
        let work = WorkBilling.unbilledWork(in: nil, operatorID: "op", in: context)
        // $75 a visit, and the edging beside it; the job with no price for
        // the raking is in neither total.
        #expect(work.map(\.total) == [once ? 170 : 20] && work.first?.records.count == (once ? 2 : 1))
    }

    /// On the job's page too: a covered service with no price holds nothing
    /// up, and the visit is billed at the contract's. One outside it does.
    @Test func aCoveredServiceNeedsNoPriceOnThePage() {
        let feeding = item("Feeding", "perSqFt", 0.02)   // and nothing measured
        let contract = Contract(name: "Season", startDate: .now, endDate: .now + 86_400, operatorID: "op")
        contract.pricingRaw = "perVisit"
        contract.price = 75
        contract.serviceIDs = [feeding.id.uuidString]
        let covered = ServiceRecord.Line(serviceID: feeding.id.uuidString, name: "Feeding", unitType: "perSqFt", price: 0, needsPrice: true)
        let extra = ServiceRecord.Line(serviceID: "", name: "Raked", unitType: "flat", price: 0, needsPrice: true)
        let services = ServiceLog.activeServices([feeding], operatorID: "op")

        let page = StopRecording.loading([covered], services: services, zones: [])
        #expect(page.recordLines == [covered] && page.unpricedCount(under: nil) == 1)
        #expect(page.unpricedCount(under: contract) == 0)
        #expect(page.invoiceLines(under: contract).map(\.lineTotal) == [75])

        let withExtra = StopRecording.loading([covered, extra], services: services, zones: [])
        #expect(withExtra.unpricedCount(under: contract) == 1)
        #expect(withExtra.invoiceLines(under: contract).isEmpty)
    }

    /// The same work, once by a helper and once by the business: the same
    /// invoice, to the cent, with the client's discount and the business's tax.
    @Test(arguments: [false, true])
    func anInvoiceIsAsForTheBusinesssOwnJob(_ taxExempt: Bool) async throws {
        func total(byHelper: Bool) async throws -> [Double] {
            let crew = try await Crew()
            defer { crew.finish() }
            let context = crew.harness.context
            try contract("perVisit", crew)
            let salt = crew.harness.service("Salt")
            salt.pricePerUnit = 24.7
            try #require(try context.fetch(FetchDescriptor<BusinessProfile>()).first).defaultTaxRate = 6.25
            crew.pat.taxExempt = taxExempt
            crew.pat.defaultDiscountPercent = 10
            try context.save()
            let ids = [crew.mowing.id.uuidString, salt.id.uuidString]
            if byHelper {
                await crew.arrive([crew.report { $0.completedServiceIDs = ids; $0.quantities = ["", ""] }])
            } else {
                let stop = try #require(crew.route?.stops?.first { $0.clientID == crew.pat.id })
                stop.completedServiceIDs = ids
                ServiceLog.recordStop(stop, of: crew.pat, run: UUID(), operatorID: "op", startedAt: crew.start,
                                      finishedAt: crew.start + 600, minutes: 10, in: context)
                try context.save()
            }
            let after = crew.fresh()
            let made = WorkBilling.invoiceAll(WorkBilling.unbilledWork(in: nil, operatorID: "op", in: after), operatorID: "op", in: after)
            let invoice = try #require(made.invoices.first)
            #expect(made.invoices.count == 1)
            return [invoice.subtotal, invoice.discountAmount, invoice.taxRate, invoice.total]
        }
        let helpers = try await total(byHelper: true), own = try await total(byHelper: false)
        #expect(helpers == own)
        // $75 a visit plus $24.70, 10% off the $24.70 alone.
        #expect(helpers.prefix(3) == [99.7, 2.47, taxExempt ? 0 : 6.25])
        #expect(abs(helpers[3] - (taxExempt ? 97.23 : 103.31)) < 0.001)
    }
}
