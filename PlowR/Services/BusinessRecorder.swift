import Foundation
import SwiftData

/// What the business's own route writes: the visit on the client, the Service
/// Log record with its prices, the day's visit, and Below Trigger checks.
/// It never refuses.
struct BusinessRecorder: RouteRecorder {
    func complete(_ work: CompletedStop, in context: ModelContext?) -> RecordOutcome {
        .recorded(record(work, in: context))
    }

    private func record(_ work: CompletedStop, in context: ModelContext?) -> RecordedStop {
        let stop = work.stop, startedAt = work.startedAt, finishedAt = work.finishedAt, minutes = work.minutes
        let runDay = work.runDay, calendar = work.calendar
        var recorded = RecordedStop()
        guard !stop.isCustomStop, let context else { return recorded }
        let clientID = stop.clientID
        // Fetch and match by UUID: a #Predicate on `id` clashes with SwiftData's own id.
        guard let client = try? context.fetch(FetchDescriptor<Client>()).first(where: { $0.id == clientID })
        else { return recorded }
        var undo = BusinessCompletion(client: .init(client: client, totalServiceMinutes: client.totalServiceMinutes,
                                                    addedMinutes: minutes, lastServiceDate: client.lastServiceDate,
                                                    finishedAt: finishedAt))
        client.totalVisits += 1
        client.totalServiceMinutes += minutes
        client.lastServiceDate = finishedAt
        guard let runID = work.runID else {
            recorded.completion = undo
            return recorded
        }
        // What the record and visit were before, read the way recordStop finds them.
        // Matched to the visit of the run's day (ServiceLog.matchDay).
        let target = ServiceLog.targetForStop(stop, of: client, run: runID, startedAt: startedAt,
                                              runDay: runDay, in: context, calendar: calendar)
        undo.recordBefore = target.record.map { ServiceRecord.Fields(of: $0) }
        let seriesBefore = target.visit.map { Set(ServiceLog.series(of: $0, in: context).map(\.id)) }
        if let visit = target.visit {
            undo.visit = .init(visit: visit, status: visit.status, completedAt: visit.completedAt,
                               serviceLogged: visit.serviceLogged)
        }
        // The "Done:" button's services, put on the stop for recordStop to
        // price (ServiceLog.lines, as Record Services' catalog prices), only
        // when nothing is recorded for it yet: asked again here, at the
        // moment of completing, as the button asked when it was drawn. A
        // per-square-foot one whose place has lost its measured area since
        // isn't added at $0 (OneTapServices.stillPriced).
        let priced = OneTapServices.stillPriced(work.services, at: stop, of: client, in: context)
        let addingServices = !priced.isEmpty
            && ServiceLog.hasNothingRecorded(for: stop, of: client, run: runID, startedAt: startedAt,
                                             runDay: runDay, in: context, calendar: calendar)
        if addingServices { stop.completedServiceIDs = priced }
        let record = ServiceLog.recordStop(stop, of: client, run: runID,
                                           operatorID: work.operatorID ?? client.operatorID,
                                           startedAt: startedAt, runDay: runDay,
                                           finishedAt: finishedAt, minutes: minutes, in: context,
                                           calendar: calendar)
        if addingServices {
            // Only what made it onto the record: a service deleted from the
            // catalog since the button was drawn has no line, and mustn't
            // count as recorded on the stop.
            let added = record.lines.map(\.serviceID).filter { priced.contains($0) }
            stop.completedServiceIDs = added
            recorded.servicesAdded = added
        }
        undo.record = record
        if let visit = target.visit, let seriesBefore {
            undo.addedVisits = ServiceLog.series(of: visit, in: context).filter { !seriesBefore.contains($0.id) }
        }
        record.arrivedAt = work.site.arrivedAt
        record.leftAt = work.site.leftAt
        undo.recordAfter = ServiceRecord.Fields(of: record)
        undo.photosAfter = Set(ServiceLog.photos(of: record, in: context).map(\.id))
        recorded.completion = undo
        recorded.awaitsDeparture = true
        return recorded
    }

    /// Nothing to write: Below Trigger's check is made by its sheet
    /// (TriggerChecks.passBelowTrigger), and Can't Service keeps its reason
    /// on the stop.
    func pass(_ work: PassedStop, in context: ModelContext?) -> Bool { true }

    func departed(run: UUID, stop: UUID, at time: Date, in context: ModelContext?) -> Bool {
        guard let context, let record = ServiceLog.runRecord(run: run, stop: stop, in: context) else { return false }
        record.leftAt = time
        return true
    }

