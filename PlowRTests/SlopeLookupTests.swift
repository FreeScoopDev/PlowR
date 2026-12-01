import CoreLocation
import Foundation
import SwiftData
import Testing
@testable import PlowR

/// The property scanner's Save no longer waits on the slope lookup: zones
/// are saved first, grades follow, and a lookup that fails or hangs is
/// given up after a timeout and said. No test touches the network.
@MainActor
struct SlopeLookupTests {

    private func database() throws -> (ModelContainer, ModelContext) {
        let container = try ModelContainer(
            for: Schema(PlowRApp.models),
            configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
        let context = container.mainContext
        context.autosaveEnabled = false
        return (container, context)
    }

    private func outline(_ offset: Double) -> [CLLocationCoordinate2D] {
        [CLLocationCoordinate2D(latitude: 43 + offset, longitude: -72),
         CLLocationCoordinate2D(latitude: 43 + offset, longitude: -72.001),
         CLLocationCoordinate2D(latitude: 43.001 + offset, longitude: -72.001)]
    }

    private func drafts(_ grades: [Double]) -> [SlopeLookup.Draft] {
        grades.enumerated().map { index, grade in
            SlopeLookup.Draft(label: "Zone \(index)", coordinates: outline(Double(index)), areaSquareFeet: 100,
                              rateType: "perSqFt", elevationGrade: grade)
        }
    }

    // MARK: - The timeout

    @Test func theAppTimesARequestOutAfterTenSeconds() {
        #expect(ElevationService.requestTimeout == .seconds(10))
        #expect(ElevationService.shared.timeout == ElevationService.requestTimeout)
    }

    @Test func aHungRequestIsGivenUpAfterTheTimeout() async {
        // A fetch that never answers in time (and ignores being cancelled).
        let service = ElevationService(fetch: { _ in
            try? await Task.sleep(for: .seconds(30))
            throw URLError(.timedOut)
        }, pause: .zero, timeout: .milliseconds(200))
        let started = ContinuousClock.now
        let grades = await service.fetchGrades(for: [outline(0)])
        let took = ContinuousClock.now - started
        #expect(grades == [nil])
        #expect(took < .seconds(5))
    }

    // MARK: - Save first

    @Test func zonesAreSavedBeforeTheLookupAndClosingDoesNotWait() async throws {
        let (container, context) = try database()
        defer { withExtendedLifetime(container) {} }
        let client = Client(name: "Ann", phone: "", address: "1 Main St", operatorID: "op")
        context.insert(client)
        let gate = AsyncStream<Void>.makeStream()
        let lookup = SlopeLookup(fetchGrades: { outlines in
            // Hold the lookup until the test lets it go.
            for await _ in gate.stream { break }
            return outlines.map { _ in 6.5 }
        })
        let task = lookup.save(drafts([1, 2]), for: client, in: context)
        // Back from Save with the lookup still out: the zones are there,
        // with their drafts' grades.
        #expect(client.sortedZones.map(\.label) == ["Zone 0", "Zone 1"])
        #expect(client.sortedZones.map(\.elevationGrade) == [1, 2])
        gate.continuation.yield()
        await task.value
        #expect(client.sortedZones.map(\.elevationGrade) == [6.5, 6.5])
        #expect(lookup.notChecked[client.id.uuidString] == nil)
    }

    @Test func aFailedLookupKeepsTheGradesAndIsSaid() async throws {
        let (container, context) = try database()
        defer { withExtendedLifetime(container) {} }
        let client = Client(name: "Ann", phone: "", address: "1 Main St", operatorID: "op")
        context.insert(client)
        let lookup = SlopeLookup(fetchGrades: { outlines in
            var grades: [Double?] = Array(repeating: nil, count: outlines.count)
            grades[0] = 3
            return grades
        })
        await lookup.save(drafts([1, 2, 4]), for: client, in: context).value
        #expect(client.sortedZones.map(\.elevationGrade) == [3, 2, 4])
        #expect(lookup.notChecked[client.id.uuidString] == 2)
        #expect(SlopeLookup.note(notChecked: 2) == "Slope not checked for 2 areas")
        #expect(SlopeLookup.note(notChecked: 1) == "Slope not checked for 1 area")
        #expect(SlopeLookup.note(notChecked: 0) == nil)
    }

    @Test func gradesSkipZonesDeletedMeanwhile() throws {
        let (container, context) = try database()
        defer { withExtendedLifetime(container) {} }
        let client = Client(name: "Ann", phone: "", address: "1 Main St", operatorID: "op")
        context.insert(client)
        let zones = SlopeLookup.saveZones(drafts([1, 2]), for: client, in: context)
        context.delete(zones[0])
        let missed = SlopeLookup.apply([9, nil], to: zones)
        #expect(zones[0].elevationGrade == 1)
        #expect(missed == 1)
    }

    // MARK: - Client mode's work order

    @Test func theWorkOrderSaysWhenSlopeWasNotChecked() {
        let flat = ClientZoneDraft(label: "Driveway", areaSquareFeet: 100, rateType: "flat", elevationGrade: 0,
                                   coordinates: [])
        let steep = ClientZoneDraft(label: "Driveway", areaSquareFeet: 100, rateType: "flat", elevationGrade: 4.25,
                                    coordinates: [])
        let unchecked = ClientZoneDraft(label: "Driveway", areaSquareFeet: 100, rateType: "flat", elevationGrade: 0,
                                        slopeChecked: false, coordinates: [])
        #expect(flat.slopeText == nil)
        #expect(steep.slopeText == "grade 4.2%" || steep.slopeText == "grade 4.3%")
        #expect(unchecked.slopeText == "slope not checked")
    }
}
