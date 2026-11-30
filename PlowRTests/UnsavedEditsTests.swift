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

    @Test func draggingInTheSheetLeavesTheSavedOrderAlone() throws {
        let route = try route(["A", "B", "C"])
        var stops = route.sortedStops
        RouteEdit.move(&stops, from: IndexSet(integer: 2), to: 0)
        let sheetOrder = stops.map(\.clientName)
        #expect(sheetOrder == ["C", "A", "B"])
        // Cancel: nothing written, so the route keeps its order.
        let saved = names(route)
        #expect(saved == ["A", "B", "C"])
    }

    @Test func saveWritesTheSheetsOrder() throws {
        let route = try route(["A", "B", "C"])
        let opened = Set(route.sortedStops.map(\.id))
        var stops = route.sortedStops
        RouteEdit.move(&stops, from: IndexSet(integer: 2), to: 0)
        RouteEdit.save(route, name: "Tuesday", stops: stops, openedWith: opened, in: context)
        let saved = names(route)
        #expect(saved == ["C", "A", "B"])
    }

    @Test func aStopAddedBehindTheSheetSurvivesSaveAfterTheOthers() throws {
        let route = try route(["A", "B", "C"])
        let opened = Set(route.sortedStops.map(\.id))
        var stops = route.sortedStops
        RouteEdit.move(&stops, from: IndexSet(integer: 0), to: 3)   // B, C, A
        // Another device adds D while the sheet is open.
        let added = RouteStop(order: 3, customName: "D")
        route.stops?.append(added)
        try context.save()

        RouteEdit.save(route, name: "Tuesday", stops: stops, openedWith: opened, in: context)
        try context.save()
        let saved = names(route)
        #expect(saved == ["B", "C", "A", "D"])
        #expect(!added.isDeleted)
    }

    @Test func onlyTheStopsRemovedInTheSheetAreDeleted() throws {
        let route = try route(["A", "B", "C"])
        let opened = Set(route.sortedStops.map(\.id))
        var stops = route.sortedStops
        let removed = stops.remove(at: 1)                           // the user removes B
        route.stops?.append(RouteStop(order: 3, customName: "D"))  // another device adds D
        try context.save()

        RouteEdit.save(route, name: "Tuesday", stops: stops, openedWith: opened, in: context)
        try context.save()
        let saved = names(route)
        #expect(saved == ["A", "C", "D"])
        let removedID = removed.id
        let left = try context.fetch(FetchDescriptor<RouteStop>(predicate: #Predicate { $0.id == removedID }))
        #expect(left.isEmpty)
    }

    @Test func aStopDeletedBehindTheSheetIsSkipped() throws {
        let route = try route(["A", "B", "C"])
        let opened = Set(route.sortedStops.map(\.id))
        let stops = route.sortedStops
        // Another device deletes B while the sheet still lists it.
        if let b = stops.first(where: { $0.clientName == "B" }) { context.delete(b) }
        try context.save()

        RouteEdit.save(route, name: "Tuesday", stops: stops, openedWith: opened, in: context)
        try context.save()
        let saved = names(route)
        #expect(saved == ["A", "C"])
        let orders = route.sortedStops.map(\.order)
        #expect(orders == [0, 1])
    }

    @Test func aStopAddedInTheSheetIsInserted() throws {
        let route = try route(["A"])
        let opened = Set(route.sortedStops.map(\.id))
        let stops = route.sortedStops + [RouteStop(order: 1, customName: "New")]
        RouteEdit.save(route, name: "Renamed", stops: stops, openedWith: opened, in: context)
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
}
