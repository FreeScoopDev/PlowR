import Foundation
import SwiftData

/// The route screen's two questions about the current stop that read the
/// database: whether Record Services already saved work there this run
/// (then neither Below Trigger nor Can't Service is offered), and which
/// contract trigger Below Trigger offers. The screen redraws on every GPS
/// fix; with a `StopChecksMemo` the database is read only when something
/// the answers depend on has changed, as `MainButtonMemo` does for the
/// copper button.
enum StopChecks {
    struct Answer {
        var isWorkRecorded: Bool
        /// The trigger Below Trigger offers, nil for none.
        var belowTrigger: StormWatch.Trigger?
    }

    /// Both answers for `stop` (`client` nil for a custom stop or one whose
    /// client is gone). `dataVersion` counts the database's saves and
    /// synced changes.
    @MainActor
    static func answer(for stop: RouteStop, client: Client?, store: ActiveRouteStore,
                       contracts: [Contract], services: [ServiceItem], in context: ModelContext,
                       memo: StopChecksMemo? = nil, dataVersion: Int = 0) -> Answer {
        let compute = {
            let recorded = isWorkRecorded(at: stop, client: client, store: store, in: context)
            var trigger: StormWatch.Trigger?
            if let client, !recorded {
                trigger = TriggerChecks.trigger(for: stop, client: client, on: store.runStartedAt ?? .now,
                                                contracts: contracts, services: services)
            }
            return Answer(isWorkRecorded: recorded, belowTrigger: trigger)
        }
        guard let memo else { return compute() }
        let key = StopChecksMemo.Key(
            stopID: stop.id, clientID: client?.id, clientActive: client?.isActive,
            propertyID: stop.propertyID, recorded: stop.completedServiceIDs,
            expected: client.map { StopServices.expected(for: stop, client: $0) } ?? [],
            runID: store.runID, runStartedAt: store.runStartedAt, stopStartedAt: store.stopStartedAt,
            day: Calendar.current.startOfDay(for: store.runStartedAt ?? .now),
            contracts: contracts.count, services: services.count, dataVersion: dataVersion)
        return memo.answer(for: key, compute: compute)
    }

    /// Whether Record Services already saved work at `stop` this run: services
    /// on the stop, or its Service Log record (CantService.isWorkRecorded).
    @MainActor
    static func isWorkRecorded(at stop: RouteStop, client: Client?, store: ActiveRouteStore,
                               in context: ModelContext) -> Bool {
        var hasRecord = false
        if let client, let run = store.runID {
            hasRecord = ServiceLog.existingRecordForStop(stop, of: client, run: run,
                                                         startedAt: store.stopStartedAt ?? store.runStartedAt ?? .now,
                                                         runStartedAt: store.runStartedAt,
                                                         in: context) != nil
        }
        return CantService.isWorkRecorded(completedServiceIDs: stop.completedServiceIDs, hasRunRecord: hasRecord)
    }
}

/// The route screen's last `StopChecks` answer and what it was worked out
/// from, so a GPS fix with nothing changed doesn't read the database. Not
/// observed: it only saves work, and changes nothing the screen shows.
@MainActor
final class StopChecksMemo {
    /// Everything the answers depend on. The record, contracts and services
    /// live in the database: `dataVersion` changes with every save and
    /// synced change.
    struct Key: Hashable {
        var stopID: UUID
        var clientID: UUID?
        var clientActive: Bool?
        var propertyID: String
        var recorded: [String]
        var expected: [String]
        var runID: UUID?
        var runStartedAt: Date?
        var stopStartedAt: Date?
        /// The day the trigger is looked up for.
        var day: Date
        var contracts: Int
        var services: Int
        var dataVersion: Int
    }

    private var last: (key: Key, answer: StopChecks.Answer)?
    /// How many times the answers were worked out (for tests).
    private(set) var computed = 0

    func answer(for key: Key, compute: () -> StopChecks.Answer) -> StopChecks.Answer {
        if let last, last.key == key { return last.answer }
        let answer = compute()
        computed += 1
        last = (key, answer)
        return answer
    }
}
