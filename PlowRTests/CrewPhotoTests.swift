import Foundation
import ImageIO
import SwiftData
import Testing
import UIKit
import UniformTypeIdentifiers
@testable import PlowR

extension CrewJobForm {
    /// `count` photos added, each with a picture of one byte.
    mutating func addPhotos(_ count: Int) {
        for index in 0..<count {
            expectPhotos(1)
            arrived(CrewJobPhoto(isBefore: index == 0, takenAt: Date(timeIntervalSince1970: 1_800_000_000 + Double(index)),
                                 picture: Data([9, UInt8(index)])))
        }
    }
}

/// Photos in Record Job: kept on the phone until the stop is done, sent with
/// its report, and never lost without being named.
@MainActor
struct CrewPhotoTests {
    typealias Harness = CrewRecorderTests.Harness

    private func open(_ h: Harness, _ store: ActiveRouteStore) throws -> CrewJobAtStop {
        CrewJobAtStop(at: try #require(store.currentStop), run: store.runID, catalog: [h.mowing], outbox: h.outbox)
    }

    private func enter(_ h: Harness, _ store: ActiveRouteStore, _ change: (inout CrewJobForm) -> Void) throws -> CrewJobSaving.Outcome {
        let job = try open(h, store)
        change(&job.form)
        return CrewJobSaving.save(job.form, in: job, store: store, outbox: h.outbox)
    }

    private func photos(_ h: Harness) -> [CrewOutboxEntry] { h.outbox.entries().filter { $0.photo != nil } }
    private func pictures(_ folder: URL) -> Int {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasSuffix(".jpg") }.count
    }

    /// A route whose first stop is current, and that stop.
    private func started(_ h: Harness) -> (ActiveRouteStore, RouteStop) {
        let store = h.makeStore()
        store.start(h.route)
        return (store, h.route.sortedStops[0])
    }

    /// The route comes back to `stop`, already done, with the last stop done
    /// before it.
    private func comeBack(_ h: Harness, _ store: ActiveRouteStore, to stop: RouteStop) throws {
        let next = try #require(store.currentStop)
        // Two stops with one order would come in either.
        for later in h.route.sortedStops where later.order > next.order { later.order += 1 }
        stop.order = next.order + 1
        try h.context.save()
        store.validate()
        h.work.now += 300
        #expect(store.completeCurrentStop(expecting: next.id) != .notRecorded)
        #expect(store.currentStopID == stop.id)
        h.work.now += 60
    }

    // MARK: Until the stop is done, and Done

