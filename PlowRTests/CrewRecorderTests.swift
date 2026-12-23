import Foundation
import SwiftData
import Testing
@testable import PlowR

/// A helper's run of a shared route: what it writes, and what it never does.
@MainActor
struct CrewRecorderTests {
    /// The helper's three-model store with one route, and crew mode's route
    /// store on it, recording into an outbox in a temporary folder.
    @MainActor
    final class Harness {
        let work = CrewOutboxTests.Harness()
        let container: ModelContainer
        let context: ModelContext
        let route: PlowRoute
        let mowing = ServiceItem(name: "Mowing", category: "lawn", unitType: "flat", pricePerUnit: 0, operatorID: "op")
        let defaults: UserDefaults
        let suite = "CrewRecorderTests-\(UUID().uuidString)"
        let surfaces = FakeRouteSurfaces()
        let sites = FakeSiteWatching()
        var writer: CrewWriter?
        var outbox: CrewOutbox { work.outbox }

        init(stopCount: Int = 3) throws {
            container = try CrewHelperStore.inMemory()
            context = container.mainContext
            defaults = try #require(UserDefaults(suiteName: suite))
            writer = work.writer
            context.insert(mowing)
            route = PlowRoute(name: "Monday", operatorID: "op")
            context.insert(route)
            for i in 0..<stopCount {
                let stop = i == 2 ? RouteStop(order: i, customName: "Church lot", customAddress: "2 Main St")
                    : RouteStop(order: i, client: Client(name: "Pat \(i)", phone: "", address: "\(i) Elm St", operatorID: "op"))
                stop.latitude = 43 + Double(i) / 100
                stop.longitude = -71
                stop.route = route
                context.insert(stop)
            }
            try context.save()
        }

        func makeStore() -> ActiveRouteStore {
            let store = ActiveRouteStore(
                defaults: defaults, surfaces: surfaces, sites: sites,
                recorder: CrewRecorder(outbox: outbox, appVersion: "2.2.0", writer: { [unowned self] in writer }),
                keys: .crew, savesAtStart: true, now: { [unowned self] in work.now })
            store.configure(context: context)
            return store
        }

        func reports() -> [CrewStopReport] { outbox.entries().compactMap(\.report) }
        func report(_ stop: RouteStop) -> CrewStopReport? { reports().first { $0.stopID == stop.id.uuidString } }
        func entry(_ stop: RouteStop) -> CrewOutboxEntry? {
            outbox.entries().first { $0.report?.stopID == stop.id.uuidString }
        }
        func run() -> CrewRun? { outbox.entries().compactMap(\.run).first }

        func finish() {
            work.finish()
            defaults.removePersistentDomain(forName: suite)
        }
    }

    @Test func aWholeRunIsInTheOutbox() throws {
        let h = try Harness()
        defer { h.finish() }
        let store = h.makeStore()
        let stops = h.route.sortedStops
        let start = h.work.now
        #expect(store.start(h.route))
        #expect(h.run()?.routeName == "Monday" && h.run()?.totalStops == 3)
        #expect(h.run()?.currentStopID == stops[0].id.uuidString)

        store.siteEntered(stops[0].id.uuidString, at: start + 60)
        h.work.now += 660
        #expect(store.completeCurrentStop(expecting: stops[0].id, recordingServices: [h.mowing.id.uuidString, "gone"])
            == .advanced(nextStopIndex: 1))
        let done = try #require(h.report(stops[0]))
        #expect(done.outcome == .done && done.minutes == 10)
        #expect(done.startedAt == start && done.finishedAt == start + 660 && done.arrivedAt == start + 60)
        #expect(done.completedServiceIDs == [h.mowing.id.uuidString])   // only what the catalog has
        #expect(done.quantities == [""] && done.serviceNames == ["Mowing"] && done.revision == 1)
        #expect(done.clientID == stops[0].clientID.uuidString && done.address == "0 Elm St")
        #expect(done.routeID == h.route.id.uuidString && done.memberID == "_me" && done.appVersion == "2.2.0")
        #expect(h.entry(stops[0])?.state == .held)
        #expect(h.run()?.completedCount == 1)

        // Its name is as the run started.
        h.route.name = "Tuesday"
        h.work.now += 120
        #expect(store.skipCurrentStop(expecting: stops[1].id, reason: "Gate locked") == .advanced(nextStopIndex: 2))
        let skipped = try #require(h.report(stops[1]))
        #expect(skipped.outcome == .cantService && skipped.cantServiceReason == "Gate locked")
        #expect(skipped.minutes == 0 && skipped.startedAt == start + 660 && skipped.finishedAt == start + 780)
        #expect(h.entry(stops[0])?.state == .waiting && h.entry(stops[1])?.state == .waiting)

