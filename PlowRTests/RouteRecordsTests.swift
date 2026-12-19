//
//  RouteRecordsTests.swift
//  PlowRTests
//

import ActivityKit
import CoreLocation
import Foundation
import SwiftData
import Testing
import UIKit
@testable import PlowR

/// A route recording the right thing and showing it: the night a stop belongs
/// to, a route left running for hours, the count shown when a route ends
/// early, who Message All texts, the "min away" refresh and the review prompt.
@MainActor
struct RouteRecordsTests {
    typealias Harness = ActiveRouteStoreTests.Harness

    // MARK: - A stop belongs to the night its route started

    /// A visit for `client` on the day `offset` days from the clock's.
    private func visit(for client: Client, daysFrom offset: Int, in h: Harness) throws -> ScheduledVisit {
        let day = try #require(Calendar.current.date(byAdding: .day, value: offset,
                                                      to: Calendar.current.startOfDay(for: h.clock)))
        let visit = ScheduledVisit(operatorID: "op", clientID: client.id.uuidString, clientName: client.name,
                                   clientAddress: client.address, scheduledDate: day.addingTimeInterval(12 * 3600))
        h.context.insert(visit)
        return visit
    }

    /// 10 pm on the clock's day.
    private func tenPM(_ h: Harness) -> Date {
        Calendar.current.startOfDay(for: h.clock).addingTimeInterval(22 * 3600)
    }

    // Started 10 pm; the second stop begins 12:30 am and is completed 12:40 am.
    // Its client has a visit that night and one the next day: the night's is
    // completed, the next day's is left alone. It completed the next day's.
    @Test func aStopReachedAfterMidnightCompletesTheNightItStarted() throws {
        let h = try Harness()
        let tonight = try visit(for: h.clients[1], daysFrom: 0, in: h)
        let tomorrow = try visit(for: h.clients[1], daysFrom: 1, in: h)
        try h.context.save()
        let start = tenPM(h)
        h.clock = start
        let store = h.makeStore()
        store.start(h.route)
        h.clock += 2.5 * 3600                     // 12:30 am
        store.completeShownStop()
        h.clock += 10 * 60                        // 12:40 am
        #expect(store.completeShownStop() == .advanced(nextStopIndex: 2))
        #expect(tonight.status == .completed)
        #expect(tomorrow.status == .scheduled)
        // The record keeps the real clock times, and is the night's visit's.
        let runID = try #require(store.runID)
        let record = try #require(ServiceLog.runRecord(run: runID, stop: h.route.sortedStops[1].id, in: h.context))
        #expect(record.visitID == tonight.id.uuidString)
        #expect(record.performedAt == h.clock)
        #expect(record.startedAt == start.addingTimeInterval(2.5 * 3600))
    }

    // A checkpoint from before the run's start was kept: the day the stop
    // was started is all there is, as before.
    @Test func anOldCheckpointWithNoRunStartMatchesTheStopsOwnDay() throws {
        let h = try Harness()
        let tonight = try visit(for: h.clients[1], daysFrom: 0, in: h)
        let tomorrow = try visit(for: h.clients[1], daysFrom: 1, in: h)
        try h.context.save()
        let stop = h.route.sortedStops[1]
        let stopStart = tenPM(h).addingTimeInterval(2.5 * 3600)
        let old = ActiveRouteStore.Checkpoint(routeID: h.route.id, currentStopIndex: 1, currentStopID: stop.id,
                                              stopStartedAt: stopStart, runID: UUID())
        h.defaults.set(try JSONEncoder().encode(old), forKey: ActiveRouteStore.checkpointKey)
        h.clock = stopStart.addingTimeInterval(10 * 60)
        let store = h.makeStore()
        #expect(store.currentStopID == stop.id)
        store.completeShownStop()
        #expect(tomorrow.status == .completed)
        #expect(tonight.status == .scheduled)
    }

    // Record Services, opened before the stop is completed, finds the same
    // visit completing will: the night's.
    @Test func recordServicesAfterMidnightFindsTheNightsVisit() throws {
        let h = try Harness()
        let tonight = try visit(for: h.clients[0], daysFrom: 0, in: h)
        _ = try visit(for: h.clients[0], daysFrom: 1, in: h)
        try h.context.save()
        let start = tenPM(h)
        let afterMidnight = start.addingTimeInterval(3 * 3600)
        let target = ServiceLog.targetForStop(h.route.sortedStops[0], of: h.clients[0], run: UUID(),
                                              startedAt: afterMidnight, runDay: start, in: h.context)
        #expect(target.visit?.id == tonight.id)
    }

    // MARK: - A route still running after 12 hours asks

    @Test func theTwelveHourRule() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let hour: TimeInterval = 3600
        #expect(!LongRun.needsAsking(runStartedAt: start, continuedAt: nil, now: start + 12 * hour))
        #expect(LongRun.needsAsking(runStartedAt: start, continuedAt: nil, now: start + 12 * hour + 1))
        // Answered Continue: only 12 hours after that.
        let continued = start + 13 * hour
        #expect(!LongRun.needsAsking(runStartedAt: start, continuedAt: continued, now: continued + 11 * hour))
        #expect(LongRun.needsAsking(runStartedAt: start, continuedAt: continued, now: continued + 13 * hour))
        // No known start: never asked.
        #expect(!LongRun.needsAsking(runStartedAt: nil, continuedAt: nil, now: start + 100 * hour))
    }

    /// A route started, then the app relaunched `hours` later.
    private func relaunched(after hours: Double, _ h: Harness) -> ActiveRouteStore {
        let before = h.makeClosedAppStore()
        before.start(h.route)
        h.clock += hours * 3600
        return h.makeStore()
    }

    @Test func relaunchedAfterTwelveHoursItAsks() throws {
        let h = try Harness()
        #expect(relaunched(after: 13, h).isLongRunQuestionOpen)
        let h2 = try Harness()
        #expect(!relaunched(after: 11, h2).isLongRunQuestionOpen)
    }

    // While the question is open, Siri and Control Center complete nothing.
    @Test func siriAndControlCenterCompleteNothingWhileItAsks() throws {
        let h = try Harness()
        let store = relaunched(after: 13, h)
        let stop = try #require(store.currentStopID)
        let reply = CompleteStopAction.siri(in: store, role: UserRole.business)
        #expect(!reply.completed)
        #expect(reply.text.contains("Open PlowR to continue it or end it"))
        // Control Center opens the app, whose route screen asks: nothing to say.
        #expect(CompleteStopAction.controlCenter(stopID: stop, in: store, role: UserRole.business) == nil)
        #expect(store.currentStopIndex == 0)
        #expect(h.clients[0].totalVisits == 0)
        #expect(h.route.sortedStops[0].actualMinutes == 0)
    }

    // Suspended, not ended, for 13 hours: Siri asks itself, and completes nothing.
    @Test func siriAsksEvenWithoutARelaunch() throws {
        let h = try Harness()
        let store = h.makeStore()
        store.start(h.route)
        h.clock += 13 * 3600
        #expect(!CompleteStopAction.siri(in: store, role: UserRole.business).completed)
        #expect(store.isLongRunQuestionOpen)
        #expect(store.currentStopIndex == 0)
    }

    // Continue starts the stop's timer again: the 13 hours aren't recorded.
    @Test func continueRestartsTheStopTimer() throws {
        let h = try Harness()
        let store = relaunched(after: 13, h)
        store.continueLongRun()
        #expect(!store.isLongRunQuestionOpen)
        #expect(store.stopStartedAt == h.clock)
        h.clock += 10 * 60
        #expect(CompleteStopAction.siri(in: store, role: UserRole.business).completed)
        #expect(h.route.sortedStops[0].actualMinutes == 10)
        // Asked again only 12 hours after Continue, and kept over a relaunch.
        h.clock += 11 * 3600
        let again = h.makeStore()
        #expect(!again.isLongRunQuestionOpen)
        h.clock += 2 * 3600
        again.checkLongRun()
        #expect(again.isLongRunQuestionOpen)
    }

    // An arrival GPS saw 13 hours ago isn't kept, and none is made up.
    @Test func continueDropsAnOldArrivalWithoutMakingOneUp() throws {
        let h = try Harness()
        let store = h.makeStore()
        store.start(h.route)
        let stop = try #require(store.currentStopID)
        h.clock += 60
        store.siteEntered(stop.uuidString, at: h.clock)
        #expect(store.site.arrivedAt != nil)
        h.clock += 13 * 3600
        store.checkLongRun()
        store.continueLongRun()
        #expect(store.site.arrivedAt == nil)
        #expect(store.site.arrivalUnseen)
    }

    // A sheet left open overnight (the text sheet after Done, Can't Service,
    // Below Trigger) and saved under the question: nothing moves on, and no
    // time, visit or record is written. It recorded about 13 hours.
    @Test func nothingMovesOnFromASheetWhileItAsks() throws {
        let h = try Harness()
        let tonight = try visit(for: h.clients[0], daysFrom: 0, in: h)
        try h.context.save()
        let store = relaunched(after: 13, h)
        let shown = try #require(store.currentStopID)
        #expect(store.isLongRunQuestionOpen)
        let completed = store.completeCurrentStop(expecting: shown, recordingServices: [])
        #expect(completed == .longRunQuestionOpen)
        let passed = store.passCurrentStop(expecting: shown)
        #expect(passed == .longRunQuestionOpen)
        let skipped = store.skipCurrentStop(expecting: shown, reason: "Gate locked")
        #expect(skipped == .longRunQuestionOpen)
        // The text sheet's Send or Complete Without Text.
        let sent = NotifyAdvance.Completion.button(drawnStop: shown, recording: []).run(store: store)
        #expect(sent == .longRunQuestionOpen)
        // Below Trigger: nothing moves on, but the check is kept with its note and photo.
        let below = TriggerChecks.passBelowTrigger(h.route.sortedStops[0], of: h.clients[0], store: store,
                                                   routeName: "", operatorID: "op", note: "Dusting",
                                                   photos: [photo(h)], in: h.context, now: h.clock)
        #expect(below == .longRunQuestionOpen)
        let checks = try h.context.fetch(FetchDescriptor<TriggerCheck>())
        #expect(checks.count == 1)
        let check = try #require(checks.first)
        #expect(check.note == "Dusting")
        #expect(TriggerChecks.photos(of: check, in: h.context).count == 1)
        let stop = h.route.sortedStops[0]
        #expect(store.currentStopIndex == 0)
        #expect(store.currentStopID == shown)
        #expect(stop.actualMinutes == 0)
        #expect(stop.cantServiceReason.isEmpty)
        #expect(h.clients[0].totalVisits == 0)
        #expect(tonight.status == .scheduled)
        #expect(try h.context.fetch(FetchDescriptor<ServiceRecord>()).isEmpty)
        #expect(store.isLongRunQuestionOpen)
    }

    private func photo(_ h: Harness) -> CapturedPhoto {
        CapturedPhoto(image: UIImage(systemName: "circle") ?? UIImage(), capturedAt: h.clock, source: .camera)
    }

    // Below Trigger saved while it asked, then again after Continue: the one
    // check is updated (its note, the new photo added), and the stop moves on.
    @Test func belowTriggerSavedAgainAfterContinueUpdatesTheOneCheck() throws {
        let h = try Harness()
        let store = relaunched(after: 13, h)
        let stop = h.route.sortedStops[0]
        let first = TriggerChecks.passBelowTrigger(stop, of: h.clients[0], store: store, routeName: "",
                                                   operatorID: "op", note: "Dusting", photos: [photo(h)],
                                                   in: h.context, now: h.clock)
        #expect(first == .longRunQuestionOpen)
        store.continueLongRun()
        h.clock += 5 * 60
        let again = TriggerChecks.passBelowTrigger(stop, of: h.clients[0], store: store, routeName: "",
                                                   operatorID: "op", note: "Half an inch", photos: [photo(h)],
                                                   in: h.context, now: h.clock)
        #expect(again == .movedOn)
        let checks = try h.context.fetch(FetchDescriptor<TriggerCheck>())
        #expect(checks.count == 1)
        let check = try #require(checks.first)
        #expect(check.note == "Half an inch")
        #expect(check.checkedAt == h.clock)
        #expect(TriggerChecks.photos(of: check, in: h.context).count == 2)
        let photos = try h.context.fetch(FetchDescriptor<StopPhoto>())
        #expect(photos.count == 2)
        #expect(store.currentStopIndex == 1)
        #expect(stop.actualMinutes == 0)
        #expect(h.clients[0].totalVisits == 0)
    }

    // Re-saved with the note cleared (the sheet opens with the kept note):
    // the note is cleared. It kept "Dusting".
    @Test func belowTriggerSavedAgainWithTheNoteClearedClearsIt() throws {
        let h = try Harness()
        let store = relaunched(after: 13, h)
        let stop = h.route.sortedStops[0]
        _ = TriggerChecks.passBelowTrigger(stop, of: h.clients[0], store: store, routeName: "", operatorID: "op",
                                           note: "Dusting", photos: [], in: h.context, now: h.clock)
        store.continueLongRun()
        let again = TriggerChecks.passBelowTrigger(stop, of: h.clients[0], store: store, routeName: "",
                                                   operatorID: "op", note: "  ", photos: [], in: h.context,
                                                   now: h.clock)
        #expect(again == .movedOn)
        let checks = try h.context.fetch(FetchDescriptor<TriggerCheck>())
        #expect(checks.count == 1)
        let note = checks.first?.note
        #expect(note == "")
    }

    // Below Trigger kept under the question, then Continue and the stop is
    // completed after all: the kept check and its photo go once Undo can't
    // bring them back, so the report, a restart of the route and the storm
    // card don't read the serviced stop as below trigger. A check from
    // another run or at another stop stays.
    @Test func completingTheStopDeletesTheCheckKeptThere() throws {
        let h = try Harness()
        let store = relaunched(after: 13, h)
        let run = try #require(store.runID)
        let day = try #require(store.runStartedAt)
        let stop = h.route.sortedStops[0]
        let below = TriggerChecks.passBelowTrigger(stop, of: h.clients[0], store: store, routeName: "",
                                                   operatorID: "op", note: "Dusting", photos: [photo(h)],
                                                   in: h.context, now: h.clock)
        #expect(below == .longRunQuestionOpen)
        // The same stop on an earlier run, and the next stop on this run.
        let earlierDay = day.addingTimeInterval(-3 * 86_400)
        let otherRun = TriggerChecks.checkAtStop(stop, of: h.clients[0], run: UUID(), routeName: "",
                                                 arrivedAt: nil, day: earlierDay, note: "Earlier",
                                                 operatorID: "op", in: h.context, now: h.clock)
        let otherStop = TriggerChecks.checkAtStop(h.route.sortedStops[1], of: h.clients[1], run: run,
                                                  routeName: "", arrivedAt: nil, day: day, note: "Next",
                                                  operatorID: "op", in: h.context, now: h.clock)
        try h.context.save()
        #expect(TriggerChecks.existingCheckAtStop(stop.id, run: run, in: h.context) != nil)
        store.continueLongRun()
        h.clock += 10 * 60
        let done = NotifyAdvance.Completion.button(drawnStop: stop.id, recording: []).run(store: store)
        #expect(done == .movedOn)
        #expect(h.clients[0].totalVisits == 1)
        // Held while Undo could bring it back (RouteOneTapDoneTests), then gone.
        #expect(TriggerChecks.existingCheckAtStop(stop.id, run: run, in: h.context) != nil)
        h.clock += ActiveRouteStore.undoWindow + 1
        store.undoWindowEnded()
        #expect(TriggerChecks.existingCheckAtStop(stop.id, run: run, in: h.context) == nil)
        let checks = try h.context.fetch(FetchDescriptor<TriggerCheck>())
        let left = Set(checks.map(\.id))
        #expect(left == [otherRun.id, otherStop.id])
        #expect(try h.context.fetch(FetchDescriptor<StopPhoto>()).isEmpty)
        // What the route page's restart and the Service Report read.
        let opening = TodaysRun.opening(h.route, on: day, checks: checks)
        #expect(!opening.belowTrigger.contains(stop.id))
        #expect(opening.belowTrigger.contains(h.route.sortedStops[1].id))
        let place = Place.id(of: h.clients[0], propertyID: stop.propertyID)
        let reported = ProofOfService.checks(of: h.clients[0], placeID: place, from: day, to: day, in: h.context)
        #expect(reported.isEmpty)
    }

    // After Continue the same sheet completes the stop, timed from Continue.
    @Test func afterContinueTheStopCompletesTimedFromContinue() throws {
        let h = try Harness()
        let store = relaunched(after: 13, h)
        let shown = try #require(store.currentStopID)
        #expect(store.completeCurrentStop(expecting: shown) == .longRunQuestionOpen)
        store.continueLongRun()
        h.clock += 10 * 60
        let sent = NotifyAdvance.Completion.button(drawnStop: shown, recording: []).run(store: store)
        #expect(sent == .movedOn)
        #expect(store.currentStopIndex == 1)
        #expect(h.route.sortedStops[0].actualMinutes == 10)
        #expect(h.clients[0].totalVisits == 1)
    }

    // Coming back to the front asks, and the Live Activity is updated (it
    // starts a new one when the system has ended it).
    @Test func becomingActiveAsksAndRefreshesTheLiveActivity() throws {
        let h = try Harness()
        let surfaces = FakeRouteSurfaces()
        let store = h.makeStore(surfaces)
        store.start(h.route)
        surfaces.calls = []
        h.clock += 13 * 3600
        store.sceneBecameActive()
        #expect(store.isLongRunQuestionOpen)
        #expect(surfaces.calls == ["update"])
    }

    // MARK: - Ending early doesn't say "Route Complete"

    private func progress(done: Int, of total: Int) -> RouteProgress {
        RouteProgress(routeID: UUID(), routeName: "Tuesday", currentStopName: "Client \(done)",
                      currentStopAddress: "", currentStopNumber: min(done + 1, total), totalStops: total,
                      completedStops: done)
    }

    @Test func anEarlyEndWritesTheRealCount() {
        let data = SystemRouteSurfaces.widgetData(progress(done: 3, of: 10), isActive: false)
        #expect(data.completedStops == 3)
        #expect(data.isEndedEarly)
        #expect(!data.isComplete)
        let line = TodayRouteWidgetData.endedLine(completed: data.completedStops, total: data.totalStops)
        #expect(line == "Route ended · 3 of 10")
        let final = SystemRouteSurfaces.finalProgress(progress(done: 3, of: 10))
        #expect(final.currentStopName == "Route ended · 3 of 10")
        #expect(final.currentStopNumber == 3)
    }

    /// An ended route's Live Activity stays up 30 seconds, except in an
    /// offline demo launch: iOS would launch the app in the background when
    /// the time is up, without the launch's arguments (the QA pre-pass).
    @Test func anEndedRoutesLiveActivityLingersExceptInAnOfflineDemoLaunch() {
        #expect(SystemRouteSurfaces.endedLinger(offlineDemo: false) == 30)
        #expect(SystemRouteSurfaces.endedLinger(offlineDemo: true) == nil)
    }

    @Test func everyStopDoneStillSaysRouteComplete() {
        let data = SystemRouteSurfaces.widgetData(progress(done: 10, of: 10), isActive: false)
        #expect(data.isComplete)
        #expect(!data.isEndedEarly)
        #expect(SystemRouteSurfaces.finalProgress(progress(done: 10, of: 10)).currentStopName == "Route Complete")
    }

    // Ended after one stop of three: the widget and the Live Activity's last
    // state say so, not "Route Complete".
    @Test func endingAfterOneStopEndsWithOneDone() throws {
        let h = try Harness()
        let surfaces = FakeRouteSurfaces()
        let store = h.makeStore(surfaces)
        store.start(h.route)
        store.completeShownStop()
        store.end()
        #expect(surfaces.calls.last == "end")
        let ended = try #require(surfaces.last)
        // What the widget and the Live Activity are given at the end: it
        // counted every stop as done and read "Route Complete".
        let widget = SystemRouteSurfaces.widgetData(ended, isActive: false)
        #expect(widget.completedStops == 1)
        #expect(widget.totalStops == 3)
        #expect(widget.isEndedEarly)
        #expect(!widget.isComplete)
        let final = SystemRouteSurfaces.finalProgress(ended)
        #expect(final.currentStopName == "Route ended · 1 of 3")
        #expect(final.currentStopNumber == 1)
    }

    // What 1.10 wrote at an end (every stop counted as done) still reads.
    @Test func widgetDataFromTheLastVersionStillReads() throws {
        let json = #"{"routeName":"Tuesday","totalStops":8,"completedStops":8,"nextStopName":"","nextStopAddress":"","isActive":false,"lastUpdated":0}"#
        let data = try JSONDecoder().decode(TodayRouteWidgetData.self, from: Data(json.utf8))
        #expect(data.isComplete)
        #expect(!data.isEndedEarly)
    }

    @Test func anEndedOrDismissedLiveActivityIsReplaced() {
        #expect(!LiveActivityCandidate.needsReplacing(.active))
        #expect(!LiveActivityCandidate.needsReplacing(.pending))
        #expect(LiveActivityCandidate.needsReplacing(.ended))
        #expect(LiveActivityCandidate.needsReplacing(.dismissed))
        #expect(LiveActivityCandidate.needsReplacing(.stale))
    }

    // MARK: - Message All means everyone still ahead

    @Test func messageAllIsTheCurrentStopAndThoseAfter() throws {
        let h = try Harness()
        let store = h.makeStore()
        store.start(h.route)
        store.completeShownStop()
        let ahead = store.stopsAhead.map(\.id)
        let expected = Array(h.route.sortedStops.dropFirst()).map(\.id)
        #expect(ahead == expected)
        store.completeShownStop()
        store.completeShownStop()
        #expect(store.stopsAhead.isEmpty)
    }

    // MARK: - The "min away" refresh

    @Test func theETARefreshesOnlyAfterTimeAndDistance() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let here = CLLocation(latitude: 45.0, longitude: -75.0)
        let near = CLLocation(latitude: 45.001, longitude: -75.0)    // about 110 m
        let far = CLLocation(latitude: 45.005, longitude: -75.0)     // about 555 m
        #expect(ETARefresh.isDue(lastAt: start, lastFrom: here, now: start + 91, location: far, isActive: true))
        // Too soon.
        #expect(!ETARefresh.isDue(lastAt: start, lastFrom: here, now: start + 60, location: far, isActive: true))
        // Not far enough.
        #expect(!ETARefresh.isDue(lastAt: start, lastFrom: here, now: start + 600, location: near, isActive: true))
        // In the background, never.
        #expect(!ETARefresh.isDue(lastAt: start, lastFrom: here, now: start + 600, location: far, isActive: false))
        // The stop's first estimate is the screen's own.
        #expect(!ETARefresh.isDue(lastAt: nil, lastFrom: nil, now: start, location: far, isActive: true))
    }

    // MARK: - The review prompt waits for a finished route

    @Test func theReviewPromptCountsOnlyAFinishedRouteOnce() {
        let run = UUID()
        #expect(ReviewPrompt.counts(stopCount: 5, allStopsDone: true, runID: run, lastCountedRunID: ""))
        // End Route tapped mid-route, or Back and End again.
        #expect(!ReviewPrompt.counts(stopCount: 5, allStopsDone: false, runID: run, lastCountedRunID: ""))
        #expect(!ReviewPrompt.counts(stopCount: 5, allStopsDone: true, runID: run,
                                     lastCountedRunID: run.uuidString))
        // A short route.
        #expect(!ReviewPrompt.counts(stopCount: 4, allStopsDone: true, runID: run, lastCountedRunID: ""))
    }
}
