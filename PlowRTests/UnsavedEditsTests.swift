import Foundation
import SwiftData
import Testing
@testable import PlowR

/// Edits that used to disappear, or a save that said done without saving:
/// each editor's "has changes" rule (the sheet asks before discarding only
/// then), Edit Route's Cancel and Save, the stops' tie-break, and the
/// save-or-alert helper.
@MainActor
struct UnsavedEditsTests {
    let container: ModelContainer
    var context: ModelContext { container.mainContext }

    init() throws {
        container = try ModelContainer(
            for: Client.self, PlowRoute.self, RouteStop.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
        container.mainContext.autosaveEnabled = false   // see ActiveRouteStoreTests.Harness
    }

    /// A saved route with stops named `names`, in that order.
    private func route(_ names: [String]) throws -> PlowRoute {
        let route = PlowRoute(name: "Tuesday", operatorID: "op")
        context.insert(route)
        route.stops = names.enumerated().map { RouteStop(order: $0.offset, customName: $0.element) }
        try context.save()
        return route
    }

    private func names(_ route: PlowRoute) -> [String] { route.sortedStops.map(\.clientName) }

    // MARK: - Edit Route

    /// Each stop's stored `order`, by ID.
    private func storedOrders(_ route: PlowRoute) -> [UUID: Int] {
        Dictionary(uniqueKeysWithValues: (route.stops ?? []).map { ($0.id, $0.order) })
    }

    // Cancel: a drag is the sheet's alone. The view's onMove calls only
    // RouteEdit.move; it used to write `order` onto the saved stops.
    @Test func draggingInTheSheetWritesNothingToTheStops() throws {
        let route = try route(["A", "B", "C"])
        let before = storedOrders(route)
        var stops = route.sortedStops
        RouteEdit.move(&stops, from: IndexSet(integer: 2), to: 0)
        RouteEdit.move(&stops, from: IndexSet(integer: 1), to: 3)
        let sheetOrder = stops.map(\.clientName)
        #expect(sheetOrder == ["C", "B", "A"])
        let after = storedOrders(route)
        #expect(after == before)
        #expect(!context.hasChanges)
        let saved = names(route)
        #expect(saved == ["A", "B", "C"])
    }

    @Test func saveWritesTheSheetsOrder() throws {
        let route = try route(["A", "B", "C"])
        let opened = RouteEdit.Opened(route)
        var stops = route.sortedStops
        RouteEdit.move(&stops, from: IndexSet(integer: 2), to: 0)
        RouteEdit.save(route, name: "Tuesday", stops: stops, opened: opened, in: context)
        let saved = names(route)
        #expect(saved == ["C", "A", "B"])
    }

    // The sheet's snapshot is taken once, when it opens, and kept through
    // iCloud's changes (EditRouteView holds it in @State).
    @Test func aStopAddedBehindTheSheetSurvivesSaveAfterTheOthers() throws {
        let route = try route(["A", "B", "C"])
        let opened = RouteEdit.Opened(route)
        let untouched = route.sortedStops
        var stops = untouched
        RouteEdit.move(&stops, from: IndexSet(integer: 0), to: 3)   // B, C, A
        // Another device adds D while the sheet is open.
        let added = RouteStop(order: 3, customName: "D")
        route.stops?.append(added)
        try context.save()
        // The kept snapshot still matches the list the sheet opened with.
        #expect(!RouteEdit.hasChanges(name: "Tuesday", stops: untouched, opened: opened))

        RouteEdit.save(route, name: "Tuesday", stops: stops, opened: opened, in: context)
        try context.save()
        let saved = names(route)
        #expect(saved == ["B", "C", "A", "D"])
        #expect(!added.isDeleted)
    }

    // Why the snapshot must not be retaken: taken after D arrived, D looks
    // like a stop the user removed in the sheet, and Save deletes it.
    @Test func aSnapshotRetakenAfterAnAddWouldDeleteTheStop() throws {
        let route = try route(["A", "B"])
        let stops = route.sortedStops
        route.stops?.append(RouteStop(order: 2, customName: "D"))
        try context.save()
        let retaken = RouteEdit.Opened(route)
        RouteEdit.save(route, name: "Tuesday", stops: stops, opened: retaken, in: context)
        try context.save()
        let saved = names(route)
        #expect(saved == ["A", "B"])
    }

    @Test func onlyTheStopsRemovedInTheSheetAreDeleted() throws {
        let route = try route(["A", "B", "C"])
        let opened = RouteEdit.Opened(route)
        var stops = route.sortedStops
        let removed = stops.remove(at: 1)                           // the user removes B
        route.stops?.append(RouteStop(order: 3, customName: "D"))  // another device adds D
        try context.save()

        RouteEdit.save(route, name: "Tuesday", stops: stops, opened: opened, in: context)
        try context.save()
        let saved = names(route)
        #expect(saved == ["A", "C", "D"])
        let removedID = removed.id
        let left = try context.fetch(FetchDescriptor<RouteStop>(predicate: #Predicate { $0.id == removedID }))
        #expect(left.isEmpty)
    }

    @Test func aStopDeletedBehindTheSheetIsSkipped() throws {
        let route = try route(["A", "B", "C"])
        let opened = RouteEdit.Opened(route)
        let stops = route.sortedStops
        // Another device deletes B while the sheet still lists it.
        if let b = stops.first(where: { $0.clientName == "B" }) { context.delete(b) }
        try context.save()

        RouteEdit.save(route, name: "Tuesday", stops: stops, opened: opened, in: context)
        try context.save()
        let saved = names(route)
        #expect(saved == ["A", "C"])
        let orders = route.sortedStops.map(\.order)
        #expect(orders == [0, 1])
        let all = try context.fetch(FetchDescriptor<RouteStop>()).map(\.clientName).sorted()
        #expect(all == ["A", "C"])
    }

    // A stop the sheet lists that has been deleted (pending, not yet saved)
    // is never inserted again, even when the snapshot doesn't name it.
    @Test func aDeletedStopInTheSheetIsNeverPutBack() throws {
        let route = try route(["A"])
        let opened = RouteEdit.Opened(route)
        let other = RouteStop(order: 1, customName: "B")
        route.stops?.append(other)
        try context.save()
        let stops = route.sortedStops                     // A, B: B isn't in the snapshot
        context.delete(other)
        let otherID = other.id

        RouteEdit.save(route, name: "Tuesday", stops: stops, opened: opened, in: context)
        let kept = (route.stops ?? []).map(\.id)
        #expect(!kept.contains(otherID))
    }

    @Test func aStopAddedInTheSheetIsInserted() throws {
        let route = try route(["A"])
        let opened = RouteEdit.Opened(route)
        let stops = route.sortedStops + [RouteStop(order: 1, customName: "New")]
        RouteEdit.save(route, name: "Renamed", stops: stops, opened: opened, in: context)
        try context.save()
        let saved = names(route)
        #expect(saved == ["A", "New"])
        #expect(route.name == "Renamed")
    }

    @Test func routeHasChangesOnlyWhenNameOrStopsDiffer() throws {
        let route = try route(["A", "B"])
        let stops = route.sortedStops
        let order = stops.map(\.id)
        #expect(!RouteEdit.hasChanges(name: "Tuesday", stops: stops, openedName: "Tuesday", openedOrder: order))
        #expect(RouteEdit.hasChanges(name: "Wednesday", stops: stops, openedName: "Tuesday", openedOrder: order))
        let reversed = Array(stops.reversed())
        #expect(RouteEdit.hasChanges(name: "Tuesday", stops: reversed, openedName: "Tuesday", openedOrder: order))
        let fewer = Array(stops.dropLast())
        #expect(RouteEdit.hasChanges(name: "Tuesday", stops: fewer, openedName: "Tuesday", openedOrder: order))
        // New Route: untouched is no name and no stops.
        #expect(!RouteEdit.hasChanges(name: "", stops: [], openedName: "", openedOrder: []))
        #expect(RouteEdit.hasChanges(name: "N", stops: [], openedName: "", openedOrder: []))
    }

    // MARK: - Stops with the same order

    @Test func stopsWithTheSameOrderSortByID() throws {
        let route = PlowRoute(name: "Tuesday", operatorID: "op")
        context.insert(route)
        let one = RouteStop(order: 0, customName: "One")
        let two = RouteStop(order: 0, customName: "Two")
        let later = RouteStop(order: 1, customName: "Later")
        route.stops = [later, two, one]
        let expected = [one, two].sorted { $0.id.uuidString < $1.id.uuidString }.map(\.id) + [later.id]
        let first = route.sortedStops.map(\.id)
        #expect(first == expected)
        route.stops = [one, later, two]
        let second = route.sortedStops.map(\.id)
        #expect(second == expected)
    }

    // MARK: - Editors' "has changes"

    @Test func contractDraftHasChangesOnlyWhenEdited() throws {
        let client = Client(name: "Pat", phone: "", address: "1 Elm", operatorID: "op")
        let opened = Contracts.Draft(for: client)
        var draft = opened
        #expect(draft == opened)
        draft.notes = "Gate code 12"
        #expect(draft != opened)
    }

    @Test func propertyDraftHasChangesOnlyWhenEdited() {
        let opened = PropertyEditing.Draft()
        var draft = opened
        #expect(draft == opened)
        draft.label = "Rental on Elm"
        #expect(draft != opened)
        draft.label = ""
        #expect(draft == opened)
    }

    private func proposal(selections: Set<String> = [], amounts: [String: String] = [:],
                          lineNotes: [String: String] = [:], validUntilEnabled: Bool = false,
                          validUntil: Date = Date(timeIntervalSince1970: 0)) -> ProposalFields {
        ProposalFields(selections: selections, amounts: amounts, lineNotes: lineNotes, customLines: [],
                       notes: "", discount: "", taxRate: "6", disclaimer: "", validUntilEnabled: validUntilEnabled,
                       validUntil: validUntil, invoiceDueDate: Date(timeIntervalSince1970: 0), grouped: false)
    }

    @Test func proposalHasChangesOnlyForWhatWouldBeSaved() {
        let opened = proposal()
        let picked = proposal(selections: ["s|-1"], amounts: ["s|-1": "40.00"])
        #expect(picked != opened)
        // Ticked and unticked again: the typed price stays on screen, but isn't a change.
        let untickedAgain = proposal(amounts: ["s|-1": "40.00"], lineNotes: ["s|-1": "note"])
        #expect(untickedAgain == opened)
        // A validity date that's off isn't a change, whatever it says.
        let dateOff = proposal(validUntil: Date(timeIntervalSince1970: 86_400))
        #expect(dateOff == opened)
        let dateOn = proposal(validUntilEnabled: true)
        #expect(dateOn != opened)
    }

    private func visit(client: String? = "c", notes: String = "", isRecurring: Bool = false,
                       recurrenceType: RecurrenceType = .weekly, isAfterHours: Bool = false,
                       multiplier: Double = 1.5) -> VisitFields {
        VisitFields(clientID: client, placeID: "", date: Date(timeIntervalSince1970: 0), minutes: 30, notes: notes,
                    isAfterHours: isAfterHours, afterHoursMultiplier: multiplier, reasonPreset: "", customReason: "",
                    serviceIDs: [], isRecurring: isRecurring, recurrenceType: recurrenceType,
                    recurrenceInterval: 1, hasEndDate: false, recurrenceEndDate: Date(timeIntervalSince1970: 0),
                    recurrenceWeekdays: [])
    }

    @Test func visitHasChangesOnlyForWhatWouldBeSaved() {
        let opened = visit()
        #expect(visit() == opened)
        #expect(visit(client: "other") != opened)
        #expect(visit(notes: "Side door") != opened)
        #expect(visit(isRecurring: true) != opened)
        // How it would repeat, or the after-hours rate, with those off: not saved, not a change.
        #expect(visit(recurrenceType: .daily) == opened)
        #expect(visit(multiplier: 2) == opened)
        #expect(visit(isAfterHours: true) != opened)
    }

    @Test func businessProfileHasChangesAndSaysWhyItCantSave() {
        let opened = BusinessProfileFields(companyName: "Acme", defaultTaxRate: "6")
        var fields = opened
        #expect(fields == opened)
        #expect(fields.canSave)
        #expect(fields.cantSaveMessage == nil)
        #expect(!fields.needsNameNote(comparedWith: opened))

        fields.companyName = ""
        fields.phone = "555"
        #expect(fields != opened)
        #expect(!fields.canSave)
        #expect(fields.cantSaveMessage?.contains("business name") == true)
        #expect(fields.needsNameNote(comparedWith: opened))

        // A new profile, untouched: no name, but nothing to say yet.
        let blank = BusinessProfileFields()
        #expect(!blank.needsNameNote(comparedWith: blank))

        var badRate = opened
        badRate.defaultTaxRate = "abc"
        #expect(!badRate.canSave)
        #expect(badRate.cantSaveMessage?.contains("tax rate") == true)
    }

    // MARK: - Save or alert

    private struct DiskFull: LocalizedError {
        var errorDescription: String? { "The disk is full." }
    }

    @Test func aFailingSaveIsReportedAndTakenBack() {
        var undone = false
        let failure = SaveOrAlert.attempt(line: "Not saved.", save: { throw DiskFull() }, undo: { undone = true })
        #expect(failure?.message == "Not saved. The disk is full.")
        #expect(undone)
    }

    @Test func aSaveThatWorksReportsNothing() {
        var undone = false
        let failure = SaveOrAlert.attempt(line: "Not saved.", save: {}, undo: { undone = true })
        #expect(failure == nil)
        #expect(!undone)
    }

    @Test func photoNoticeCountsPhotos() {
        #expect(PhotoNotice.message(notAdded: 1) == "1 photo couldn't be added")
        #expect(PhotoNotice.message(notAdded: 3) == "3 photos couldn't be added")
    }

    // MARK: - A failed save at a route stop

    typealias Harness = ActiveRouteStoreTests.Harness

    private func item(_ h: Harness, _ name: String, price: Double) -> ServiceItem {
        let item = ServiceItem(name: name, category: "snow", unitType: "flat", pricePerUnit: price, operatorID: "op",
                               sortOrder: 0)
        h.context.insert(item)
        return item
    }

    private func screen(_ items: [ServiceItem]) -> StopRecording {
        StopRecording(services: items.map { .init(id: $0.id.uuidString, name: $0.name, unitType: $0.unitType,
                                                  pricePerUnit: $0.pricePerUnit) },
                      zones: [], selectedIDs: Set(items.map(\.id.uuidString)), typedPrices: [:])
    }

    /// One Save as the sheet does it, with an invoice and a photo, then taken back.
    private func failedAttempt(_ h: Harness, _ stop: RouteStop, run: UUID, items: [ServiceItem], notes: String) {
        let recording = screen(items)
        var attempt = StopRecordingAttempt(stop, of: h.client, run: run, startedAt: h.clock, in: h.context)
        let record = ServiceLog.saveRecording(recording, notes: notes, for: stop, of: h.client, run: run,
                                              operatorID: "op", startedAt: h.clock, in: h.context)
        attempt.record = record
        let photo = StopPhoto(operatorID: "op", clientID: h.client.id.uuidString, routeID: "", isBefore: true,
                              imageData: Data())
        h.context.insert(photo)
        attempt.photos = [photo]
        if ServiceLog.invoice(of: record, in: h.context) == nil {
            attempt.invoice = ServiceLog.invoice(record, recording: recording, under: nil, client: h.client,
                                                 operatorID: "op", notes: notes, now: h.clock, in: h.context)
        }
        attempt.undo(in: h.context)
    }

    @Test func aFailedFirstSaveLeavesNothingPending() throws {
        let h = try Harness(stopCount: 1)
        let clear = item(h, "Clear", price: 40)
        let stop = try #require(h.route.sortedStops.first)
        failedAttempt(h, stop, run: UUID(), items: [clear], notes: "Icy")
        try h.context.save()

        let records = try h.context.fetch(FetchDescriptor<ServiceRecord>())
        let invoices = try h.context.fetch(FetchDescriptor<Proposal>())
        let photos = try h.context.fetch(FetchDescriptor<StopPhoto>())
        #expect(records.isEmpty)
        #expect(invoices.isEmpty)
        #expect(photos.isEmpty)
        #expect(stop.completedServiceIDs.isEmpty)
        #expect(stop.completedNotes.isEmpty)
    }

    @Test func aFailedSaveAgainPutsTheRecordBack() throws {
        let h = try Harness(stopCount: 1)
        let clear = item(h, "Clear", price: 40)
        let salt = item(h, "Salt", price: 10)
        let stop = try #require(h.route.sortedStops.first)
        let run = UUID()
        let record = ServiceLog.saveRecording(screen([clear]), notes: "First", for: stop, of: h.client, run: run,
                                              operatorID: "op", startedAt: h.clock, in: h.context)
        try h.context.save()
        let before = ServiceRecord.Fields(of: record)

        failedAttempt(h, stop, run: run, items: [salt], notes: "Second")
        try h.context.save()

        let records = try h.context.fetch(FetchDescriptor<ServiceRecord>())
        let invoices = try h.context.fetch(FetchDescriptor<Proposal>())
        #expect(records.count == 1)
        #expect(ServiceRecord.Fields(of: record) == before)
        #expect(record.lines.map(\.name) == ["Clear"])
        #expect(invoices.isEmpty)
        #expect(stop.completedServiceIDs == [clear.id.uuidString])
        #expect(stop.completedNotes == "First")
    }
}
