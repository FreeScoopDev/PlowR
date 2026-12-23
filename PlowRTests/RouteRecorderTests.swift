//
//  RouteRecorderTests.swift
//  PlowRTests
//

import Foundation
import SwiftData
import Testing
@testable import PlowR

/// Writes nothing but what it was told, as a recorder with no business would.
final class StandInRecorder: RouteRecorder {
    var completed: [CompletedStop] = []
    var passed: [(stop: UUID, why: PassReason)] = []
    var passes: [PassedStop] = []
    var departed: [UUID] = []
    var undone: [UUID] = []
    var started: [RunPosition] = []
    var moved: [RunPosition] = []
    var ended: [RunPosition] = []
    var dropped: [UUID] = []
    var changed = false
    var refuses = false

    struct Completion: RecordedCompletion {
        let recorder: StandInRecorder
        let stopID: UUID
        var fieldsChanged: Bool { recorder.changed }
        func isChanged(in context: ModelContext?) -> Bool { recorder.changed }
        func undo(in context: ModelContext?) { recorder.undone.append(stopID) }
    }

    func complete(_ work: CompletedStop, in context: ModelContext?) -> RecordOutcome {
        // Written to before the refusal is known, as a failed write may be.
        work.stop.completedServiceIDs = work.services
        guard !refuses else { return .refused }
        completed.append(work)
        return .recorded(RecordedStop(servicesAdded: work.services, awaitsDeparture: true,
                                      completion: Completion(recorder: self, stopID: work.stop.id)))
    }
    func pass(_ work: PassedStop, in context: ModelContext?) -> Bool {
        guard !refuses else { return false }
        passed.append((work.stop.id, work.why))
        passes.append(work)
        return true
    }
    func departed(run: UUID, stop: UUID, at time: Date, in context: ModelContext?) -> Bool {
        departed.append(stop)
        return true
    }
    func contradictedCheck(at stop: UUID, run: UUID?, in context: ModelContext) -> (any ContradictedCheck)? { nil }
    func deleteCheck(_ id: UUID, in context: ModelContext) -> Bool { false }
    func hasRecorded(run: UUID, in context: ModelContext) -> Bool? { !completed.isEmpty || !passed.isEmpty }
    func runStarted(_ run: RunPosition) { started.append(run) }
    func runMoved(_ run: RunPosition) { moved.append(run) }
    func runEnded(_ run: RunPosition) { ended.append(run) }
    func savedRunDropped(_ run: UUID, at time: Date) { dropped.append(run) }
}

/// The seam between where a run is (`ActiveRouteStore`) and what it writes
/// (`RouteRecorder`), and the rule that only the live store touches what a
/// phone has one of (`RouteStores`).
@MainActor
struct RouteRecorderTests {
    typealias Harness = ActiveRouteStoreTests.Harness

    /// A database of only routes, stops and services, with one route in it.
    @MainActor
    final class RouteOnly {
        let container: ModelContainer
        let context: ModelContext
        let defaults: UserDefaults
        let route: PlowRoute
        let recorder = StandInRecorder()
        let surfaces = FakeRouteSurfaces()
        let sites = FakeSiteWatching()
        var clock = Date(timeIntervalSince1970: 1_800_000_000)
        static let keys = ActiveRouteStore.StorageKeys(checkpoint: "otherCheckpoint", departures: "otherDepartures")

        init(stopCount: Int = 4, defaults: UserDefaults? = nil) throws {
            let schema = Schema([PlowRoute.self, RouteStop.self, ServiceItem.self])
            container = try ModelContainer(for: schema, configurations: ModelConfiguration(
                schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none))
            context = container.mainContext
            context.autosaveEnabled = false
            self.defaults = try #require(defaults ?? UserDefaults(suiteName: "RouteRecorderTests-\(UUID().uuidString)"))
            route = PlowRoute(name: "Thursday", operatorID: "op")
            context.insert(route)
            for i in 0..<stopCount {
                // Made from a client that is never put in the database.
                let stop = RouteStop(order: i, client: Client(name: "Place \(i)", phone: "555-0100",
                                                              address: "\(i) Elm St", operatorID: "op"))
                stop.latitude = 43 + Double(i) / 100
                stop.longitude = -79
                stop.route = route
                context.insert(stop)
            }
            try context.save()
        }