    func contradictedCheck(at stop: UUID, run: UUID?, in context: ModelContext) -> (any ContradictedCheck)? {
        TriggerChecks.existingCheckAtStop(stop, run: run, in: context).map { ContradictedTriggerCheck(check: $0) }
    }

    func deleteCheck(_ id: UUID, in context: ModelContext) -> Bool {
        guard let held = try? context.fetch(FetchDescriptor<TriggerCheck>()).first(where: { $0.id == id })
        else { return false }
        TriggerChecks.delete(held, in: context)
        return true
    }

    /// A Service Log record or a Below Trigger check.
    func hasRecorded(run: UUID, in context: ModelContext) -> Bool? {
        let runID = run.uuidString
        var records = FetchDescriptor<ServiceRecord>(predicate: #Predicate { $0.runID == runID })
        records.fetchLimit = 1
        var checks = FetchDescriptor<TriggerCheck>(predicate: #Predicate { $0.runID == runID })
        checks.fetchLimit = 1
        guard let madeRecords = try? context.fetch(records), let madeChecks = try? context.fetch(checks) else { return nil }
        return !(madeRecords.isEmpty && madeChecks.isEmpty)
    }

    // The run itself isn't recorded: only its stops are.
    func runStarted(_ run: RunPosition) {}
    func runMoved(_ run: RunPosition) {}
    func runEnded(_ run: RunPosition) {}
    func savedRunDropped(_ run: UUID, at time: Date) {}
}

/// What completing a stop changed in the business's records, each value as it
/// was before, so Undo can put it back exactly.
private struct BusinessCompletion: RecordedCompletion {
    /// What a completion added to a client's totals, and the last service
    /// date before it. Undo takes back only what it added: a change synced
    /// from another device in the meantime stands.
    struct ClientTotals {
        var client: Client
        var totalServiceMinutes: Double
        var addedMinutes: Double
        var lastServiceDate: Date?
        var finishedAt: Date
    }

    var client: ClientTotals
    /// The record completing wrote to; nil when it wrote none.
    var record: ServiceRecord?
    /// Its fields before, when it existed already (Record Services, the
    /// Schedule): put back by Undo. nil when completing made it: deleted.
    var recordBefore: ServiceRecord.Fields?
    /// Its fields and photos as completing left them. Anything written to
    /// it since (but its departure, `leftAt`, which Undo takes back too)
    /// refuses the undo: `.recordChanged`.
    var recordAfter: ServiceRecord.Fields?
    var photosAfter: Set<UUID> = []
    /// The day's visit before (shared with the Schedule's Undo).
    var visit: UndoVisitState?
    /// The next visit of a repeating series, added when the visit was completed.
    var addedVisits: [ScheduledVisit] = []

    var fieldsChanged: Bool {
        guard let record, let after = recordAfter else { return false }
        if record.isDeleted { return true }
        var now = ServiceRecord.Fields(of: record)
        now.leftAt = after.leftAt
        return now != after
    }

    func isChanged(in context: ModelContext?) -> Bool {
        if fieldsChanged { return true }
        guard let record, let context else { return false }
        return !Set(ServiceLog.photos(of: record, in: context).map(\.id)).isSubset(of: photosAfter)
    }

    func undo(in context: ModelContext?) {
        let totals = client
        if !totals.client.isDeleted {
            let client = totals.client
            client.totalVisits = max(0, client.totalVisits - 1)
            // Exactly as before when nothing else added since; else less
            // what this completion added.
            if client.totalServiceMinutes == totals.totalServiceMinutes + totals.addedMinutes {
                client.totalServiceMinutes = totals.totalServiceMinutes
            } else {
                client.totalServiceMinutes = max(0, client.totalServiceMinutes - totals.addedMinutes)
            }
            if client.lastServiceDate == totals.finishedAt { client.lastServiceDate = totals.lastServiceDate }
        }
        if let record, !record.isDeleted, let context {
            if let before = recordBefore {
                before.restore(to: record)
            } else {
                // Billed only on the invoice already made for its visit
                // (billFromVisit), which stays: nothing was billed since.
                ServiceLog.deleteRecord(record, in: context, evenIfInvoiced: true)
            }
        }
        if let state = visit, !state.visit.isDeleted {
            state.visit.status = state.status
            state.visit.completedAt = state.completedAt
            state.visit.serviceLogged = state.serviceLogged
        }
        for added in addedVisits where !added.isDeleted { context?.delete(added) }
    }
}

/// A Below Trigger check, and its photos.
private struct ContradictedTriggerCheck: ContradictedCheck {
    let check: TriggerCheck
    var id: UUID { check.id }
    var isDeleted: Bool { check.isDeleted }
    func delete(in context: ModelContext) { TriggerChecks.delete(check, in: context) }
}
