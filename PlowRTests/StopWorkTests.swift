//
//  StopWorkTests.swift
//  PlowRTests
//

import Foundation
import SwiftData
import Testing
@testable import PlowR

/// A stop's work as a plain value (`StopWork`): the Service Log records it by
/// the same rules, whether or not the stop, its route, or the client is still
/// in the database.
@MainActor
struct StopWorkTests {
    typealias Harness = ActiveRouteStoreTests.Harness

    private func records(_ h: Harness) throws -> [ServiceRecord] {
        try h.context.fetch(FetchDescriptor<ServiceRecord>())
    }

    private func visit(_ h: Harness, clientID: String? = nil, propertyID: String = "",
                       at date: Date? = nil) -> ScheduledVisit {
        let visit = ScheduledVisit(operatorID: "op", clientID: clientID ?? h.client.id.uuidString,
                                   clientName: h.client.name, clientAddress: h.client.address,
                                   scheduledDate: date ?? h.clock)
        visit.propertyID = propertyID
        h.context.insert(visit)
        return visit
    }

    /// Work written out field by field, with no `RouteStop` read: what's left
    /// when the stop and its route are gone.
    private func work(_ h: Harness, run: UUID = UUID(), stop: UUID = UUID(), clientID: String? = nil,
                      propertyID: String? = nil, runDay: Date? = nil, startedAt: Date? = nil) -> StopWork {
        let client = clientID ?? h.client.id.uuidString
        let start = startedAt ?? h.clock
        return StopWork(run: run, stop: stop, clientID: client, clientName: "Client 0",
                        propertyID: propertyID ?? client, address: "0 Main St", isBillable: true,
                        routeID: h.route.id.uuidString, routeName: "Tuesday", runDay: runDay,
                        startedAt: start, finishedAt: start + 600, minutes: 10)
    }

