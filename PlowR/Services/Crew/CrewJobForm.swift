import Foundation
import SwiftData

/// What a helper entered in Record Job at a stop not completed yet. Services
/// and notes are on the stop too; how many, and what isn't on the list, have
/// no place there. Names and counts only.
nonisolated struct CrewJobDraft: Codable, Equatable {
    /// How many, by service ID.
    var quantities: [String: String] = [:]
    var customItemNames: [String] = []
    var savedAt: Date
    /// The stop, by ID and by the name to say: its row may be gone when a
    /// route that left is spoken of.
    var stopID = ""
    var clientName = ""
    /// Something is lost if the stop is never done: work or notes were
    /// entered, or a job recorded earlier on this run was changed.
    var isWork = true
}

/// What Record Job was told on this visit to a stop. The one rule for what
/// Done adds, on the button and in the report, and for whether the stop may
/// still be passed.
struct CrewVisitWork {
    /// Record Job's last save here; nil when it wasn't saved on this visit.
    let draft: CrewJobDraft?
    private let isTicked: Bool

    init(at stop: RouteStop, draft: CrewJobDraft?) {
        self.draft = draft
        isTicked = !stop.completedServiceIDs.isEmpty
    }

    /// `startedAt`: when the stop became current. A save from before the
    /// stop's report belongs to an earlier visit, once the route has moved
    /// on and come back.
    init(at stop: RouteStop, run: UUID?, startedAt: Date?, outbox: CrewOutbox) {
        let name = CrewStopReport.recordName(runID: run?.uuidString ?? "", stopID: stop.id.uuidString)
        var draft = outbox.draft(for: name)
        if let kept = draft, let earlier = outbox.entry(named: name), let finished = earlier.report?.finishedAt,
           kept.savedAt <= finished, earlier.isMovedPast(startedAt: startedAt) { draft = nil }
        self.init(at: stop, draft: draft)
    }

    /// Done records the expected services only while nobody has said what
    /// was done: a saved form is reported exactly as it is, empty or not.
    var takesExpectedServices: Bool { draft == nil && !isTicked }
    /// Can't Service and Below Trigger would drop what was entered.
    var mayPass: Bool { !isTicked && draft?.isWork != true }
}

extension CrewOutboxEntry {
    /// Whether the route had moved on from the stop after this was written,
    /// and has come back to it since. Its timer starts again then; it goes on
    /// from the same start when PlowR was ended between writing the report
    /// and saving that the route moved on.
    func isMovedPast(startedAt: Date?) -> Bool {
        report?.startedAt != startedAt.map { CrewValue.wholeMilliseconds($0) }
    }
}