    /// Kept through PlowR being ended, in no backup, and sent with the report
    /// they belong to, held for Undo as it is.
    @Test func photosChosenBeforeDoneGoWithTheReport() throws {
        let h = try Harness()
        defer { h.finish() }
        let (store, stop) = started(h)
        #expect(try enter(h, store) {
            $0.addPhotos(2)
            $0.setLabel(PhotoLabel.damage.rawValue, ofPhoto: $0.photos[1].id)
        } == .saved)
        let folder = h.outbox.files.draftPicturesFolder
        #expect(photos(h).isEmpty && pictures(folder) == 2)
        #expect(h.work.recorder.protects(folder))
        #expect(try folder.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)

        let reopened = CrewOutbox(files: h.outbox.files, now: { h.work.now })
        let kept = CrewJobAtStop(at: stop, run: store.runID, catalog: [], outbox: reopened).form.photos
        #expect(kept.map(\.label) == ["", "Damage"] && kept.map(\.isBefore) == [true, false])

        h.work.now += 600
        #expect(store.completeCurrentStop(expecting: stop.id) != .notRecorded)
        let report = try #require(h.entry(stop))
        let sent = photos(h)
        #expect(sent.count == 2 && sent.allSatisfy { $0.photo?.reportID == report.name })
        #expect(sent.allSatisfy { $0.state == .held && $0.heldUntil == report.heldUntil })
        #expect(Set(sent.compactMap(\.photo?.caption)) == ["", "Damage"])
        for photo in kept {
            #expect(try Data(contentsOf: h.outbox.files.pictureFile(photoID: photo.id)).first == 9)
        }
        #expect(!h.outbox.toSend(as: h.work.writer).contains { $0.photo != nil })
        // The next stop's Done lets them go.
        store.completeShownStop()
        #expect(photos(h).allSatisfy { $0.state == .waiting })
        store.end()
        #expect(pictures(folder) == 0 && pictures(h.outbox.files.picturesFolder) == 2)
    }

    /// No room for one of the writes, whichever it is: the stop isn't done,
    /// no photo is in the outbox by itself, and none is lost.
    @Test(arguments: 0..<4)
    func aDoneWithNoRoomForItsPhotosLeavesAllAsItWas(_ room: Int) throws {
        let h = try Harness()
        defer { h.finish() }
        let (store, stop) = started(h)
        #expect(try enter(h, store) { $0.addPhotos(3) } == .saved)
        h.work.roomFor = room
        #expect(store.completeCurrentStop(expecting: stop.id) == .notRecorded)
        #expect(photos(h).isEmpty && h.report(stop) == nil)
        h.work.roomFor = nil
        #expect(try open(h, store).form.photos.count == 3)
        #expect(store.completeCurrentStop(expecting: stop.id) != .notRecorded)
        #expect(photos(h).count == 3 && h.report(stop) != nil)
    }

    /// No room when Save is tapped: nothing half kept.
    @Test(arguments: 0..<3)
    func aSaveWithNoRoomKeepsWhatWasThere(_ room: Int) throws {
        let h = try Harness()
        defer { h.finish() }
        let (store, _) = started(h)
        #expect(try enter(h, store) { $0.addPhotos(1) } == .saved)
        h.work.roomFor = room
        #expect(try enter(h, store) { $0.addPhotos(2) } == .notSaved)
        h.work.roomFor = nil
        #expect(try open(h, store).form.photos.count == 1)
        #expect(pictures(h.outbox.files.draftPicturesFolder) == 1)
    }

    @Test func aPhotoTakenOffBeforeDoneLeavesNoFile() throws {
        let h = try Harness()
        defer { h.finish() }
        let (store, stop) = started(h)
        #expect(try enter(h, store) { $0.addPhotos(2) } == .saved)
        #expect(try enter(h, store) { $0.removePhoto($0.photos[0].id) } == .saved)
        #expect(pictures(h.outbox.files.draftPicturesFolder) == 1)
        store.completeCurrentStop(expecting: stop.id)
        #expect(photos(h).count == 1)
    }

    /// Its file is gone: the stop is still done, and the photo is said not to
    /// be sent.
    @Test func aPhotoWhosePictureIsGoneNeverStopsTheRoute() throws {
        let h = try Harness()
        defer { h.finish() }
        let (store, stop) = started(h)
        #expect(try enter(h, store) { $0.addPhotos(2) } == .saved)
        let lost = try open(h, store).form.photos[0]
        try FileManager.default.removeItem(at: h.outbox.files.draftPictureFile(photoID: lost.id))
        #expect(store.completeCurrentStop(expecting: stop.id) != .notRecorded)
        #expect(photos(h).filter(\.isGivenUp).map { $0.photo?.photoID } == [lost.id])
        let recap = try #require(CrewRecap(store, outbox: h.outbox))
        let rows = recap.rows(h.outbox.entries(), names: [:], outbox: h.outbox, membership: nil)
        #expect(rows.first?.photos == "2 photos · 0 sent · 1 can't be sent")
    }

    // MARK: Undo

    @Test func undoTakesThePhotosBackAndKeepsThem() throws {
        let h = try Harness()
        defer { h.finish() }
        let (store, stop) = started(h)
        #expect(try enter(h, store) { $0.addPhotos(2) } == .saved)
        store.completeCurrentStop(expecting: stop.id)
        #expect(store.undoLastCompletion(expecting: stop.id) == .undone)
        #expect(photos(h).isEmpty && pictures(h.outbox.files.picturesFolder) == 0)
        #expect(store.jobsEntered(in: h.outbox) == CrewEnteredJobs(ahead: ["Pat 0 (2 photos)"]))
        #expect(try open(h, store).form.photos.count == 2)
        store.completeCurrentStop(expecting: stop.id)
        #expect(photos(h).count == 2 && store.jobsEntered(in: h.outbox) == CrewEnteredJobs())
    }

    /// Photos alone, on a return visit: the report is as it was, and Undo
    /// still takes them back out.
    @Test func photosAddedOnAReturnVisitAreHeldAndUndone() throws {
        let h = try Harness()
        defer { h.finish() }
        let (store, stop) = started(h)
        #expect(try enter(h, store) { $0.addPhotos(1) } == .saved)
        store.completeCurrentStop(expecting: stop.id)
        let first = try #require(photos(h).first?.name)
        try comeBack(h, store, to: stop)
        #expect(try open(h, store).form.photos.map(\.isReported) == [true])
        #expect(try enter(h, store) { $0.addPhotos(2) } == .saved)
        let report = h.report(stop)
        store.completeCurrentStop(expecting: stop.id)
        #expect(h.report(stop) == report)
        #expect(photos(h).filter { $0.state == .held }.count == 2 && photos(h).count == 3)
        #expect(store.undoLastCompletion(expecting: stop.id) == .undone)
        #expect(photos(h).map(\.name) == [first])
        #expect(store.jobsEntered(in: h.outbox).ahead == ["Pat 0 (2 photos)"])
    }

    /// Undo on a return visit with no room, for all of it, for the first
    /// write alone, or after the first: what was entered is in the report
    /// still, or named; never neither.
    enum NoRoom: CaseIterable { case atAll, forTheFirst, afterTheFirst }
    @Test(arguments: NoRoom.allCases)
    func anUndoOnAFullDiskLosesNothingOfAReturnVisit(_ noRoom: NoRoom) throws {
        let h = try Harness()
        defer { h.finish() }
        let (store, stop) = started(h)
        #expect(try enter(h, store) { $0.newItem = "Raked" } == .saved)
        store.completeCurrentStop(expecting: stop.id)
        try comeBack(h, store, to: stop)
        #expect(try enter(h, store) {
            $0.newItem = "Swept"
            $0.addPhotos(1)
        } == .saved)
        store.completeCurrentStop(expecting: stop.id)
        switch noRoom {
        case .atAll: h.work.isFull = true
        case .forTheFirst: h.work.refusesNext = 1
        case .afterTheFirst: h.work.roomFor = 1
        }
        store.undoLastCompletion(expecting: stop.id)
        h.work.isFull = false
        h.work.roomFor = nil
        let isReported = h.report(stop)?.customItemNames.contains("Swept") == true && photos(h).count == 1
        let isNamed = store.jobsEntered(in: h.outbox).ahead == ["Pat 0 (1 photo)"]
        #expect(isReported || isNamed)
        // Done again, it is all there once.
        store.completeCurrentStop(expecting: stop.id)
        #expect(h.report(stop)?.customItemNames == ["Raked", "Swept"] && photos(h).count == 1)
    }

    // MARK: A stop that goes and comes back

    /// The business takes the stop off the route and puts it back: the new
    /// row knows nothing, and what was entered is all still there.
    @Test(arguments: [true, false])
    func aStopPutBackKeepsWhatWasEntered(_ opensForm: Bool) throws {
        let h = try Harness()
        defer { h.finish() }
        let (store, stop) = started(h)
        #expect(try enter(h, store) {
            $0.toggle($0.services[0])
            $0.notes = "Ice"
            $0.addPhotos(1)
        } == .saved)
        let id = stop.id
        h.context.delete(stop)
        try h.context.save()
        store.validate()
        #expect(store.currentStop?.clientName == "Pat 1")
        let again = RouteStop(order: 1, customName: "Pat 0")
        again.id = id
        h.context.insert(again)
        again.route = h.route
        h.route.sortedStops.first { $0.clientName == "Pat 1" }?.order = 0
        try h.context.save()
        store.validate()
        store.completeShownStop()
        #expect(store.currentStopID == id && again.completedServiceIDs.isEmpty && again.completedNotes.isEmpty)
        if opensForm {
            let form = try open(h, store).form
            #expect(form.ticked == [h.mowing.id.uuidString] && form.notes == "Ice" && form.photos.count == 1)
        }
        #expect(!CrewVisitWork(at: again, run: store.runID, startedAt: store.stopStartedAt, outbox: h.outbox).takesExpectedServices)
        store.completeCurrentStop(expecting: id)
        let report = try #require(h.report(again))
        #expect(report.completedServiceIDs == [h.mowing.id.uuidString] && report.notes == "Ice" && photos(h).count == 1)
    }

    // MARK: A photo alone

    /// It doesn't say what was done: Done still records the expected
    /// services, and a pass takes the photo with it.
    @Test(arguments: [true, false])
    func aPhotoAloneIsNotWork(_ completes: Bool) throws {
        let h = try Harness()
        defer { h.finish() }
        let (store, stop) = started(h)
        StopServices.setForThisRoute([h.mowing.id.uuidString], on: stop)
        #expect(try enter(h, store) { $0.addPhotos(1) } == .saved)
        let work = CrewVisitWork(at: stop, run: store.runID, startedAt: store.stopStartedAt, outbox: h.outbox)
        #expect(work.takesExpectedServices && work.mayPass)
        #expect(store.jobsEntered(in: h.outbox) == CrewEnteredJobs(ahead: ["Pat 0 (1 photo)"]))
        if completes {
            store.completeCurrentStop(expecting: stop.id, recordingServices: [h.mowing.id.uuidString])
            #expect(h.report(stop)?.completedServiceIDs == [h.mowing.id.uuidString])
        } else {
            h.work.isFull = true
            #expect(store.skipCurrentStop(expecting: stop.id, reason: "Gate locked") == .notRecorded)
            h.work.isFull = false
            #expect(photos(h).isEmpty)
            #expect(store.skipCurrentStop(expecting: stop.id, reason: "Gate locked") != .notRecorded)
            #expect(h.report(stop)?.outcome == .cantService && photos(h).first?.state == .waiting)
        }
        #expect(photos(h).count == 1 && store.jobsEntered(in: h.outbox) == CrewEnteredJobs())
    }

    // MARK: Too late

    /// The business has the job by the time more is entered there: the photos
    /// can't go, and that is said, after Undo too.
    @Test func photosForAJobTheBusinessHasAreNamed() throws {
        let h = try Harness()
        defer { h.finish() }
        let (store, stop) = started(h)
        store.completeCurrentStop(expecting: stop.id)
        try comeBack(h, store, to: stop)
        #expect(try enter(h, store) { $0.addPhotos(2) } == .saved)
        let name = try #require(h.entry(stop)?.name)
        try h.outbox.markReceived(report: name, in: h.work.writer.zone, revision: 1, importedAt: h.work.now)
        #expect(store.completeCurrentStop(expecting: stop.id) != .notRecorded)
        #expect(photos(h).isEmpty)
        #expect(store.jobsEntered(in: h.outbox) == CrewEnteredJobs(tooLate: ["Pat 0 (2 photos)"]))
        if store.undoLastCompletion(expecting: stop.id) == .undone {
            #expect(store.jobsEntered(in: h.outbox) == CrewEnteredJobs(tooLate: ["Pat 0 (2 photos)"]))
            store.completeCurrentStop(expecting: stop.id)
        }
        store.end()
        #expect(h.outbox.tooLateAtEnd == ["Pat 0 (2 photos)"] && h.outbox.enteredAtEnd.isEmpty)
    }

    /// What came too late is entered again from the recap: it is no longer
    /// said to be lost, there or anywhere.
    @Test func aJobChangedFromTheRecapIsNoLongerMissed() throws {
        let h = try Harness()
        defer { h.finish() }
        let (store, stop) = started(h)
        let job = try open(h, store)
        job.form.addPhotos(1)
        store.completeCurrentStop(expecting: stop.id)
        #expect(CrewJobSaving.save(job.form, in: job, store: store, outbox: h.outbox) == .stopDone)
        let recap = try #require(CrewRecap(store, outbox: h.outbox))
        #expect(recap.lost == "The last changes you entered at Pat 0 (1 photo) won't be sent, because that stop was already marked done.")
        #expect(recap.lost(changedSince: ["other"]) == recap.lost)
        #expect(recap.lost(changedSince: [stop.id.uuidString]) == nil)

        let entry = try #require(h.entry(stop))
        var form = CrewJobForm(services: [], report: try #require(entry.report), photos: h.outbox.jobPhotos(of: entry.name))
        form.addPhotos(1)
        #expect(CrewJobSaving.save(form, to: entry.name, outbox: h.outbox) == .saved)
        #expect(photos(h).count == 1)
        #expect(store.jobsEntered(in: h.outbox) == CrewEnteredJobs())
    }

    // MARK: A job recorded before

    private func recorded(_ h: Harness, photos count: Int) throws -> (CrewOutboxEntry, () -> CrewJobForm) {
        let (store, stop) = started(h)
        #expect(try enter(h, store) { $0.addPhotos(count) } == .saved)
        store.completeCurrentStop(expecting: stop.id)
        store.end()
        let entry = try #require(h.entry(stop))
        return (entry, {
            CrewJobForm(services: [], report: h.outbox.entry(named: entry.name)?.report ?? h.work.report(),
                        photos: h.outbox.jobPhotos(of: entry.name))
        })
    }

    @Test func photosAreChangedFromTheRecap() throws {
        let h = try Harness()
        defer { h.finish() }
        let (entry, form) = try recorded(h, photos: CrewJobPhoto.atMost)
        var change = form()
        #expect(change.photosLeft == 0)
        change.removePhoto(change.photos[0].id)
        change.setLabel("Ice", ofPhoto: change.photos[0].id)
        change.addPhotos(1)
        let wanted = Set(change.photos.map(\.id))
        // One off and one on, with as many as there may be.
        h.work.isFull = true
        #expect(CrewJobSaving.save(change, to: entry.name, outbox: h.outbox) == .notSaved)
        h.work.isFull = false
        #expect(photos(h).count == CrewJobPhoto.atMost && !Set(photos(h).compactMap(\.photo?.photoID)).isSubset(of: wanted))
        #expect(CrewJobSaving.save(change, to: entry.name, outbox: h.outbox) == .saved)
        #expect(Set(form().photos.map(\.id)) == wanted)
        #expect(form().photos.filter { $0.label == "Ice" }.count == 1)
    }

    /// iCloud has one: it can't be taken off or labelled any more, and that
    /// is said. The rest is saved.
    @Test(arguments: [true, false])
    func aSentPhotoStays(_ removes: Bool) throws {
        let h = try Harness()
        defer { h.finish() }
        let (entry, form) = try recorded(h, photos: 2)
        var change = form()
        let id = change.photos[0].id
        change.notes = "Ice"
        if removes { change.removePhoto(id) } else { change.setLabel("Ice", ofPhoto: id) }
        let sent = try #require(h.outbox.entry(named: "photo-" + id))
        #expect(h.outbox.standing(of: change.photos[0]) == .onPhone)
        try h.outbox.confirm(sent.record.record, systemFields: Data([1]), as: h.work.writer)
        #expect(CrewJobSaving.save(change, to: entry.name, outbox: h.outbox) == .photoStays)
        #expect(form().photos.count == 2 && form().photos.allSatisfy { $0.label.isEmpty })
        #expect(h.outbox.entry(named: entry.name)?.report?.notes == "Ice")
        let photo = try #require(form().photos.first { $0.id == id })
        #expect(h.outbox.standing(of: photo) == .sent)
        #expect(CrewRunCopy.photo(.sent, company: "Green Valley") == "Already sent to Green Valley.")
    }

    // MARK: Endings

    /// Photos in the outbox for a report never written go with the run; the
    /// ones with a report stay.
    @Test func photosWithNoReportGoWithTheRun() throws {
        let h = try Harness()
        defer { h.finish() }
        let (store, stop) = started(h)
        #expect(try enter(h, store) { $0.addPhotos(1) } == .saved)
        store.completeCurrentStop(expecting: stop.id)
        #expect(try enter(h, store) { $0.addPhotos(2) } == .saved)
        // PlowR ended between the photos and the report.
        let second = h.route.sortedStops[1]
        let name = CrewStopReport.recordName(runID: try #require(store.runID).uuidString, stopID: second.id.uuidString)
        #expect(try h.outbox.add(#require(h.outbox.draft(for: name)).photos, to: name, isDone: true, by: h.work.writer).count == 2)
        #expect(photos(h).count == 3)
        #expect(try open(h, store).form.photos.count == 2)
        store.end()
        #expect(photos(h).map { $0.photo?.reportID } == [h.entry(stop)?.name])
        #expect(h.outbox.enteredAtEnd == ["Pat 1 (2 photos)"])
    }

    /// The same, and then photos are taken off the form: they go neither
    /// with Done nor with a run that ends, and none is left behind.
    @Test(arguments: [1, 2], [true, false])
    func aPhotoTakenOffAfterATryCutShortIsNeverSent(_ takenOff: Int, _ isDone: Bool) throws {
        let h = try Harness()
        defer { h.finish() }
        let (store, stop) = started(h)
        #expect(try enter(h, store) { $0.addPhotos(2) } == .saved)
        let name = CrewStopReport.recordName(runID: try #require(store.runID).uuidString, stopID: stop.id.uuidString)
        let entered = try #require(h.outbox.draft(for: name)).photos
        #expect(try h.outbox.add(entered, to: name, isDone: true, by: h.work.writer).count == 2)
        #expect(try enter(h, store) { form in entered.prefix(takenOff).forEach { form.removePhoto($0.id) } } == .saved)
        #expect(photos(h).count == 2)
        let kept = isDone ? entered.dropFirst(takenOff).map { "photo-" + $0.id } : []
        if isDone { #expect(store.completeCurrentStop(expecting: stop.id) != .notRecorded) }
        store.end()
        #expect(photos(h).map(\.name) == kept && pictures(h.outbox.files.picturesFolder) == kept.count)
        #expect(h.outbox.toSend(as: h.work.writer).filter { $0.photo != nil }.map(\.name) == kept)
    }

    /// Off the crew with a photo unsent, of a job that was: both go, and the
    /// photo is named first.
    @Test func anUnsentPhotoGoesWithItsSentReport() throws {
        let h = try Harness()
        defer { h.finish() }
        let (entry, _) = try recorded(h, photos: 1)
        try h.outbox.confirm(entry.record.record, systemFields: Data([1]), as: h.work.writer)
        #expect(CrewRunCopy.lostText(h.outbox.photosGoing()) == "1 photo at Pat 0 wasn't sent, and is no longer on this phone.")
        try h.outbox.files.wipeCopy()
        #expect(h.outbox.entry(named: entry.name) == nil && photos(h).isEmpty && pictures(h.outbox.files.picturesFolder) == 0)
    }

    /// One that never can be sent goes with its report too, and is named with
    /// those that still may be.
    @Test(arguments: [1, 2])
    func aPhotoThatCantBeSentGoesWithItsReport(_ count: Int) throws {
        let h = try Harness()
        defer { h.finish() }
        let (entry, _) = try recorded(h, photos: count)
        try h.outbox.confirm(entry.record.record, systemFields: Data([1]), as: h.work.writer)
        try h.outbox.notePictureGone(named: try #require(photos(h).first?.name), as: h.work.writer)
        #expect(h.outbox.photosGoing().map(\.photos) == [count])
        try h.outbox.files.wipeCopy()
        #expect(h.outbox.entry(named: entry.name) == nil && photos(h).isEmpty)
    }

    // MARK: Said

    /// A photo came too late at a stop that is ahead again: finishing it
    /// sends the ones saved before, so the late one is said by itself.
    @Test(arguments: [true, false])
    func aPhotoTooLateIsNotCountedWithTheJobStillAhead(_ isUndone: Bool) throws {
        let h = try Harness()
        defer { h.finish() }
        let (store, stop) = started(h)
        #expect(try enter(h, store) { $0.addPhotos(2) } == .saved)
        let job = try open(h, store)
        job.form.addPhotos(1)
        if isUndone {
            #expect(store.completeCurrentStop(expecting: stop.id) == .advanced(nextStopIndex: 1))
            #expect(CrewJobSaving.save(job.form, in: job, store: store, outbox: h.outbox) == .stopDone)
            #expect(store.undoLastCompletion(expecting: stop.id) == .undone)
        } else {
            // Taken off the route, and put back.
            stop.route = nil
            try h.context.save()
            store.validate()
            #expect(CrewJobSaving.save(job.form, in: job, store: store, outbox: h.outbox) == .stopChanged)
            #expect(store.jobsEntered(in: h.outbox) == CrewEnteredJobs(removed: ["Pat 0 (3 photos)"]))
            stop.route = h.route
            stop.order = 9
            try h.context.save()
            store.validate()
        }
        let jobs = store.jobsEntered(in: h.outbox)
        // Only a stop that was done is called done.
        #expect(jobs == (isUndone ? CrewEnteredJobs(ahead: ["Pat 0 (2 photos)"], tooLate: ["Pat 0 (1 photo)"])
            : CrewEnteredJobs(ahead: ["Pat 0 (2 photos)"], late: ["Pat 0 (1 photo)"])))
        let late = isUndone
            ? "The last changes you entered at Pat 0 (1 photo) won't be sent, because that stop was already marked done."
            : "The last changes you entered at Pat 0 (1 photo) came too late, so they won't be sent."
        #expect(CrewRunCopy.endText(notDone: ["Pat 0"], entered: jobs.ahead, tooLate: jobs.tooLate, late: jobs.late)
            == "1 stop isn't done: Pat 0. The job you entered at Pat 0 (2 photos) won't be sent unless you finish that stop first. "
            + late + " "
            + "The jobs at stops you finished are saved.")
        let lost = "The job you entered at Pat 0 (2 photos) wasn't done yet, so it won't be sent. "
            + late
        #expect(CrewRecap(store, outbox: h.outbox)?.lost == lost)
        while store.currentStopID != stop.id { #expect(store.completeShownStop() != .notRecorded) }
        store.completeCurrentStop(expecting: stop.id)
        #expect(photos(h).count == 2)
        #expect(store.jobsEntered(in: h.outbox)
            == (isUndone ? CrewEnteredJobs(tooLate: ["Pat 0 (1 photo)"]) : CrewEnteredJobs(late: ["Pat 0 (1 photo)"])))
    }

    /// Photos that wait say why, when it isn't the connection.
    @Test func photosWaitingSayWhy() throws {
        let h = try Harness()
        defer { h.finish() }
        let (entry, _) = try recorded(h, photos: 2)
        var membership = CrewMembership(zone: h.work.writer.zone, joinedAt: h.work.now)
        membership.memberID = h.work.writer.memberID
        try h.outbox.confirm(entry.record.record, systemFields: Data([1]), as: h.work.writer)
        try h.outbox.note(.ownersICloudFull, named: try #require(photos(h).first?.name), as: h.work.writer)
        func line(isSignedOut: Bool) -> String? {
            let counts = CrewJobCounts(h.outbox.entries(), outbox: h.outbox, membership: membership, isSignedOut: isSignedOut)
            #expect(counts.hasProblem)
            // Every job is with them all the same.
            #expect(counts.proof(company: "Pat") == "1 job sent to Pat.")
            #expect(counts.photosLine(company: "Pat") == counts.line(company: "Pat"))
            return counts.photosLine(company: "Pat")
        }
        #expect(line(isSignedOut: false)
            == "Pat's iCloud storage is full, so 2 photos can't be sent yet. Let them know. Your photos are safe on this phone.")
        #expect(line(isSignedOut: true) == "Sign in to iCloud in the Settings app to send 2 photos.")
    }

    /// Every job sent, and a photo not: that is said, with Send Now.
    @Test func photosStillWaitingAreSaid() throws {
        let h = try Harness()
        defer { h.finish() }
        let (entry, _) = try recorded(h, photos: 2)
        var membership = CrewMembership(zone: h.work.writer.zone, joinedAt: h.work.now)
        membership.memberID = h.work.writer.memberID
        func counts() -> CrewJobCounts {
            CrewJobCounts(h.outbox.entries(), outbox: h.outbox, membership: membership, isSignedOut: false)
        }
        #expect(counts().photosLine(company: nil) == nil && counts().isAnythingWaiting)
        try h.outbox.confirm(entry.record.record, systemFields: Data([1]), as: h.work.writer)
        #expect(counts().waiting == 0 && counts().isAnythingWaiting)
        #expect(counts().photosLine(company: nil) == "2 photos waiting to send." && counts().line(company: nil) == "2 photos waiting to send.")
        for photo in photos(h) { try h.outbox.confirm(photo.record.record, systemFields: Data([1]), as: h.work.writer) }
        #expect(!counts().isAnythingWaiting && counts().line(company: nil) == nil)
    }

    /// A week later a job is still listed while a photo of it can't be sent.
    @Test func sentWorkKeepsAJobWhosePhotoWontGo() throws {
        let h = try Harness()
        defer { h.finish() }
        let (entry, _) = try recorded(h, photos: 1)
        try h.outbox.confirm(entry.record.record, systemFields: Data([1]), as: h.work.writer)
        try h.outbox.notePictureGone(named: try #require(photos(h).first?.name), as: h.work.writer)
        h.outbox.tidy()
        let groups = CrewSentWork.groups(h.outbox.entries(), names: [:], outbox: h.outbox, membership: nil,
                                         now: h.work.now + 30 * 86_400)
        #expect(groups.flatMap(\.rows).map(\.photos) == ["1 photo · 0 sent · 1 can't be sent"])
    }

    // MARK: The form

    @Test func aJobHasSixPhotosAtMost() {
        var form = CrewJobForm(services: [], ticked: [], quantities: [:], customItemNames: [], notes: "")
        let empty = form
        form.expectPhotos(4)
        #expect(form.photosLeft == 2 && form.newPhotos(since: empty) == 4 && !form.saysTheSame(as: empty))
        for _ in 0..<3 { form.arrived(CrewJobPhoto(isBefore: true, takenAt: .now, picture: Data([9]))) }
        form.arrived(nil)
        #expect(form.photos.count == 3 && form.arriving == 0 && form.notAdded == 1)
        form.addPhotos(4)
        #expect(form.photos.count == 6 && form.photosLeft == 0 && form.notAdded == 1)
        #expect(CrewRunCopy.photoLimit == "6 photos per job. Remove one to add another.")
    }

    /// One photo that won't load is given up on: the rest arrive, and a
    /// picture that comes for it later is left out.
    @Test func onePhotoCanBeGivenUpOn() async {
        var form = CrewJobForm(services: [], ticked: [], quantities: [:], customItemNames: [], notes: "")
        let empty = form
        let ids = form.expectPhotos(2)
        let picture = CrewJobPhoto(isBefore: true, takenAt: .now, picture: Data([9]))
        form.stopWaiting(for: ids[0])
        #expect(form.arriving == 1)
        form.arrived(picture, as: ids[0])
        #expect(form.photos.isEmpty && form.arriving == 1 && form.notAdded == 0)
        form.arrived(picture, as: ids[1])
        #expect(form.photos == [picture] && form.arriving == 0)
        form.removePhoto(picture.id)
        #expect(form.saysTheSame(as: empty))

        let loads = CrewPhotoLoads()
        var isStuck = false
        let stuck = Task { await loads.load(ids[0]) {
            isStuck = true
            try? await Task.sleep(for: .seconds(60))
            return picture
        } }
        while !isStuck { await Task.yield() }
        loads.stop(ids[0])
        #expect(await stuck.value == nil)
        // Stopped before its turn came.
        loads.stop(ids[1])
        #expect(await loads.load(ids[1]) { picture } == nil)
        #expect(await loads.load(UUID()) { picture } == picture)
    }

    /// Nothing of the device or the person in a picture's file is kept.
    private func expectNoDevice(_ picture: Data) throws {
        let source = try #require(CGImageSourceCreateWithData(picture as CFData, nil))
        let all = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        let tiff = all[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        let exif = all[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        for key in [kCGImagePropertyTIFFMake, kCGImagePropertyTIFFModel, kCGImagePropertyTIFFSoftware, kCGImagePropertyTIFFArtist] {
            #expect(tiff[key] == nil, "\(key)")
        }
        for key in [kCGImagePropertyExifBodySerialNumber, kCGImagePropertyExifCameraOwnerName, kCGImagePropertyExifLensModel,
                    kCGImagePropertyExifUserComment] {
            #expect(exif[key] == nil, "\(key)")
        }
        #expect(all[kCGImagePropertyMakerAppleDictionary] == nil && all[kCGImagePropertyIPTCDictionary] == nil)
    }

    private static let device: [CFString: Any] = [
        kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "Apple", kCGImagePropertyTIFFModel: "iPhone 17",
                                         kCGImagePropertyTIFFSoftware: "27.2", kCGImagePropertyTIFFArtist: "Sam"],
        kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2026:12:20 08:30:00",
                                         kCGImagePropertyExifBodySerialNumber: "SERIAL", kCGImagePropertyExifCameraOwnerName: "Sam",
                                         kCGImagePropertyExifLensModel: "Back Camera", kCGImagePropertyExifUserComment: "Home"]
    ]

    @Test func whatTookAPhotoIsNotKept() async throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: 400, height: 200), format: format).image {
            UIColor.green.setFill()
            $0.fill(CGRect(x: 0, y: 0, width: 400, height: 200))
        }
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try #require(image.cgImage), Self.device as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
        try expectNoDevice(try #require(await CrewJobPhoto.picked(data as Data, isBefore: true)?.picture))
        let metadata = Dictionary(uniqueKeysWithValues: Self.device.map { ($0.key as String, $0.value) })
        try expectNoDevice(try #require(CrewJobPhoto.taken(image, metadata: metadata, isBefore: true)?.picture))
    }

    /// A photo from the library, with where it was taken in its file: smaller,
    /// a JPEG, its time read, and no location in what is kept.
    @Test func aPickedPhotoKeepsItsTimeAndNoLocation() async throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        for (side, type) in [(3_000, UTType.jpeg), (400, .jpeg), (400, .png)] {
            let image = UIGraphicsImageRenderer(size: CGSize(width: side, height: side / 2), format: format).image {
                UIColor.green.setFill()
                $0.fill(CGRect(x: 0, y: 0, width: side, height: side / 2))
            }
            let data = NSMutableData()
            let destination = try #require(CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil))
            CGImageDestinationAddImage(destination, try #require(image.cgImage), [
                kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 43.37, kCGImagePropertyGPSLatitudeRef: "N",
                                                kCGImagePropertyGPSLongitude: 72.34, kCGImagePropertyGPSLongitudeRef: "W"],
                kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2026:12:20 08:30:00"]
            ] as CFDictionary)
            #expect(CGImageDestinationFinalize(destination))
            #expect(PhotoCapture.hasLocation(data as Data), "\(side) \(type)")
            let photo = try #require(await CrewJobPhoto.picked(data as Data, isBefore: true))
            let picture = try #require(photo.picture)
            #expect(!PhotoCapture.hasLocation(picture) && picture.starts(with: [0xFF, 0xD8]))
            #expect(PhotoSize.pixelSize(of: picture)?.width == CGFloat(min(side, PhotoSize.photoLongEdge)))
            #expect(photo.capturedAt != nil && photo.captureSource == CaptureSource.fileAssumedZone.rawValue)
        }
        #expect(await CrewJobPhoto.picked(Data([1, 2]), isBefore: true) == nil)
    }
}
