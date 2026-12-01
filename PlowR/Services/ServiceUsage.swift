import Foundation
import SwiftData

/// What still uses a catalog service, for the question Service Catalog asks
/// before deleting one. Contracts, clients, route stops and visits hold
/// services by ID: a deleted service can't be recorded any more, so work a
/// contract covered by it is billed as an extra from then on. Deleting is
/// allowed (turning it off is offered first); it's never done unasked.
enum ServiceUsage {
    struct Counts: Equatable {
        /// Signed contracts not over (Contracts.Status.isInForce) that cover it.
        var contracts = 0
        /// Clients with it among their usual services, or a property's.
        var clients = 0
        /// Route stops with their own list of services that has it.
        var stops = 0
        /// Scheduled visits from today on that expect it.
        var visits = 0

        var isUnused: Bool { contracts == 0 && clients == 0 && stops == 0 && visits == 0 }
    }

    /// What uses any of `serviceIDs` among this business's records.
    static func counts(of serviceIDs: Set<String>, operatorID: String, contracts: [Contract], clients: [Client],
                       stops: [RouteStop], visits: [ScheduledVisit], now: Date = .now,
                       calendar: Calendar = .current) -> Counts {
        func uses(_ ids: [String]) -> Bool { ids.contains { serviceIDs.contains($0) } }
        let today = calendar.startOfDay(for: now)
        var counts = Counts()
        counts.contracts = contracts.filter {
            $0.operatorID == operatorID && uses($0.serviceIDs)
                && Contracts.status(of: $0, now: now, calendar: calendar).isInForce
        }.count
        counts.clients = clients.filter { client in
            client.operatorID == operatorID
                && (uses(client.expectedServiceIDs) || (client.properties ?? []).contains { uses($0.expectedServiceIDs) })
        }.count
        counts.stops = stops.filter {
            $0.route?.operatorID == operatorID && $0.hasOwnServices && uses($0.expectedServiceIDs)
        }.count
        counts.visits = visits.filter {
            $0.operatorID == operatorID && $0.status == .scheduled && $0.scheduledDate >= today
                && uses($0.expectedServiceIDs)
        }.count
        return counts
    }

    /// The same, looked up in `context`.
    static func counts(of serviceIDs: Set<String>, operatorID: String, in context: ModelContext,
                       now: Date = .now) -> Counts {
        counts(of: serviceIDs, operatorID: operatorID,
               contracts: (try? context.fetch(FetchDescriptor<Contract>())) ?? [],
               clients: (try? context.fetch(FetchDescriptor<Client>())) ?? [],
               stops: (try? context.fetch(FetchDescriptor<RouteStop>())) ?? [],
               visits: (try? context.fetch(FetchDescriptor<ScheduledVisit>())) ?? [],
               now: now)
    }

    /// What the delete question says: "Used by 3 signed contracts and 12
    /// clients. New jobs for those contracts won't count as covered."
    /// Empty when nothing uses it.
    static func warning(_ counts: Counts) -> String {
        func count(_ n: Int, _ one: String, _ many: String) -> String? {
            n == 0 ? nil : n == 1 ? "1 \(one)" : "\(n) \(many)"
        }
        let parts = [count(counts.contracts, "signed contract", "signed contracts"),
                     count(counts.clients, "client", "clients"),
                     count(counts.stops, "route stop", "route stops"),
                     count(counts.visits, "coming visit", "coming visits")].compactMap { $0 }
        guard let last = parts.last else { return "" }
        let list = parts.count == 1 ? last : parts.dropLast().joined(separator: ", ") + " and " + last
        var text = "Used by \(list)."
        if counts.contracts > 0 {
            text += counts.contracts == 1
                ? " New jobs for that contract won't count as covered."
                : " New jobs for those contracts won't count as covered."
        }
        return text
    }
}
