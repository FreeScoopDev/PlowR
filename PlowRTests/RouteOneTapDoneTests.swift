//
//  RouteOneTapDoneTests.swift
//  PlowRTests
//

import Foundation
import SwiftData
import Testing
import UIKit
@testable import PlowR

/// The route screen's one-tap Done (2.0): the stop completes at once and the
/// text is offered afterwards; Undo from the text sheet; the remembered map
/// app; End Route's count of stops not done; the card's Camera saving
/// through Record Services' path; a failed save taking back everything it
/// did (a stop's and a visit's); `ServiceRecord.Fields` covering every
/// field; and a Below Trigger check that Undo brings back.
@MainActor
struct RouteOneTapDoneTests {
    typealias Harness = ActiveRouteStoreTests.Harness

    private struct SaveFailed: Error {}

    private func item(_ h: Harness, _ name: String, price: Double, order: Int = 0) -> ServiceItem {
        let item = ServiceItem(name: name, category: "lawn", unitType: "flat", pricePerUnit: price, operatorID: "op",
                               sortOrder: order)
        h.context.insert(item)
        return item
    }

    private func screen(_ items: [ServiceItem]) -> StopRecording {
        StopRecording(services: items.map { .init(id: $0.id.uuidString, name: $0.name, unitType: $0.unitType,
                                                  pricePerUnit: $0.pricePerUnit) },
                      zones: [], selectedIDs: Set(items.map(\.id.uuidString)), typedPrices: [:])
    }