        /// `configured: false` is the store of an app since closed.
        func makeStore(configured: Bool = true, stores: (() -> RouteStores)? = nil) -> ActiveRouteStore {
            let store = ActiveRouteStore(defaults: defaults, surfaces: surfaces, sites: sites, recorder: recorder,
                                         keys: Self.keys, stores: stores, now: { [unowned self] in clock })
            if configured { store.configure(context: context) }
            return store
        }
    }

    /// Both of a phone's stores, on the same preferences.
    @MainActor
    final class Phone {
        let business: Harness
        let businessSurfaces = FakeRouteSurfaces()
        let businessSites = FakeSiteWatching()
        let other: RouteOnly
        var role: String? = UserRole.business
        var otherIsOpen = true
        private(set) var stores: RouteStores!
        private(set) var otherStore: ActiveRouteStore!

        init() throws {
            business = try Harness()
            other = try RouteOnly(defaults: business.defaults)
            let businessStore = makeBusinessStore()
            otherStore = other.makeStore(configured: false, stores: { [unowned self] in stores })
            stores = RouteStores(business: businessStore, crew: { [unowned self] in otherIsOpen ? otherStore : nil },
                                 role: { [unowned self] in role })
        }

        private func makeBusinessStore() -> ActiveRouteStore {
            ActiveRouteStore(defaults: business.defaults, surfaces: businessSurfaces, sites: businessSites,
                             stores: { [unowned self] in stores }, now: { [unowned self] in business.clock })
        }

        func configure() {
            stores.business.configure(context: business.context)
            otherStore.configure(context: other.context)
        }

        func forgetCalls() {
            businessSurfaces.calls = []
            businessSites.watched = []
            other.surfaces.calls = []
            other.sites.watched = []
        }
    }

    // MARK: - A database with nothing but routes

    // Start, complete, undo, pass, skip, a relaunch, a route changed under
    // it, a departure, end: none of it may read a model the database lacks.
    @Test func aWholeRunNeedsOnlyTheRoutesOwnModels() throws {
        let r = try RouteOnly()
        let before = r.makeStore(configured: false)
        #expect(before.start(r.route))
        let stops = r.route.sortedStops
        let runID = try #require(before.runID)
        #expect(r.recorder.started.map(\.runID) == [runID])

        // The app is closed and opened again.
        let store = r.makeStore()
        #expect(store.runID == runID)
        #expect(r.surfaces.calls.last == "resume")
        r.clock += 600
        #expect(store.completeCurrentStop(expecting: stops[0].id, recordingServices: ["mow"]) == .advanced(nextStopIndex: 1))
        #expect(r.recorder.completed.first?.minutes == 10)
        #expect(r.recorder.completed.first?.runID == runID)
        #expect(stops[0].completedServiceIDs == ["mow"])
        #expect(store.undoOffer?.stopID == stops[0].id)
        #expect(store.undoLastCompletion(expecting: stops[0].id) == .undone)
        #expect(r.recorder.undone == [stops[0].id])
        #expect(stops[0].actualMinutes == 0)
        #expect(stops[0].completedServiceIDs.isEmpty)
        #expect(r.recorder.moved.map(\.progress.completedStops) == [1, 0])

        r.clock += 60
        #expect(store.completeCurrentStop(expecting: stops[0].id) == .advanced(nextStopIndex: 1))
        store.siteExited(stops[0].id.uuidString, at: r.clock + 5)
        #expect(r.recorder.departed == [stops[0].id])
        #expect(store.passCurrentStop(expecting: stops[1].id) == .advanced(nextStopIndex: 2))
        #expect(store.skipCurrentStop(expecting: stops[2].id, reason: "Gate locked") == .advanced(nextStopIndex: 3))
        #expect(r.recorder.passed.map(\.why) == [.belowTrigger, .cantService(reason: "Gate locked")])
        #expect(stops[2].cantServiceReason == "Gate locked")
        #expect(!store.canChangeRunDay)

        // The stop it's at is removed; a save runs validate().
        r.context.delete(stops[3])
        try r.context.save()
        store.validate()
        #expect(store.allStopsDone)
        #expect(r.recorder.moved.last?.progress.totalStops == 3)
        store.end()
        #expect(r.recorder.ended.map(\.runID) == [runID])
        #expect(!store.isActive)
        #expect(r.defaults.data(forKey: RouteOnly.keys.checkpoint) == nil)
        store.eraseAll()
    }