/// Record Job's form, as values: what was done at a stop, with no price.
nonisolated struct CrewJobForm: Equatable {
    /// A service on the form. Made from the catalog without its price.
    struct Service: Equatable, Identifiable {
        let id: String
        let name: String
        /// "bags", for a service counted in units; nil for any other.
        let unitLabel: String?
    }

    /// Expected first, then the rest of the active catalog.
    let services: [Service]
    private(set) var ticked: [String]
    var quantities: [String: String]
    private(set) var customItemNames: [String]
    /// Typed under Something Else and not added to the list yet.
    var newItem = ""
    var notes: String

    init(services: [Service], ticked: [String], quantities: [String: String], customItemNames: [String], notes: String) {
        self.services = services
        self.ticked = ticked
        self.quantities = quantities
        self.customItemNames = customItemNames
        self.notes = notes
    }

    /// From a report made before.
    init(services: [Service], report: CrewStopReport) {
        self.init(services: services, ticked: report.completedServiceIDs, quantities: report.quantitiesByService,
                  customItemNames: report.customItemNames, notes: report.notes)
    }

    /// The form's services: the active ones, those in `expected` first, and
    /// any in `kept` (ticked before) whatever the catalog says of them now.
    @MainActor
    static func services(_ catalog: [ServiceItem], expected: [String], kept: [String]) -> [Service] {
        let shown = catalog.filter { $0.isActive || kept.contains($0.id.uuidString) }
            .sorted { ($0.sortOrder, $0.name) < ($1.sortOrder, $1.name) }
        let first = shown.filter { expected.contains($0.id.uuidString) }
        let rest = shown.filter { !expected.contains($0.id.uuidString) }
        return (first + rest).map { item in
            let unit = item.unitLabel.trimmingCharacters(in: .whitespaces)
            return Service(id: item.id.uuidString, name: item.name,
                           unitLabel: item.unitType == "perUnit" ? (unit.isEmpty ? "units" : unit) : nil)
        }
    }

    func isTicked(_ service: Service) -> Bool { ticked.contains(service.id) }

    mutating func toggle(_ service: Service) {
        if let index = ticked.firstIndex(of: service.id) {
            ticked.remove(at: index)
        } else {
            ticked.append(service.id)
        }
    }

    mutating func addNewItem() {
        let name = newItem.trimmingCharacters(in: .whitespacesAndNewlines)
        newItem = ""
        guard !name.isEmpty, !customItemNames.contains(name) else { return }
        customItemNames.append(name)
    }

    mutating func removeItem(_ name: String) { customItemNames.removeAll { $0 == name } }

    /// As Save takes it: a name still being typed counts, and a count is
    /// kept only for a service that is ticked and counted.
    var saved: CrewJobForm {
        var form = self
        form.addNewItem()
        let counted = Set(services.filter { $0.unitLabel != nil }.map(\.id))
        form.quantities = quantities
            .mapValues { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { id, count in !count.isEmpty && ticked.contains(id) && counted.contains(id) }
        form.notes = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        return form
    }

    func apply(to report: inout CrewStopReport) {
        let form = saved
        report.completedServiceIDs = form.ticked
        report.quantities = form.ticked.map { form.quantities[$0] ?? "" }
        report.customItemNames = form.customItemNames
        report.notes = form.notes
    }
}

nonisolated extension CrewStopReport {
    var quantitiesByService: [String: String] {
        Dictionary(zip(completedServiceIDs, quantities), uniquingKeysWith: { first, _ in first }).filter { !$0.value.isEmpty }
    }
}

extension ActiveRouteStore {
    /// The stops ahead with a job entered in Record Job and not done.
    func stopsEntered(in outbox: CrewOutbox) -> [RouteStop] {
        guard let runID else { return [] }
        let entered = Set(outbox.enteredNotDone(run: runID, current: currentStopID).map(\.stopID))
        return entered.isEmpty ? [] : stopsAhead.filter { entered.contains($0.id.uuidString) }
    }
}

/// Record Job's saves: at the stop the route is at, and on a job already
/// recorded.
@MainActor
enum CrewJobSaving {
    enum Outcome: Equatable {
        case saved
        /// Not the stop the route is at any more: nothing was kept.
        case stopChanged
        /// It couldn't be written on this phone.
        case notSaved
        /// The business has the job: its office changes it from now on.
        case received
    }

    /// What the form opens with at `stop`: what was entered on this visit,
    /// else what an earlier one on this run recorded.
    static func form(for stop: RouteStop, run: UUID?, catalog: [ServiceItem], outbox: CrewOutbox) -> CrewJobForm {
        let name = CrewStopReport.recordName(runID: run?.uuidString ?? "", stopID: stop.id.uuidString)
        let earlier = outbox.entry(named: name)?.report.flatMap { $0.outcome == .done ? $0 : nil }
        var draft = outbox.draft(for: name)
        if let entered = draft, let finished = earlier?.finishedAt, entered.savedAt <= finished { draft = nil }
        let ticked = stop.completedServiceIDs.isEmpty && draft == nil ? earlier?.completedServiceIDs ?? []
            : stop.completedServiceIDs
        return CrewJobForm(
            services: CrewJobForm.services(catalog, expected: StopServices.expected(for: stop, client: nil), kept: ticked),
            ticked: ticked, quantities: draft?.quantities ?? earlier?.quantitiesByService ?? [:],
            customItemNames: draft?.customItemNames ?? earlier?.customItemNames ?? [],
            notes: stop.completedNotes.isEmpty && draft == nil ? earlier?.notes ?? "" : stop.completedNotes)
    }

    /// Kept for Done, which writes the report. The file first: nothing is
    /// shown as entered that isn't on the phone.
    static func save(_ form: CrewJobForm, at stopID: UUID, store: ActiveRouteStore, outbox: CrewOutbox) -> Outcome {
        store.validate()
        guard let stop = store.currentStop, stop.id == stopID, let run = store.runID else { return .stopChanged }
        let form = form.saved
        let name = CrewStopReport.recordName(runID: run.uuidString, stopID: stopID.uuidString)
        let isWork = !form.ticked.isEmpty || !form.customItemNames.isEmpty || !form.notes.isEmpty
            || outbox.entry(named: name)?.report?.outcome == .done
        do {
            try outbox.save(CrewJobDraft(quantities: form.quantities, customItemNames: form.customItemNames,
                                         savedAt: store.currentTime, stopID: stopID.uuidString,
                                         clientName: stop.clientName, isWork: isWork), for: name)
        } catch {
            return .notSaved
        }
        stop.completedServiceIDs = form.ticked
        stop.completedNotes = form.notes
        do { try stop.modelContext?.save() } catch { return .notSaved }
        return .saved
    }

    /// A change to a job recorded before, sent again if it had been.
    static func save(_ form: CrewJobForm, to name: String, outbox: CrewOutbox) -> Outcome {
        guard let writer = outbox.entry(named: name)?.writer else { return .notSaved }
        do {
            try outbox.edit(report: name, by: writer) { form.apply(to: &$0) }
            return .saved
        } catch CrewOutboxRefusal.received {
            return .received
        } catch {
            return .notSaved
        }
    }
}
