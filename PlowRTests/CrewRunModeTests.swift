import Foundation
import SwiftData
import Testing
@testable import PlowR

/// Crew mode's run screens, as values: Start Route's answers, what the
/// buttons and messages say, the recap, and Sent Work.
@MainActor
struct CrewRunModeTests {
    private static let now = Date(timeIntervalSince1970: 1_800_000_000)
    private static let route = UUID()
    private static let zone = CrewZoneIdentity(name: "PlowRCrew", ownerName: "_test-owner")
    private static let company = "Green Valley"

    private static func run(_ id: String = "r", route: UUID = route, updated: TimeInterval = -60, ended: Bool = false,
                            name: String = "Robin", done: Int = 3) -> CrewRun {
        CrewRun(runID: id, routeID: route.uuidString, routeName: "Monday", memberID: "_other", memberName: name,
                startedAt: now - 3_600, endedAt: ended ? now : nil, currentStopID: "", completedCount: done, totalStops: 12,
                updatedAt: now + updated)
    }

    private static func decide(_ change: (inout CrewStart.Facts) -> Void = { _ in }) -> CrewStart {
        var facts = CrewStart.Facts(stopCount: 12)
        change(&facts)
        return CrewStart.decide(route: route, facts, now: now)
    }

    // MARK: Start Route

    @Test func startRouteStartsOrSaysWhyNot() {
        #expect(Self.decide() == .start)
        #expect(Self.decide { $0.firstRouteSeen = false } == .showFirstRoute)
        #expect(Self.decide { $0.stopCount = 0 } == .nothing)
        #expect(Self.decide { $0.canRun = false } == .nothing)
        #expect(Self.decide { $0.crewActive = false } == .proEnded)
        #expect(Self.decide { $0.runningRoute = "Tuesday" } == .finishFirst(route: "Tuesday"))
        #expect(Self.decide { $0.runningRoute = "" } == .finishFirst(route: nil))
        #expect(Self.decide { $0.knowsWho = false } == .notKnownYet)
        // A refusal comes before a question, and the sheet comes last.
        #expect(Self.decide { $0.crewActive = false; $0.others = [Self.run()]; $0.firstRouteSeen = false } == .proEnded)
        #expect(Self.decide { $0.others = [Self.run()]; $0.firstRouteSeen = false } == .someoneElse(Self.run()))
        // Run It Too answers the question, never a refusal.
        #expect(Self.decide { $0.others = [Self.run()]; $0.startsAnyway = true } == .start)
        #expect(Self.decide { $0.startsAnyway = true; $0.crewActive = false } == .proEnded)
        #expect(Self.decide { $0.startsAnyway = true; $0.knowsWho = false } == .notKnownYet)
    }

    @Test func onlyALiveRunOfThisRouteIsWarnedAbout() {
        let half = LongRun.askAfter
        #expect(Self.decide { $0.others = [Self.run(updated: -half)] } != .start)
        #expect(Self.decide { $0.others = [Self.run(updated: -half - 1)] } == .start)
        #expect(Self.decide { $0.others = [Self.run(route: UUID())] } == .start)
        #expect(Self.decide { $0.others = [Self.run(ended: true)] } == .start)
        // The one heard from last.
        let late = Self.run("late", updated: -10)
        #expect(Self.decide { $0.others = [Self.run(), late, Self.run("old", updated: -500)] } == .someoneElse(late))
        #expect(Self.decide { $0.ownElsewhere = [Self.run()] } == .ownElsewhere(Self.run()))
        #expect(Self.decide { $0.ownElsewhere = [Self.run(updated: -half - 1)] } == .start)
    }