        h.work.now += 10
        #expect(store.passCurrentStop(expecting: stops[2].id) != .notRecorded)
        let below = try #require(h.report(stops[2]))
        #expect(below.outcome == .belowTrigger && below.cantServiceReason.isEmpty)
        #expect(below.clientID.isEmpty && below.clientName == "Church lot")   // no client of the business's
        store.end()
        let run = try #require(h.run())
        #expect(run.endedAt == h.work.now && run.completedCount == 3 && run.currentStopID.isEmpty)
        #expect(run.routeName == "Monday" && run.startedAt == start)
        #expect(h.outbox.toSend(as: h.work.writer).count == 4)
    }

    /// The last stop's completion can't be undone, so it isn't held.
    @Test func theLastStopIsNotHeld() throws {
        let h = try Harness(stopCount: 1)
        defer { h.finish() }
        let store = h.makeStore()
        store.start(h.route)
        store.completeShownStop()
        #expect(h.reports().count == 1)
        #expect(h.outbox.entries().allSatisfy { $0.state == .waiting })
    }

    // MARK: Refusing

    /// A full disk, or not knowing who this is: the stop stays current.
    @Test(arguments: [true, false])
    func aStopWithNoReportNeverShowsAsDone(_ isFull: Bool) throws {
        let h = try Harness()
        defer { h.finish() }
        let store = h.makeStore()
        store.start(h.route)
        let stop = h.route.sortedStops[0]
        if isFull { h.work.isFull = true } else { h.writer = nil }
        #expect(store.completeCurrentStop(expecting: stop.id, recordingServices: [h.mowing.id.uuidString]) == .notRecorded)
        #expect(store.passCurrentStop(expecting: stop.id) == .notRecorded)
        #expect(store.skipCurrentStop(expecting: stop.id, reason: "Gate locked") == .notRecorded)
        #expect(store.currentStopID == stop.id)
        #expect(stop.actualMinutes == 0 && stop.completedServiceIDs.isEmpty && stop.cantServiceReason.isEmpty)
        #expect(h.reports().isEmpty)
        // Room again.
        h.work.isFull = false
        h.writer = h.work.writer
        #expect(store.completeCurrentStop(expecting: stop.id) == .advanced(nextStopIndex: 1))
        #expect(h.reports().count == 1)
    }

    /// The stop changed under the button: nothing is written for either.
    @Test func aStopThatIsNotCurrentWritesNothing() throws {
        let h = try Harness()
        defer { h.finish() }
        let store = h.makeStore()
        store.start(h.route)
        _ = store.completeCurrentStop(expecting: h.route.sortedStops[1].id)
        #expect(store.currentStopIndex == 0)
        #expect(h.reports().isEmpty)
    }

    // MARK: Undo

    @Test func undoTakesTheReportBack() throws {
        let h = try Harness()
        defer { h.finish() }
        let store = h.makeStore()
        store.start(h.route)
        let stop = h.route.sortedStops[0]
        store.completeCurrentStop(expecting: stop.id, recordingServices: [h.mowing.id.uuidString])
        // Leaving isn't work: Undo still can.
        store.siteExited(stop.id.uuidString, at: h.work.now + 5)
        #expect(h.report(stop)?.leftAt == h.work.now + 5)
        #expect(h.entry(stop)?.state == .held)
        #expect(store.undoLastCompletion(expecting: stop.id) == .undone)
        #expect(h.reports().isEmpty)
        #expect(stop.completedServiceIDs.isEmpty)
        #expect(h.run()?.completedCount == 0)
    }

    /// The receipt comes before the phone leaves the area, as it often does.
    @Test func aDepartureAfterTheReceiptIsStillReported() throws {
        let h = try Harness()
        defer { h.finish() }
        let store = h.makeStore()
        store.start(h.route)
        let stop = h.route.sortedStops[0]
        store.completeCurrentStop(expecting: stop.id)
        h.work.now += 31
        let name = try #require(h.entry(stop)?.name)
        try h.work.confirm(name)
        try h.outbox.markReceived(report: name, as: h.work.writer)
        #expect(h.entry(stop)?.state == .received)
        h.work.now += 60
        store.siteExited(stop.id.uuidString, at: h.work.now)
        #expect(h.report(stop)?.leftAt == h.work.now && h.report(stop)?.revision == 2)
        #expect(h.outbox.toSend(as: h.work.writer).contains { $0.name == name })
        #expect(h.outbox.isWithBusiness(stop.id, run: store.runID))
    }

    @Test func whenUndoIsOverTheReportMayBeSent() throws {
        let h = try Harness()
        defer { h.finish() }
        let store = h.makeStore()
        store.start(h.route)
        let stop = h.route.sortedStops[0]
        store.completeCurrentStop(expecting: stop.id)
        #expect(!h.outbox.toSend(as: h.work.writer).contains { $0.report != nil })
        h.work.now += 31
        #expect(store.undoLastCompletion(expecting: stop.id) != .undone)
        #expect(h.outbox.toSend(as: h.work.writer).contains { $0.report != nil })
    }

    @Test(arguments: [true, false])
    func workAddedSinceRefusesUndo(_ isPhoto: Bool) throws {
        let h = try Harness()
        defer { h.finish() }
        let store = h.makeStore()
        store.start(h.route)
        let stop = h.route.sortedStops[0]
        store.completeCurrentStop(expecting: stop.id)
        let name = try #require(h.entry(stop)?.name)
        if isPhoto {
            try h.outbox.add(h.work.photo(report: name), picture: Data([9]), by: h.work.writer)
        } else {
            try h.outbox.edit(report: name, by: h.work.writer) { $0.notes = "Ice" }
        }
        #expect(store.undoLastCompletion(expecting: stop.id) == .recordChanged)
        #expect(h.reports().count == 1)
    }

    // MARK: Record Job

    private func open(_ h: Harness, _ store: ActiveRouteStore, at stop: RouteStop) -> CrewJobAtStop {
        CrewJobAtStop(at: stop, run: store.runID, catalog: [h.mowing], outbox: h.outbox)
    }

    private func enter(_ h: Harness, _ store: ActiveRouteStore, _ change: (inout CrewJobForm) -> Void) throws -> CrewJobSaving.Outcome {
        let stop = try #require(store.currentStop)
        let job = open(h, store, at: stop)
        var form = job.form
        change(&form)
        return CrewJobSaving.save(form, in: job, store: store, outbox: h.outbox)
    }

    /// What Record Job was told is in the report Done writes, and still on
    /// the form after Undo.
    @Test func whatIsEnteredGoesInTheReport() throws {
        let h = try Harness()
        defer { h.finish() }
        h.mowing.unitType = "perUnit"
        h.mowing.unitLabel = "bags"
        let store = h.makeStore()
        store.start(h.route)
        let stop = h.route.sortedStops[0]
        #expect(try enter(h, store) {
            $0.toggle($0.services[0])
            $0.quantities[h.mowing.id.uuidString] = " 4 "
            $0.newItem = "Moved a branch"
            $0.notes = "Gate was open"
        } == .saved)
        #expect(h.reports().isEmpty)   // not done yet
        #expect(stop.completedServiceIDs == [h.mowing.id.uuidString])
        // A long-run Continue restarts the timer: what was entered stays.
        h.work.now += 13 * 3_600
        store.checkLongRun()
        store.continueLongRun()
        store.completeCurrentStop(expecting: stop.id)
        for _ in 0..<2 {
            let report = try #require(h.report(stop))
            #expect(report.completedServiceIDs == [h.mowing.id.uuidString] && report.quantities == ["4"])
            #expect(report.customItemNames == ["Moved a branch"] && report.notes == "Gate was open")
            #expect(store.undoLastCompletion(expecting: stop.id) == .undone)
            let form = CrewJobSaving.form(for: stop, run: store.runID, catalog: [h.mowing], outbox: h.outbox)
            #expect(form.quantities.values.sorted() == ["4"] && form.customItemNames == ["Moved a branch"])
            store.completeCurrentStop(expecting: stop.id)
        }
        // Nothing of it is left for the next run.
        store.end()
        #expect(h.outbox.files.readDrafts().isEmpty)
    }

    @Test func aJobThatCantBeKeptChangesNothing() throws {
        let h = try Harness()
        defer { h.finish() }
        let store = h.makeStore()
        store.start(h.route)
        h.work.isFull = true
        #expect(try enter(h, store) { $0.toggle($0.services[0]); $0.notes = "Ice" } == .notSaved)
        #expect(h.route.sortedStops[0].completedServiceIDs.isEmpty && h.route.sortedStops[0].completedNotes.isEmpty)
        h.work.isFull = false
        // The route moved on under the form.
        let job = open(h, store, at: h.route.sortedStops[1])
        #expect(CrewJobSaving.save(job.form, in: job, store: store, outbox: h.outbox) == .stopChanged)
        // With nothing on the form, nothing is said to be lost.
        #expect(store.jobsEntered(in: h.outbox) == CrewEnteredJobs())
    }

    /// Back at a done stop, Record Job opens with what was recorded, and its
    /// Save is what counts: a count changed, one thing added, one taken off.
    @Test func recordJobAtAStopDoneBeforeReplacesItsWork() throws {
        let h = try Harness()
        defer { h.finish() }
        let edging = ServiceItem(name: "Edging", category: "lawn", unitType: "perUnit", pricePerUnit: 0, operatorID: "op")
        edging.unitLabel = "yards"
        h.context.insert(edging)
        let store = h.makeStore()
        let stop = try backAtTheFirstStop(h, store)
        var first = try #require(h.report(stop))
        let job = CrewJobAtStop(at: stop, run: store.runID, catalog: [h.mowing, edging], outbox: h.outbox)
        var form = job.form
        #expect(form.isTicked(try #require(form.services.first { $0.name == "Mowing" })))
        for service in form.services { form.toggle(service) }   // mowing off, edging on
        form.quantities[edging.id.uuidString] = "12"
        form.newItem = "Raked"
        #expect(CrewJobSaving.save(form, in: job, store: store, outbox: h.outbox) == .saved)
        store.completeCurrentStop(expecting: stop.id)
        let report = try #require(h.report(stop))
        #expect(report.completedServiceIDs == [edging.id.uuidString] && report.quantities == ["12"])
        #expect(report.customItemNames == ["Raked"])
        #expect(report.minutes == first.minutes && report.finishedAt == first.finishedAt)
        #expect(store.undoLastCompletion(expecting: stop.id) == .undone)
        first.revision = 3
        #expect(h.report(stop) == first)
    }

    /// What was entered on the first visit isn't put over an edit made since.
    @Test func whatWasEnteredOnTheFirstVisitIsNotUsedAgain() throws {
        let h = try Harness()
        defer { h.finish() }
        let store = h.makeStore()
        store.start(h.route)
        #expect(try enter(h, store) { $0.toggle($0.services[0]); $0.newItem = "Raked" } == .saved)
        let stop = try backAtTheFirstStop(h, store, isStarted: true)
        let name = try #require(h.entry(stop)?.name)
        try h.outbox.edit(report: name, by: h.work.writer) { $0.customItemNames = ["Swept"] }
        store.completeCurrentStop(expecting: stop.id)
        #expect(h.report(stop)?.customItemNames == ["Swept"])
        #expect(h.report(stop)?.completedServiceIDs == [h.mowing.id.uuidString])
    }

    private func work(_ h: Harness, _ store: ActiveRouteStore) throws -> CrewVisitWork {
        CrewVisitWork(at: try #require(store.currentStop), run: store.runID, startedAt: store.stopStartedAt, outbox: h.outbox)
    }

    /// What the button names, and Done as the button does it.
    private func done(_ h: Harness, _ store: ActiveRouteStore) throws -> [String] {
        let stop = try #require(store.currentStop)
        let named = CrewDoneButton.services(at: stop, work: try work(h, store), catalog: [h.mowing])
        // Also handed the expected service, as by a button drawn earlier.
        #expect(store.completeCurrentStop(expecting: stop.id, recordingServices: [h.mowing.id.uuidString]) != .notRecorded)
        return named.map(\.name)
    }

    /// A saved form is what was done: Done names and adds no service.
    @Test func doneAddsNothingToASavedForm() throws {
        let h = try Harness()
        defer { h.finish() }
        let stop = h.route.sortedStops[0]
        StopServices.setForThisRoute([h.mowing.id.uuidString], on: stop)
        let store = h.makeStore()
        store.start(h.route)
        #expect(CrewDoneButton.services(at: stop, work: try work(h, store), catalog: [h.mowing]).map(\.name) == ["Mowing"])
        #expect(try enter(h, store) { $0.newItem = "Cleared the drain" } == .saved)
        #expect(try done(h, store) == [])
        #expect(h.report(stop)?.completedServiceIDs == [] && h.report(stop)?.quantities == [])
        #expect(h.report(stop)?.customItemNames == ["Cleared the drain"])
        // Back by Undo, the form still counts.
        #expect(store.undoLastCompletion(expecting: stop.id) == .undone)
        #expect(try done(h, store) == [])
        #expect(h.report(stop)?.completedServiceIDs == [])
    }

    @Test func untickingEverythingOnAReturnVisitIsKept() throws {
        let h = try Harness()
        defer { h.finish() }
        let store = h.makeStore()
        let stop = try backAtTheFirstStop(h, store)
        StopServices.setForThisRoute([h.mowing.id.uuidString], on: stop)
        #expect(h.report(stop)?.completedServiceIDs == [h.mowing.id.uuidString])
        #expect(try enter(h, store) { $0.toggle($0.services[0]) } == .saved)
        #expect(stop.completedServiceIDs.isEmpty)
        #expect(try work(h, store).mayPass == false)   // the change would be dropped
        #expect(try done(h, store) == [])
        #expect(h.report(stop)?.completedServiceIDs == [])
    }

    /// Work entered hides Can't Service and Below Trigger. A note alone
    /// doesn't, as their report carries it, nor does a form saved empty.
    @Test func aStopWithSomethingEnteredIsNotPassed() throws {
        let h = try Harness()
        defer { h.finish() }
        let store = h.makeStore()
        store.start(h.route)
        #expect(try work(h, store).mayPass)
        #expect(try enter(h, store) { $0.newItem = "Raked" } == .saved)
        #expect(try work(h, store).mayPass == false)
        #expect(try enter(h, store) { $0.removeItem("Raked"); $0.notes = "Ice" } == .saved)
        #expect(try work(h, store).mayPass)
        #expect(store.stopsEntered(in: h.outbox).map(\.clientName) == ["Pat 0"])
        #expect(try enter(h, store) { $0.notes = ""; $0.toggle($0.services[0]) } == .saved)
        #expect(try work(h, store).mayPass == false)
        #expect(try enter(h, store) { $0.toggle($0.services[0]) } == .saved)
        #expect(try work(h, store).mayPass)
        #expect(store.stopsEntered(in: h.outbox).isEmpty)
    }

    /// Ending the route, or losing it, drops a job entered and not done: it
    /// is named, until its stop is done.
    @Test(arguments: [true, false])
    func anEnteredJobIsNamedWhenTheRouteEnds(_ isUnshared: Bool) throws {
        let h = try Harness()
        defer { h.finish() }
        let store = h.makeStore()
        store.start(h.route)
        func entered() -> [String] { store.stopsEntered(in: h.outbox).map(\.clientName) }
        #expect(try enter(h, store) { $0.toggle($0.services[0]) } == .saved)
        #expect(entered() == ["Pat 0"])
        store.completeShownStop()
        #expect(entered().isEmpty)
        #expect(try enter(h, store) { $0.newItem = "Raked" } == .saved)
        #expect(entered() == ["Pat 1"])
        #expect(CrewRunCopy.endText(notDone: store.stopsAhead.map(\.clientName), entered: entered())
            .contains("The job you entered at Pat 1 won't be sent"))
        // Undo goes back a stop; the job at the next is still not done.
        #expect(store.undoLastCompletion(expecting: h.route.sortedStops[0].id) == .undone)
        #expect(entered() == ["Pat 0", "Pat 1"])
        store.completeShownStop()
        if isUnshared {
            h.context.delete(h.route)
            try h.context.save()
            store.validate()
        } else {
            store.end()
        }
        #expect(!store.isActive)
        #expect(h.outbox.enteredAtEnd == ["Pat 1"])
        #expect(CrewRunCopy.unsharedText(entered: h.outbox.enteredAtEnd).contains("Pat 1 wasn't done yet"))
        #expect(h.reports().map(\.clientName) == ["Pat 0"])
    }

    /// A job changed on a return visit is named too, and not once it is done.
    @Test func aJobChangedOnAReturnVisitIsNamedUntilDone() throws {
        let h = try Harness()
        defer { h.finish() }
        let store = h.makeStore()
        let stop = try backAtTheFirstStop(h, store)
        #expect(store.stopsEntered(in: h.outbox).isEmpty)
        #expect(try enter(h, store) { $0.newItem = "Raked" } == .saved)
        #expect(store.stopsEntered(in: h.outbox).map(\.id) == [stop.id])
        store.completeCurrentStop(expecting: stop.id)
        store.end()
        #expect(h.outbox.enteredAtEnd.isEmpty)
    }

    /// The business takes away the stop a job was entered at: it can't be
    /// finished, so the job is never called saved, at any way out.
    @Test(arguments: [true, false])
    func aJobAtAStopThatLeftTheRouteIsSaidNotToBeSent(_ finishesTheRest: Bool) throws {
        let h = try Harness()
        defer { h.finish() }
        let store = h.makeStore()
        store.start(h.route)
        #expect(try enter(h, store) { $0.newItem = "Raked" } == .saved)
        h.context.delete(h.route.sortedStops[0])
        try h.context.save()
        store.validate()
        #expect(store.stopChangedUnseen && store.currentStop?.clientName == "Pat 1")
        let jobs = store.jobsEntered(in: h.outbox)
        #expect(jobs == CrewEnteredJobs(removed: ["Pat 0"]))
        let lost = "The job you entered at Pat 0 won't be sent, because that stop was removed from the route."
        #expect(CrewRunMessage.routeChanged.text(company: nil, removed: jobs.removed).hasSuffix(" " + lost))
        #expect(CrewRunCopy.endText(notDone: store.stopsAhead.map(\.clientName), entered: jobs.ahead, behind: jobs.behind,
                                    removed: jobs.removed)
            == "2 stops aren't done: Pat 1 and Church lot. \(lost) The jobs at stops you finished are saved.")
        #expect(CrewRunCopy.longRunText(runStartedAt: h.work.now, entered: [], removed: jobs.removed).hasSuffix(" " + lost))
        if finishesTheRest {
            store.completeShownStop()
            store.completeShownStop()
            #expect(store.allStopsDone)
        }
        let recap = try #require(CrewRecap(store, outbox: h.outbox))
        #expect(recap.isComplete == finishesTheRest && recap.lost == lost)
        store.end()
        #expect(h.outbox.enteredAtEnd == ["Pat 0"])
        #expect(h.reports().allSatisfy { $0.clientName != "Pat 0" })
    }

    /// Undo brings the first stop back, with a job entered at the second, and
    /// the business moves the second ahead of it: the route is past it.
    @Test func aJobAtAStopTheRouteIsPastIsNamed() throws {
        let h = try Harness()
        defer { h.finish() }
        let store = h.makeStore()
        store.start(h.route)
        let stops = h.route.sortedStops
        store.completeShownStop()
        #expect(try enter(h, store) { $0.newItem = "Raked" } == .saved)
        #expect(store.undoLastCompletion(expecting: stops[0].id) == .undone)
        stops[1].order = -1
        try h.context.save()
        store.validate()
        let jobs = store.jobsEntered(in: h.outbox)
        #expect(jobs == CrewEnteredJobs(behind: ["Pat 1"]))
        #expect(CrewRunCopy.endText(notDone: ["Pat 0"], entered: jobs.ahead, behind: jobs.behind)
            == "1 stop isn't done: Pat 0. The job you entered at Pat 1 wasn't done yet, so it won't be sent. "
            + "The jobs at stops you finished are saved.")
        #expect(CrewRecap(store, outbox: h.outbox)?.lost == "The job you entered at Pat 1 wasn't done yet, so it won't be sent.")
    }

    private func endText(_ store: ActiveRouteStore, _ jobs: CrewEnteredJobs) -> String {
        CrewRunCopy.endText(notDone: store.stopsAhead.map(\.clientName), entered: jobs.ahead, behind: jobs.behind,
                            removed: jobs.removed, tooLate: jobs.tooLate)
    }

    /// The business takes the stop away while Record Job is open at it, and
    /// then the helper taps Save.
    @Test(arguments: [true, false])
    func aJobSavedAfterItsStopLeftTheRouteIsSaidNotToBeSent(_ isUnshared: Bool) throws {
        let h = try Harness()
        defer { h.finish() }
        let store = h.makeStore()
        store.start(h.route)
        let job = open(h, store, at: h.route.sortedStops[0])
        var form = job.form
        form.toggle(form.services[0])
        form.newItem = "Raked"
        h.context.delete(h.route.sortedStops[0])
        try h.context.save()
        store.validate()
        // A full disk: the form stays open and says so.
        h.work.isFull = true
        #expect(CrewJobSaving.save(form, in: job, store: store, outbox: h.outbox) == .notSaved)
        h.work.isFull = false
        let outcome = CrewJobSaving.save(form, in: job, store: store, outbox: h.outbox)
        #expect(outcome == .stopChanged)
        let lost = "The job you entered at Pat 0 won't be sent, because that stop was removed from the route."
        let jobs = store.jobsEntered(in: h.outbox)
        #expect(jobs == CrewEnteredJobs(removed: ["Pat 0"]))
        #expect(CrewRunMessage.after(outcome)?.text(company: nil, removed: jobs.removed, tooLate: jobs.tooLate).hasSuffix(" " + lost) == true)
        #expect(endText(store, jobs) == "2 stops aren't done: Pat 1 and Church lot. \(lost) The jobs at stops you finished are saved.")
        #expect(CrewRecap(store, outbox: h.outbox)?.lost == lost)
        if isUnshared {
            h.context.delete(h.route)
            try h.context.save()
            store.validate()
            #expect(!store.isActive)
        } else {
            store.end()
        }
        #expect(h.outbox.enteredAtEnd == ["Pat 0"] && h.outbox.tooLateAtEnd.isEmpty)
        #expect(h.reports().isEmpty)
    }

    /// Siri completes the stop while Record Job is open at it: the job is
    /// sent as it was, and what the form said since isn't in it.
    @Test(arguments: [true, false])
    func aJobSavedAfterItsStopWasDoneIsSaidNotToBeSent(_ wasEntered: Bool) throws {
        let h = try Harness()
        defer { h.finish() }
        let store = h.makeStore()
        store.start(h.route)
        let stop = h.route.sortedStops[0]
        if wasEntered { #expect(try enter(h, store) { $0.newItem = "Raked" } == .saved) }
        let job = open(h, store, at: stop)
        var form = job.form
        form.newItem = "Swept"
        #expect(store.completeCurrentStop(expecting: stop.id) == .advanced(nextStopIndex: 1))
        let report = try #require(h.report(stop))
        // Nothing changed on the form: nothing is lost.
        #expect(CrewJobSaving.save(job.form, in: job, store: store, outbox: h.outbox) == .stopDone)
        #expect(store.jobsEntered(in: h.outbox) == CrewEnteredJobs())
        let outcome = CrewJobSaving.save(form, in: job, store: store, outbox: h.outbox)
        #expect(outcome == .stopDone)
        let lost = "The last changes you entered at Pat 0 won't be sent, because that stop was already marked done."
        let jobs = store.jobsEntered(in: h.outbox)
        #expect(jobs == CrewEnteredJobs(tooLate: ["Pat 0"]))
        #expect(CrewRunMessage.after(outcome)?.text(company: nil, removed: jobs.removed, tooLate: jobs.tooLate)
            == "This stop was marked done while Record Job was open. \(lost)")
        #expect(endText(store, jobs) == "2 stops aren't done: Pat 1 and Church lot. \(lost) The jobs at stops you finished are saved.")
        #expect(CrewRecap(store, outbox: h.outbox)?.lost == lost)
        #expect(h.report(stop) == report)
        // Undo brings back what was saved before, and not the rest.
        #expect(store.undoLastCompletion(expecting: stop.id) == .undone)
        #expect(store.jobsEntered(in: h.outbox) == (wasEntered ? CrewEnteredJobs(ahead: ["Pat 0"]) : CrewEnteredJobs(behind: ["Pat 0"])))
        #expect(open(h, store, at: stop).form.customItemNames == (wasEntered ? ["Raked"] : []))
        store.completeCurrentStop(expecting: stop.id)
        #expect(h.report(stop)?.customItemNames == report.customItemNames)
        store.end()
        #expect(h.outbox.enteredAtEnd.isEmpty && h.outbox.tooLateAtEnd == ["Pat 0"])
    }

    /// The stop is behind the route with nothing done there: moved by the
    /// business while Record Job was open at it, not "already done".
    @Test func aStopTheBusinessMovedBehindIsNotCalledDone() throws {
        let h = try Harness()
        defer { h.finish() }
        let store = h.makeStore()
        store.start(h.route)
        let stops = h.route.sortedStops
        store.completeShownStop()
        let job = open(h, store, at: stops[1])
        job.form.newItem = "Raked"
        #expect(store.undoLastCompletion(expecting: stops[0].id) == .undone)
        stops[1].order = -1
        try h.context.save()
        store.validate()
        #expect(store.isBehindCurrentStop(stops[1].id))
        let outcome = CrewJobSaving.save(job.form, in: job, store: store, outbox: h.outbox)
        #expect(outcome == .stopChanged)
        let jobs = store.jobsEntered(in: h.outbox)
        #expect(jobs == CrewEnteredJobs(behind: ["Pat 1"]))
        #expect(CrewRunMessage.after(outcome)?.text(company: nil, behind: jobs.behind, removed: jobs.removed, tooLate: jobs.tooLate)
            .hasSuffix("before you mark it done. The job you entered at Pat 1 wasn't done yet, so it won't be sent.") == true)
    }

    // MARK: Every way a stop or a run goes away

    enum Leaving: CaseIterable { case helperEnds, longRunEnds, stopRemoved, stopMovedBehind, doneOutside, unshared, routeDeleted }
    enum JobState: CaseIterable {
        case neverOpened, saved, openChanged, openUnchanged, savedThenOpenChanged, savedThenOpenUnchanged

        var isSaved: Bool { [.saved, .savedThenOpenChanged, .savedThenOpenUnchanged].contains(self) }
        var isOpen: Bool { self != .neverOpened && self != .saved }
        var isChanged: Bool { self == .openChanged || self == .savedThenOpenChanged }
    }

    /// Every state with something typed, and again with photos alone chosen.
    struct Entered: CustomTestStringConvertible {
        let state: JobState
        let hasPhotos: Bool
        var testDescription: String { "\(state)\(hasPhotos ? ", photos" : "")" }
        static let all = [false, true].flatMap { hasPhotos in JobState.allCases.map { Entered(state: $0, hasPhotos: hasPhotos) } }
    }

    private func routeChangedText(_ message: CrewRunMessage, _ jobs: CrewEnteredJobs) -> String {
        message.text(company: nil, behind: jobs.behind, removed: jobs.removed, tooLate: jobs.tooLate)
    }

    /// Work that is lost is named, at the stop it was entered at, by every
    /// text the helper sees; none is with nothing lost; and nothing is called
    /// saved but the jobs at finished stops. Photos are named with the job
    /// they were chosen for, and leave no file behind.
    @Test(arguments: Leaving.allCases, Entered.all)
    func whatIsLostIsAlwaysNamed(_ leaving: Leaving, _ entered: Entered) throws {
        let (state, hasPhotos) = (entered.state, entered.hasPhotos)
        let h = try Harness()
        defer { h.finish() }
        let store = h.makeStore()
        store.start(h.route)
        let stops = h.route.sortedStops
        store.completeShownStop()
        let stop = stops[1]
        if state.isSaved {
            #expect(try enter(h, store) { if hasPhotos { $0.addPhotos(2) } else { $0.newItem = "Raked" } } == .saved)
        }
        let job = state.isOpen ? open(h, store, at: stop) : nil
        h.outbox.openJob = job
        if state.isChanged {
            if hasPhotos { job?.form.addPhotos(1) } else { job?.form.newItem = "Swept" }
        }

        var texts: [String] = []
        func theEndsTexts() throws {
            let jobs = store.jobsEntered(in: h.outbox)
            // Asked only with Record Job closed.
            if h.outbox.openJob == nil {
                texts.append(leaving == .longRunEnds
                    ? CrewRunCopy.longRunText(runStartedAt: h.work.now, entered: jobs.ahead, behind: jobs.behind,
                                              removed: jobs.removed, tooLate: jobs.tooLate)
                    : endText(store, jobs))
            }
            texts.append(try #require(CrewRecap(store, outbox: h.outbox)).lost ?? "")
            store.end()
        }
        switch leaving {
        case .helperEnds: try theEndsTexts()
        case .longRunEnds:
            h.work.now += 13 * 3_600
            store.checkLongRun()
            #expect(store.isLongRunQuestionOpen)
            try theEndsTexts()
        case .unshared, .routeDeleted:
            if leaving == .unshared {
                var membership = CrewMembership(zone: h.work.writer.zone, joinedAt: h.work.now)
                let gone = stops.map { CrewRecordType.stop.name($0.id.uuidString) } + [CrewRecordType.route.name(h.route.id.uuidString)]
                try CrewMaterializer(context: h.context, appVersion: "2.2.0").apply(saved: [], deleted: gone, to: &membership)
            } else {
                h.context.delete(h.route)
                try h.context.save()
            }
            store.validate()
            #expect(!store.isActive)
            texts.append(CrewRunCopy.unsharedText(entered: h.outbox.enteredAtEnd, tooLate: h.outbox.tooLateAtEnd))
        case .stopRemoved, .stopMovedBehind, .doneOutside:
            if leaving == .stopRemoved {
                h.context.delete(stop)
            } else if leaving == .stopMovedBehind {
                #expect(store.undoLastCompletion(expecting: stops[0].id) == .undone)
                stop.order = -1
            } else {
                #expect(store.completeCurrentStop(expecting: stop.id) == .advanced(nextStopIndex: 2))
            }
            try h.context.save()
            store.validate()
            if let job {
                // Its Save, and what is said once it has closed.
                let outcome = CrewJobSaving.save(job.form, in: job, store: store, outbox: h.outbox)
                #expect(outcome == (leaving == .doneOutside ? .stopDone : .stopChanged))
                h.outbox.openJob = nil
                texts.append(routeChangedText(try #require(CrewRunMessage.after(outcome)), store.jobsEntered(in: h.outbox)))
            } else if store.stopChangedUnseen {
                texts.append(routeChangedText(.routeChanged, store.jobsEntered(in: h.outbox)))
            }
            try theEndsTexts()
        }
        #expect(!store.isActive && h.outbox.openJob == nil)

        // What the stop's done report took is in it: a job saved before, and
        // what Record Job said, open there.
        let isSent = (state.isSaved || state.isChanged) && leaving == .doneOutside
        let isLost = (state.isChanged || state.isSaved) && !isSent
        #expect(!texts.isEmpty)
        let entered = !hasPhotos ? 0 : (state.isSaved ? 2 : 0) + (state.isChanged ? 1 : 0)
        let photos = isSent ? 0 : entered
        if isSent, !hasPhotos {
            #expect(h.report(stop)?.customItemNames == (state.isSaved ? ["Raked"] : []) + (state.isChanged ? ["Swept"] : []))
        }
        let files = h.outbox.files
        #expect(!FileManager.default.fileExists(atPath: files.draftPicturesFolder.path))
        #expect(h.outbox.entries().compactMap(\.photo).count == (isSent ? entered : 0))
        for text in texts {
            #expect(text.contains("entered at Pat 1 (\(CrewRunCopy.photos(photos))) ") == (photos > 0), "\(text)")
            #expect(text.contains("entered at Pat 1 ") == isLost, "\(text)")
            #expect(text.contains("won't be sent") == isLost, "\(text)")
            let rest = text.replacingOccurrences(of: "The jobs at stops you finished are saved", with: "")
            #expect(!rest.contains("saved"), "\(text)")
        }
    }

    /// Save tapped as the run ends under it, seen by Save itself or just
    /// before: it closes, and the alert names the stop.
    @Test(arguments: [true, false], [true, false])
    func aJobSavedAsTheRunEndsIsNamed(_ saveSeesItFirst: Bool, _ isChanged: Bool) throws {
        let h = try Harness()
        defer { h.finish() }
        let store = h.makeStore()
        store.start(h.route)
        let job = open(h, store, at: h.route.sortedStops[0])
        if saveSeesItFirst { h.outbox.openJob = job }
        if isChanged { job.form.notes = "Ice" }
        h.context.delete(h.route)
        if !saveSeesItFirst {
            try h.context.save()
            store.validate()
        }
        #expect(CrewJobSaving.save(job.form, in: job, store: store, outbox: h.outbox) == .stopChanged)
        #expect(!store.isActive && h.outbox.openJob == nil)
        #expect(h.outbox.enteredAtEnd == (isChanged ? ["Pat 0"] : []) && h.outbox.tooLateAtEnd.isEmpty)
        #expect(h.outbox.files.readDrafts().isEmpty)
    }

    /// Undo took the report back, and a full disk kept the draft marked as
    /// used: the job is on no report, so it is still named.
    @Test func aJobUndoneOnAFullDiskIsStillNamed() throws {
        let h = try Harness()
        defer { h.finish() }
        let store = h.makeStore()
        store.start(h.route)
        let stop = h.route.sortedStops[0]
        #expect(try enter(h, store) { $0.newItem = "Raked" } == .saved)
        store.completeCurrentStop(expecting: stop.id)
        #expect(store.jobsEntered(in: h.outbox) == CrewEnteredJobs())
        h.work.isFull = true
        #expect(store.undoLastCompletion(expecting: stop.id) == .undone)
        h.work.isFull = false
        #expect(h.report(stop) == nil && h.outbox.files.readDrafts().values.first?.used != nil)
        let jobs = store.jobsEntered(in: h.outbox)
        #expect(jobs == CrewEnteredJobs(ahead: ["Pat 0"]))
        #expect(endText(store, jobs).contains("The job you entered at Pat 0 won't be sent unless you finish that stop first."))
        store.completeCurrentStop(expecting: stop.id)
        #expect(h.report(stop)?.customItemNames == ["Raked"])
        #expect(store.jobsEntered(in: h.outbox) == CrewEnteredJobs())
    }

    /// Done with no form, then the job is changed: the next visit's Done
    /// doesn't put back what the change took off.
    @Test func aChangeToAJobDoneWithNoFormIsNotUndoneByTheNextVisit() throws {
        let h = try Harness()
        defer { h.finish() }
        let store = h.makeStore()
        let stop = try backAtTheFirstStop(h, store)
        let name = try #require(h.entry(stop)?.name)
        #expect(h.report(stop)?.completedServiceIDs == [h.mowing.id.uuidString] && h.outbox.draft(for: name) == nil)
        try h.outbox.edit(report: name, by: h.work.writer) {
            $0.completedServiceIDs = []
            $0.quantities = []
            $0.customItemNames = ["Swept"]
        }
        let edited = try #require(h.entry(stop))
        #expect(try done(h, store) == [])
        #expect(h.entry(stop) == edited)
    }

    /// What the first visit said was done stands: the expected service it
    /// left out isn't offered or added at the next.
    @Test func aReturnVisitAddsNoServiceTheFirstLeftOut() throws {
        let h = try Harness()
        defer { h.finish() }
        let store = h.makeStore()
        StopServices.setForThisRoute([h.mowing.id.uuidString], on: h.route.sortedStops[0])
        store.start(h.route)
        #expect(try enter(h, store) { $0.newItem = "Raked" } == .saved)
        let stop = try backAtTheFirstStop(h, store, isStarted: true)
        let first = try #require(h.report(stop))
        #expect(first.completedServiceIDs == [] && first.customItemNames == ["Raked"])
        #expect(try done(h, store) == [])
        #expect(h.report(stop) == first)
    }

    /// The business moves the stop after the next one: the route comes to it
    /// once more.
    private func backAgain(_ h: Harness, _ store: ActiveRouteStore, at stop: RouteStop) throws {
        let next = try #require(store.currentStop)
        #expect(next.id != stop.id)
        stop.order = next.order + 1
        try h.context.save()
        store.validate()
        h.work.now += 300
        #expect(store.completeCurrentStop(expecting: next.id) != .notRecorded)
        #expect(store.currentStopID == stop.id)
        h.work.now += 60
    }

    /// The second visit's form was reported: at the third it isn't new, and
    /// isn't put over a change made to the job since.
    @Test func whatTheSecondVisitEnteredIsNotUsedAtTheThird() throws {
        let h = try Harness()
        defer { h.finish() }
        let store = h.makeStore()
        let stop = try backAtTheFirstStop(h, store)
        #expect(try enter(h, store) { $0.newItem = "Raked"; $0.notes = "Ice" } == .saved)
        #expect(store.stopsEntered(in: h.outbox).map(\.id) == [stop.id])
        #expect(store.completeCurrentStop(expecting: stop.id) != .notRecorded)
        #expect(h.report(stop)?.customItemNames == ["Raked"] && h.report(stop)?.notes == "Ice")
        #expect(store.jobsEntered(in: h.outbox) == CrewEnteredJobs())
        // Undo makes it new again.
        #expect(store.undoLastCompletion(expecting: stop.id) == .undone)
        #expect(store.stopsEntered(in: h.outbox).map(\.id) == [stop.id])
        #expect(try work(h, store).draft != nil)
        #expect(store.completeCurrentStop(expecting: stop.id) != .notRecorded)

        try backAgain(h, store, at: stop)
        #expect(store.jobsEntered(in: h.outbox) == CrewEnteredJobs())
        #expect(try work(h, store).draft == nil)
        let name = try #require(h.entry(stop)?.name)
        try h.outbox.edit(report: name, by: h.work.writer) {
            $0.completedServiceIDs = []
            $0.quantities = []
            $0.customItemNames = ["Swept"]
            $0.notes = "Salted"
        }
        let edited = try #require(h.report(stop))
        let form = CrewJobSaving.form(for: stop, run: store.runID, catalog: [h.mowing], outbox: h.outbox)
        #expect(form.ticked == [] && form.customItemNames == ["Swept"] && form.notes == "Salted")
        #expect(try done(h, store) == [])
        #expect(h.report(stop) == edited)
    }

    /// A note says nothing of what was done: Done still names and records the
    /// expected services, and a pass's report carries it.
    @Test(arguments: [true, false])
    func aNoteAloneIsNotWork(_ completes: Bool) throws {
        let h = try Harness()
        defer { h.finish() }
        let stop = h.route.sortedStops[0]
        StopServices.setForThisRoute([h.mowing.id.uuidString], on: stop)
        let store = h.makeStore()
        store.start(h.route)
        #expect(try enter(h, store) { $0.notes = "Ice" } == .saved)
        #expect(try work(h, store).mayPass)
        #expect(store.jobsEntered(in: h.outbox) == CrewEnteredJobs(ahead: ["Pat 0"]))
        if completes {
            #expect(try done(h, store) == ["Mowing"])
            #expect(h.report(stop)?.completedServiceIDs == [h.mowing.id.uuidString])
        } else {
            #expect(store.skipCurrentStop(expecting: stop.id, reason: "Gate locked") == .advanced(nextStopIndex: 1))
            #expect(h.report(stop)?.outcome == .cantService)
        }
        #expect(h.report(stop)?.notes == "Ice")
        #expect(store.jobsEntered(in: h.outbox) == CrewEnteredJobs())
    }

    /// One draft written without the fields added later costs none of them.
    @Test func draftsMissingAFieldAreStillRead() throws {
        let h = try Harness()
        defer { h.finish() }
        let whole = CrewJobDraft(quantities: ["a": "4"], customItemNames: ["Raked"], savedAt: h.work.now, stopID: "s",
                                 clientName: "Pat", isWork: false, hasNotes: true, used: .init(services: ["a"], notes: "Ice"))
        try h.outbox.save(whole, for: "whole")
        try h.outbox.save(whole, for: "old")
        let file = h.outbox.files.draftsFile
        var json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: [String: Any]])
        json["old"] = ["savedAt": h.work.now.timeIntervalSinceReferenceDate, "customItemNames": ["Swept"], "later": 1]
        try JSONSerialization.data(withJSONObject: json).write(to: file)
        let read = h.outbox.files.readDrafts()
        #expect(read["whole"] == whole)
        #expect(read["old"] == CrewJobDraft(customItemNames: ["Swept"], savedAt: h.work.now))
    }

    @Test func aJobIsEditedFromTheRecapUntilTheBusinessHasIt() throws {
        let h = try Harness(stopCount: 1)
        defer { h.finish() }
        let store = h.makeStore()
        store.start(h.route)
        store.completeShownStop()
        store.end()
        let entry = try #require(h.entry(h.route.sortedStops[0]))
        try h.outbox.confirm(entry.record.record, systemFields: Data([1]), as: h.work.writer)
        let report = try #require(entry.report)
        var form = CrewJobForm(services: CrewJobForm.services([h.mowing], expected: [], kept: []), report: report)
        form.notes = "Bin moved"
        #expect(CrewJobSaving.save(form, to: entry.name, outbox: h.outbox) == .saved)
        #expect(h.outbox.entry(named: entry.name)?.report?.notes == "Bin moved")
        #expect(h.outbox.entry(named: entry.name)?.state == .waiting)
        try h.outbox.markReceived(report: entry.name, as: h.work.writer)
        form.notes = "Late"
        #expect(CrewJobSaving.save(form, to: entry.name, outbox: h.outbox) == .received)
        #expect(h.outbox.entry(named: entry.name)?.report?.notes == "Bin moved")
    }

    /// PlowR ended between writing a done report and moving on, then Can't
    /// Service at the same stop: it was never shown as done.
    @Test func cantServiceTakesThePlaceOfAReportLeftByAnEndedLaunch() throws {
        let h = try Harness()
        defer { h.finish() }
        let store = h.makeStore()
        store.start(h.route)
        let stop = h.route.sortedStops[0]
        let run = try #require(store.runID)
        let left = CrewStopReport(runID: run.uuidString, stopID: stop.id.uuidString, routeID: "", clientID: "",
                                  clientName: "Pat 0", address: "", outcome: .done, startedAt: store.stopStartedAt,
                                  finishedAt: h.work.now, notes: "", memberID: "_me", memberName: "Mike", appVersion: "2.2.0")
        try h.outbox.save(left, by: h.work.writer)
        #expect(store.skipCurrentStop(expecting: stop.id, reason: "Gate locked") == .advanced(nextStopIndex: 1))
        #expect(h.report(stop)?.outcome == .cantService && h.report(stop)?.cantServiceReason == "Gate locked")
    }

    // MARK: Back at a stop already done

    /// A and B are done, and the helper is at C when the owner moves C first:
    /// after C, the route comes to A again.
    private func backAtTheFirstStop(_ h: Harness, _ store: ActiveRouteStore, isStarted: Bool = false) throws -> RouteStop {
        if !isStarted { store.start(h.route) }
        let stops = h.route.sortedStops
        for (stop, minutes) in [(stops[0], 10.0), (stops[1], 20)] {
            h.work.now += minutes * 60
            #expect(store.completeCurrentStop(expecting: stop.id, recordingServices: [h.mowing.id.uuidString])
                != .notRecorded)
        }
        stops[2].order = -1
        try h.context.save()
        store.validate()
        h.work.now += 300
        #expect(store.completeCurrentStop(expecting: stops[2].id) == .advanced(nextStopIndex: 1))
        #expect(store.currentStopID == stops[0].id)
        h.work.now += 60
        return stops[0]
    }

    @Test(arguments: [true, false])
    func passingAStopAlreadyDoneKeepsItsReport(_ isBelowTrigger: Bool) throws {
        let h = try Harness()
        defer { h.finish() }
        let store = h.makeStore()
        let stop = try backAtTheFirstStop(h, store)
        let first = try #require(h.entry(stop))
        let result = isBelowTrigger ? store.passCurrentStop(expecting: stop.id)
            : store.skipCurrentStop(expecting: stop.id, reason: "Gate locked")
        #expect(result == .advanced(nextStopIndex: 2))
        #expect(h.entry(stop) == first && first.report?.minutes == 10)
        #expect(h.outbox.entries().allSatisfy { $0.state != .held })
    }

    /// The first visit's times stay, new work is added, and Undo puts the
    /// first report back though iCloud never had it.
    @Test func completingAStopAgainAddsToItsReportAndUndoPutsItBack() throws {
        let h = try Harness()
        defer { h.finish() }
        let store = h.makeStore()
        let stop = try backAtTheFirstStop(h, store)
        let first = try #require(h.entry(stop))
        #expect(first.systemFields == nil)
        let edging = ServiceItem(name: "Edging", category: "lawn", unitType: "flat", pricePerUnit: 0, operatorID: "op")
        h.context.insert(edging)
        let job = CrewJobAtStop(at: stop, run: store.runID, catalog: [h.mowing, edging], outbox: h.outbox)
        var form = job.form
        form.toggle(try #require(form.services.first { $0.name == "Edging" }))
        form.notes = "Ice"
        #expect(CrewJobSaving.save(form, in: job, store: store, outbox: h.outbox) == .saved)
        #expect(store.completeCurrentStop(expecting: stop.id) == .advanced(nextStopIndex: 2))
        var expected = try #require(first.report)
        expected.completedServiceIDs.append(edging.id.uuidString)
        expected.quantities.append("")
        expected.serviceNames.append("Edging")
        expected.notes = "Ice"
        expected.revision = 2
        #expect(h.report(stop) == expected && expected.minutes == 10)
        #expect(stop.actualMinutes == 10)
        // Leaving this time isn't leaving the visit it tells of.
        store.siteExited(stop.id.uuidString, at: h.work.now + 5)
        #expect(h.report(stop)?.leftAt == nil)
        #expect(store.undoLastCompletion(expecting: stop.id) == .undone)
        var before = try #require(first.report)
        before.revision = 3
        #expect(h.report(stop) == before && h.entry(stop)?.state == first.state)
        #expect(store.currentStopID == stop.id)
    }

    /// Nothing new: the report isn't touched, and Undo leaves it.
    @Test func completingAStopAgainWithNothingNewLeavesItsReport() throws {
        let h = try Harness()
        defer { h.finish() }
        let store = h.makeStore()
        let stop = try backAtTheFirstStop(h, store)
        let first = try #require(h.entry(stop))
        #expect(store.completeCurrentStop(expecting: stop.id) == .advanced(nextStopIndex: 2))
        #expect(h.entry(stop) == first)
        #expect(store.undoLastCompletion(expecting: stop.id) == .undone)
        #expect(h.entry(stop) == first)
    }

    /// A stop passed, then come back to and serviced: Undo puts the pass back.
    @Test func servicingAStopPassedEarlierCanBeUndoneToThePass() throws {
        let h = try Harness()
        defer { h.finish() }
        let store = h.makeStore()
        store.start(h.route)
        let stops = h.route.sortedStops
        h.work.now += 60
        store.skipCurrentStop(expecting: stops[0].id, reason: "Gate locked")
        let passed = try #require(h.entry(stops[0]))
        stops[1].order = -1
        try h.context.save()
        store.validate()
        h.work.now += 60
        store.completeCurrentStop(expecting: stops[1].id)
        h.work.now += 600
        store.completeCurrentStop(expecting: stops[0].id)
        #expect(h.report(stops[0])?.outcome == .done && h.report(stops[0])?.minutes == 10)
        #expect(store.undoLastCompletion(expecting: stops[0].id) == .undone)
        // As it was, under a number of its own.
        #expect(h.entry(stops[0])?.record.record.saysTheSame(as: passed.record.record) == true)
        #expect(h.report(stops[0])?.revision == 3 && h.entry(stops[0])?.state == passed.state)
    }

    /// The business has the report: it stays, and the route isn't stuck.
    @Test(arguments: [true, false])
    func aReceivedReportLetsTheRouteMoveOn(_ completes: Bool) throws {
        let h = try Harness()
        defer { h.finish() }
        let store = h.makeStore()
        let stop = try backAtTheFirstStop(h, store)
        let name = try #require(h.entry(stop)?.name)
        try h.work.confirm(name)
        try h.outbox.markReceived(report: name, as: h.work.writer)
        let received = try #require(h.entry(stop))
        #expect(received.state == .received)
        stop.completedNotes = "Ice"
        let result = completes ? store.completeCurrentStop(expecting: stop.id) : store.passCurrentStop(expecting: stop.id)
        #expect(result == .advanced(nextStopIndex: 2))
        #expect(h.entry(stop) == received)
        if completes { #expect(store.undoLastCompletion(expecting: stop.id) == .undone) }
        #expect(h.entry(stop) == received)
    }

    /// The stop the route is at, back again, with its job sent.
    private func sentAndBack(_ h: Harness, _ store: ActiveRouteStore) throws -> (RouteStop, String) {
        let stop = try backAtTheFirstStop(h, store)
        let name = try #require(h.entry(stop)?.name)
        try h.work.confirm(name)
        return (stop, name)
    }

    private func openJob(_ h: Harness, _ store: ActiveRouteStore) throws -> CrewJobAtStop {
        CrewJobAtStop(at: try #require(store.currentStop), run: store.runID, catalog: [h.mowing], outbox: h.outbox)
    }

    private static let tooLate = CrewEnteredJobs(tooLate: ["Pat 0"])

    /// The business gets the job after more was saved for it here: whichever
    /// way the route moves on, that is named, and the job stays as it is.
    @Test(arguments: ["done", "passed", "can't service"], [true, false])
    func workSavedBeforeTheReceiptIsNamed(_ how: String, _ isRepeated: Bool) throws {
        let h = try Harness()
        defer { h.finish() }
        let store = h.makeStore()
        let (stop, name) = try sentAndBack(h, store)
        let job = try openJob(h, store)
        #expect(!job.isReceived && !h.outbox.isWithBusiness(stop.id, run: store.runID))
        if !isRepeated { job.form.newItem = "Raked" }
        #expect(CrewJobSaving.save(job.form, in: job, store: store, outbox: h.outbox) == .saved)
        try h.outbox.markReceived(report: name, as: h.work.writer)
        let received = try #require(h.entry(stop))
        #expect(h.outbox.isWithBusiness(stop.id, run: store.runID))
        // The same as the job has already is no loss.
        let expected = isRepeated ? CrewEnteredJobs() : Self.tooLate
        #expect(store.jobsEntered(in: h.outbox) == expected)
        let result = switch how {
        case "done": store.completeCurrentStop(expecting: stop.id)
        case "passed": store.passCurrentStop(expecting: stop.id)
        default: store.skipCurrentStop(expecting: stop.id, reason: "Gate locked")
        }
        #expect(result == .advanced(nextStopIndex: 2) && h.entry(stop) == received)
        #expect(store.jobsEntered(in: h.outbox) == expected)
        store.end()
        #expect(h.outbox.lost.flatMap(\.stops).contains { $0.why == .reason && $0.name == "Pat 0" } == (how == "can't service"))
    }

    /// The receipt comes while Record Job is open: Save says so, and what was
    /// entered is named. One opened after is to look at.
    @Test(arguments: [true, false])
    func aReceiptUnderRecordJobNamesWhatWasEntered(_ isClosedForThem: Bool) throws {
        let h = try Harness()
        defer { h.finish() }
        let store = h.makeStore()
        let (stop, name) = try sentAndBack(h, store)
        let job = try openJob(h, store)
        job.form.newItem = "Raked"
        try h.outbox.markReceived(report: name, as: h.work.writer)
        let received = try #require(h.entry(stop))
        if isClosedForThem {
            try CrewJobSaving.keep(job, isDone: true, at: h.work.now, outbox: h.outbox)
            #expect(!job.isChanged)
        } else {
            #expect(CrewJobSaving.save(job.form, in: job, store: store, outbox: h.outbox) == .received)
        }
        #expect(store.jobsEntered(in: h.outbox) == Self.tooLate && h.entry(stop) == received)
        let again = try openJob(h, store)
        #expect(again.isReceived && again.form.customItemNames.isEmpty)
        #expect(CrewJobSaving.save(again.form, in: again, store: store, outbox: h.outbox) == .received)
        #expect(store.jobsEntered(in: h.outbox) == Self.tooLate)
    }

    enum After: CaseIterable { case nothing, siri, controlCenter }

    /// The business gets the job in the seconds a changed one can be undone:
    /// what Undo gives back can't go any more, and is named so. Done from
    /// outside PlowR moves on from there, and the job stays as it is.
    @Test(arguments: After.allCases, [true, false])
    func whatAnUndoGivesBackAfterTheReceiptIsNamed(_ after: After, _ isRepeated: Bool) throws {
        let h = try Harness()
        defer { h.finish() }
        let store = h.makeStore()
        let (stop, name) = try sentAndBack(h, store)
        let job = try openJob(h, store)
        if !isRepeated { job.form.newItem = "Raked" }
        #expect(CrewJobSaving.save(job.form, in: job, store: store, outbox: h.outbox) == .saved)
        #expect(store.completeCurrentStop(expecting: stop.id) == .advanced(nextStopIndex: 2))
        h.work.now += 5
        try h.outbox.markReceived(report: name, as: h.work.writer)
        #expect(store.undoLastCompletion(expecting: stop.id) == .undone && store.currentStopID == stop.id)
        let received = try #require(h.entry(stop))
        #expect(h.outbox.isWithBusiness(stop.id, run: store.runID) && received.report?.customItemNames.isEmpty == true)
        // The same as the job has already is no loss.
        let expected = isRepeated ? CrewEnteredJobs() : Self.tooLate
        #expect(store.jobsEntered(in: h.outbox) == expected)
        #expect(!endText(store, store.jobsEntered(in: h.outbox)).contains("unless you finish"))
        h.work.now += 10
        switch after {
        case .nothing: return
        case .siri: #expect(CompleteStopAction.siri(in: store, role: UserRole.crew).completed)
        case .controlCenter: #expect(CompleteStopAction.controlCenter(stopID: stop.id, in: store, role: UserRole.crew) == nil)
        }
        #expect(store.currentStopID != stop.id && h.entry(stop) == received)
        #expect(store.jobsEntered(in: h.outbox) == expected)
    }

    /// The phone fills up as Undo gives it back, so it isn't noted then: Done
    /// from outside PlowR still moves the route on, and names it.
    @Test(arguments: [After.siri, .controlCenter])
    func doneFromOutsideNamesWhatTheBusinessCantTakeAnyMore(_ after: After) throws {
        let h = try Harness()
        defer { h.finish() }
        let store = h.makeStore()
        let (stop, name) = try sentAndBack(h, store)
        let job = try openJob(h, store)
        job.form.newItem = "Raked"
        #expect(CrewJobSaving.save(job.form, in: job, store: store, outbox: h.outbox) == .saved)
        #expect(store.completeCurrentStop(expecting: stop.id) == .advanced(nextStopIndex: 2))
        h.work.now += 5
        try h.outbox.markReceived(report: name, as: h.work.writer)
        // For the entered job as it was, and the report: not for the note.
        h.work.roomFor = 2
        #expect(store.undoLastCompletion(expecting: stop.id) == .undone)
        h.work.roomFor = nil
        let received = try #require(h.entry(stop))
        #expect(h.outbox.isWithBusiness(stop.id, run: store.runID) && h.outbox.draft(for: name)?.used == nil)
        h.work.now += 10
        if after == .siri {
            #expect(CompleteStopAction.siri(in: store, role: UserRole.crew).completed)
        } else {
            #expect(CompleteStopAction.controlCenter(stopID: stop.id, in: store, role: UserRole.crew) == nil)
        }
        #expect(store.currentStopID != stop.id && h.entry(stop) == received)
        #expect(store.jobsEntered(in: h.outbox) == Self.tooLate)
    }

    /// No room to name it: the route stays, and so does what was entered.
    @Test func theRouteStaysUntilWhatWasLateIsNamed() throws {
        let h = try Harness()
        defer { h.finish() }
        let store = h.makeStore()
        let (stop, name) = try sentAndBack(h, store)
        let job = try openJob(h, store)
        try h.outbox.markReceived(report: name, as: h.work.writer)
        job.form.newItem = "Raked"
        h.work.isFull = true
        #expect(CrewJobSaving.save(job.form, in: job, store: store, outbox: h.outbox) == .notSaved)
        h.work.isFull = false
        #expect(CrewJobSaving.save(job.form, in: job, store: store, outbox: h.outbox) == .received)
        #expect(store.passCurrentStop(expecting: stop.id) == .advanced(nextStopIndex: 2))
        #expect(store.jobsEntered(in: h.outbox) == Self.tooLate)
    }

    /// The same for a stop the business was told couldn't be serviced.
    @Test func aReceivedPassLetsTheRouteMoveOn() throws {
        let h = try Harness()
        defer { h.finish() }
        let store = h.makeStore()
        store.start(h.route)
        let stops = h.route.sortedStops
        store.skipCurrentStop(expecting: stops[0].id, reason: "Gate locked")
        let name = try #require(h.entry(stops[0])?.name)
        try h.work.confirm(name)
        try h.outbox.markReceived(report: name, as: h.work.writer)
        let received = try #require(h.entry(stops[0]))
        stops[1].order = -1
        try h.context.save()
        store.validate()
        h.work.now += 60
        store.completeCurrentStop(expecting: stops[1].id)
        #expect(store.passCurrentStop(expecting: stops[0].id) == .advanced(nextStopIndex: 2))
        #expect(h.entry(stops[0]) == received)
    }

    /// The business was told it couldn't be serviced, and it was after all:
    /// the done report takes the pass's place, waits to be sent, and has its
    /// own receipt to come. Undo puts the pass back as received.
    @Test(arguments: [true, false])
    func aStopDoneAfterItsPassWasReceivedIsReportedDone(_ undoes: Bool) throws {
        let h = try Harness()
        defer { h.finish() }
        let store = h.makeStore()
        store.start(h.route)
        let stops = h.route.sortedStops
        store.skipCurrentStop(expecting: stops[0].id, reason: "Gate locked")
        let name = try #require(h.entry(stops[0])?.name)
        try h.work.confirm(name)
        let zone = h.work.writer.zone
        // Its clock is an hour ahead of this phone's.
        let first = h.work.now + 3_600
        try h.outbox.markReceived(report: name, in: zone, revision: 1, importedAt: first)
        let received = try #require(h.entry(stops[0]))
        #expect(received.state == .received)
        stops[1].order = -1
        try h.context.save()
        store.validate()
        h.work.now += 60
        store.completeCurrentStop(expecting: stops[1].id)
        h.work.now += 600
        #expect(store.completeCurrentStop(expecting: stops[0].id) == .advanced(nextStopIndex: 2))
        #expect(h.report(stops[0])?.outcome == .done && h.report(stops[0])?.minutes == 10)
        #expect(h.entry(stops[0])?.state == .held && h.entry(stops[0])?.systemFields == received.systemFields)
        if undoes {
            #expect(store.undoLastCompletion(expecting: stops[0].id) == .undone)
            let back = try #require(h.entry(stops[0]))
            #expect(back.record.record.saysTheSame(as: received.record.record) && back.report?.revision == 3)
            // Nothing in it is new to the business, but its number is.
            #expect(back.state == .sent && !back.isUnsentWork && h.outbox.toSend(as: h.work.writer).contains { $0.name == name })
            try h.work.confirm(name)
            #expect(h.entry(stops[0])?.state == .sent && h.outbox.toSend(as: h.work.writer).allSatisfy { $0.name != name })
            try h.outbox.markReceived(report: name, in: zone, revision: 3, importedAt: first)
            #expect(h.entry(stops[0])?.state == .received)
            return
        }
        h.work.now += 31
        #expect(h.outbox.toSend(as: h.work.writer).contains { $0.name == name })
        // The pass's receipt, read again: not for this.
        try h.outbox.markReceived(report: name, in: zone, revision: 1, importedAt: first)
        try h.work.confirm(name)
        try h.outbox.markReceived(report: name, in: zone, revision: 1, importedAt: first + 900)
        #expect(h.entry(stops[0])?.state == .sent && !h.outbox.isDoneWithBusiness(name))
        // Its own, by a clock that went back.
        try h.outbox.markReceived(report: name, in: zone, revision: 2, importedAt: first - 900)
        #expect(h.entry(stops[0])?.state == .received)
    }

    /// The pass's receipt arrives only once the done report has taken its
    /// place here, and before iCloud has that one.
    @Test(arguments: [true, false])
    func aLateReceiptForAPassIsNotTheDoneReports(_ undoes: Bool) throws {
        let h = CrewOutboxTests.Harness()
        defer { h.finish() }
        var pass = h.report()
        pass.outcome = .belowTrigger
        try h.outbox.save(pass, by: h.writer)
        try h.confirm("report-r-s")
        let before = try #require(try h.outbox.save(h.report(), by: h.writer, heldUntil: h.now + 30))
        try h.outbox.markReceived(report: "report-r-s", in: h.writer.zone, revision: 1, importedAt: h.now)
        if undoes {
            try h.outbox.withdraw(report: "report-r-s", restoring: before)
            pass.revision = 3
            #expect(h.state("report-r-s") == .sent && h.outbox.entry(named: "report-r-s")?.report == pass)
            return
        }
        h.now += 31
        // Still this phone's to change.
        try h.outbox.edit(report: "report-r-s", by: h.writer) { $0.notes = "Ice" }
        try h.confirm("report-r-s")
        #expect(h.state("report-r-s") == .sent)
    }

    /// Record Job opens with the note so far, and its Save is the note. One
    /// that is only on the stop, and wasn't entered on this visit, isn't added.
    @Test(arguments: [("Salted", "Salted"), ("Salted", "Salted twice"), ("Salted twice", "Salted"),
                      ("Salted", "Salted\nGate left open"), ("Salted", ""), ("", "Salted")], [true, false])
    func aSecondVisitsNoteIsTheOneEntered(_ notes: (first: String, later: String), _ isEntered: Bool) throws {
        let h = try Harness()
        defer { h.finish() }
        let store = h.makeStore()
        store.start(h.route)
        // Starting clears what the last run left.
        h.route.sortedStops[0].completedNotes = notes.first
        let stop = try backAtTheFirstStop(h, store, isStarted: true)
        #expect(h.report(stop)?.notes == notes.first)
        if isEntered {
            #expect(open(h, store, at: stop).form.notes == notes.first)
            #expect(try enter(h, store) { $0.notes = notes.later } == .saved)
        } else {
            stop.completedNotes = notes.later
        }
        #expect(store.completeCurrentStop(expecting: stop.id) == .advanced(nextStopIndex: 2))
        #expect(h.report(stop)?.notes == (isEntered ? notes.later : notes.first))
    }

    /// PlowR was ended after the report was written and before the route's
    /// move was saved: the stop is current again, and Undo of completing it
    /// takes the report away, as it is the same completion.
    @Test func aReportLeftByAnEndedLaunchIsUndoneWithItsCompletion() throws {
        let h = try Harness()
        defer { h.finish() }
        let first = h.makeStore()
        h.work.now += 0.123456
        first.start(h.route)
        let stop = h.route.sortedStops[0]
        let checkpoint = try #require(h.defaults.data(forKey: ActiveRouteStore.StorageKeys.crew.checkpoint))
        h.work.now += 600
        first.completeCurrentStop(expecting: stop.id)
        first.putAway()
        h.defaults.set(checkpoint, forKey: ActiveRouteStore.StorageKeys.crew.checkpoint)
        let second = h.makeStore()
        #expect(second.currentStopID == stop.id && h.reports().count == 1)
        h.work.now += 600
        second.completeCurrentStop(expecting: stop.id)
        #expect(h.report(stop)?.minutes == 20)
        #expect(second.undoLastCompletion(expecting: stop.id) == .undone)
        #expect(h.reports().isEmpty)
    }

    // MARK: Departures and relaunch

    @Test func leavingAfterItWasSentSendsItAgain() throws {
        let h = try Harness()
        defer { h.finish() }
        let store = h.makeStore()
        store.start(h.route)
        let stop = h.route.sortedStops[0]
        store.completeCurrentStop(expecting: stop.id)
        h.work.now += 31
        try h.work.confirm(try #require(h.entry(stop)?.name))
        #expect(h.entry(stop)?.state == .sent)
        store.siteExited(stop.id.uuidString, at: h.work.now)
        #expect(h.report(stop)?.leftAt == h.work.now)
        #expect(h.entry(stop)?.state == .waiting)
    }

    @Test func aRelaunchGoesOnWithTheSameRun() throws {
        let h = try Harness()
        defer { h.finish() }
        let first = h.makeStore()
        first.start(h.route)
        first.completeShownStop()
        let runID = first.runID
        let second = h.makeStore()
        #expect(second.runID == runID && second.currentStopIndex == 1)
        second.completeShownStop()
        #expect(Set(h.reports().map(\.runID)) == [try #require(runID).uuidString])
        #expect(h.outbox.entries().filter { $0.run != nil }.count == 1)
    }

    /// Last run's results are cleared on disk: this database never saves itself.
    @Test func startingAgainSavesTheClearedStops() throws {
        let h = try Harness()
        defer { h.finish() }
        let store = h.makeStore()
        store.start(h.route)
        store.completeShownStop()
        store.end()
        try h.context.save()
        store.start(h.route)
        let fresh = try ModelContext(h.container).fetch(FetchDescriptor<RouteStop>())
        #expect(fresh.allSatisfy { $0.actualMinutes == 0 })
    }

    /// The route was taken away while PlowR was closed.
    @Test func aSavedRunWhoseRouteIsGoneIsEnded() throws {
        let h = try Harness()
        defer { h.finish() }
        h.makeStore().start(h.route)
        h.context.delete(h.route)
        try h.context.save()
        h.work.now += 60
        let store = h.makeStore()
        #expect(!store.isActive && !store.hasRun)
        #expect(h.run()?.endedAt == h.work.now)
    }

    // MARK: Money, and the business's own records

    /// Through every step a shared route takes to a helper's phone and back
    /// into their outbox: a business's prices are in none of the files.
    @Test func noPriceReachesTheOutbox() throws {
        let owner = try ModelContainer(for: Schema(PlowRApp.models), configurations: ModelConfiguration(
            isStoredInMemoryOnly: true, cloudKitDatabase: .none))
        owner.mainContext.autosaveEnabled = false
        let mowing = ServiceItem(name: "Mowing", category: "lawn", unitType: "flat", pricePerUnit: 137.43, operatorID: "op")
        let pat = Client(name: "Pat", phone: "", address: "1 Elm St", operatorID: "op")
        pat.defaultDiscountPercent = 12.45
        pat.notes = "Pays 41.07 cash"
        pat.expectedServiceIDs = [mowing.id.uuidString]
        let monday = PlowRoute(name: "Monday", operatorID: "op")
        let stop = RouteStop(order: 0, client: pat)
        for model in [mowing, pat, monday, stop] as [any PersistentModel] { owner.mainContext.insert(model) }
        stop.route = monday
        try owner.mainContext.save()
        func counts() throws -> [Int] {
            func count<T: PersistentModel>(_ model: T.Type) throws -> Int {
                try owner.mainContext.fetchCount(FetchDescriptor<T>())
            }
            return try PlowRApp.models.map { try count($0) }
        }
        let before = try counts()
        let records = CrewProjector.records(operatorID: "op", routes: [monday], clients: [pat], catalog: [mowing],
                                            profile: nil, access: Access(plan: .pro, clientCount: 1),
                                            minimumAppVersion: "2.2.0")

        let h = try Harness()
        defer { h.finish() }
        let helper = try CrewHelperStore.inMemory()
        var membership = CrewMembership(zone: h.work.writer.zone, joinedAt: h.work.now)
        try CrewMaterializer(context: helper.mainContext, appVersion: "2.2.0").apply(saved: records, deleted: [], to: &membership)
        let shared = try #require(try helper.mainContext.fetch(FetchDescriptor<PlowRoute>()).first)
        let store = ActiveRouteStore(defaults: h.defaults, surfaces: h.surfaces, sites: h.sites,
                                     recorder: CrewRecorder(outbox: h.outbox, appVersion: "2.2.0", writer: { h.writer }),
                                     keys: .crew, savesAtStart: true, now: { h.work.now })
        store.configure(context: helper.mainContext)
        store.start(shared)
        store.completeCurrentStop(expecting: stop.id, recordingServices: [mowing.id.uuidString])
        store.end()
        #expect(h.reports().map(\.completedServiceIDs) == [[mowing.id.uuidString]])

        for entry in h.outbox.entries() {
            for (key, value) in entry.record.record.fields {
                for amount in ["137.43", "137,43", "12.45", "41.07"] {
                    #expect(!"\(value)".contains(amount), "\(entry.name).\(key)")
                }
            }
        }
        // The business's own database gained nothing.
        #expect(try counts() == before)
        #expect(pat.totalVisits == 0 && stop.actualMinutes == 0)
        #expect(!owner.mainContext.hasChanges)
    }

    /// Every field a helper may write, per type. Adding one fails here until
    /// it is added on purpose, after asking whether it can carry an amount.
    @Test func helpersRecordsWriteExactlyTheirAllowedFields() {
        let allowed: [CrewRecordType: Set<String>] = [
            .run: ["format", "runID", "routeID", "routeName", "memberID", "memberName", "startedAt", "endedAt",
                   "currentStopID", "completedCount", "totalStops", "updatedAt"],
            .stopReport: ["format", "runID", "stopID", "routeID", "clientID", "propertyID", "clientName", "address",
                          "outcome", "cantServiceReason", "startedAt", "finishedAt", "minutes", "arrivedAt", "leftAt",
                          "completedServiceIDs", "quantities", "serviceNames", "customItemNames", "notes", "memberID",
                          "memberName", "appVersion", "revision"],
            .photo: ["format", "reportID", "isBefore", "takenAt", "capturedAt", "captureSource", "caption"]
        ]
        for (type, record) in [(CrewRecordType.run, CrewRecordTests.run.record),
                               (.stopReport, CrewRecordTests.report.record), (.photo, CrewRecordTests.photo.record)] {
            #expect(Set(record.fields.keys) == allowed[type], "\(type.rawValue)")
            let schema = Set((CrewSchema.fields[type.rawValue] ?? [:]).keys).subtracting([CrewSchema.imageField])
            #expect(schema == allowed[type], "\(type.rawValue)")
            // No name says money, with the count of stops named on purpose.
            for name in schema where name != "totalStops" {
                for word in ["price", "rate", "total", "tax", "discount", "invoice", "amount", "cost", "paid", "payment",
                             "tip", "balance", "fee", "money"] {
                    #expect(!name.lowercased().contains(word), "\(type.rawValue).\(name)")
                }
            }
        }
    }

    // MARK: Through the helper's sync

    /// A phone on a crew, reopened, with its route store ready to run.
    /// `prepare` may give it its own route store; its second argument is the
    /// phone's open crew store.
    private func running(_ prepare: (CrewHelperSyncTests.Harness, @escaping () -> ActiveRouteStore?) -> Void = { _, _ in },
                         change: (inout CrewMembership) -> Void = { _ in })
        async throws -> (CrewHelperSyncTests.Harness, CrewHelperSync, ActiveRouteStore) {
        let harness = try CrewHelperSyncTests.Harness()
        weak var opened: CrewHelperSync?
        prepare(harness) { opened?.openRouteStore }
        let sync = try await harness.joined {
            $0.memberID = "_me"
            change(&$0)
        }
        opened = sync
        sync.start()
        let store = try #require(sync.openRouteStore)
        let context = try #require(sync.container?.mainContext)
        let route = try #require(try context.fetch(FetchDescriptor<PlowRoute>()).first { $0.name == "Monday" })
        // The fixture shares routes with no stops.
        for i in 0..<3 {
            let stop = RouteStop(order: i, customName: "Lot \(i)")
            context.insert(stop)
            stop.route = route
        }
        try context.save()
        #expect(store.start(route))
        store.completeShownStop()
        #expect(sync.outbox.entries().count == 2)
        return (harness, sync, store)
    }

    @Test func thereIsNoRouteStoreBeforeTheRoutesAreRead() async throws {
        let harness = try CrewHelperSyncTests.Harness()
        defer { harness.finish() }
        let sync = harness.sync()
        #expect(sync.openRouteStore == nil)
        sync.received(CrewHelperSyncTests.invite())
        harness.engine.fetches = [.fails(.couldNotReach)]
        #expect(await sync.join() == .joined)
        await sync.refresh()
        #expect(sync.container != nil && sync.openRouteStore == nil)
        harness.engine.fetches = [.events(CrewHelperSyncTests.fullRead())]
        await sync.refresh()
        #expect(sync.openRouteStore != nil)
    }

    /// An ending: the run is over, its database is let go of before it
    /// closes, and the work stays.
    @Test func anEndingEndsTheRunAndKeepsTheWork() async throws {
        let (harness, sync, store) = try await running()
        defer { harness.finish() }
        harness.engine.look = .notThere
        harness.engine.handler?.handle(.zoneDeleted(CrewHelperSyncTests.zone))
        for _ in 0..<2_000 where sync.membership != nil { try? await Task.sleep(for: .milliseconds(2)) }
        #expect(sync.container == nil && sync.openRouteStore == nil)
        #expect(!store.isOpen && !store.isActive && !store.hasRun)
        #expect(!harness.files.hasStore)
        let entries = sync.outbox.entries()
        #expect(entries.count == 2 && entries.allSatisfy { $0.state == .waiting })
        #expect(entries.compactMap(\.run).first?.endedAt != nil)
        #expect(entries.allSatisfy { $0.status(on: sync.membership, at: harness.now) == .notSent })
    }

    /// The Apple Account went away: the routes go, the run stays saved.
    @Test func signingOutPutsTheRunAwayAndKeepsIt() async throws {
        let (harness, sync, store) = try await running()
        defer { harness.finish() }
        let runID = store.runID
        harness.engine.handler?.handle(.signedOut)
        #expect(sync.container == nil && !store.isOpen && !store.isActive)
        #expect(store.hasRun)
        #expect(sync.openRouteStore == nil)
        #expect(sync.membership?.memberID.isEmpty == true)
        #expect(sync.outbox.entries().count == 2)
        #expect(sync.outbox.entries().compactMap(\.run).first?.endedAt == nil)
        #expect(sync.outbox.entries().compactMap(\.run).first?.runID == runID?.uuidString)
    }

    @Test func erasingTakesTheRunAndTheWork() async throws {
        let (harness, sync, store) = try await running()
        defer { harness.finish() }
        try sync.eraseAll()
        #expect(!store.isOpen && !store.hasRun)
        #expect(sync.outbox.entries().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: harness.files.root.path))
    }

    /// Joining the same crew again mid-run keeps who records, and the run:
    /// the next stop is reported on the same run, by the same person.
    @Test func joiningTheSameCrewAgainKeepsWhoRecords() async throws {
        let (harness, sync, store) = try await running(change: { membership in
            membership.memberName = "Mike"
            membership.firstRouteSeen = true
        })
        defer { harness.finish() }
        let runID = try #require(store.runID)
        sync.received(CrewHelperSyncTests.invite())
        #expect(await sync.join() == .joined)
        #expect(harness.engine.accepts.count == 2)
        for membership in [sync.membership, harness.files.readMembership().membership] {
            #expect(membership?.memberID == "_me" && membership?.memberName == "Mike")
            #expect(membership?.firstRouteSeen == true)
        }
        #expect(store.isActive && store.runID == runID)
        store.completeShownStop()
        let entries = sync.outbox.entries()
        #expect(entries.count == 3)
        #expect(entries.allSatisfy { $0.memberID == "_me" && ($0.run?.runID ?? $0.report?.runID) == runID.uuidString })
        #expect(entries.compactMap { $0.run?.memberID ?? $0.report?.memberID } == ["_me", "_me", "_me"])
        #expect(entries.compactMap(\.run).first?.endedAt == nil && entries.compactMap(\.run).first?.completedCount == 2)
    }

    enum Closing: CaseIterable { case leaving, signingOut, erasing, switchingOff }

    /// The run comes off the Lock Screen and the widget on every path that
    /// closes its database: while its store is still the phone's live one.
    @Test(arguments: Closing.allCases)
    func closingTheRoutesClearsTheRunFromThePhone(_ closing: Closing) async throws {
        let surfaces = FakeRouteSurfaces()
        let sites = FakeSiteWatching()
        let business = ActiveRouteStore(defaults: try #require(UserDefaults(suiteName: "CrewRecorderTests-business")),
                                        surfaces: FakeRouteSurfaces())
        let (harness, sync, store) = try await running { harness, crew in
            let stores = RouteStores(business: business, crew: {
                CrewFeature.isAvailable(defaults: harness.defaults) ? crew() : nil
            }, role: { UserRole.crew })
            harness.makeRouteStore = {
                ActiveRouteStore(defaults: $1, surfaces: surfaces, sites: sites, recorder: $0, keys: .crew,
                                 stores: { stores }, savesAtStart: true)
            }
        }
        defer { harness.finish() }
        #expect(surfaces.calls.last == "update")
        surfaces.calls = []
        sites.watched = []
        switch closing {
        case .leaving:
            // Refused with a route going: the owner takes them off instead.
            #expect(await sync.leave() == .routeRunning && store.isActive)
            harness.engine.look = .notThere
            harness.engine.handler?.handle(.zoneDeleted(CrewHelperSyncTests.zone))
            for _ in 0..<2_000 where sync.membership != nil { try? await Task.sleep(for: .milliseconds(2)) }
        case .signingOut: harness.engine.handler?.handle(.signedOut)
        case .erasing: try sync.eraseAll()
        case .switchingOff:
            sync.switchWillTurnOff()
            harness.defaults.set(false, forKey: CrewFeature.switchKey)
            sync.switchChanged()
        }
        #expect(!store.isOpen && sync.container == nil)
        #expect(surfaces.calls.contains("clear"))
        #expect(sites.watched.last == [])
    }

    @Test func whoRecordsIsForgottenWithTheAccountOnly() {
        var membership = CrewMembership(zone: CrewHelperSyncTests.zone, joinedAt: Date())
        #expect(CrewWriter(membership) == nil)
        #expect(CrewWriter(nil) == nil)
        membership.memberID = "_me"
        membership.memberName = "Mike"
        membership.firstRouteSeen = true
        #expect(CrewWriter(membership)?.memberID == "_me")
        let out = membership.signedOut()
        #expect(out.memberID.isEmpty && out.memberName.isEmpty && !out.firstRouteSeen)
    }

    @Test func anyVersionLeavesOutOnlyTheBusinesssMinimum() {
        var membership = CrewMembership(zone: CrewHelperSyncTests.zone, joinedAt: Date())
        membership.minimumAppVersion = "9.0.0"
        #expect(membership.needsUpdate(appVersion: "2.2.0"))
        #expect(!membership.needsUpdate(appVersion: "2.2.0", ignoringMinimum: true))
        // Records this version can't read are no matter of permission.
        membership.skippedNewerFormatOn = "2.2.0"
        #expect(membership.needsUpdate(appVersion: "2.2.0", ignoringMinimum: true))
    }
}