    @Test func aStopsWorkIsReadFromTheStopItsRouteAndItsClient() throws {
        let h = try Harness(stopCount: 1)
        let stop = h.route.sortedStops[0]
        stop.clientName = "An old copy"
        stop.clientAddress = "9 Rental Rd"
        stop.propertyID = "rental"
        h.client.isComped = true
        let run = UUID()
        let day = h.clock - 86_400

        let work = StopWork(stop, of: h.client, run: run, startedAt: h.clock, runDay: day,
                            finishedAt: h.clock + 300, minutes: 5)
        #expect(work == StopWork(run: run, stop: stop.id, clientID: h.client.id.uuidString, clientName: "Client 0",
                                 propertyID: "rental", address: "9 Rental Rd", isBillable: false,
                                 routeID: h.route.id.uuidString, routeName: "Tuesday", runDay: day,
                                 startedAt: h.clock, finishedAt: h.clock + 300, minutes: 5))

        // The main place is the client's own ID, and a stop not completed
        // yet has only its start.
        stop.propertyID = ""
        stop.route = nil
        let open = StopWork(stop, of: h.client, run: run, startedAt: h.clock, runDay: nil)
        #expect(open.propertyID == h.client.id.uuidString)
        #expect(open.routeID.isEmpty && open.routeName.isEmpty)
        #expect(open.finishedAt == h.clock && open.minutes == 0)
    }

    // Written from the value alone, the record is the one the stop itself
    // gives, field for field.
    @Test func theValueAndTheStopWriteTheSameRecord() throws {
        let h = try Harness(stopCount: 1)
        let stop = h.route.sortedStops[0]
        let run = UUID()
        let fromStop = ServiceLog.recordStop(stop, of: h.client, run: run, operatorID: "op", startedAt: h.clock,
                                             runDay: h.clock, finishedAt: h.clock + 600, minutes: 10, in: h.context)
        var expected = ServiceRecord.Fields(of: fromStop)
        h.context.delete(fromStop)
        try h.context.save()

        let fromValue = ServiceLog.recordStop(work(h, run: run, stop: stop.id, runDay: h.clock), operatorID: "op",
                                              in: h.context)
        expected.createdAt = fromValue.createdAt
        #expect(ServiceRecord.Fields(of: fromValue) == expected)
        #expect(fromValue.sourceKey == ServiceLog.stopKey(run: run, stop: stop.id))
        #expect(fromValue.source == .route)
        // Said outright too: both ways share the code that writes them.
        #expect(fromValue.clientID == h.client.id.uuidString && fromValue.propertyID == h.client.id.uuidString)
        #expect(fromValue.clientName == "Client 0" && fromValue.propertyAddress == "0 Main St")
        #expect(fromValue.routeID == h.route.id.uuidString && fromValue.routeName == "Tuesday")
        #expect(fromValue.runID == run.uuidString && fromValue.stopID == stop.id.uuidString)
        #expect(fromValue.runDay == h.clock && fromValue.startedAt == h.clock)
        #expect(fromValue.performedAt == h.clock + 600 && fromValue.minutes == 10)
        #expect(fromValue.isBillable)
    }

    // The route and its stop deleted since, and a second visit booked that
    // day (so the day no longer says which visit it was): the work is still
    // found by its run and stop, never written a second time.
    @Test func workWhoseStopIsGoneFindsItsRecord() throws {
        let h = try Harness(stopCount: 1)
        let stop = h.route.sortedStops[0]
        let run = UUID(), stopID = stop.id
        let due = visit(h)
        let first = ServiceLog.recordStop(stop, of: h.client, run: run, operatorID: "op", startedAt: h.clock,
                                          finishedAt: h.clock + 60, minutes: 1, in: h.context)
        var again = work(h, run: run, stop: stopID)
        h.context.delete(stop)
        h.context.delete(h.route)
        let booked = visit(h)
        try h.context.save()

        again.minutes = -3
        let second = ServiceLog.recordStop(again, operatorID: "op", in: h.context)
        #expect(second.id == first.id)
        #expect(try records(h).count == 1)
        #expect(second.visitID == due.id.uuidString)
        #expect(booked.status == .scheduled)
        #expect(second.performedAt == h.clock + 600)
        // Never less than nothing, as for a stop.
        #expect(second.minutes == 0)
    }

    // With no stop to go by, the day's visit is completed, its series
    // continues, and the invoice already made for it takes the job.
    @Test func workWithNoStopCompletesTheDaysVisit() throws {
        let h = try Harness(stopCount: 1)
        let due = visit(h)
        due.isRecurring = true
        due.recurrenceType = .weekly
        let invoice = ServiceLog.newDraftInvoice(for: h.client, items: [], operatorID: "op", now: h.clock,
                                                 in: h.context)
        due.proposalID = invoice.id.uuidString
        try h.context.save()

        let record = ServiceLog.recordStop(work(h), operatorID: "op", in: h.context)
        #expect(record.sourceKey == ServiceLog.visitKey(due.id))
        #expect(record.visitID == due.id.uuidString)
        #expect(due.status == .completed && due.serviceLogged)
        #expect(due.completedAt == h.clock + 600)
        #expect(record.invoiceID == invoice.id.uuidString)
        let next = try h.context.fetch(FetchDescriptor<ScheduledVisit>()).filter { $0.id != due.id }
        #expect(next.map(\.status) == [.scheduled])
    }

    // A night run's work is its first day's, and work at one place is never
    // another place's visit.
    @Test func workIsMatchedByItsRunsDayAndItsPlace() throws {
        let h = try Harness(stopCount: 1)
        let tonight = visit(h)
        let tomorrow = visit(h, at: h.clock + 86_400)
        try h.context.save()
        let late = h.clock + 86_400
        #expect(ServiceLog.visitForStop(work(h, runDay: h.clock, startedAt: late), in: h.context)?.id == tonight.id)
        #expect(ServiceLog.visitForStop(work(h, startedAt: late), in: h.context)?.id == tomorrow.id)
        #expect(ServiceLog.visitForStop(work(h, propertyID: "rental"), in: h.context) == nil)
        tonight.propertyID = "rental"
        #expect(ServiceLog.visitForStop(work(h, propertyID: "rental"), in: h.context)?.id == tonight.id)
        #expect(ServiceLog.visitForStop(work(h), in: h.context) == nil)
    }

    // No client on file: a record of its own, never a client-less visit's
    // that happens to be on the same day.
    @Test func workWithNoClientIsNoOnesVisit() throws {
        let h = try Harness(stopCount: 1)
        let walkIn = visit(h, clientID: "")
        try h.context.save()
        var alone = work(h, clientID: "")
        alone.isBillable = false
        let record = ServiceLog.recordStop(alone, operatorID: "op", in: h.context)
        #expect(walkIn.status == .scheduled)
        #expect(record.sourceKey == ServiceLog.stopKey(run: alone.run, stop: alone.stop))
        #expect(record.clientID.isEmpty && record.visitID.isEmpty)
        #expect(record.clientName == "Client 0" && record.propertyAddress == "0 Main St")
        #expect(!record.isBillable)
    }
}