    @Test func aRouteDeletedUnderTheRunEndsItForTheRecorder() throws {
        let r = try RouteOnly()
        let store = r.makeStore()
        store.start(r.route)
        let runID = store.runID
        r.context.delete(r.route)
        try r.context.save()
        store.validate()
        #expect(!store.isActive)
        #expect(r.recorder.ended.map(\.runID) == [runID])
        #expect(r.recorder.ended.first?.progress.routeName == "Thursday")
    }

    // Work written on the record since completing refuses Undo.
    @Test func theRecorderSaysWhetherACompletionCanStillBeUndone() throws {
        let r = try RouteOnly()
        let store = r.makeStore()
        store.start(r.route)
        let stop = try #require(store.currentStopID)
        store.completeShownStop()
        r.recorder.changed = true
        #expect(store.undoOffer == nil)
        #expect(store.undoLastCompletion(expecting: stop) == .recordChanged)
        #expect(r.recorder.undone.isEmpty)
        #expect(store.currentStopIndex == 1)
    }

    // The store's file names no model but the route's: a fetch that fails
    // quietly would pass the test above.
    @Test func theStoreReadsNoOtherModel() throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "PlowR/Services/ActiveRouteStore.swift")
        let code = try String(contentsOf: file, encoding: .utf8).components(separatedBy: .newlines)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
        let own = ["PlowRoute", "RouteStop"]
        let others = PlowRApp.models.map { String(describing: $0) }.filter { !own.contains($0) }
            + ["ServiceLog", "TriggerChecks", "OneTapServices"]
        #expect(others.count > 10)
        for name in others {
            let hits = code.filter { $0.range(of: "\\b\(name)\\b", options: .regularExpression) != nil }
            #expect(hits.isEmpty, "\(name) belongs behind RouteRecorder")
        }
    }

    // MARK: - Refusing

    @Test func aRefusedCompletionChangesNothing() throws {
        let r = try RouteOnly()
        let store = r.makeStore()
        store.start(r.route)
        let stops = r.route.sortedStops
        r.clock += 300
        store.completeShownStop()
        r.clock += 5
        let checkpoint = try #require(r.defaults.data(forKey: RouteOnly.keys.checkpoint))
        let departures = store.departures
        #expect(!departures.isEmpty)
        let started = store.stopStartedAt
        r.recorder.refuses = true
        r.recorder.moved = []
        r.surfaces.calls = []

        #expect(store.completeCurrentStop(expecting: stops[1].id, recordingServices: ["mow"]) == .notRecorded)
        #expect(store.passCurrentStop(expecting: stops[1].id) == .notRecorded)
        #expect(store.skipCurrentStop(expecting: stops[1].id, reason: "Gate locked") == .notRecorded)
        #expect(store.currentStopID == stops[1].id)
        #expect(store.stopStartedAt == started)
        #expect(stops[1].actualMinutes == 0)
        #expect(stops[1].completedServiceIDs.isEmpty)
        #expect(stops[1].cantServiceReason.isEmpty && stops[1].cantServiceAt == nil)
        #expect(store.departures == departures)
        #expect(SiteDepartures.load(from: r.defaults, key: RouteOnly.keys.departures) == departures)
        #expect(r.defaults.data(forKey: RouteOnly.keys.checkpoint) == checkpoint)
        #expect(r.recorder.moved.isEmpty)
        #expect(r.surfaces.calls.isEmpty)
        // The stop before can still be undone.
        #expect(store.undoLastCompletion(expecting: stops[0].id) == .undone)
    }

    @Test func aRefusalIsSaidAndShowsNothingAsDone() throws {
        let r = try RouteOnly()
        let store = r.makeStore()
        store.start(r.route)
        r.recorder.refuses = true
        let stop = try #require(store.currentStopID)
        let reply = CompleteStopAction.siri(in: store, role: UserRole.crew)
        #expect(reply == .init(text: "PlowR couldn't save that, so the stop isn't marked done. Open PlowR and try again.",
                               completed: false))
        #expect(CompleteStopAction.controlCenter(stopID: stop, in: store, role: UserRole.crew) == reply.text)
        #expect(DoneTap.after(.notRecorded, canTextNext: true, undoOpen: true)
            == DoneTap.Then(showsNotSaved: true))
        #expect(NotifyAdvance.run(completing: stop, store: store) == .notSaved)
        #expect(StopNotSaved.text.contains("not marked done"))
        #expect(store.currentStopIndex == 0)
    }

    /// A Below Trigger check with a stop that can't be written down: said,
    /// and its note and photos aren't dropped.
    @Test func aRefusedPassKeepsItsCheck() throws {
        let h = try ActiveRouteStoreTests.Harness(stopCount: 2)
        let recorder = StandInRecorder()
        recorder.refuses = true
        let store = ActiveRouteStore(defaults: h.defaults, surfaces: FakeRouteSurfaces(), sites: FakeSiteWatching(),
                                     recorder: recorder, now: { h.clock })
        store.configure(context: h.context)
        store.start(h.route)
        let stop = try #require(store.currentStop)
        #expect(TriggerChecks.passBelowTrigger(stop, of: h.clients[0], store: store, routeName: "", operatorID: "op",
                                               note: "An inch", photos: [], in: h.context, now: h.clock) == .notSaved)
        #expect(store.currentStopID == stop.id)
        #expect(try h.context.fetch(FetchDescriptor<TriggerCheck>()).map(\.note) == ["An inch"])
    }

    /// The check held for the stop before is let go only once the recorder
    /// has taken the next one: a refusal leaves its Undo whole.
    @Test func aRefusalLeavesTheHeldCheckAlone() throws {
        let h = try ActiveRouteStoreTests.Harness(stopCount: 3)
        let recorder = RefusingBusinessRecorder()
        let store = ActiveRouteStore(defaults: h.defaults, surfaces: FakeRouteSurfaces(), sites: FakeSiteWatching(),
                                     recorder: recorder, now: { h.clock })
        store.configure(context: h.context)
        store.start(h.route)
        let stop = try #require(store.currentStop)
        recorder.refuses = true
        #expect(TriggerChecks.passBelowTrigger(stop, of: h.clients[0], store: store, routeName: "", operatorID: "op",
                                               note: "An inch", photos: [], in: h.context, now: h.clock) == .notSaved)
        recorder.refuses = false
        store.completeCurrentStop(expecting: stop.id)
        h.clock += 5
        recorder.refuses = true
        let next = try #require(store.currentStopID)
        #expect(store.completeCurrentStop(expecting: next) == .notRecorded)
        #expect(try h.context.fetchCount(FetchDescriptor<TriggerCheck>()) == 1)
        #expect(store.undoOffer?.stopID == stop.id)
        #expect(store.undoLastCompletion(expecting: stop.id) == .undone)
        #expect(try h.context.fetchCount(FetchDescriptor<TriggerCheck>()) == 1)
        // Taken, it goes with the completion that can't be undone any more.
        recorder.refuses = false
        store.completeCurrentStop(expecting: stop.id)
        store.completeCurrentStop(expecting: next)
        #expect(try h.context.fetchCount(FetchDescriptor<TriggerCheck>()) == 0)
    }

    // MARK: - Two stores on one phone

    @Test func theBusinessKeepsTheKeysItAlwaysHad() {
        #expect(ActiveRouteStore.StorageKeys.business.checkpoint == "activeRouteCheckpoint")
        #expect(ActiveRouteStore.StorageKeys.business.departures == "siteDepartures")
    }

    @Test func neitherStoreTouchesTheOthersSavedRun() throws {
        let p = try Phone()
        // The business's run, saved by an app since closed.
        let closed = p.business.makeClosedAppStore()
        for (i, stop) in p.business.route.sortedStops.enumerated() {
            stop.latitude = 44 + Double(i) / 100
            stop.longitude = -80
        }
        closed.start(p.business.route)
        closed.completeShownStop()
        let defaults = p.business.defaults
        // Not configured, so it wrote no record; a departure as if it had.
        SiteDepartures.save([PendingDeparture(runID: UUID(), stopID: UUID(), completedAt: p.business.clock,
                                              latitude: 44, longitude: -80)], to: defaults)
        let checkpoint = try #require(defaults.data(forKey: ActiveRouteStore.checkpointKey))
        let departures = try #require(defaults.data(forKey: SiteDepartures.key))
        func untouched() -> Bool {
            defaults.data(forKey: ActiveRouteStore.checkpointKey) == checkpoint
                && defaults.data(forKey: SiteDepartures.key) == departures
        }

        let other = p.other.makeStore()                  // restore(), nothing saved
        #expect(!other.isActive && other.departures.isEmpty)
        #expect(untouched())
        other.validate()
        other.start(p.other.route)
        other.completeShownStop()
        #expect(untouched())
        let othersOwn = try #require(defaults.data(forKey: RouteOnly.keys.checkpoint))
        #expect(defaults.data(forKey: RouteOnly.keys.departures) != nil)

        // And the other way.
        let business = p.business.makeStore()
        #expect(business.isActive)
        business.eraseAll()
        #expect(defaults.data(forKey: ActiveRouteStore.checkpointKey) == nil)
        #expect(defaults.data(forKey: RouteOnly.keys.checkpoint) == othersOwn)
        #expect(defaults.data(forKey: RouteOnly.keys.departures) != nil)
        other.eraseAll()
        #expect(defaults.data(forKey: RouteOnly.keys.checkpoint) == nil)
        #expect(defaults.data(forKey: RouteOnly.keys.departures) == nil)
    }

    // An idle store clears every Live Activity at launch and replaces the
    // watched areas on every save.
    @Test func aStoreThatIsntLiveTouchesNothingOutsideIt() throws {
        let p = try Phone()
        p.role = UserRole.crew
        p.configure()                                    // both restore, with nothing saved
        #expect(p.businessSurfaces.calls.isEmpty && p.businessSites.watched.isEmpty)
        #expect(p.other.surfaces.calls == ["clear"] && !p.other.sites.watched.isEmpty)

        #expect(p.otherStore.start(p.other.route))
        p.forgetCalls()
        p.stores.business.validate()
        p.stores.business.sceneBecameActive()
        p.stores.business.eraseAll()
        try p.business.context.save()
        #expect(p.businessSurfaces.calls.isEmpty && p.businessSites.watched.isEmpty)

        // The other one, on a phone back in its business.
        p.role = UserRole.business
        p.forgetCalls()
        p.otherStore.sceneBecameActive()
        p.otherStore.completeShownStop()
        p.otherStore.end()
        p.otherStore.eraseAll()
        #expect(p.other.surfaces.calls.isEmpty && p.other.sites.watched.isEmpty)
        #expect(p.other.recorder.completed.count == 1)   // its own run went on
        p.stores.business.start(p.business.route)
        #expect(p.businessSurfaces.calls == ["start"] && !p.businessSites.watched.isEmpty)
    }

    // A run saved by a closed app comes back in the store that isn't live,
    // and still shows nothing.
    @Test func aRunRestoredInTheStoreThatIsntLiveShowsNothing() throws {
        let p = try Phone()
        p.business.makeClosedAppStore().start(p.business.route)
        p.role = UserRole.crew
        p.configure()
        #expect(p.stores.business.isActive)
        p.stores.business.completeShownStop()
        p.stores.business.end()
        #expect(p.businessSurfaces.calls.isEmpty && p.businessSites.watched.isEmpty)
    }

    @Test func onlyOneStoreRunsARouteAtATime() throws {
        let p = try Phone()
        p.configure()
        #expect(p.stores.business.start(p.business.route))
        p.forgetCalls()
        let stop = p.other.route.sortedStops[0]
        stop.actualMinutes = 9
        #expect(!p.otherStore.start(p.other.route))
        #expect(!p.otherStore.isActive)
        #expect(stop.actualMinutes == 9)                 // not cleared for a run that didn't start
        #expect(p.other.recorder.started.isEmpty)
        p.stores.business.end()
        #expect(p.otherStore.start(p.other.route))
        #expect(!p.stores.business.start(p.business.route))
        #expect(!p.stores.business.isActive)
        // Its own run is replaced, as ever.
        #expect(p.otherStore.start(p.other.route))
    }

    /// A run saved and not restored yet (its database couldn't be read)
    /// still comes back: the other store starts none meanwhile.
    @Test(arguments: [true, false])
    func aSavedRunNotRestoredYetStillCounts(isBusinesss: Bool) throws {
        let p = try Phone()
        if isBusinesss {
            p.business.makeClosedAppStore().start(p.business.route)
            p.otherStore.configure(context: p.other.context)
            #expect(!p.stores.business.isActive && p.stores.business.hasRun)
            #expect(!p.otherStore.start(p.other.route))
            // Restored, and ended: now it may.
            p.stores.business.configure(context: p.business.context)
            p.stores.business.end()
            #expect(p.otherStore.start(p.other.route))
        } else {
            p.other.makeStore(configured: false).start(p.other.route)
            p.stores.business.configure(context: p.business.context)
            p.role = UserRole.crew
            #expect(!p.stores.business.start(p.business.route))
            // In business mode it can neither come back nor be ended: it
            // waits, and stops nothing.
            p.role = UserRole.business
            p.otherStore.configure(context: p.other.context)
            #expect(!p.otherStore.isActive && p.otherStore.hasRun)
            #expect(p.stores.business.start(p.business.route))
            p.stores.business.end()
            p.role = UserRole.crew
            // Closed, its run can't come back for now: the business goes on.
            p.otherIsOpen = false
            #expect(p.stores.business.start(p.business.route))
        }
    }

    /// Both saved: the business's comes back, and the other waits its turn.
    @Test func twoSavedRunsNeverRunAtOnce() throws {
        let p = try Phone()
        p.business.makeClosedAppStore().start(p.business.route)
        p.other.makeStore(configured: false).start(p.other.route)
        p.otherStore.configure(context: p.other.context)
        #expect(!p.otherStore.isActive && p.otherStore.hasRun)
        p.stores.business.configure(context: p.business.context)
        #expect(p.stores.business.isActive)
        p.otherStore.validate()
        #expect(!p.otherStore.isActive)
        p.stores.business.end()
        // And until the phone is in crew mode, where its screens are.
        p.otherStore.validate()
        #expect(!p.otherStore.isActive && p.otherStore.hasRun)
        p.role = UserRole.crew
        p.otherStore.validate()
        #expect(p.otherStore.isActive)
    }

    @Test func aStorePutAwayKeepsItsRunForLater() throws {
        let r = try RouteOnly()
        let store = r.makeStore()
        store.start(r.route)
        store.completeShownStop()
        let runID = store.runID
        let departures = store.departures
        #expect(!departures.isEmpty)
        store.putAway()
        #expect(!store.isOpen && !store.isActive && store.hasRun)
        #expect(r.surfaces.calls.last == "clear" && r.sites.ids.isEmpty)
        #expect(r.recorder.ended.isEmpty && r.recorder.dropped.isEmpty)
        try r.context.save()                             // no longer its database
        #expect(!store.isActive)
        store.configure(context: r.context)
        #expect(store.runID == runID && store.currentStopIndex == 1)
        #expect(store.departures == departures)
    }

    @Test func aSavedRunThatCantComeBackIsSaid() throws {
        let r = try RouteOnly()
        let closed = r.makeStore(configured: false)
        closed.start(r.route)
        let runID = try #require(closed.runID)
        r.context.delete(r.route)
        try r.context.save()
        #expect(!r.makeStore().hasRun)
        #expect(r.recorder.dropped == [runID])
    }

    /// A stop passed says when it became current and what GPS saw there.
    @Test func aPassSaysTheTimesAtTheStop() throws {
        let r = try RouteOnly()
        let store = r.makeStore()
        store.start(r.route)
        let start = r.clock
        store.siteEntered(r.route.sortedStops[0].id.uuidString, at: start + 60)
        r.clock += 300
        store.passCurrentStop(expecting: try #require(store.currentStopID))
        r.clock += 40
        store.passCurrentStop(expecting: try #require(store.currentStopID))
        let passes = r.recorder.passes
        #expect(passes.map(\.startedAt) == [start, start + 300])
        #expect(passes.map(\.passedAt) == [start + 300, start + 340])
        #expect(passes.map(\.site.arrivedAt) == [start + 60, nil])
        #expect(passes.allSatisfy { $0.runID == store.runID })
    }

    @Test func crewModesKeysAreItsOwn() {
        let crew = ActiveRouteStore.StorageKeys.crew
        let business = ActiveRouteStore.StorageKeys.business
        #expect(crew.checkpoint != business.checkpoint && crew.departures != business.departures)
    }

    @Test func whichStoreIsLive() throws {
        let p = try Phone()
        for role in [UserRole.business, UserRole.client, "", nil] as [String?] {
            p.role = role
            #expect(p.stores.live === p.stores.business)
        }
        p.role = UserRole.crew
        #expect(p.stores.live === p.otherStore)
        #expect(p.stores.isLive(p.otherStore) && !p.stores.isLive(p.stores.business))
        p.otherIsOpen = false
        #expect(p.stores.live === p.stores.business)
    }

    // The app has only the business's store so far: it is live whatever role
    // is stored, and nothing else can be running.
    @Test func theAppsOwnStoreIsAlwaysLive() {
        for role in [UserRole.business, UserRole.crew, UserRole.client, "", nil] as [String?] {
            let stores = RouteStores(business: .shared, role: { role })
            #expect(stores.isLive(.shared))
            #expect(!stores.isAnotherRunning(than: .shared))
        }
        #expect(RouteStores.shared.business === ActiveRouteStore.shared)
        #expect(RouteStores.shared.live === ActiveRouteStore.shared)
    }

    // MARK: - Siri and Control Center

    @Test func whoRunsRoutes() {
        #expect(UserRole.runsRoutes(UserRole.business))
        #expect(UserRole.runsRoutes(UserRole.crew))
        #expect(!UserRole.runsRoutes(UserRole.client))
        #expect(!UserRole.runsRoutes(""))
        #expect(!UserRole.runsRoutes(nil))
    }

    @Test func siriActsOnTheStoreOfTheRole() throws {
        let p = try Phone()
        p.configure()
        p.role = UserRole.crew
        p.otherStore.start(p.other.route)
        #expect(NotifyNextAction.siri(in: p.stores, role: UserRole.crew).stopID == p.other.route.sortedStops[0].id)
        #expect(CompleteStopAction.siri(in: p.stores, role: UserRole.crew).text == "Place 0 is done. Next: Place 1.")
        p.other.clock += 10
        #expect(CompleteStopAction.controlCenter(stopID: p.other.route.sortedStops[1].id, in: p.stores,
                                                 role: UserRole.crew) == nil)
        #expect(p.otherStore.currentStopIndex == 2)
        #expect(p.business.clients.allSatisfy { $0.totalVisits == 0 })
    }

    // A phone in crew mode with no store open, or in no role that runs
    // routes, never reaches the business's route.
    @Test(arguments: [UserRole.crew, UserRole.client, "", nil] as [String?])
    func noOtherRoleReachesTheBusinesssRoute(role: String?) throws {
        let p = try Phone()
        p.otherIsOpen = false
        p.role = role
        for stop in p.business.route.sortedStops { stop.clientPhone = "555-0100" }
        p.configure()
        p.stores.business.start(p.business.route)
        let shown = try #require(p.stores.business.currentStopID)
        #expect(CompleteStopAction.siri(in: p.stores, role: role) == .init(text: "No route is in progress.", completed: false))
        #expect(CompleteStopAction.controlCenter(stopID: shown, in: p.stores, role: role) == nil)
        #expect(NotifyNextAction.siri(in: p.stores, role: role) == .init(text: "No route is in progress.", stopID: nil))
        #expect(p.stores.business.currentStopIndex == 0)
        #expect(p.business.clients.allSatisfy { $0.totalVisits == 0 })
    }

    @Test func aBusinessReachesItsOwnRouteThroughTheStores() throws {
        let p = try Phone()
        p.configure()
        p.stores.business.start(p.business.route)
        #expect(CompleteStopAction.siri(in: p.stores, role: UserRole.business)
            == .init(text: "Client 0 is done. Next: Client 1.", completed: true))
        #expect(p.business.clients[0].totalVisits == 1)
        #expect(NotifyNextAction.siri(in: p.stores, role: UserRole.business).text == "Client 1 has no phone number in PlowR.")
    }
}

