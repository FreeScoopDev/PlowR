import CoreLocation
import Foundation
import Observation
import SwiftData

/// The property scanner's slope lookup, after its Save. The zones are saved
/// first, each with the grade its draft had, and the scanner closes; then
/// the grades are looked up (ElevationService, 10 s a request) and written
/// onto the saved zones, skipping any deleted meanwhile. A slow or failed
/// lookup used to hold Save, and the zones with it.
///
/// Zones whose slope couldn't be checked are counted per client, in memory
/// only (no field is stored): the client's page says so in one line.
@MainActor
@Observable
final class SlopeLookup {
    static let shared = SlopeLookup()

    typealias FetchGrades = @Sendable ([[CLLocationCoordinate2D]]) async -> [Double?]

    /// Client ID (uuidString) → how many of their zones weren't checked.
    private(set) var notChecked: [String: Int] = [:]
    @ObservationIgnored private let fetchGrades: FetchGrades

    init(fetchGrades: @escaping FetchGrades = { await ElevationService.shared.fetchGrades(for: $0) }) {
        self.fetchGrades = fetchGrades
    }

    /// One zone as drawn: its label, outline, size and rate, and the grade
    /// it already had (kept if the lookup fails).
    struct Draft {
        var label: String
        var coordinates: [CLLocationCoordinate2D]
        var areaSquareFeet: Double
        var rateType: String
        var elevationGrade: Double
    }

    /// Replaces the client's zones with `drafts`, each with its draft's
    /// grade. Returns the saved zones, in order.
    @discardableResult
    static func saveZones(_ drafts: [Draft], for client: Client, in context: ModelContext) -> [PropertyZone] {
        for zone in client.sortedZones { context.delete(zone) }
        return drafts.enumerated().map { index, draft in
            let zone = PropertyZone(label: draft.label, rateType: draft.rateType, sortOrder: index)
            zone.setCoordinates(draft.coordinates)
            zone.areaSquareFeet = draft.areaSquareFeet
            zone.elevationGrade = draft.elevationGrade
            zone.client = client
            context.insert(zone)
            return zone
        }
    }

    /// Writes `grades` onto `zones` by position, skipping zones deleted since
    /// (the scanner saved again, or the client went). Returns how many live
    /// zones got no grade.
    static func apply(_ grades: [Double?], to zones: [PropertyZone]) -> Int {
        var missed = 0
        for (index, zone) in zones.enumerated() where zone.modelContext != nil && !zone.isDeleted {
            if let grade = grades.indices.contains(index) ? grades[index] : nil {
                zone.elevationGrade = grade
            } else {
                missed += 1
            }
        }
        return missed
    }

    /// "Slope not checked for 2 areas"; nil for none.
    nonisolated static func note(notChecked count: Int) -> String? {
        guard count > 0 else { return nil }
        return "Slope not checked for \(count) \(count == 1 ? "area" : "areas")"
    }

    /// Saves the zones, then looks their slopes up without holding anyone.
    /// Returns once the zones are saved; the lookup carries on.
    @discardableResult
    func save(_ drafts: [Draft], for client: Client, in context: ModelContext) -> Task<Void, Never> {
        let clientID = client.id.uuidString
        let zones = Self.saveZones(drafts, for: client, in: context)
        notChecked[clientID] = nil
        let outlines = drafts.map(\.coordinates)
        let fetchGrades = fetchGrades
        return Task { [weak self] in
            let grades = await fetchGrades(outlines)
            let missed = Self.apply(grades, to: zones)
            guard let self else { return }
            // A later save for this client started its own lookup: it speaks.
            guard zones.allSatisfy({ $0.modelContext != nil && !$0.isDeleted }) else { return }
            self.notChecked[clientID] = missed > 0 ? missed : nil
        }
    }
}
