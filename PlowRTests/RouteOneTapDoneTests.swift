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

    // Done on a middle stop, through what the screen runs (DoneTap):
    // the visit and the services it named are recorded straight away,
    // before any sheet; then the check, one success haptic, and the
    // heads-up with the Undo. The heads-up completes nothing.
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

        // A tap, whoever is next and whether they can be texted: complete now.
        #expect(DoneTap.onTap(stopIsBehind: false, lockedOut: false) == .completeNow)
        var askedToText: [UUID] = []
        let then = DoneTap.run(middle.id, recording: [mow.id.uuidString], in: store) { next in
            // Asked only once the stop is completed: no sheet comes first.
            #expect(store.isBehindCurrentStop(middle.id))
            askedToText.append(next.id)
            return true
        }
        #expect(store.currentStopIndex == 2)
        #expect(askedToText == [h.route.sortedStops[2].id])
        #expect(then == DoneTap.Then(successHaptic: true, showsCompletedCheck: true,
                                     headsUp: .offer(withUndo: true)))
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

    // The sheet offered after Done carries the Undo, and it's the bar's:
    // the stop is current again, its services and record come off, and no
    // heads-up follows for the stop undone.
    @Test func undoFromTheSheetTakesTheCompletionBack() throws {
        let h = try Harness(stopCount: 3)
        let mow = item(h, "Mow", price: 40)
        try h.context.save()
        let store = h.makeStore()
        store.start(h.route)
        let run = try #require(store.runID)
        let first = try #require(store.currentStop)
        let then = DoneTap.run(first.id, recording: [mow.id.uuidString], in: store) { _ in true }
        #expect(then.headsUp == .offer(withUndo: true))
        #expect(store.currentStopIndex == 1)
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

    // What follows each answer from the store.
    @Test func whatFollowsATapIsDoneTaps() {
        #expect(DoneTap.onTap(stopIsBehind: true, lockedOut: false) == .ignore)
        #expect(DoneTap.onTap(stopIsBehind: false, lockedOut: true) == .ignore)
        let advanced = ActiveRouteStore.CompletionResult.advanced(nextStopIndex: 1)
        // No one to text (said no, no number, no texting): the check only.
        #expect(DoneTap.after(advanced, canTextNext: false, undoOpen: true)
                == DoneTap.Then(successHaptic: true, showsCompletedCheck: true, headsUp: .none))
        #expect(DoneTap.after(advanced, canTextNext: true, undoOpen: false).headsUp == .offer(withUndo: false))
        #expect(DoneTap.after(.finishedLastStop, canTextNext: true, undoOpen: false)
                == DoneTap.Then(successHaptic: true, opensRecap: true))
        #expect(DoneTap.after(.stopChanged, canTextNext: true, undoOpen: false) == DoneTap.Then(showsRouteChanged: true))
        #expect(DoneTap.after(.tooSoon, canTextNext: true, undoOpen: true) == .nothing)
        #expect(DoneTap.after(.longRunQuestionOpen, canTextNext: true, undoOpen: true) == .nothing)
        // The button is back only once the check has gone.
        #expect(CompletionLockout.duration >= DoneTap.checkShownFor)
    }

    // MARK: - A second tap doesn't complete the next stop

    @Test func theLockoutHoldsForItsDurationOnly() {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        var lockout = CompletionLockout()
        #expect(lockout.allows(at: t0))
        #expect(lockout.endsAt == nil)
        lockout.movedOn(at: t0)
        #expect(!lockout.allows(at: t0))
        #expect(!lockout.allows(at: t0 + 0.8))
        #expect(!lockout.allows(at: t0 + CompletionLockout.duration - 0.01))
        #expect(lockout.allows(at: t0 + CompletionLockout.duration))
        #expect(lockout.endsAt == t0 + CompletionLockout.duration)
        // A clock set back doesn't hold the button for that long.
        #expect(lockout.allows(at: t0 - 60))
        #expect(lockout.remaining(at: t0 - 60) == 0)
        #expect(lockout.remaining(at: t0) == CompletionLockout.duration)
        #expect(lockout.remaining(at: t0 + 3600) == 0)
        // Undo's own, shorter hold.
        #expect(!lockout.allowsUndo(at: t0 + 0.3))
        #expect(lockout.allowsUndo(at: t0 + CompletionLockout.undoHold))
        #expect(lockout.allowsUndo(at: t0 - 60))
        lockout.reset()
        #expect(lockout.allows(at: t0 + 0.1))
        #expect(lockout.allowsUndo(at: t0 + 0.1))
        #expect((1.0...1.5).contains(CompletionLockout.duration))
        #expect((0.3...0.7).contains(CompletionLockout.undoHold))
    }

    // A glove double tap: the second tap lands on the button now drawn for
    // the next stop. It completes nothing, the first stop's Undo stays.
    @Test func aSecondTapInsideTheLockoutDoesNothing() throws {
        let h = try Harness(stopCount: 3)
        let store = h.makeStore()
        store.start(h.route)
        let stops = h.route.sortedStops
        h.clock += 60
        #expect(DoneTap.run(stops[0].id, recording: [], in: store) { _ in true }.showsCompletedCheck)
        #expect(store.currentStopID == stops[1].id)

        h.clock += 0.4
        // The same button's second tap, after the redraw: for the next stop.
        #expect(DoneTap.run(stops[1].id, recording: [], in: store) { _ in true } == .nothing)
        // And at the store, for any caller that guards a repeat.
        #expect(store.completeCurrentStop(expecting: stops[1].id, guardingRepeat: true) == .tooSoon)
        // Complete Without Services, under the main button, the same.
        #expect(DoneTap.run(stops[1].id, recording: [], in: store) { _ in true } == .nothing)
        #expect(store.currentStopID == stops[1].id)
        #expect(h.clients[1].totalVisits == 0)
        #expect(store.undoOffer?.stopID == stops[0].id)
    }

    // After the lockout the next stop completes as usual.
    @Test func aTapAfterTheLockoutCompletes() throws {
        let h = try Harness(stopCount: 3)
        let store = h.makeStore()
        store.start(h.route)
        let stops = h.route.sortedStops
        _ = DoneTap.run(stops[0].id, recording: [], in: store) { _ in false }
        h.clock += CompletionLockout.duration
        let then = DoneTap.run(stops[1].id, recording: [], in: store) { _ in false }
        #expect(then == DoneTap.Then(successHaptic: true, showsCompletedCheck: true, headsUp: .none))
        #expect(store.currentStopID == stops[2].id)
        #expect(h.clients[1].totalVisits == 1)
    }

    // Undo works inside the completion's lockout once its own short hold
    // has passed; Done straight after Undo is a bounce and is ignored, so
    // the Undo stands; after the lockout the stop completes again.
    @Test func undoWorksInsideTheLockout() throws {
        let h = try Harness(stopCount: 3)
        let store = h.makeStore()
        store.start(h.route)
        let first = h.route.sortedStops[0]
        _ = DoneTap.run(first.id, recording: [], in: store) { _ in true }
        h.clock += CompletionLockout.undoHold + 0.1
        #expect(!store.completionLockout.allows(at: store.currentTime))
        #expect(store.undoLastCompletion(expecting: first.id, guardingRepeat: true) == .undone)
        #expect(store.currentStopID == first.id)
        #expect(h.clients[0].totalVisits == 0)

        h.clock += 0.2
        #expect(DoneTap.run(first.id, recording: [], in: store) { _ in true } == .nothing)
        #expect(store.currentStopID == first.id)
        #expect(h.clients[0].totalVisits == 0)

        h.clock += CompletionLockout.duration
        #expect(DoneTap.run(first.id, recording: [], in: store) { _ in true }.showsCompletedCheck)
        #expect(h.clients[0].totalVisits == 1)
    }

    // The tap that completed, bouncing onto the Undo bar that just
    // appeared: ignored, the bar stays. A moment later Undo works.
    @Test func undoInsideItsBounceHoldIsIgnored() throws {
        let h = try Harness(stopCount: 3)
        let store = h.makeStore()
        store.start(h.route)
        let first = h.route.sortedStops[0]
        _ = DoneTap.run(first.id, recording: [], in: store) { _ in true }
        h.clock += 0.2
        #expect(store.undoLastCompletion(expecting: first.id, guardingRepeat: true) == .tooSoon)
        #expect(store.isBehindCurrentStop(first.id))
        #expect(h.clients[0].totalVisits == 1)
        #expect(store.undoOffer?.stopID == first.id)

        h.clock += CompletionLockout.undoHold
        #expect(store.undoLastCompletion(expecting: first.id, guardingRepeat: true) == .undone)
        #expect(store.currentStopID == first.id)
    }

    // Can't Service and Below Trigger move on too: the button under the
    // closing sheet is held as well.
    @Test func aPassStartsTheLockoutToo() throws {
        let h = try Harness(stopCount: 3)
        let store = h.makeStore()
        store.start(h.route)
        let stops = h.route.sortedStops
        #expect(store.skipCurrentStop(expecting: stops[0].id, reason: "Gate locked") == .advanced(nextStopIndex: 1))
        h.clock += 0.5
        #expect(DoneTap.run(stops[1].id, recording: [], in: store) { _ in true } == .nothing)
        #expect(store.currentStopID == stops[1].id)
    }

    // Control Center's button redraws in place too: guarded. Siri isn't
    // tapped, so it isn't.
    @Test func controlCenterIsGuardedAndSiriIsNot() throws {
        let h = try Harness(stopCount: 4)
        let store = h.makeStore()
        store.start(h.route)
        store.markCurrentStopSeen()
        let stops = h.route.sortedStops
        _ = DoneTap.run(stops[0].id, recording: [], in: store) { _ in true }
        h.clock += 0.3
        let said = CompleteStopAction.controlCenter(stopID: stops[1].id, in: store, role: UserRole.business)
        #expect(said?.contains("a moment ago") == true)
        #expect(store.currentStopID == stops[1].id)
        let siri = CompleteStopAction.siri(in: store, role: UserRole.business)
        #expect(siri.completed)
        #expect(store.currentStopID == stops[2].id)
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
        // The same lines stored in an encoding PlowR never writes (sorted,
        // pretty): written again at all, they'd come back compact, so the
        // bytes below can only match if the lines weren't reassigned.
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        record.servicesData = try encoder.encode(record.lines)
        try h.context.save()
        let before = ServiceRecord.Fields(of: record)
        let linesBefore = record.lines
        let servicesBefore = stop.completedServiceIDs

        let outcome = StopRecordingSave.savePhoto(captured(h), catalog: [clear, salt], for: stop, of: h.client,
                                                  run: run, operatorID: "op", startedAt: h.clock, runStartedAt: nil,
                                                  in: h.context)
        #expect(outcome.failure == nil)
        #expect(outcome.record.id == record.id)
        // Not even written again: the stored lines are byte for byte as they
        // were, so iCloud has nothing to sync (every field as it was).
        #expect(record.servicesData == before.servicesData)
        #expect(ServiceRecord.Fields(of: record) == before)
        #expect(record.lines == linesBefore)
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

    /// Record Services' visit-mode save, the sheet's own
    /// (`StopRecordingSave.saveVisit`), with an invoice marked sent and a
    /// photo, and a save that fails.
    private func failedVisitSave(_ h: Harness, _ visit: ScheduledVisit, items: [ServiceItem],
                                 visitsWhileSaving: Int) throws {
        var reachedSave = false
        let outcome = StopRecordingSave.saveVisit(
            screen(items), notes: "Gate", photos: [StopRecordingSave.Photo(captured: captured(h), isBefore: true)],
            invoice: .sent, contract: nil, for: visit, of: h.client, operatorID: "op", now: h.clock, in: h.context,
            save: { context in
                // What the save did before it failed: the completion, the
                // series' next visit, the invoice linked, the client
                // awaiting a response, the photo.
                #expect(visit.status == .completed)
                #expect(try context.fetchCount(FetchDescriptor<ScheduledVisit>()) == visitsWhileSaving)
                #expect(!visit.proposalID.isEmpty)
                #expect(h.client.lastMessageSentAt == h.clock)
                #expect(try context.fetchCount(FetchDescriptor<StopPhoto>()) == 1)
                reachedSave = true
                throw SaveFailed()
            })
        #expect(reachedSave)
        #expect(outcome.invoice != nil)
        let failure = try #require(outcome.failure)
        #expect(failure.message.hasPrefix(StopRecordingSave.notSavedLine))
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
        let again = StopRecordingSave.saveVisit(screen([edge]), notes: "Gate", photos: [], invoice: .none,
                                                contract: nil, for: visit, of: h.client, operatorID: "op",
                                                now: h.clock, in: h.context)
        #expect(again.failure == nil)
        let record = again.record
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

    // The same save, working: the invoice asked for, or nothing to bill.
    @Test func aVisitSaveThatSavesKeepsItsInvoice() throws {
        let h = try Harness(stopCount: 0)
        let mow = item(h, "Mow", price: 40)
        let visit = ScheduledVisit(operatorID: "op", clientID: h.client.id.uuidString, clientName: h.client.name,
                                   clientAddress: h.client.address, scheduledDate: h.clock)
        h.context.insert(visit)
        try h.context.save()
        let saved = StopRecordingSave.saveVisit(screen([mow]), notes: "", photos: [], invoice: .draft, contract: nil,
                                                for: visit, of: h.client, operatorID: "op", now: h.clock,
                                                in: h.context)
        #expect(saved.failure == nil)
        let invoice = try #require(saved.invoice)
        #expect(!saved.nothingToBill)
        #expect(visit.status == .completed)
        #expect(visit.proposalID == invoice.id.uuidString)
        #expect(invoice.invoiceSentAt == nil)
        #expect(!h.context.hasChanges)

        let other = ScheduledVisit(operatorID: "op", clientID: h.client.id.uuidString, clientName: h.client.name,
                                   clientAddress: h.client.address, scheduledDate: h.clock)
        h.context.insert(other)
        let empty = StopRecordingSave.saveVisit(screen([]), notes: "", photos: [], invoice: .draft, contract: nil,
                                                for: other, of: h.client, operatorID: "op", now: h.clock,
                                                in: h.context)
        #expect(empty.invoice == nil)
        #expect(empty.nothingToBill)
        #expect(other.status == .completed)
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

    // End Route inside the Undo window: the held check goes, and the
    // delete is saved before the checkpoint naming it is removed.
    @Test func endingTheRouteInsideTheUndoWindowSavesTheChecksDelete() throws {
        let h = try Harness(stopCount: 3)
        let store = h.makeStore()
        store.start(h.route)
        let stop = try #require(store.currentStop)
        _ = try keptCheck(at: stop, of: h.clients[0], store, h)
        store.completeShownStop()
        #expect(store.undoOffer != nil)
        h.clock += 5

        store.end()
        #expect(!h.context.hasChanges)
        // Read from another context: in the store, not only in this one.
        let fresh = ModelContext(h.container)
        #expect(try fresh.fetchCount(FetchDescriptor<TriggerCheck>()) == 0)
        #expect(try fresh.fetchCount(FetchDescriptor<StopPhoto>()) == 0)
        #expect(h.defaults.data(forKey: ActiveRouteStore.checkpointKey) == nil)
    }

    // Settled inside a save (validate(), after the window): the checkpoint
    // keeps naming the check until the delete is saved, just after.
    @Test func aCheckSettledInsideASaveIsSavedJustAfter() async throws {
        let h = try Harness(stopCount: 3)
        let store = h.makeStore()
        store.start(h.route)
        let stop = try #require(store.currentStop)
        let kept = try keptCheck(at: stop, of: h.clients[0], store, h)
        store.completeShownStop()
        h.clock += ActiveRouteStore.undoWindow + 1

        store.validate()
        #expect(h.context.hasChanges)   // deleted, not saved yet
        let named = try checkpoint(h)?.heldCheckID
        #expect(named == kept.check.id)
        for _ in 0..<100 where h.context.hasChanges {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(!h.context.hasChanges)
        let fresh = ModelContext(h.container)
        #expect(try fresh.fetchCount(FetchDescriptor<TriggerCheck>()) == 0)
        #expect(try checkpoint(h)?.heldCheckID == nil)
        #expect(store.isActive)
    }

    private func checkpoint(_ h: Harness) throws -> ActiveRouteStore.Checkpoint? {
        guard let data = h.defaults.data(forKey: ActiveRouteStore.checkpointKey) else { return nil }
        return try JSONDecoder().decode(ActiveRouteStore.Checkpoint.self, from: data)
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