    @Test func whatStartRouteSays() {
        let time = CrewModeCopy.time(Self.now - 3_600, now: Self.now)
        #expect(CrewStart.someoneElse(Self.run()).title == "Robin is running this route")
        #expect(CrewStart.someoneElse(Self.run(name: "")).title == "Someone on the crew is running this route")
        #expect(CrewStart.someoneElse(Self.run()).text(company: Self.company, now: Self.now)
            == "They started at \(time) and are on stop 4 of 12. If you both record the same stop, Green Valley gets both.")
        // At the end of the route, never "stop 13 of 12".
        #expect(CrewStart.someoneElse(Self.run(done: 12)).text(company: nil, now: Self.now)?.contains("stop 12 of 12") == true)
        #expect(CrewStart.someoneElse(Self.run()).goOn == "Run It Too")
        #expect(CrewStart.ownElsewhere(Self.run()).goOn == "Start Here")
        #expect(CrewStart.notKnownYet.goOn == "Try Again")
        #expect(CrewStart.proEnded.goOn == nil && CrewStart.finishFirst(route: "Tuesday").goOn == nil)
        #expect(CrewStart.finishFirst(route: "Tuesday").title == "Finish or end Tuesday first.")
        #expect(CrewStart.start.title == nil && CrewStart.showFirstRoute.title == nil && CrewStart.nothing.title == nil)
    }

    // MARK: The run screen

    @Test func whatATapThatDidntWorkSays() {
        #expect(CrewRunMessage.after(ActiveRouteStore.CompletionResult.notRecorded) == .notSaved)
        #expect(CrewRunMessage.after(ActiveRouteStore.CompletionResult.stopChanged) == .routeChanged)
        for quiet in [ActiveRouteStore.CompletionResult.advanced(nextStopIndex: 1), .finishedLastStop, .tooSoon, .longRunQuestionOpen] {
            #expect(CrewRunMessage.after(quiet) == nil)
        }
        #expect(CrewRunMessage.notSaved.title == "Couldn't save this job")
        #expect(CrewRunMessage.routeChanged.text(company: nil).hasPrefix("This business changed this route."))
    }

    @Test func doneNamesTheExpectedServicesWhileNoneIsTicked() throws {
        let container = try CrewHelperStore.inMemory()
        let context = container.mainContext
        context.autosaveEnabled = false
        let catalog = ["Edging", "Mowing", "Leaves"].enumerated().map {
            ServiceItem(name: $0.element, category: "lawn", unitType: "flat", pricePerUnit: 0, operatorID: "op", sortOrder: 2 - $0.offset)
        }
        for item in catalog { context.insert(item) }
        let stop = RouteStop(order: 0, customName: "Lot")
        context.insert(stop)
        func named() -> [ServiceItem] {
            CrewDoneButton.services(at: stop, work: CrewVisitWork(at: stop, draft: nil), catalog: catalog)
        }
        #expect(named().isEmpty)
        #expect(CrewDoneButton.titles([]) == ["Done"])
        StopServices.setForThisRoute(catalog.prefix(2).map(\.id.uuidString), on: stop)
        #expect(named().map(\.name) == ["Mowing", "Edging"])
        #expect(CrewDoneButton.titles(["Mowing", "Edging"]).first == "Done: Mowing, Edging")
        catalog[0].isActive = false
        #expect(named().map(\.name) == ["Mowing"])
        stop.completedServiceIDs = [catalog[2].id.uuidString]
        #expect(named().isEmpty)

        // The form: expected first, a retired one only where it was ticked.
        let expected = catalog.prefix(2).map(\.id.uuidString)
        catalog[2].unitType = "perUnit"
        catalog[2].unitLabel = "bags"
        #expect(CrewJobForm.services(catalog, expected: expected, kept: []).map(\.name) == ["Mowing", "Leaves"])
        let kept = CrewJobForm.services(catalog, expected: expected, kept: [catalog[0].id.uuidString])
        #expect(kept.map(\.name) == ["Mowing", "Edging", "Leaves"])
        #expect(kept.map(\.unitLabel) == [nil, nil, "bags"])
    }

    @Test func theFormKeepsCountsOnlyForWhatIsTickedAndCounted() {
        let bags = CrewJobForm.Service(id: "a", name: "Mulch", unitLabel: "bags")
        let mowing = CrewJobForm.Service(id: "b", name: "Mowing", unitLabel: nil)
        var form = CrewJobForm(services: [bags, mowing], ticked: ["b", "gone"], quantities: ["a": "3", "b": "9"],
                               customItemNames: ["Raked"], notes: " Ice \n")
        form.newItem = " Raked "
        #expect(form.saved.quantities.isEmpty && form.saved.customItemNames == ["Raked"] && form.saved.notes == "Ice")
        form.toggle(bags)
        form.newItem = "Swept"
        var report = CrewStopReport(runID: "r", stopID: "s", routeID: "", clientID: "", clientName: "", address: "", outcome: .done,
                                    notes: "", memberID: "_me", memberName: "", appVersion: "")
        form.apply(to: &report)
        // One the catalog no longer has stays: it was done.
        #expect(report.completedServiceIDs == ["b", "gone", "a"] && report.quantities == ["", "", "3"])
        #expect(report.customItemNames == ["Raked", "Swept"])
        #expect(CrewJobForm(services: [bags, mowing], report: report).quantities == ["a": "3"])
    }

    /// Whether closing the form loses anything: each part of it counts.
    @Test func anyChangeToTheFormIsAChange() {
        let bags = CrewJobForm.Service(id: "a", name: "Mulch", unitLabel: "bags")
        let mowing = CrewJobForm.Service(id: "b", name: "Mowing", unitLabel: nil)
        let opened = CrewJobForm(services: [bags, mowing], ticked: ["a"], quantities: ["a": "3"], customItemNames: ["Raked"], notes: "Ice")
        func isChanged(_ change: (inout CrewJobForm) -> Void) -> Bool {
            var form = opened
            change(&form)
            return !form.saysTheSame(as: opened)
        }
        #expect(isChanged { $0.toggle(mowing) })
        #expect(isChanged { $0.quantities["a"] = "4" })
        #expect(isChanged { $0.quantities["a"] = "" })
        #expect(isChanged { $0.newItem = "Swept" })
        #expect(isChanged { $0.removeItem("Raked") })
        #expect(isChanged { $0.notes = "Ice at the gate" })
        #expect(isChanged { $0.notes = "" })
        // Nothing Save would keep.
        #expect(!isChanged { $0.notes = " Ice \n"; $0.quantities["a"] = " 3 "; $0.quantities["b"] = "9"; $0.newItem = " " })
    }

    /// Cancel asks before anything entered is lost, not for photos alone.
    @Test func cancelAsksWhateverWasEntered() {
        let bags = CrewJobForm.Service(id: "a", name: "Mulch", unitLabel: "bags")
        let mowing = CrewJobForm.Service(id: "b", name: "Mowing", unitLabel: nil)
        let opened = CrewJobForm(services: [bags, mowing], ticked: ["a"], quantities: [:], customItemNames: [], notes: "")
        func asks(_ change: (inout CrewJobForm) -> Void) -> Bool {
            var form = opened
            change(&form)
            return form.asksToDiscard(since: opened)
        }
        #expect(!asks { _ in })
        #expect(asks { $0.toggle(mowing) })
        #expect(asks { $0.quantities["a"] = "4" })
        #expect(asks { $0.notes = "Ice" })
        #expect(asks { $0.newItem = "Swept" })
        #expect(asks { $0.newItem = "Swept"; $0.addNewItem() })
        #expect(asks { $0.addPhotos(1) })
        #expect(asks { $0.expectPhotos(1) })
    }

    // MARK: What was sent

    /// Every mix: "All" only with every job confirmed.
    @Test func theProofNeverSaysAllSentWithOneThatIsnt() {
        for total in 1...4 {
            for sent in 0...total {
                for waiting in 0...(total - sent) {
                    for problem in [nil, CrewOutboxEntry.Problem.ownersICloudFull, .notPermitted, .couldNotSend] {
                        let proof = CrewJobCounts(total: total, sent: sent, waiting: waiting, problem: problem)
                            .proof(company: Self.company) ?? ""
                        let saysAll = proof.hasPrefix("All ") || proof == "1 job sent to Green Valley."
                        #expect(saysAll == (sent == total), "\(sent) of \(total), \(waiting) waiting: \(proof)")
                    }
                }
            }
        }
    }

    @Test func theProofsWords() {
        func proof(_ total: Int, _ sent: Int, _ waiting: Int, _ problem: CrewOutboxEntry.Problem? = nil,
                   out: Bool = false) -> String? {
            CrewJobCounts(total: total, sent: sent, waiting: waiting, problem: problem, isSignedOut: out).proof(company: Self.company)
        }
        #expect(proof(0, 0, 0) == nil)
        #expect(proof(9, 9, 0) == "All 9 jobs sent to Green Valley.")
        #expect(proof(9, 6, 3) == "6 of 9 jobs sent. 3 are waiting for a connection.")
        #expect(proof(9, 8, 1) == "8 of 9 jobs sent. 1 is waiting for a connection.")
        #expect(proof(9, 0, 9) == "9 jobs are waiting for a connection. They're safe on this phone.")
        #expect(proof(1, 0, 1) == "1 job is waiting for a connection. It's safe on this phone.")
        #expect(proof(9, 7, 0) == "7 of 9 jobs sent.")   // two can't be sent from here
        #expect(proof(9, 6, 3, .ownersICloudFull)
            == "Green Valley's iCloud storage is full, so 3 jobs can't be sent yet. Let them know. Your jobs are safe on this phone.")
        #expect(proof(9, 6, 3, .notPermitted)
            == "This phone isn't allowed to send jobs to Green Valley. Ask them to remove you and invite you again. Your jobs are safe on this phone.")
        #expect(proof(9, 6, 3, .couldNotSend) == "Couldn't send 3 jobs yet. PlowR will keep trying.")
        #expect(proof(9, 6, 3, .couldNotSend, out: true) == "Sign in to iCloud in the Settings app to send 3 jobs.")
        #expect(CrewJobCounts(total: 1, waiting: 1).line(company: nil) == "1 job waiting to send.")
        #expect(CrewJobCounts(total: 3, waiting: 3).line(company: nil) == "3 jobs waiting to send.")
        // Sent, and changed here since: the change waits, not the job.
        let change = CrewJobCounts(total: 1, waiting: 1, changesWaiting: 1)
        #expect(change.shortLine(company: nil) == "1 job change waiting to send")
        #expect(change.line(company: nil) == "1 job change waiting to send.")
        #expect(change.proof(company: "Pat") == "1 job sent to Pat. 1 job change waiting to send.")
        let some = CrewJobCounts(total: 9, sent: 5, waiting: 4, changesWaiting: 2)
        #expect(some.shortLine(company: nil) == "2 jobs and 2 job changes waiting to send")
        #expect(some.proof(company: "Pat") == "7 of 9 jobs sent. 2 are waiting for a connection. 2 job changes waiting to send.")
        #expect(CrewJobCounts(total: 1, waiting: 1, changesWaiting: 1, problem: .ownersICloudFull).line(company: "Pat")
            == "Pat's iCloud storage is full, so 1 job change can't be sent yet. Let them know. Your change is safe on this phone.")
        #expect(CrewJobCounts(total: 1, waiting: 1).shortLine(company: nil) == "1 job waiting to send")
        #expect(CrewJobCounts(total: 3, sent: 3).line(company: nil) == nil)
    }

    /// A run's jobs from their files: held, waiting, sent, received, not sent.
    @Test func theRecapFollowsEachJobsFile() throws {
        let h = Files()
        defer { h.finish() }
        try h.save("a")
        try h.save("b", .cantService, reason: "Gate locked")
        try h.save("gone")
        try h.save("x", run: "other")
        let recap = CrewRecap(runID: "r", routeName: "Monday",
                              stops: [.init(id: "a", name: "Pat"), .init(id: "b", name: "Lee"), .init(id: "c", name: "Kim")], stopsDone: 2)
        #expect(recap.title == "Route Ended" && recap.subtitle == "2 of 3 stops done")
        func rows() -> [CrewJobRow] {
            recap.rows(h.outbox.entries(), names: ["m": "Mowing"], outbox: h.outbox, membership: h.membership)
        }
        // A job at a stop that left the route is still listed.
        #expect(rows().map(\.result.text) == ["Done · 12 min", "Couldn't service: Gate locked", "Not done", "Done · 12 min"])
        #expect(rows()[0].work == ["Mowing", "Raked"])
        #expect(rows().map { $0.state(company: Self.company) } == ["Waiting to send", "Waiting to send", nil, "Waiting to send"])
        #expect(rows().map(\.opensJob) == [true, false, false, true])

        try h.outbox.add(CrewPhoto(photoID: "p", reportID: "report-r-a", isBefore: true, takenAt: Self.now), picture: Data([9]), by: h.writer)
        try h.confirm("report-r-a")
        try h.confirm("report-r-gone")
        try h.outbox.markReceived(report: "report-r-gone", in: Self.zone, revision: 1, importedAt: Self.now)
        #expect(rows().map { $0.state(company: Self.company) } == ["Sent", "Waiting to send", nil, "Received by Green Valley"])
        #expect(rows()[0].photos == "1 photo · 0 sent" && rows()[1].photos == nil)
        try h.outbox.note(.ownersICloudFull, named: "report-r-b", as: h.writer)
        var counts = CrewJobCounts(recap.entries(in: h.outbox.entries()), outbox: h.outbox, membership: h.membership, isSignedOut: false)
        #expect(counts == CrewJobCounts(total: 3, sent: 2, waiting: 1, photosWaiting: 1, problem: .ownersICloudFull))
        // Changed since it was sent.
        try h.outbox.edit(report: "report-r-a", by: h.writer) { $0.notes = "Later" }
        counts = CrewJobCounts(recap.entries(in: h.outbox.entries()), outbox: h.outbox, membership: h.membership, isSignedOut: false)
        #expect(counts == CrewJobCounts(total: 3, sent: 1, waiting: 2, changesWaiting: 1, photosWaiting: 1, problem: .ownersICloudFull))
        try h.confirm("report-r-a")
        // Off the crew: what wasn't sent never will be from here.
        counts = CrewJobCounts(recap.entries(in: h.outbox.entries()), outbox: h.outbox, membership: nil, isSignedOut: false)
        #expect(counts == CrewJobCounts(total: 3, sent: 2, waiting: 0))
    }

    /// Held for Undo: a send leaves it out, and the recap still counts it.
    @Test func aJobHeldForUndoIsNotSent() throws {
        let h = Files()
        defer { h.finish() }
        try h.save("a", heldUntil: Self.now + 30)
        #expect(h.outbox.toSend(as: h.writer).isEmpty)
        let counts = CrewJobCounts(h.outbox.entries(), outbox: h.outbox, membership: h.membership, isSignedOut: false)
        #expect(counts.waiting == 1 && counts.sent == 0)
    }

    /// The done report wins over a reason left on the phone's stop.
    @Test func aDoneReportIsWhatHappened() {
        var report = CrewStopReport(runID: "r", stopID: "s", routeID: "", clientID: "", clientName: "", address: "", outcome: .done,
                                    cantServiceReason: "Gate locked", notes: "", memberID: "", memberName: "", appVersion: "")
        #expect(CrewStopResult(report) == .done(minutes: 0) && CrewStopResult(report).text == "Done")
        report.outcome = .belowTrigger
        #expect(CrewStopResult(report).text == "Below trigger")
        #expect(CrewStopResult(nil).text == "Not done")
    }

    @Test func sentWorkIsAWeekByDayAndRoute() throws {
        let h = Files()
        defer { h.finish() }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
        let day: TimeInterval = 86_400
        try h.save("old", run: "1", finished: Self.now - 9 * day)
        try h.save("stuck", run: "1", finished: Self.now - 9 * day + 60)
        try h.save("a", run: "2", finished: Self.now - day)
        try h.save("b", run: "3", finished: Self.now)
        try h.save("c", run: "3", finished: Self.now - 60)
        h.outbox.keep(CrewRun(runID: "3", routeID: "x", routeName: "Monday", memberID: "_me", memberName: "", startedAt: Self.now,
                              updatedAt: Self.now), by: h.writer)
        h.now = Self.now - 8 * day
        try h.confirm("report-1-old")
        h.now = Self.now
        let groups = CrewSentWork.groups(h.outbox.entries(), names: [:], outbox: h.outbox, membership: h.membership,
                                         now: Self.now, calendar: calendar)
        // Sent over a week ago, gone; still waiting, listed however old.
        #expect(groups.map { $0.rows.map(\.name) } == [["c", "b"], ["a"], ["stuck"]])
        #expect(groups[0].title(now: Self.now, calendar: calendar) == "Today · Monday")
        #expect(!groups[1].title(now: Self.now, calendar: calendar).contains("·"))
    }

    // MARK: Words

    @Test func endingEarlyNamesWhatIsLeft() {
        #expect(CrewRunCopy.endText(notDone: ["Pat"], entered: []) == "1 stop isn't done: Pat. The jobs at stops you finished are saved.")
        #expect(CrewRunCopy.endText(notDone: ["Pat", "Lee", "Kim"], entered: []).hasPrefix("3 stops aren't done: Pat, Lee"))
    }

    /// A job entered and never done is not called saved.
    @Test func anEnteredJobIsSaidToGoWithTheRoute() {
        let lost = "The job you entered at Pat won't be sent unless you finish that stop first."
        #expect(CrewRunCopy.endText(notDone: ["Pat"], entered: ["Pat"])
            == "1 stop isn't done: Pat. \(lost) The jobs at stops you finished are saved.")
        #expect(CrewRunCopy.endText(notDone: ["Pat", "Lee"], entered: ["Pat", "Lee"])
            .contains("The jobs you entered at Pat and Lee won't be sent unless you finish those stops first."))
        #expect(CrewRunCopy.longRunText(runStartedAt: Self.now, entered: ["Pat"]).hasSuffix(" " + lost))
        #expect(CrewRunCopy.longRunText(runStartedAt: Self.now, entered: []) == LongRun.question(runStartedAt: Self.now))
        #expect(CrewRunCopy.unsharedText(entered: [])
            == "Your route has ended. The jobs at stops you finished are saved and will be sent.")
        #expect(CrewRunCopy.unsharedText(entered: ["Pat"]) == "Your route has ended. The job you entered at Pat wasn't done yet, "
            + "so it won't be sent. The jobs at stops you finished are saved and will be sent.")
        let late = "The last changes you entered at Pat and Lee won't be sent, because those stops were already marked done."
        #expect(CrewRunCopy.unsharedText(entered: [], tooLate: ["Pat", "Lee"])
            == "Your route has ended. \(late) The jobs at stops you finished are saved and will be sent.")
        #expect(CrewRunCopy.longRunText(runStartedAt: Self.now, entered: [], tooLate: ["Pat", "Lee"]).hasSuffix(" " + late))
    }

    @Test func aJobAtARemovedStopIsSaidToBeLost() {
        #expect(CrewRunCopy.removedText([]) == nil && CrewRunCopy.lostText(CrewEnteredJobs()) == nil)
        #expect(CrewRunCopy.removedText(["Pat", "Lee"])
            == "The jobs you entered at Pat and Lee won't be sent, because those stops were removed from the route.")
        #expect(CrewRunCopy.lostText(CrewEnteredJobs(ahead: ["Kim"], removed: ["Pat"]))
            == "The job you entered at Kim wasn't done yet, so it won't be sent. "
            + "The job you entered at Pat won't be sent, because that stop was removed from the route.")
        #expect(CrewRunMessage.routeChanged.text(company: nil) == CrewRunMessage.routeChanged.text(company: nil, removed: []))
        #expect(CrewStart.proEnded.text(company: nil, now: Self.now)?.hasSuffix("the jobs at stops you finished are still sent.") == true)
    }

    @Test func noRunStringMentionsMoneyOrSnow() {
        let starts: [CrewStart] = [.proEnded, .finishFirst(route: nil), .notKnownYet, .someoneElse(Self.run()), .ownElsewhere(Self.run())]
        var strings = starts.flatMap { [$0.title, $0.text(company: nil, now: Self.now), $0.goOn] }.compactMap { $0 }
        for message in [CrewRunMessage.notSaved, .routeChanged, .stopDone, .reasonLost(name: "Pat", isDone: true),
                        .reasonLost(name: "Pat", isDone: false)] { strings += [message.title, message.text(company: nil)] }
        for problem in [nil, CrewOutboxEntry.Problem.ownersICloudFull, .notPermitted, .couldNotSend] {
            for sent in 0...2 {
                let counts = CrewJobCounts(total: 2, sent: sent, waiting: 2 - sent, problem: problem)
                strings += [counts.proof(company: nil), counts.line(company: nil)].compactMap { $0 }
            }
        }
        strings += CrewRunCopy.firstPoints(company: nil) + CantService.presets
        strings += [CrewRunCopy.photosTitle, CrewRunCopy.takePhoto, CrewRunCopy.choosePhoto, CrewRunCopy.photoLimit,
                    CrewRunCopy.addingPhoto, CrewRunCopy.stopAdding, CrewRunCopy.lostTitle, CrewRunCopy.photoStaysTitle, CrewRunCopy.photoStays(company: nil),
                    CrewRunCopy.discardTitle, CrewRunCopy.discardText, CrewRunCopy.job(at: "Pat", photos: 2)]
        strings += [CrewOutbox.PhotoStanding.onItsWay, .sent, .cantBeSent].map { CrewRunCopy.photo($0, company: nil) }
        strings += [CrewRunCopy.startRoute, CrewRunCopy.noStops, CrewRunCopy.sentWork, CrewRunCopy.sentWorkEmpty,
                    CrewRunCopy.sendNow, CrewRunCopy.sending, CrewRunCopy.stillWaiting, CrewRunCopy.waiting("2 jobs"), CrewRunCopy.goOn,
                    CrewRunCopy.running(stop: 1, of: 2), CrewRunCopy.runningAllDone, CrewRunCopy.stop(1, of: 2), CrewRunCopy.runWaits,
                    CrewRunCopy.firstTitle, CrewRunCopy.firstContinue, CrewRunCopy.notNow, CrewRunCopy.recordJob,
                    CrewRunCopy.cantService, CrewRunCopy.belowTrigger, CrewRunCopy.endRoute, CrewRunCopy.keepGoing,
                    CrewRunCopy.allStopsDone, CrewRunCopy.endTitle, CrewRunCopy.belowTriggerTitle, CrewRunCopy.belowTriggerText,
                    CrewRunCopy.markBelowTrigger, CrewRunCopy.endText(notDone: ["Pat"], entered: []), CrewRunCopy.cantServiceNote(company: nil),
                    CrewRunCopy.unshared(route: "Monday"), CrewRunCopy.unsharedText(entered: []),
                    CrewRunCopy.unsharedText(entered: ["Pat"]), CrewRunCopy.unsharedText(entered: ["Pat", "Lee"]), CrewRunCopy.entered,
                    CrewRunCopy.endText(notDone: ["Pat", "Lee"], entered: ["Pat", "Lee"]),
                    CrewRunCopy.longRunText(runStartedAt: Self.now, entered: ["Pat"]), CrewRunCopy.services, CrewRunCopy.somethingElse,
                    CrewRunCopy.notes, CrewRunCopy.somethingElseField, CrewRunCopy.howMany("bags"), CrewRunCopy.notesField(company: nil),
                    CrewRunCopy.received(company: nil), LongRun.question(runStartedAt: Self.now)]
        strings += [CrewRunCopy.lostText(CrewEnteredJobs(ahead: ["Pat"], removed: ["Lee"])),
                    CrewRunCopy.lostText(CrewEnteredJobs(ahead: ["Pat", "Lee"], removed: ["Kim", "Jo"])),
                    CrewRunCopy.lateText(["Pat"]), CrewRunCopy.reasonText(["Pat"]),
                    CrewRunCopy.tooLateText(["Pat"]), CrewRunCopy.tooLateText(["Pat", "Lee"])].compactMap { $0 }
        #expect(strings.count > 50)
        for string in strings {
            // The app's own name aside.
            let text = string.replacingOccurrences(of: "PlowR", with: "").lowercased()
            for word in ["plow", "snow", "customer", "$", "price", "invoice", "bill"] {
                #expect(!text.contains(word), "\(string)")
            }
        }
    }

    /// Crew mode's screens never read what a service costs.
    @Test func noCrewScreenReadsAPrice() throws {
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appending(path: "PlowR")
        let folder = app.appending(path: "Views/CrewMode")
        var files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        files += ["CrewRunMode", "CrewJobForm", "CrewJobPhoto", "CrewRecorder"].map { app.appending(path: "Services/Crew/\($0).swift") }
        #expect(files.count > 8)
        for file in files {
            #expect(try !String(contentsOf: file, encoding: .utf8).contains("pricePerUnit"), "\(file.lastPathComponent)")
        }
    }

    @Test func theRunScreensStayWhenARouteLeaves() {
        let recap = CrewRecap(runID: "r", routeName: "Monday", stops: [], stopsDone: 0)
        let path: [CrewDestination] = [.sentWork, .run, .recap(recap)]
        let after = CrewOpenScreens.afterChange(path, routeExists: { _ in false }, stopExists: { _ in false })
        #expect(after.path == path && after.goneRoute == nil)
    }

    /// An outbox in a folder of its own.
    private final class Files {
        var now = CrewRunModeTests.now
        let files = CrewHelperFiles(root: FileManager.default.temporaryDirectory
            .appending(path: "CrewRunModeTests-\(UUID().uuidString)", directoryHint: .isDirectory))
        let writer = CrewWriter(zone: CrewRunModeTests.zone, memberID: "_me", memberName: "Mike")
        private(set) lazy var outbox = CrewOutbox(files: files, now: { [unowned self] in now })
        var membership: CrewMembership {
            var membership = CrewMembership(zone: CrewRunModeTests.zone, joinedAt: now)
            membership.memberID = "_me"
            return membership
        }

        func save(_ stop: String, _ outcome: CrewStopReport.Outcome = .done, run: String = "r", reason: String = "",
                  finished: Date? = nil, heldUntil: Date? = nil) throws {
            try outbox.save(CrewStopReport(runID: run, stopID: stop, routeID: "", clientID: "", clientName: stop, address: "",
                                           outcome: outcome, cantServiceReason: reason, finishedAt: finished ?? now, minutes: 12,
                                           completedServiceIDs: ["m"], quantities: [""], customItemNames: ["Raked"], notes: "",
                                           memberID: "_me", memberName: "Mike", appVersion: "2.2.0"), by: writer, heldUntil: heldUntil)
        }

        func confirm(_ name: String) throws {
            let entry = try #require(outbox.entry(named: name))
            try outbox.confirm(entry.record.record, systemFields: Data([1]), as: writer)
        }

        func finish() { try? FileManager.default.removeItem(at: files.root) }
    }
}
