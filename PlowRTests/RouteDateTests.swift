//
//  RouteDateTests.swift
//  PlowRTests
//

import Foundation
import SwiftData
import Testing
import UIKit
@testable import PlowR

/// The route's date: the day a run's work counts for. A run started between
/// midnight and noon can be set to the day before (the driver who set off at
/// 12:20 AM for last night's visits), and each job keeps the day, so the next
/// day's visit is never taken for work already done.
///
/// Thursday is December 10, 2026; Friday, December 11. All in New York.
@MainActor
struct RouteDateTests {
    typealias Harness = ActiveRouteStoreTests.Harness

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York") ?? .current
        return calendar
    }

    private func at(_ day: Int, _ hour: Int, _ minute: Int = 0, month: Int = 12, year: Int = 2026) throws -> Date {
        try #require(calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute)))
    }

    private func visit(_ h: Harness, client index: Int = 0, on date: Date) throws -> ScheduledVisit {
        let client = h.clients[index]
        let visit = ScheduledVisit(operatorID: "op", clientID: client.id.uuidString, clientName: client.name,
                                   clientAddress: client.address, scheduledDate: date)
        h.context.insert(visit)
        try h.context.save()
        return visit
    }

    private func records(_ h: Harness) throws -> [ServiceRecord] {
        try h.context.fetch(FetchDescriptor<ServiceRecord>())
    }

    private func isDay(_ date: Date?, _ day: Int, month: Int = 12) -> Bool {
        guard let date else { return false }
        let parts = calendar.dateComponents([.month, .day], from: date)
        return parts.month == month && parts.day == day
    }

    /// A run started Friday at 12:20 AM.
    private func startedFridayMorning(_ h: Harness) throws -> ActiveRouteStore {
        h.clock = try at(11, 0, 20)
        let store = h.makeStore(calendar: calendar)
        store.start(h.route)
        return store
    }

    /// 12:20 AM Friday by this phone's calendar, which the screen goes by.
    private func phonesFriday() throws -> Date {
        try #require(Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 11, minute: 20)))
    }

    /// Thursday evening's visit, done from the Schedule with a $45 mow (the
    /// catalog says $40) and a note. It's 12:20 AM Friday now.
    private func mowedThursdayFromTheSchedule(_ h: Harness) throws -> (mow: ServiceItem, job: ServiceRecord) {
        let mow = ServiceItem(name: "Mow", category: "lawn", unitType: "flat", pricePerUnit: 40, operatorID: "op",
                              sortOrder: 0)
        h.context.insert(mow)
        h.clock = try phonesFriday()
        let thursday = try visit(h, on: h.clock.addingTimeInterval(-6 * 3600))
        let job = try #require(ServiceLog.complete(thursday, among: [thursday], in: h.context, now: h.clock))
        job.lines = [ServiceRecord.Line(serviceID: mow.id.uuidString, name: "Mow", unitType: "flat", price: 45)]
        job.notes = "Gate open"
        try h.context.save()
        return (mow, job)
    }

    // MARK: - The Friday case

    // Set to Thursday, the run's job is Thursday night's. Thursday's visit
    // hadn't reached this device, so the job is the stop's own. Friday's own
    // visit, completed on the Schedule, must not take it: Friday would never
    // be billed. Thursday's visit, once it arrives, does take it.
    @Test func fridaysVisitNeverTakesThursdayNightsJob() throws {
        let h = try Harness(stopCount: 1)
        let store = try startedFridayMorning(h)
        #expect(store.setRunDay(.dayBefore))
        h.clock += 15 * 60                                    // 12:35 AM Friday
        store.completeShownStop()
        let job = try #require(try records(h).first)
        #expect(job.visitID.isEmpty && isDay(job.runDay, 10))
        let friday = try visit(h, on: at(11, 10))
        let thursday = try visit(h, on: at(10, 20))

        #expect(ServiceLog.routeJob(for: friday, in: h.context, calendar: calendar) == nil)
        #expect(ServiceLog.routeJob(for: thursday, in: h.context, calendar: calendar)?.id == job.id)

        // Friday's work is a job of its own, still to bill.
        let fridays = try #require(ServiceLog.complete(friday, among: [friday], in: h.context, now: at(11, 11),
                                                       linking: ServiceLog.routeJob(for: friday, in: h.context,
                                                                                    calendar: calendar)))
        #expect(fridays.id != job.id)
        #expect(ServiceLog.isUnbilled(fridays, in: h.context))
        #expect(try records(h).count == 2)
        // Thursday's takes the route's job: no second one, so no double bill.
        let thursdays = try ServiceLog.complete(thursday, among: [thursday], in: h.context, now: at(11, 11),
                                                linking: ServiceLog.routeJob(for: thursday, in: h.context,
                                                                             calendar: calendar))
        #expect(thursdays?.id == job.id)
        #expect(try records(h).count == 2)
    }

    // The other way: both visits are here, and the stop completes the one on
    // the route's date, leaving the other due.
    @Test func theStopCompletesTheVisitOnTheRoutesDate() throws {
        let h = try Harness(stopCount: 1)
        let thursday = try visit(h, on: at(10, 20))
        let friday = try visit(h, on: at(11, 10))
        let store = try startedFridayMorning(h)
        #expect(store.setRunDay(.dayBefore))
        let began = h.clock
        h.clock += 15 * 60
        store.completeShownStop()
        #expect(thursday.status == .completed && friday.status == .scheduled)
        let job = try #require(try records(h).first)
        #expect(job.visitID == thursday.id.uuidString && isDay(job.runDay, 10))
        // The real clock is untouched.
        #expect(job.startedAt == began && job.performedAt == h.clock && job.minutes == 15)
        #expect(store.runStartedAt == began)
        #expect(thursday.completedAt == h.clock)
    }

    // Nothing set: Friday's, as before this existed.
    @Test func withNoDateSetTheRunCountsForTheDayItStarted() throws {
        let h = try Harness(stopCount: 1)
        let thursday = try visit(h, on: at(10, 20))
        let friday = try visit(h, on: at(11, 10))
        let store = try startedFridayMorning(h)
        #expect(store.runDay == h.clock)
        h.clock += 15 * 60
        store.completeShownStop()
        #expect(thursday.status == .scheduled && friday.status == .completed)
        #expect(isDay(try records(h).first?.runDay, 11))
    }

    // Set to Thursday, then back.
    @Test func theDateCanBePutBack() throws {
        let h = try Harness(stopCount: 1)
        let store = try startedFridayMorning(h)
        #expect(store.setRunDay(.dayBefore))
        #expect(isDay(store.runDay, 10))
        #expect(store.setRunDay(.startDay))
        #expect(store.runDay == store.runStartedAt)
    }

    // MARK: - A run from the evening before

    // Started Thursday at 10 PM, first stop completed at 12:40 AM Friday: the
    // run's earliest record starts on Friday, which read as Friday's run.
    @Test func aTenPMRunWhoseFirstRecordIsAfterMidnightIsThatNights() throws {
        let h = try Harness(stopCount: 2)
        h.clock = try at(10, 22)
        let store = h.makeStore(calendar: calendar)
        store.start(h.route)
        // The first stop is passed at 12:30 AM, so no record starts on Thursday.
        h.clock = try at(11, 0, 30)
        store.passCurrentStop(expecting: h.route.sortedStops[0].id)
        h.clock = try at(11, 0, 40)
        store.completeShownStop()
        let job = try #require(try records(h).first)
        #expect(try job.runDay == at(10, 22))
        #expect(isDay(job.startedAt, 11))
        let friday = try visit(h, client: 1, on: at(11, 10))
        #expect(ServiceLog.routeJob(for: friday, in: h.context, calendar: calendar) == nil)
        let thursday = try visit(h, client: 1, on: at(10, 20))
        #expect(ServiceLog.routeJob(for: thursday, in: h.context, calendar: calendar)?.id == job.id)
        // A record from before the day was kept is still read by its run's
        // earliest start, and nothing fills the day in.
        job.runDay = nil
        #expect(ServiceLog.routeJob(for: thursday, in: h.context, calendar: calendar) == nil)
        #expect(ServiceLog.routeJob(for: friday, in: h.context, calendar: calendar)?.id == job.id)
        #expect(job.runDay == nil)
    }

    // MARK: - Every way of recording, and a check

    // Record Services' Save, which the card's Camera saves through too.
    @Test func recordServicesKeepsTheDay() throws {
        let h = try Harness(stopCount: 1)
        let store = try startedFridayMorning(h)
        #expect(store.setRunDay(.dayBefore))
        let stop = h.route.sortedStops[0]
        let run = try #require(store.runID)
        let outcome = StopRecordingSave.save(StopRecording(services: [], zones: []), notes: "Gate open", photos: [],
                                             invoice: .none, contract: nil, for: stop, of: h.client, run: run,
                                             operatorID: "op", startedAt: h.clock, runDay: store.runDay,
                                             in: h.context)
        #expect(outcome.failure == nil)
        #expect(outcome.record.runDay == store.runDay)
        #expect(outcome.record.startedAt == nil && outcome.record.performedAt == h.clock)
        #expect(!store.canChangeRunDay)
        // Completing finds that record.
        h.clock += 600
        store.completeShownStop()
        #expect(try records(h).count == 1)
    }

    // What the route screen asks as it draws, through the memos it keeps.
    // Thursday's visit was done from the Schedule, so once the route is
    // Thursday's its work is already recorded; as Friday's there's none yet.
    @Test func theScreensQuestionsFollowTheDate() throws {
        let h = try Harness(stopCount: 1)
        let (mow, _) = try mowedThursdayFromTheSchedule(h)
        let stop = h.route.sortedStops[0]
        stop.expectedServiceIDs = [mow.id.uuidString]
        stop.hasOwnServices = true
        let store = h.makeStore()
        store.start(h.route)

        let checks = StopChecksMemo(), buttons = MainButtonMemo()
        func isRecorded() -> Bool {
            StopChecks.answer(for: stop, client: h.client, store: store, contracts: [], services: [mow],
                              in: h.context, memo: checks).isWorkRecorded
        }
        func button() -> OneTapServices.MainButton {
            OneTapServices.mainButton(for: stop, client: h.client, catalog: [mow], operatorID: "op", store: store,
                                      in: h.context, memo: buttons)
        }
        #expect(!isRecorded())
        #expect(button() == .done(serviceIDs: [mow.id.uuidString], names: ["Mow"]))
        #expect(store.setRunDay(.dayBefore))
        #expect(isRecorded())
        #expect(button() == .completeRoute)
        #expect(store.setRunDay(.startDay))
        #expect(!isRecorded())
    }

    // Record Services and the card's Camera open on Thursday's job, and a
    // photo that can't be saved leaves that job as it was.
    @Test func recordServicesOpensTheDatesJob() throws {
        let h = try Harness(stopCount: 1)
        let (mow, job) = try mowedThursdayFromTheSchedule(h)
        let stop = h.route.sortedStops[0]
        let store = h.makeStore()
        store.start(h.route)
        #expect(store.setRunDay(.dayBefore))
        let run = try #require(store.runID)
        let image = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).image { $0.fill(CGRect(x: 0, y: 0, width: 8, height: 8)) }
        let photo = CapturedPhoto(image: image, capturedAt: h.clock, source: .camera)
        let before = try #require(StopPhoto.make(from: photo, isBefore: true, operatorID: "op",
                                                 clientID: h.client.id.uuidString, routeID: "",
                                                 recordID: job.id.uuidString))
        h.context.insert(before)
        try h.context.save()

        let opened = StopRecordingSave.current(for: stop, of: h.client, catalog: [mow], operatorID: "op", run: run,
                                               startedAt: h.clock, runDay: store.runDay, in: h.context)
        #expect(opened.notes == "Gate open")
        func photos() -> Int {
            StopRecordingSave.photoCount(for: stop, of: h.client, run: run, startedAt: h.clock,
                                         runDay: store.runDay, in: h.context)
        }
        func savePhoto(_ save: (ModelContext) throws -> Void) -> StopRecordingSave.Outcome {
            StopRecordingSave.savePhoto(photo, catalog: [mow], for: stop, of: h.client, run: run, operatorID: "op",
                                        startedAt: h.clock, runDay: store.runDay, in: h.context, save: save)
        }
        #expect(photos() == 1)
        #expect(savePhoto { _ in throw CancellationError() }.failure != nil)
        #expect(try records(h).map(\.id) == [job.id])
        #expect(job.runID.isEmpty && job.runDay == nil && photos() == 1)
        #expect(savePhoto { try $0.save() }.failure == nil)
        #expect(try records(h).map(\.id) == [job.id])
        #expect(job.lines.map(\.price) == [45] && job.runDay == store.runDay && photos() == 2)
    }

    // A Done button drawn before the date was set still names Mow. Thursday's
    // job has it already, so completing adds nothing.
    @Test func doneAddsNothingToTheDatesJob() throws {
        let h = try Harness(stopCount: 1)
        let (mow, job) = try mowedThursdayFromTheSchedule(h)
        let store = h.makeStore()
        store.start(h.route)
        #expect(store.setRunDay(.dayBefore))
        let stop = h.route.sortedStops[0]
        store.completeCurrentStop(expecting: stop.id, recordingServices: [mow.id.uuidString])
        #expect(try records(h).map(\.id) == [job.id])
        #expect(job.lines.map(\.price) == [45] && stop.completedServiceIDs.isEmpty)
    }

    // Below Trigger goes by the route's date; what a job is billed under, by
    // when the stop really started. Each contract covers one of the days.
    @Test func belowTriggerGoesByTheDateAndBillingByTheClock() throws {
        let h = try Harness(stopCount: 1)
        h.clock = try phonesFriday()
        func contract(_ name: String, on day: Date) -> Contract {
            let contract = Contract(name: name, startDate: day, endDate: day, operatorID: "op")
            contract.clientID = h.client.id.uuidString
            contract.placeIDs = [h.client.id.uuidString]
            contract.triggerInches = name == "Thursday" ? 2 : 0
            contract.signedAt = day
            h.context.insert(contract)
            return contract
        }
        let contracts = [contract("Thursday", on: h.clock.addingTimeInterval(-6 * 3600)), contract("Friday", on: h.clock)]
        try h.context.save()
        let stop = h.route.sortedStops[0]
        let store = h.makeStore()
        store.start(h.route)
        let memo = StopChecksMemo()
        func trigger() -> Double? {
            StopChecks.answer(for: stop, client: h.client, store: store, contracts: contracts, services: [],
                              in: h.context, memo: memo).belowTrigger?.inches
        }
        #expect(trigger() == nil)
        #expect(store.setRunDay(.dayBefore))
        #expect(trigger() == 2)
        h.clock += 600
        store.completeShownStop()
        let job = try #require(try records(h).first)
        #expect(job.runDay == store.runDay)
        #expect(Contracts.contract(covering: job, among: contracts)?.name == "Friday")
    }

    // The day before is kept as its noon, so a device a few hours away reads
    // the same day.
    @Test func theDayBeforeIsTheSameDayFromAnotherTimeZone() throws {
        let day = RouteDate.day(.dayBefore, runStartedAt: try at(11, 0, 20), calendar: calendar)
        for zone in ["America/Los_Angeles", "Europe/London"] {
            var there = calendar
            there.timeZone = try #require(TimeZone(identifier: zone))
            #expect(there.component(.day, from: day) == 10)
        }
    }

    // The screen can't be run here, so its calls are read: Record Services,
    // the recap, the invoice and the photo count are all told the route's
    // date, never the start time.
    @Test func theScreenPassesTheRoutesDate() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let folder = root.appendingPathComponent("PlowR/Views/ActiveRoute")
        let screen = try String(contentsOf: folder.appendingPathComponent("ActiveRouteView.swift"), encoding: .utf8)
        let passed = screen.matches(of: /runDay: ([\w.]+)/).map { String($0.1) }
        #expect(passed == Array(repeating: "store.runDay", count: 4))
        let recap = try String(contentsOf: folder.appendingPathComponent("RouteRecapView.swift"), encoding: .utf8)
        #expect(recap.contains("runDay: runDay\n"))
        let recorder = try String(contentsOf: folder.appendingPathComponent("StopServiceRecorderView.swift"),
                                  encoding: .utf8)
        #expect(recorder.matches(of: /runDay: runDay\b/).count == 3)
    }

    // A visit's record another run made, taken over by a run that knows no
    // day: the other run's day doesn't stay beside this run's ID.
    @Test func aRecordTakenOverDropsTheOtherRunsDay() throws {
        let h = try Harness(stopCount: 1)
        let stop = h.route.sortedStops[0]
        let evening = try at(10, 20)
        _ = try visit(h, on: evening)
        let first = ServiceLog.recordForStop(stop, of: h.client, run: UUID(), operatorID: "op", startedAt: evening,
                                             runDay: evening, in: h.context, calendar: calendar).record
        #expect(first.runDay == evening)
        let run = UUID()
        let taken = ServiceLog.recordForStop(stop, of: h.client, run: run, operatorID: "op", startedAt: evening,
                                             in: h.context, calendar: calendar).record
        #expect(taken.id == first.id && taken.runID == run.uuidString)
        #expect(taken.runDay == nil)
    }

    // The record Undo compares and puts back knows the day.
    @Test func fieldsCarryTheDay() throws {
        let h = try Harness(stopCount: 1)
        let record = ServiceRecord(operatorID: "op", sourceKey: "k", source: .route)
        h.context.insert(record)
        let before = ServiceRecord.Fields(of: record)
        record.runDay = try at(10, 12)
        #expect(ServiceRecord.Fields(of: record) != before)
        before.restore(to: record)
        #expect(record.runDay == nil)
    }

    @Test func aBelowTriggerCheckIsOnTheRoutesDate() throws {
        let h = try Harness(stopCount: 2)
        let store = try startedFridayMorning(h)
        #expect(store.setRunDay(.dayBefore))
        #expect(store.canChangeRunDay)
        TriggerChecks.passBelowTrigger(h.route.sortedStops[0], of: h.client, store: store, routeName: "",
                                       operatorID: "op", note: "", photos: [], in: h.context, now: h.clock,
                                       calendar: calendar)
        let check = try #require(try h.context.fetch(FetchDescriptor<TriggerCheck>()).first)
        #expect(try check.day == at(10, 0))
        #expect(check.checkedAt == h.clock)
        // A check is recorded work: the date stays from here.
        #expect(!store.canChangeRunDay)
        #expect(!store.setRunDay(.startDay))
        #expect(isDay(store.runDay, 10))
    }

    // MARK: - When it can change

    @Test func theDateStaysOnceAStopIsRecordedAndUndoGivesItBack() throws {
        let h = try Harness()
        let thursday = try visit(h, on: at(10, 20))
        let friday = try visit(h, on: at(11, 10))
        let store = try startedFridayMorning(h)
        #expect(store.setRunDay(.dayBefore))
        let stop = h.route.sortedStops[0]
        h.clock += 600
        store.completeShownStop()
        #expect(!store.canChangeRunDay)
        #expect(!store.setRunDay(.startDay))
        #expect(isDay(store.runDay, 10))

        // Undone: nothing is recorded, so it can change, and what the stop
        // completes next follows it.
        h.clock += 5
        #expect(store.undoLastCompletion(expecting: stop.id) == .undone)
        #expect(try records(h).isEmpty)
        #expect(thursday.status == .scheduled && isDay(store.runDay, 10))
        #expect(store.canChangeRunDay)
        #expect(store.setRunDay(.startDay))
        h.clock += 60
        store.completeShownStop()
        #expect(thursday.status == .scheduled && friday.status == .completed)
        #expect(isDay(try records(h).first?.runDay, 11))
    }

    @Test func theDateSurvivesARelaunchAndANewRunClearsIt() throws {
        let h = try Harness()
        h.clock = try at(11, 0, 20)
        let before = h.makeClosedAppStore(calendar: calendar)
        before.start(h.route)
        // Not configured, so it can't tell what's recorded: it changes nothing.
        #expect(!before.setRunDay(.dayBefore))
        let first = h.makeStore(calendar: calendar)
        #expect(first.setRunDay(.dayBefore))
        let set = first.runDay

        h.clock += 600
        let after = h.makeStore(calendar: calendar)
        #expect(after.runDay == set && isDay(after.runDay, 10))
        #expect(try after.runStartedAt == at(11, 0, 20))

        after.start(h.route)
        #expect(after.runDay == h.clock && isDay(after.runDay, 11))
        #expect(after.setRunDay(.dayBefore))
        after.end()
        #expect(after.runDay == nil)
    }

    // A checkpoint with no set date (an older PlowR's) restores as before.
    @Test func aCheckpointWithNoSetDateCountsForItsStart() throws {
        let h = try Harness()
        let start = try at(11, 0, 20)
        h.clock = start + 60
        let old = ActiveRouteStore.Checkpoint(routeID: h.route.id, currentStopIndex: 0,
                                              currentStopID: h.route.sortedStops[0].id, stopStartedAt: start,
                                              runID: UUID(), runStartedAt: start)
        let data = try JSONEncoder().encode(old)
        #expect(!String(decoding: data, as: UTF8.self).contains("chosenRunDay"))
        h.defaults.set(data, forKey: ActiveRouteStore.checkpointKey)
        let store = h.makeStore(calendar: calendar)
        #expect(store.isActive && store.runDay == start)
    }

    // MARK: - The line

    @Test func theLineIsForARunStartedBetweenMidnightAndNoon() throws {
        for (hour, minute, shows) in [(0, 0, true), (0, 20, true), (11, 59, true), (12, 0, false), (22, 0, false)] {
            #expect(try RouteDate.isOffered(runStartedAt: at(11, hour, minute), calendar: calendar) == shows)
        }
        let h = try Harness()
        h.clock = try at(10, 22)
        let store = h.makeStore(calendar: calendar)
        #expect(!store.showsRunDay)                             // no route
        store.start(h.route)
        #expect(!store.showsRunDay && !store.canChangeRunDay)
        #expect(!store.setRunDay(.dayBefore))
        h.clock = try at(11, 1)                                 // still Thursday's run
        #expect(!store.showsRunDay)
        store.end()
        store.start(h.route)
        #expect(store.showsRunDay && store.canChangeRunDay)
        h.clock += 600
        store.completeShownStop()
        #expect(store.showsRunDay && !store.canChangeRunDay)    // the line stays, without Change
    }

    @Test func theLinesWords() throws {
        let friday = try at(11, 0, 20)
        let locale = Locale(identifier: "en_US")
        #expect(RouteDate.short(friday, calendar: calendar, locale: locale) == "Fri, Dec 11")
        let before = RouteDate.day(.dayBefore, runStartedAt: friday, calendar: calendar)
        #expect(RouteDate.short(before, calendar: calendar, locale: locale) == "Thu, Dec 10")
        #expect(RouteDate.spoken(before, calendar: calendar, locale: locale) == "Thursday, December 10")
    }

    // MARK: - Daylight saving

    // The clocks go forward at 2 AM on Sunday, March 14, 2027 and back on
    // Sunday, November 7: the day before is still the day before, from either
    // side of the change, and the night's visits are still matched.
    @Test func aDaylightSavingNight() throws {
        for (month, day) in [(3, 14), (11, 7)] {
            for hour in [0, 1, 3, 11] {
                let start = try at(day, hour, 30, month: month, year: 2027)
                #expect(RouteDate.isOffered(runStartedAt: start, calendar: calendar))
                let before = RouteDate.day(.dayBefore, runStartedAt: start, calendar: calendar)
                #expect(isDay(before, day - 1, month: month))
            }
            // The Monday after, whose day before is 23 or 25 hours long.
            let monday = try at(day + 1, 0, 20, month: month, year: 2027)
            #expect(isDay(RouteDate.day(.dayBefore, runStartedAt: monday, calendar: calendar), day, month: month))

            let h = try Harness(stopCount: 1)
            let saturday = try visit(h, on: at(day - 1, 23, 30, month: month, year: 2027))
            let sunday = try visit(h, on: at(day, 10, month: month, year: 2027))
            h.clock = try at(day, 0, 30, month: month, year: 2027)
            let store = h.makeStore(calendar: calendar)
            store.start(h.route)
            #expect(store.setRunDay(.dayBefore))
            h.clock += 3 * 3600                                 // past the change
            store.completeShownStop()
            #expect(saturday.status == .completed && sunday.status == .scheduled)
            #expect(try records(h).first?.minutes == 180)       // the real time
        }
    }
}