/// The business's recorder, made to refuse.
private final class RefusingBusinessRecorder: RouteRecorder {
    private let business = BusinessRecorder()
    var refuses = false

    func complete(_ work: CompletedStop, in context: ModelContext?) -> RecordOutcome {
        refuses ? .refused : business.complete(work, in: context)
    }
    func pass(_ work: PassedStop, in context: ModelContext?) -> Bool { !refuses && business.pass(work, in: context) }
    func departed(run: UUID, stop: UUID, at time: Date, in context: ModelContext?) -> Bool {
        business.departed(run: run, stop: stop, at: time, in: context)
    }
    func contradictedCheck(at stop: UUID, run: UUID?, in context: ModelContext) -> (any ContradictedCheck)? {
        business.contradictedCheck(at: stop, run: run, in: context)
    }
    func deleteCheck(_ id: UUID, in context: ModelContext) -> Bool { business.deleteCheck(id, in: context) }
    func hasRecorded(run: UUID, in context: ModelContext) -> Bool? { business.hasRecorded(run: run, in: context) }
    func runStarted(_ run: RunPosition) { business.runStarted(run) }
    func runMoved(_ run: RunPosition) { business.runMoved(run) }
    func runEnded(_ run: RunPosition) { business.runEnded(run) }
    func savedRunDropped(_ run: UUID, at time: Date) { business.savedRunDropped(run, at: time) }
}
