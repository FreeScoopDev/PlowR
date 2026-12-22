import Foundation
import SwiftData
import Testing
@testable import PlowR

/// Start Route through the helper's sync: what it is told, what it refuses,
/// and that it comes to nothing once its page has closed.
@MainActor
struct CrewStartTests {
    /// A phone on a crew, reopened, with a route of two stops.
    private func phone(_ change: (inout CrewMembership) -> Void = { _ in }) async throws -> (CrewHelperSyncTests.Harness, CrewHelperSync) {
        let harness = try CrewHelperSyncTests.Harness()
        let sync = try await harness.joined {
            $0.memberID = "_me"
            $0.firstRouteSeen = true
            change(&$0)
        }
        sync.start()
        if let context = sync.container?.mainContext {
            context.autosaveEnabled = false
            let route = try #require(try context.fetch(FetchDescriptor<PlowRoute>()).first { $0.id == CrewHelperSyncTests.routeID })
            for i in 0..<2 {
                let stop = RouteStop(order: i, customName: "Lot \(i)")
                context.insert(stop)
                stop.route = route
            }
            try context.save()
        }
        return (harness, sync)
    }

    private func model(_ sync: CrewHelperSync, stores: RouteStores? = nil,
                       refresh: @escaping () async -> Void = {}) -> CrewStartModel {
        CrewStartModel(sync: sync, routeID: CrewHelperSyncTests.routeID, stores: stores, refresh: refresh)
    }

    /// Back while iCloud is asked: the route doesn't start, and nothing is said.
    @Test(arguments: [true, false])
    func aCheckComesToNothingOnceThePageCloses(_ closes: Bool) async throws {
        let (harness, sync) = try await phone()
        defer { harness.finish() }
        var held: CheckedContinuation<Void, Never>?
        let start = model(sync) { await withCheckedContinuation { held = $0 } }
        var started = 0
        let task = try #require(start.check { started += 1 })
        #expect(start.isChecking && start.check {} == nil)
        while held == nil { await Task.yield() }
        if closes { start.pageClosed() }
        #expect(start.isChecking == !closes)
        held?.resume()
        await task.value
        #expect(started == (closes ? 0 : 1))
        #expect(sync.openRouteStore?.isActive == !closes)
        #expect(start.question == nil && !start.isChecking)
    }

    @Test func aRefusalIsNotSaidOnceThePageCloses() async throws {
        let (harness, sync) = try await phone { $0.crewActive = false }
        defer { harness.finish() }
        let start = model(sync)
        let task = try #require(start.check {})
        start.pageClosed()
        await task.value
        #expect(start.question == nil)
        await start.check {}?.value
        #expect(start.question == .proEnded)
    }

    @Test func proEndedIsPassedOn() async throws {
        let (harness, sync) = try await phone { $0.crewActive = false }
        defer { harness.finish() }
        #expect(!sync.startFacts(stopCount: 2, startsAnyway: false).crewActive)
        let start = model(sync)
        start.act(startsAnyway: false) { Issue.record("Started") }
        #expect(start.question == .proEnded)
    }

    @Test func anUpdateNeededIsPassedOn() async throws {
        let (harness, sync) = try await phone()
        defer { harness.finish() }
        #expect(sync.startFacts(stopCount: 2, startsAnyway: false).canRun)
        let (old, needsUpdate) = try await phone { $0.minimumAppVersion = "9.0.0" }
        defer { old.finish() }
        #expect(needsUpdate.status == .needsUpdate)
        #expect(!needsUpdate.startFacts(stopCount: 2, startsAnyway: false).canRun)
        model(needsUpdate).act(startsAnyway: true) { Issue.record("Started") }
    }

    /// One route at a time on a phone, the business's included.
    @Test func aBusinessRouteInProgressIsPassedOn() async throws {
        let (harness, sync) = try await phone()
        defer { harness.finish() }
        let container = try CrewHelperStore.inMemory()
        let context = container.mainContext
        context.autosaveEnabled = false
        let route = PlowRoute(name: "Tuesday", operatorID: "op")
        context.insert(route)
        let stop = RouteStop(order: 0, customName: "Lot")
        context.insert(stop)
        stop.route = route
        try context.save()
        let suite = "CrewStartTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let business = ActiveRouteStore(defaults: defaults, surfaces: FakeRouteSurfaces())
        business.configure(context: context)
        let stores = RouteStores(business: business, crew: { sync.openRouteStore }, role: { UserRole.crew })
        #expect(sync.startFacts(stopCount: 2, startsAnyway: false, stores: stores).runningRoute == nil)
        #expect(business.start(route))
        #expect(sync.startFacts(stopCount: 2, startsAnyway: false, stores: stores).runningRoute == "Tuesday")
        let start = model(sync, stores: stores)
        start.act(startsAnyway: true) { Issue.record("Started") }
        #expect(start.question == .finishFirst(route: "Tuesday"))
        business.end()
    }

    /// Continue on the sheet before the first route: shown once, on this
    /// launch and the next.
    @Test func continueOnTheFirstRouteIsRemembered() async throws {
        let (harness, sync) = try await phone { $0.firstRouteSeen = false }
        defer { harness.finish() }
        let start = model(sync)
        start.act(startsAnyway: false) { Issue.record("Started") }
        #expect(start.isShowingFirstRoute && sync.openRouteStore?.isActive == false)
        var said: [String] = []
        start.continueFirstRoute(askForLocation: { said.append("location") }) { said.append("started") }
        #expect(said == ["location", "started"] && sync.openRouteStore?.isActive == true)
        #expect(sync.startFacts(stopCount: 2, startsAnyway: false).firstRouteSeen)
        #expect(harness.files.readMembership().membership?.firstRouteSeen == true)
    }

    // MARK: Jobs entered and not done go with the copy

    enum Going: CaseIterable { case signedOut, anotherAccount, leaving, removed, erased }

    /// With no run in progress, so nothing but the copy's going takes them.
    @Test(arguments: Going.allCases)
    func enteredJobsGoWithTheCopy(_ going: Going) async throws {
        let (harness, sync) = try await phone()
        defer { harness.finish() }
        await sync.refresh()
        // A leave still owed: an erase then keeps the folder.
        if going == .erased { try harness.files.saveLeaveOwed(CrewHelperSyncTests.otherZone) }
        try sync.outbox.save(CrewJobDraft(customItemNames: ["Raked"], savedAt: harness.now), for: "report-r-s")
        try sync.outbox.save(CrewJobDraft(savedAt: harness.now, photos: [
            CrewJobPhoto(isBefore: true, takenAt: harness.now, picture: Data([9]))]), for: "report-r-t")
        let gone = [harness.files.draftsFile, harness.files.draftPicturesFolder]
        for file in gone { #expect(FileManager.default.fileExists(atPath: file.path)) }
        switch going {
        case .signedOut: sync.handle(.signedOut)
        case .anotherAccount: sync.handle(.switchedAccounts)
        case .leaving: #expect(await sync.leave() == .left)
        case .removed:
            harness.engine.look = .notThere
            sync.handle(.zoneDeleted(CrewHelperSyncTests.zone))
            for _ in 0..<2_000 where sync.membership != nil { try? await Task.sleep(for: .milliseconds(2)) }
            #expect(sync.membership == nil)
        case .erased: try sync.eraseAll()
        }
        for file in gone { #expect(!FileManager.default.fileExists(atPath: file.path), "\(file.lastPathComponent)") }
    }
}