    private func image() -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8), format: format).image { context in
            UIColor.gray.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        }
    }

    private func captured(_ h: Harness) -> CapturedPhoto {
        CapturedPhoto(image: image(), capturedAt: h.clock, source: .camera)
    }

    private func count<T: PersistentModel>(_ type: T.Type, _ h: Harness) throws -> Int {
        try h.context.fetchCount(FetchDescriptor<T>())
    }

    // MARK: - Done completes at once

    // Done on a middle stop records the visit and the services it named
    // straight away, with no sheet involved; the text offered after it
    // (the heads-up) completes nothing.
    @Test func doneOnAMiddleStopCompletesItAtOnceAndTheOfferCompletesNothing() throws {
        let h = try Harness(stopCount: 3)
        let mow = item(h, "Mow", price: 40)
        try h.context.save()
        let store = h.makeStore()
        store.start(h.route)
        store.completeShownStop()
        let run = try #require(store.runID)
        let middle = try #require(store.currentStop)
        h.clock += 5 * 60

        let result = store.completeCurrentStop(expecting: middle.id, recordingServices: [mow.id.uuidString])
        #expect(result == .advanced(nextStopIndex: 2))
        #expect(middle.completedServiceIDs == [mow.id.uuidString])
        let record = try #require(ServiceLog.runRecord(run: run, stop: middle.id, in: h.context))
        let names = record.lines.map(\.name)
        #expect(names == ["Mow"])
        #expect(h.clients[1].totalVisits == 1)
        let offer = try #require(store.undoOffer)
        #expect(offer.stopID == middle.id)

        // The heads-up offered next names no stop: Send or No Text completes nothing.
        let headsUp = NotifyAdvance.Completion.headsUp
        #expect(!headsUp.completesStop)
        #expect(headsUp.run(store: store) == .confirmed)
        #expect(store.currentStopIndex == 2)
        #expect(h.clients[2].totalVisits == 0)
        #expect(ServiceLog.runRecord(run: run, stop: h.route.sortedStops[2].id, in: h.context) == nil)
    }

    // The sheet's Undo is the bar's: the stop is current again, its services
    // and record come off, and no heads-up follows for the stop undone.
    @Test func undoFromTheSheetTakesTheCompletionBack() throws {
        let h = try Harness(stopCount: 3)
        let mow = item(h, "Mow", price: 40)
        try h.context.save()
        let store = h.makeStore()
        store.start(h.route)
        let run = try #require(store.runID)
        let first = try #require(store.currentStop)
        #expect(store.completeCurrentStop(expecting: first.id, recordingServices: [mow.id.uuidString])
                == .advanced(nextStopIndex: 1))
        let offer = try #require(store.undoOffer)
        let window = offer.expiresAt.timeIntervalSince(h.clock)
        #expect(window == ActiveRouteStore.undoWindow)

        h.clock += 10   // the sheet has been up a moment
        #expect(store.undoLastCompletion(expecting: offer.stopID) == .undone)
        #expect(store.currentStopID == first.id)
        #expect(first.completedServiceIDs.isEmpty)
        #expect(h.clients[0].totalVisits == 0)
        #expect(ServiceLog.runRecord(run: run, stop: first.id, in: h.context) == nil)
        // What offerHeadsUp checks first: the stop undone isn't behind any more.
        #expect(!store.isBehindCurrentStop(first.id))
        #expect(store.undoOffer == nil)
    }

    // MARK: - Navigate remembers the map app

    @Test func theMapAppIsAskedOnceThenRemembered() {
        let all: [MapLinks.App] = [.appleMaps, .googleMaps, .waze]
        // Nothing remembered: ask.
        #expect(MapLinks.navigationChoice(offered: all, remembered: nil) == .ask)
        #expect(MapLinks.navigationChoice(offered: all, remembered: "") == .ask)
        // Picked once: used from then on.
        let picked = MapLinks.App.waze.rawValue
        #expect(MapLinks.navigationChoice(offered: all, remembered: picked) == .open(.waze))
        // No longer installed (or can't take this place): ask again.
        #expect(MapLinks.navigationChoice(offered: [.appleMaps, .googleMaps], remembered: picked) == .ask)
        // The long press's Choose Map App… asks whatever is remembered.
        #expect(MapLinks.navigationChoice(offered: all, remembered: picked, choosing: true) == .ask)
        // Only Apple Maps: it opens, as it always did.
        #expect(MapLinks.navigationChoice(offered: [.appleMaps], remembered: picked) == .open(.appleMaps))
        #expect(MapLinks.navigationChoice(offered: all, remembered: "TomTom") == .ask)
        // The kept names are the preference's: renaming a case would forget everyone's pick.
        let kept = MapLinks.App.allCases.map(\.rawValue)
        #expect(kept == ["appleMaps", "googleMaps", "waze"])
    }

    // MARK: - End Route says what's left

    @Test func theStopsNotDoneAreTheCurrentOneAndThoseAfter() throws {
        let five = ["A", "B", "C", "D", "E"]
        #expect(ActiveRouteStore.notDone(five, currentIndex: 0) == five)
        #expect(ActiveRouteStore.notDone(five, currentIndex: 2) == ["C", "D", "E"])
        #expect(ActiveRouteStore.notDone(five, currentIndex: 5).isEmpty)
        #expect(ActiveRouteStore.notDone(five, currentIndex: 9).isEmpty)

        let h = try Harness(stopCount: 3)
        let store = h.makeStore()
        store.start(h.route)
        store.completeShownStop()
        let left = store.stopsAhead.map(\.clientName)
        #expect(left == ["Client 1", "Client 2"])
        store.completeShownStop()
        store.completeShownStop()
        #expect(store.stopsAhead.isEmpty)   // every stop done: End Route ends as before
    }

    @Test func endRouteNamesUpToThreeClients() {
        #expect(EndRouteCheck.title(notDone: 3) == "End route with 3 stops not done?")
        #expect(EndRouteCheck.title(notDone: 1) == "End route with 1 stop not done?")
        #expect(EndRouteCheck.message(names: ["Pat"]) == "Pat isn't done yet.")
        #expect(EndRouteCheck.message(names: ["Pat", "Sam", "Jo"]) == "Pat, Sam, and Jo aren't done yet.")
        #expect(EndRouteCheck.message(names: ["Pat", "Sam", "Jo", "Lee", "Kim"])
                == "Pat, Sam, Jo, and 2 more aren't done yet.")
    }

    // MARK: - The card's Camera

    // A photo-only save goes through Record Services' save with what's on
    // the stop: the notes, services and their prices stay exactly as they were.
    @Test func aPhotoFromTheCardLeavesNotesAndServicesAlone() throws {
        let h = try Harness(stopCount: 2)
        let clear = item(h, "Clear", price: 40)
        let salt = item(h, "Salt", price: 10, order: 1)
        let stop = try #require(h.route.sortedStops.first)
        let run = UUID()
        var typed = screen([clear, salt])
        typed.typedPrices[clear.id.uuidString] = "55.00"
        let record = ServiceLog.saveRecording(typed, notes: "Icy steps", for: stop, of: h.client, run: run,
                                              operatorID: "op", startedAt: h.clock, in: h.context)
        try h.context.save()
        let before = ServiceRecord.Fields(of: record)
        let linesBefore = record.lines
        let servicesBefore = stop.completedServiceIDs

        let outcome = StopRecordingSave.savePhoto(captured(h), catalog: [clear, salt], for: stop, of: h.client,
                                                  run: run, operatorID: "op", startedAt: h.clock, runStartedAt: nil,
                                                  in: h.context)
        #expect(outcome.failure == nil)
        #expect(outcome.record.id == record.id)
        // The lines are written again, equal; JSONEncoder's key order can
        // differ between two encodings of the same lines, so they're
        // compared as lines, and every other field as it was.
        #expect(record.lines == linesBefore)
        var after = ServiceRecord.Fields(of: record)
        after.servicesData = before.servicesData
        #expect(after == before)
        let prices = record.lines.map(\.price)
        #expect(prices == [55, 10])
        #expect(record.notes == "Icy steps")
        #expect(stop.completedNotes == "Icy steps")
        #expect(stop.completedServiceIDs == servicesBefore)
        let photos = ServiceLog.photos(of: record, in: h.context)
        #expect(photos.count == 1)
        #expect(photos.first?.isBefore == false)
        let shown = StopRecordingSave.photoCount(for: stop, of: h.client, run: run, startedAt: h.clock,
                                                 runStartedAt: nil, in: h.context)
        #expect(shown == 1)
    }

    // A failed save says so and takes the photo back, and the record it made.
    @Test func aPhotoThatDoesntSaveIsTakenBack() throws {
        let h = try Harness(stopCount: 1)
        let stop = try #require(h.route.sortedStops.first)
        let outcome = StopRecordingSave.savePhoto(captured(h), catalog: [], for: stop, of: h.client, run: UUID(),
                                                  operatorID: "op", startedAt: h.clock, runStartedAt: nil,
                                                  in: h.context, save: { _ in throw SaveFailed() })
        let failure = try #require(outcome.failure)
        #expect(failure.message.hasPrefix("The photo wasn't saved."))
        try h.context.save()
        #expect(try count(StopPhoto.self, h) == 0)
        #expect(try count(ServiceRecord.self, h) == 0)
    }

    // MARK: - A failed stop save puts the client back

    // Save & Mark Sent at a stop that shares the day's visit, failing: the
    // client's Awaiting Response fields, the visit's link and the invoice
    // with its line items are all as before.
    @Test func aFailedMarkSentAtAStopRestoresTheClient() throws {
        let h = try Harness(stopCount: 1)
        let clear = item(h, "Clear", price: 40)
        let stop = try #require(h.route.sortedStops.first)
        let day = Calendar.current.startOfDay(for: h.clock).addingTimeInterval(12 * 3600)
        let visit = ScheduledVisit(operatorID: "op", clientID: h.client.id.uuidString, clientName: h.client.name,
                                   clientAddress: h.client.address, scheduledDate: day)
        h.context.insert(visit)
        let sentBefore = Date(timeIntervalSince1970: 1_700_000_000)
        let answeredBefore = Date(timeIntervalSince1970: 1_700_100_000)
        h.client.lastMessageSentAt = sentBefore
        h.client.clientRespondedAt = answeredBefore
        try h.context.save()
        let run = UUID()
        // The save finds the day's visit (what the attempt puts back).
        let target = ServiceLog.targetForStop(stop, of: h.client, run: run, startedAt: h.clock, in: h.context)
        #expect(target.visit?.id == visit.id)

        let outcome = StopRecordingSave.save(screen([clear]), notes: "Done", photos: [], invoice: .sent,
                                             contract: nil, for: stop, of: h.client, run: run, operatorID: "op",
                                             startedAt: h.clock, runStartedAt: nil, in: h.context,
                                             save: { _ in throw SaveFailed() })
        #expect(outcome.failure != nil)
        try h.context.save()
        #expect(h.client.lastMessageSentAt == sentBefore)
        #expect(h.client.clientRespondedAt == answeredBefore)
        #expect(visit.proposalID.isEmpty)
        #expect(!visit.serviceLogged)
        #expect(try count(Proposal.self, h) == 0)
        #expect(try count(ProposalLineItem.self, h) == 0)
        #expect(try count(ServiceRecord.self, h) == 0)
        #expect(stop.completedServiceIDs.isEmpty)
    }

    // The same save, working: the invoice is sent and the client awaits a response.
    @Test func aMarkSentThatSavesKeepsTheInvoiceAndTheClientsFollowUp() throws {
        let h = try Harness(stopCount: 1)
        let clear = item(h, "Clear", price: 40)
        let stop = try #require(h.route.sortedStops.first)
        try h.context.save()
        let outcome = StopRecordingSave.save(screen([clear]), notes: "", photos: [], invoice: .sent, contract: nil,
                                             for: stop, of: h.client, run: UUID(), operatorID: "op",
                                             startedAt: h.clock, runStartedAt: nil, in: h.context)
        #expect(outcome.failure == nil)
        let invoices = try h.context.fetch(FetchDescriptor<Proposal>())
        #expect(invoices.count == 1)
        #expect(invoices.first?.invoiceSentAt != nil)
        #expect(h.client.lastMessageSentAt != nil)
        #expect(try count(ProposalLineItem.self, h) == 1)
    }

    @Test func theSaveButtonSaysWhatItDoes() {
        let titles = StopRecordingSave.Invoice.allCases.map(\.saveTitle)
        #expect(titles == ["Save", "Save & Draft Invoice", "Save & Mark Sent"])
        let choices = StopRecordingSave.Invoice.allCases.map(\.choiceLabel)
        #expect(choices == ["None", "Draft", "Mark Sent"])
    }

    // MARK: - A failed visit save takes back everything

    /// Record Services' visit-mode save, as the sheet does it, with an
    /// invoice marked sent and a photo, ending with the save that failed.
    private func failedVisitSave(_ h: Harness, _ visit: ScheduledVisit, items: [ServiceItem],
                                 visitsWhileSaving: Int) throws {
        let recording = screen(items)
        var attempt = VisitRecordingAttempt(visit, of: h.client, in: h.context)
        let record = ServiceLog.saveVisitRecording(recording, notes: "Gate", for: visit, client: h.client,
                                                   operatorID: "op", now: h.clock, in: h.context)
        attempt.record = record
        let added = StopRecordingSave.insert([StopRecordingSave.Photo(captured: captured(h), isBefore: true)],
                                             operatorID: "op", clientID: h.client.id.uuidString, routeID: "",
                                             recordID: record.id.uuidString, in: h.context)
        attempt.photos = added.inserted
        let invoice = try #require(ServiceLog.invoice(record, recording: recording, under: nil, client: h.client,
                                                      operatorID: "op", notes: "Gate", now: h.clock, in: h.context))
        attempt.invoice = invoice
        DocumentSent.markSent(invoice, in: h.context, now: h.clock)
        // What the save did before it failed: the completion, the series'
        // next visit, the invoice linked, the client awaiting a response.
        #expect(visit.status == .completed)
        #expect(try count(ScheduledVisit.self, h) == visitsWhileSaving)
        #expect(!visit.proposalID.isEmpty)
        #expect(h.client.lastMessageSentAt == h.clock)
        let failure = SaveOrAlert.attempt(line: "Not saved.", save: { throw SaveFailed() },
                                          undo: { attempt.undo(in: h.context) })
        #expect(failure != nil)
    }

    @Test func aFailedVisitSaveTakesBackTheCompletionAndAllItMade() throws {
        let h = try Harness(stopCount: 0)
        let mow = item(h, "Mow", price: 40)
        let edge = item(h, "Edge", price: 15, order: 1)
        let visit = ScheduledVisit(operatorID: "op", clientID: h.client.id.uuidString, clientName: h.client.name,
                                   clientAddress: h.client.address, scheduledDate: h.clock)
        visit.isRecurring = true
        visit.recurrenceType = .weekly
        h.context.insert(visit)
        try h.context.save()

        try failedVisitSave(h, visit, items: [mow], visitsWhileSaving: 2)
        try h.context.save()
        #expect(visit.status == .scheduled)
        #expect(visit.completedAt == nil)
        #expect(!visit.serviceLogged)
        #expect(visit.proposalID.isEmpty)
        #expect(try count(ScheduledVisit.self, h) == 1)
        #expect(try count(ServiceRecord.self, h) == 0)
        #expect(try count(Proposal.self, h) == 0)
        #expect(try count(ProposalLineItem.self, h) == 0)
        #expect(try count(StopPhoto.self, h) == 0)
        #expect(h.client.lastMessageSentAt == nil)

        // Try Again after changing the services saves the new lines.
        let record = ServiceLog.saveVisitRecording(screen([edge]), notes: "Gate", for: visit, client: h.client,
                                                   operatorID: "op", now: h.clock, in: h.context)
        try h.context.save()
        let lines = record.lines.map(\.name)
        #expect(lines == ["Edge"])
        #expect(visit.status == .completed)
        #expect(try count(ScheduledVisit.self, h) == 2)
        #expect(try count(ServiceRecord.self, h) == 1)
    }

    // A visit already completed, with its record: a failed save puts the
    // record's fields back rather than deleting it.
    @Test func aFailedVisitSaveKeepsARecordThatWasThere() throws {
        let h = try Harness(stopCount: 0)
        let mow = item(h, "Mow", price: 40)
        let edge = item(h, "Edge", price: 15, order: 1)
        let visit = ScheduledVisit(operatorID: "op", clientID: h.client.id.uuidString, clientName: h.client.name,
                                   clientAddress: h.client.address, scheduledDate: h.clock)
        h.context.insert(visit)
        let record = ServiceLog.saveVisitRecording(screen([mow]), notes: "First", for: visit, client: h.client,
                                                   operatorID: "op", now: h.clock, in: h.context)
        try h.context.save()
        let before = ServiceRecord.Fields(of: record)
        let completedAt = visit.completedAt

        try failedVisitSave(h, visit, items: [edge], visitsWhileSaving: 1)
        try h.context.save()
        #expect(ServiceRecord.Fields(of: record) == before)
        #expect(visit.status == .completed)
        #expect(visit.completedAt == completedAt)
        #expect(try count(Proposal.self, h) == 0)
        #expect(try count(ServiceRecord.self, h) == 1)
    }

    // MARK: - ServiceRecord.Fields can't miss a field

    // Undo puts a record back from `Fields`: a stored property added to the
    // model and not to `Fields` would silently not be put back.
    @Test func fieldsHoldsEveryStoredAttributeOfAServiceRecord() throws {
        let schema = Schema([ServiceRecord.self])
        let entity = try #require(schema.entities.first { $0.name == "ServiceRecord" })
        let stored = Set(entity.attributes.map(\.name)).subtracting(["id"])
        let record = ServiceRecord(operatorID: "op", sourceKey: "k", source: .manual)
        let held = Set(Mirror(reflecting: ServiceRecord.Fields(of: record)).children.compactMap(\.label))
        #expect(stored == held)
        #expect(!stored.isEmpty)
        #expect(entity.relationships.isEmpty)
    }

    // MARK: - Undo brings back a Below Trigger check

    /// A Below Trigger check kept at `stop` on the store's run, with a photo.
    private func keptCheck(at stop: RouteStop, of client: Client, _ store: ActiveRouteStore,
                           _ h: Harness) throws -> (check: TriggerCheck, photo: StopPhoto) {
        let check = TriggerChecks.checkAtStop(stop, of: client, run: store.runID, routeName: "", arrivedAt: nil,
                                              day: h.clock, note: "Dusting", operatorID: "op", in: h.context,
                                              now: h.clock)
        let photo = StopPhoto(operatorID: "op", clientID: client.id.uuidString, routeID: "", isBefore: true,
                              imageData: Data([1]))
        photo.checkID = check.id.uuidString
        h.context.insert(photo)
        try h.context.save()
        return (check, photo)
    }

    @Test func undoBringsBackTheCheckTheCompletionRemoved() throws {
        let h = try Harness(stopCount: 3)
        let store = h.makeStore()
        store.start(h.route)
        let run = store.runID
        let stop = try #require(store.currentStop)
        let kept = try keptCheck(at: stop, of: h.clients[0], store, h)

        #expect(store.completeShownStop() == .advanced(nextStopIndex: 1))
        // Held while Undo can bring it back.
        #expect(TriggerChecks.existingCheckAtStop(stop.id, run: run, in: h.context)?.id == kept.check.id)
        h.clock += 10
        store.validate()   // a save or the app coming back meanwhile
        #expect(TriggerChecks.existingCheckAtStop(stop.id, run: run, in: h.context) != nil)

        #expect(store.undoLastCompletion(expecting: stop.id) == .undone)
        try h.context.save()
        let back = try #require(TriggerChecks.existingCheckAtStop(stop.id, run: run, in: h.context))
        #expect(back.id == kept.check.id)
        let photos = TriggerChecks.photos(of: back, in: h.context).map(\.id)
        #expect(photos == [kept.photo.id])

        // Completed again and Undo left to lapse: the check and its photo go.
        #expect(store.completeShownStop() == .advanced(nextStopIndex: 1))
        h.clock += ActiveRouteStore.undoWindow + 1
        store.undoWindowEnded()
        #expect(TriggerChecks.existingCheckAtStop(stop.id, run: run, in: h.context) == nil)
        #expect(try count(TriggerCheck.self, h) == 0)
        #expect(try count(StopPhoto.self, h) == 0)
    }

    // The next completion ends the last one's Undo: its held check goes then.
    @Test func theNextCompletionDeletesTheHeldCheck() throws {
        let h = try Harness(stopCount: 3)
        let store = h.makeStore()
        store.start(h.route)
        let stop = try #require(store.currentStop)
        _ = try keptCheck(at: stop, of: h.clients[0], store, h)
        store.completeShownStop()
        #expect(try count(TriggerCheck.self, h) == 1)
        h.clock += 5
        store.completeShownStop()
        #expect(try count(TriggerCheck.self, h) == 0)
        #expect(try count(StopPhoto.self, h) == 0)
    }

    // The last stop has no Undo: its check goes with the completion.
    @Test func completingTheLastStopDeletesItsCheckAtOnce() throws {
        let h = try Harness(stopCount: 1)
        let store = h.makeStore()
        store.start(h.route)
        let stop = try #require(store.currentStop)
        _ = try keptCheck(at: stop, of: h.clients[0], store, h)
        #expect(store.completeShownStop() == .finishedLastStop)
        #expect(try count(TriggerCheck.self, h) == 0)
    }

    // Undo doesn't outlive the app: a check held when it was ended goes at
    // the next launch, as the completion stands.
    @Test func aCheckHeldWhenTheAppEndedGoesAtTheNextLaunch() throws {
        let h = try Harness(stopCount: 3)
        let before = h.makeClosedAppStore()
        before.configure(context: h.context)
        before.start(h.route)
        let stop = try #require(before.currentStop)
        _ = try keptCheck(at: stop, of: h.clients[0], before, h)
        before.completeShownStop()
        #expect(try count(TriggerCheck.self, h) == 1)

        let after = h.makeClosedAppStore()
        after.configure(context: h.context)
        #expect(after.currentStopIndex == 1)
        #expect(try count(TriggerCheck.self, h) == 0)
        #expect(try count(StopPhoto.self, h) == 0)
    }
}
