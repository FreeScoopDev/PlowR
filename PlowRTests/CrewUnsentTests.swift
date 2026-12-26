import CloudKit
import Foundation
import SwiftData
import Testing
@testable import PlowR

/// Jobs that didn't go before the crew ended, was left, or was deleted, or
/// before the phone's Apple Account changed: kept, counted, asked about, and
/// never sent as anybody else.
@MainActor
struct CrewUnsentTests {
    typealias Phone = CrewHelperSendTests.Phone
    typealias Sync = CrewHelperSyncTests

    /// A phone with `count` jobs done on a route since ended.
    private func phone(jobs count: Int = 2, photos: Int = 0) async throws -> Phone {
        let phone = try await Phone.readingStops()
        let store = try phone.startRoute()
        for _ in 0..<count {
            if photos > 0 {
                let job = CrewJobAtStop(at: try #require(store.currentStop), run: store.runID, catalog: [], outbox: phone.outbox)
                job.form.addPhotos(photos)
                #expect(CrewJobSaving.save(job.form, in: job, store: store, outbox: phone.outbox) == .saved)
            }
            store.completeShownStop()
        }
        store.end()
        phone.outbox.releaseHeld()
        #expect(phone.sync.waiting.jobs == count && phone.sync.unsent.isEmpty)
        return phone
    }

    private func remove(_ phone: Phone) async {
        phone.engine.look = .notThere
        phone.engine.handler?.handle(.zoneDeleted(Sync.zone))
        await CrewHelperSendTests.until("ended") { phone.sync.membership == nil }
    }

    // MARK: The crew ended

    /// Counted and asked about at each launch, until deleted; Later holds for
    /// this launch, or until the row is tapped.
    @Test func jobsNotSentAreAskedAboutAtEachLaunch() async throws {
        let phone = try await phone()
        defer { phone.finish() }
        await remove(phone)
        let work = try #require(phone.sync.unsentToAsk)
        #expect(!phone.sync.isWorkWaiting && phone.sync.ending != nil)
        #expect(CrewUnsentCopy.title(work) == "2 jobs didn't reach \(work.companyName)")
        #expect(!work.companyName.isEmpty)
        #expect(CrewUnsentCopy.text(work) == "You came off the crew before they could be sent. They're still on this phone. "
            + "You can share a summary with \(work.companyName), or delete them.")
        phone.sync.putOff(work)
        #expect(phone.sync.unsentToAsk == nil && phone.sync.unsent == [work])
        phone.sync.askAgain(work)
        #expect(phone.sync.unsentToAsk == work)
        phone.sync.putOff(work)
        await phone.relaunch()
        #expect(phone.sync.unsentToAsk == work)
        phone.sync.delete(work)
        #expect(phone.sync.unsent.isEmpty && phone.outbox.entries().isEmpty)
        await phone.relaunch()
        #expect(phone.sync.unsentToAsk == nil)
    }

    /// Back on the same crew as the same person, they are sent, and that is
    /// said; as somebody else, they are not.
    @Test(arguments: [true, false])
    func backOnTheCrewTheyAreSentOnlyAsWhoRecordedThem(_ isSame: Bool) async throws {
        let phone = try await phone()
        defer { phone.finish() }
        await remove(phone)
        phone.engine.look = .there
        phone.engine.sends = .saves
        phone.engine.identity = CrewHelperIdentity(memberID: isSame ? "_me" : "_you", memberName: "Robin")
        phone.sync.received(Sync.invite())
        #expect(await phone.sync.join() == .joined)
        await phone.sync.refresh()
        if isSame {
            await CrewHelperSendTests.until("sent") { !phone.sync.isWorkWaiting }
            #expect(phone.engine.inICloud.values.filter { $0.recordType == "CrewStopReport" }.count == 2)
            #expect(phone.sync.notice == .sendingFromBefore(companyName: phone.sync.membership?.companyName ?? "", jobs: 2))
            #expect(phone.sync.unsent.isEmpty)
        } else {
            _ = await phone.sync.sendNow()
            #expect(phone.engine.inICloud.isEmpty)
            #expect(phone.sync.notice == nil)
            let work = try #require(phone.sync.unsentToAsk)
            #expect(work.isOtherAccount && work.jobs == 2)
            #expect(CrewUnsentCopy.title(work) == "2 jobs recorded earlier are still on this phone")
        }
    }

    /// Never to another crew.
    @Test func anotherCrewNeverGetsThem() async throws {
        let phone = try await phone()
        defer { phone.finish() }
        await remove(phone)
        phone.engine.look = .there
        phone.engine.sends = .saves
        phone.sync.received(Sync.invite(zone: Sync.otherZone))
        #expect(await phone.sync.join() == .joined)
        await phone.sync.refresh()
        _ = await phone.sync.sendNow()
        #expect(phone.engine.inICloud.isEmpty && phone.sync.notice == nil)
        #expect(phone.sync.unsentToAsk?.jobs == 2 && !phone.sync.isWorkWaiting)
    }

    /// A job iCloud has, with a photo it hasn't: Leave and the deletes name
    /// the photo first, and the ending's own message does, as neither stays.
    /// So with one that never can go, but Leave doesn't ask for it.
    @Test(arguments: [true, false])
    func aSentJobWithAnUnsentPhotoCounts(_ canGo: Bool) async throws {
        let phone = try await phone(jobs: 1, photos: 1)
        defer { phone.finish() }
        let entries = phone.outbox.entries()
        let report = try #require(entries.first { $0.report != nil })
        let photo = try #require(entries.first { $0.photo != nil })
        try phone.outbox.confirm(report.record.record, systemFields: Data([1]), as: report.writer)
        if !canGo { try phone.outbox.notePictureGone(named: photo.name, as: photo.writer) }
        #expect(phone.sync.waiting.jobs == 0 && phone.sync.waiting.photoCount == (canGo ? 1 : 0))
        let row = CrewUnsentCopy.waitingRow(jobs: 0, photos: 1, company: "Pat")
        #expect(row == "1 photo for Pat is waiting to send.")
        let risk = phone.sync.workAtRisk
        #expect(risk.jobs.isEmpty && risk.deleteLines.count == 1)
        #expect(risk.deleteLines.first?.hasPrefix("1 photo at Lot 0 hasn't reached ") == true)
        if canGo {
            guard case .jobsWaiting(let left) = await phone.sync.leave() else { return #expect(Bool(false), "asked") }
            #expect(left == CrewLeftBehind(photos: risk.photos.flatMap(\.stops)))
            #expect(CrewUnsentCopy.leaveTitle(left, company: "Pat") == "1 photo hasn't reached Pat")
            #expect(CrewUnsentCopy.leaveText(left)
                == "1 photo at Lot 0 hasn't been sent. If you leave now it's removed from this phone.")
            #expect(phone.outbox.entries().contains { $0.photo != nil })
        }
        await remove(phone)
        #expect(phone.sync.unsentToAsk == nil && !phone.outbox.entries().contains { $0.report != nil || $0.photo != nil })
        let text = CrewEndingCopy.text(try #require(phone.sync.ending))
        #expect(text.hasSuffix("1 photo at Lot 0 wasn't sent, and is no longer on this phone."))
        #expect(phone.harness.files.readEnding() == phone.sync.ending)
    }

    /// The message that names it can't be written: the photo stays until it can.
    @Test func noPhotoGoesBeforeItIsNamed() async throws {
        let phone = try await phone(jobs: 1, photos: 1)
        defer { phone.finish() }
        let report = try #require(phone.outbox.entries().first { $0.report != nil })
        try phone.outbox.confirm(report.record.record, systemFields: Data([1]), as: report.writer)
        let files = phone.harness.files
        // A folder where the message goes: it can't be written there.
        try FileManager.default.createDirectory(at: files.endedFile.appending(path: "x"), withIntermediateDirectories: true)
        let ending = CrewEnding(companyName: "Pat", reason: .ended, lost: phone.outbox.photosGoing())
        #expect(throws: (any Error).self) { try files.wipeCopy(saying: ending) }
        #expect(phone.outbox.entries().contains { $0.photo != nil } && FileManager.default.fileExists(atPath: files.membershipFile.path))
        try FileManager.default.removeItem(at: files.endedFile)
        try files.wipeCopy(saying: ending)
        #expect(files.readEnding() == ending && !phone.outbox.entries().contains { $0.photo != nil })
    }

    /// Handed to iCloud, with no answer yet: it may have been sent, and is
    /// told apart from one that certainly wasn't.
    @Test func aPhotoWithNoAnswerMayHaveBeenSent() async throws {
        let phone = try await phone(jobs: 1, photos: 2)
        defer { phone.finish() }
        let entries = phone.outbox.entries()
        let report = try #require(entries.first { $0.report != nil })
        try phone.outbox.confirm(report.record.record, systemFields: Data([1]), as: report.writer)
        try phone.outbox.noteHandedOver(true, named: try #require(entries.first { $0.photo != nil }).name)
        let left = CrewLeftBehind(photos: phone.outbox.photosGoing())
        #expect(CrewUnsentCopy.leaveTitle(left, company: "Pat") == "2 photos may not have reached Pat")
        #expect(CrewUnsentCopy.leaveText(left) == "1 photo at Lot 0 hasn't been sent. If you leave now it's removed from this phone. "
            + "1 photo at Lot 0 may not have been sent. If you leave now it's removed from this phone.")
        let company = try #require(phone.sync.membership?.companyName)
        #expect(phone.sync.workAtRisk.deleteLines == [
            "1 photo at Lot 0 hasn't reached \(company). Deleting removes it for good.",
            "1 photo at Lot 0 may not have reached \(company). Deleting removes it for good."])
        let work = CrewUnsentWork(zone: Sync.zone, companyName: "Pat", whose: .theirs, reports: [], jobs: 0, photos: left.photos.filter(\.mayBeSent))
        #expect(CrewUnsentCopy.title(work) == "1 photo may not have reached Pat")
        #expect(CrewUnsentCopy.text(work).hasPrefix("1 photo at Lot 0 may not have been sent, but the job was. "))
        await remove(phone)
        #expect(CrewEndingCopy.text(try #require(phone.sync.ending)).hasSuffix(
            "1 photo at Lot 0 wasn't sent, and is no longer on this phone. "
                + "1 photo at Lot 0 may not have been sent, and is no longer on this phone."))
        #expect(phone.harness.files.readEnding() == phone.sync.ending)
    }

    // MARK: A change to a job the business has

    /// The crew ends before the change goes: the change is what didn't
    /// arrive, never the job.
    @Test func aChangeToASentJobIsNotAJobThatNeverArrived() async throws {
        let phone = try await phone(jobs: 2, photos: 1)
        defer { phone.finish() }
        let company = try #require(phone.sync.membership?.companyName)
        for entry in phone.outbox.entries() where entry.report != nil || entry.photo?.reportID.hasSuffix("1") == true {
            try phone.outbox.confirm(entry.record.record, systemFields: Data([1]), as: entry.writer)
        }
        let report = try #require(phone.outbox.entries().first { $0.report?.clientName == "Lot 0" })
        // Driving away.
        try phone.outbox.edit(report: report.name, by: report.writer) { $0.leftAt = phone.harness.now }
        #expect(phone.sync.waiting.jobs == 0 && phone.sync.waiting.changes == 1 && phone.sync.waiting.photoCount == 1)
        #expect(await phone.sync.leave() == .jobsWaiting(CrewLeftBehind(changes: 1)))
        #expect(CrewUnsentCopy.leaveTitle(CrewLeftBehind(changes: 1), company: "Pat") == "1 job change hasn't reached Pat")
        #expect(phone.sync.workAtRisk.deleteLines == [
            "1 job change you recorded hasn't reached \(company). Deleting removes it for good.",
            "1 photo at Lot 0 hasn't reached \(company). Deleting removes it for good."])
        await remove(phone)
        let work = try #require(phone.sync.unsentToAsk)
        #expect(work.jobs == 0 && work.changes == ["Lot 0"])
        #expect(CrewUnsentCopy.title(work) == "1 job change and 1 photo didn't reach \(company)")
        #expect(CrewUnsentCopy.text(work) == "The last change to the job at Lot 0 hasn't been sent, but the job was. "
            + "1 photo at Lot 0 hasn't been sent, but the job was. You came off the crew before they could be sent. "
            + "They're still on this phone. You can share a summary with \(company), or delete them.")
        #expect(CrewUnsentCopy.deleteTitle(work) == "Delete 1 job change and 1 photo?")
        let summary = phone.sync.summary(of: work)
        #expect(summary.text.contains("This job was sent, but not its last change or 1 photo") && summary.pictures.count == 1)
        let all = phone.outbox.entries()
        let row = CrewJobRow.make(try #require(all.first { $0.name == report.name }), among: all, names: [:], outbox: phone.outbox, membership: nil)
        #expect(row?.state(company: "Pat") == "Last change not sent")
        phone.sync.delete(work)
        #expect(phone.outbox.entries().isEmpty)
    }

    /// The business has the stop as passed: the done job is news to it.
    @Test func aDoneJobInPlaceOfAPassIsAJob() async throws {
        let phone = try await Phone()
        defer { phone.finish() }
        let writer = CrewHelperSendTests.me
        let pass = phone.report(outcome: .belowTrigger)
        try phone.outbox.save(pass, by: writer)
        try phone.outbox.confirm(pass.record, systemFields: Data([1]), as: writer)
        try phone.outbox.save(phone.report(), by: writer)
        #expect(phone.sync.waiting.jobs == 1 && phone.sync.waiting.changes == 0)
    }

    /// A recorded job's change the phone has no room for isn't "too late".
    @Test(arguments: [true, false])
    func aChangeThatCouldntBeStoredSaysSo(_ isFull: Bool) async throws {
        let phone = try await phone(jobs: 1)
        defer { phone.finish() }
        let report = try #require(phone.outbox.entries().compactMap(\.report).first)
        let open = CrewRecordedJob(id: report.recordName, stopID: report.stopID, clientName: report.clientName,
                                   form: CrewJobForm(services: [], report: report, photos: []), isReceived: false)
        open.form.newItem = "Raked"
        phone.outbox.openChange = open
        phone.outbox.lostWasSaid()
        // Or the business took the job in meanwhile, which is too late.
        if !isFull { try phone.outbox.markReceived(report: report.recordName, as: CrewHelperSendTests.me) }
        phone.isFull = isFull
        phone.outbox.keepOpenChange()
        #expect(phone.outbox.lost.map(\.text) == [isFull
            ? "The last changes you entered at Lot 0 couldn't be saved, so they won't be sent. This phone may be out of space."
            : "The last changes you entered at Lot 0 came too late, so they won't be sent."])
    }

    // MARK: Share a Summary

    @Test func theSummaryHasTheWorkAndNobodysName() async throws {
        let phone = try await phone(jobs: 1, photos: 2)
        defer { phone.finish() }
        let name = try #require(phone.outbox.entries().first { $0.report != nil }).name
        let service = try #require(try phone.sync.container?.mainContext.fetch(FetchDescriptor<ServiceItem>()).first)
        let id = service.id.uuidString
        try phone.outbox.edit(report: name, by: CrewHelperSendTests.me) {
            $0.notes = "Gate was open"
            $0.customItemNames = ["Raked"]
            $0.completedServiceIDs = [id]
            $0.quantities = ["3"]
        }
        await remove(phone)
        // Its crew's list has gone; the names were kept.
        let work = try #require(phone.sync.unsentToAsk)
        let summary = phone.sync.summary(of: work)
        for part in ["Monday", "Services: Mulch: 3 bags", "Also: Raked", "Notes: Gate was open", "2 photos"] {
            #expect(summary.text.contains(part), "\(part): \(summary.text)")
        }
        #expect(summary.pictures.count == 2)
        #expect(!summary.text.contains("Mike") && !summary.text.contains("_me") && !summary.text.contains("$"))
        // Sharing settles nothing.
        #expect(phone.sync.unsentToAsk == work)
    }

    // MARK: Leaving

    @Test func leaveAsksWithJobsWaitingAndKeepsThem() async throws {
        let phone = try await phone()
        defer { phone.finish() }
        let sends = phone.engine.sendCount
        #expect(await phone.sync.leave() == .jobsWaiting(CrewLeftBehind(jobs: 2)))
        #expect(phone.engine.sendCount > sends, "it tries first")
        #expect(phone.engine.leaves.isEmpty && phone.sync.membership != nil)
        #expect(CrewLeaveResult.make(.jobsWaiting(CrewLeftBehind(jobs: 2)), status: phone.sync.status) == .jobsWaiting(CrewLeftBehind(jobs: 2)))
        #expect(CrewUnsentCopy.leaveTitle(CrewLeftBehind(jobs: 2), company: "Pat") == "2 jobs haven't reached Pat")
        #expect(await phone.sync.leave(leavingJobs: true) == .left)
        #expect(phone.sync.unsentToAsk?.jobs == 2)
    }

    @Test func leaveSendsAndGoesOnWhenItCan() async throws {
        let phone = try await phone()
        defer { phone.finish() }
        phone.engine.sends = .saves
        #expect(await phone.sync.leave() == .left)
        #expect(phone.engine.inICloud.values.filter { $0.recordType == "CrewStopReport" }.count == 2)
        #expect(phone.sync.unsent.isEmpty)
    }

    @Test func leaveIsRefusedDuringARoute() async throws {
        let phone = try await Phone()
        defer { phone.finish() }
        let store = try phone.startRoute()
        #expect(await phone.sync.leave() == .routeRunning)
        #expect(await phone.sync.leave(leavingJobs: true) == .routeRunning)
        #expect(phone.engine.leaves.isEmpty && store.isActive)
        #expect(CrewLeaveResult.routeRunning.title(company: "Pat") == "End your route first.")
    }

    // MARK: Deleting

    enum Deleting: CaseIterable { case leaveAndDelete, everything, thisDevice }

    /// Each tries to send, says how many go, and leaves nothing: with a route
    /// running, its saved run and its Live Activity go too.
    @Test(arguments: Deleting.allCases)
    func everyDeleteTriesToSendThenLeavesNothing(_ deleting: Deleting) async throws {
        let phone = try await Phone()
        defer { phone.finish() }
        let store = try phone.startRoute()
        store.completeShownStop()
        let risk = phone.sync.workAtRisk.deleteLines
        #expect(risk.count == 1 && risk[0].hasPrefix("1 job you recorded hasn't reached ")
            && risk[0].hasSuffix("Deleting removes it for good."), "\(risk)")
        #expect(DeleteDataCopy.removeLines(syncOff: false, crewWork: risk).last == risk[0])
        #expect(DeleteDataCopy.removeConfirmation(syncOff: false, crewWork: risk).hasSuffix(risk[0]))
        #expect(DeleteDataCopy.deleteEverythingLines(crewZoneKnown: false, crewWork: risk).contains(risk[0]))
        #expect(DeleteDataCopy.deleteEverythingConfirmation(crewZoneKnown: false, crewWork: risk).hasSuffix(risk[0]))
        phone.surfaces.calls = []
        let sends = phone.engine.sendCount
        switch deleting {
        case .leaveAndDelete: #expect(await phone.sync.leaveAndDelete() == .done)
        case .everything:
            try await phone.sync.leaveCrew()
            try phone.sync.eraseAll()
        case .thisDevice:
            await phone.sync.trySendingFirst()
            try phone.sync.eraseAll()
        }
        #expect(phone.engine.sendCount > sends)
        #expect(!FileManager.default.fileExists(atPath: phone.harness.files.root.path))
        #expect(phone.surfaces.calls.contains("clear"))
        #expect(phone.harness.defaults.object(forKey: "crewRouteCheckpoint") == nil && phone.sync.routeStore.savedRunID == nil)
        await phone.relaunch()
        #expect(phone.sync.unsentToAsk == nil && phone.sync.outbox.lost.isEmpty && phone.sync.ending == nil)
    }

    // MARK: Another Apple Account

    /// Recorded while iCloud hasn't said who joined, then somebody else is
    /// here: asked about, and never said to be theirs.
    @Test func workFromBeforeWhoIsKnownIsNeverTheOtherPersons() async throws {
        let phone = try await Phone.readingStops()
        defer { phone.finish() }
        let store = try phone.startRoute()
        store.completeShownStop()
        phone.engine.identity = nil
        phone.sync.received(Sync.invite())
        #expect(await phone.sync.join() == .joined)
        await phone.sync.refresh()
        #expect(phone.sync.membership?.asksWhoThisIs == true)
        store.completeShownStop()
        phone.engine.identity = CrewHelperIdentity(memberID: "_you", memberName: "Robin")
        phone.engine.sends = .saves
        await phone.sync.refresh()
        await CrewHelperSendTests.until("somebody else") { phone.sync.membership?.memberID == "_you" }
        _ = await phone.sync.sendNow()
        #expect(phone.engine.inICloud.isEmpty)
        let work = try #require(phone.sync.unsentToAsk)
        #expect(work.jobs == 2 && work.isOtherAccount)
        let said = [CrewUnsentCopy.title(work), CrewUnsentCopy.text(work), phone.sync.summary(of: work).text]
        for text in said { #expect(!text.contains("Robin") && !text.contains("Mike") && !text.contains("you recorded")) }
        #expect(phone.sync.summary(of: work).text.contains("Monday"))
    }

    /// Signed out mid-run, and back: the run, and what was typed, come back.
    @Test func theSameAccountBackHasItsRunAndItsOpenJob() async throws {
        let phone = try await Phone.readingStops()
        defer { phone.finish() }
        let store = try phone.startRoute()
        let run = try #require(store.runID)
        let stop = try #require(store.currentStop)
        let job = CrewJobAtStop(at: stop, run: run, catalog: [], outbox: phone.outbox)
        phone.outbox.openJob = job
        job.form.newItem = "Raked"
        job.form.addPhotos(1)
        phone.surfaces.calls = []
        phone.engine.identity = nil
        phone.engine.handler?.handle(.signedOut)
        #expect(phone.outbox.openJob == nil && phone.surfaces.calls.contains("clear"))
        #expect(phone.sync.routeStore.savedRunID == run)
        phone.engine.identity = CrewHelperIdentity(memberID: "_me", memberName: "Mike")
        await phone.sync.refresh()
        let back = try phone.store
        #expect(back.isActive && back.runID == run && phone.outbox.lost.isEmpty)
        let again = CrewJobAtStop(at: try #require(back.currentStop), run: run, catalog: [], outbox: phone.outbox)
        #expect(again.form.customItemNames == ["Raked"] && again.form.photos.count == 1)
    }

    // MARK: What Record Job left behind

    /// Another run's form names nothing on this one.
    @Test func anOpenJobIsItsOwnRunsOnly() async throws {
        let phone = try await Phone()
        defer { phone.finish() }
        let store = try phone.startRoute()
        let job = CrewJobAtStop(at: try #require(store.currentStop), run: UUID(), catalog: [], outbox: phone.outbox)
        job.form.newItem = "Raked"
        phone.outbox.openJob = job
        #expect(store.jobsEntered(in: phone.outbox, withOpen: true) == CrewEnteredJobs())
        #expect(CrewJobSaving.save(job.form, in: job, store: store, outbox: phone.outbox) != .saved)
        store.end()
        try phone.startRoute()
        #expect(phone.outbox.openJob == nil)
    }

    /// The run screen closes with its run; a recap stays.
    @Test func theRunScreenClosesWithItsRun() async throws {
        #expect(CrewDestination.path([.run], withRun: true) == [.run])
        #expect(CrewDestination.path([.sentWork, .run], withRun: false) == [.sentWork])
    }

    /// Both sheets are the outbox's, so a run ending under one closes it, and
    /// names what was in it, the reason typed in Can't Service included.
    @Test(arguments: [true, false])
    func aRunEndingClosesItsSheets(_ isStashed: Bool) async throws {
        let phone = try await Phone()
        defer { phone.finish() }
        let store = try phone.startRoute()
        let stop = try #require(store.currentStop)
        let reason = CrewReasonAtStop(stopID: stop.id, run: store.runID, clientName: "Pat")
        #expect(!reason.isEntered)
        reason.draft = CantService.Draft(stopID: stop.id, preset: CantService.presets[0], note: "Locked")
        if isStashed { phone.outbox.unsavedReason = reason } else { phone.outbox.openReason = reason }
        let context = try #require(phone.sync.container?.mainContext)
        for route in try context.fetch(FetchDescriptor<PlowRoute>()) { context.delete(route) }
        try context.save()
        store.validate()
        #expect(!store.isActive && phone.outbox.openReason == nil && phone.outbox.unsavedReason == nil)
        #expect(phone.outbox.lost.first?.text.contains("The reason you entered at Pat wasn't saved, so it won't be sent.") == true)
    }

    /// Only a row that says so has told anybody.
    @Test func aRowTellsOnlyWhatItSays() async throws {
        let phone = try await phone(jobs: 1, photos: 1)
        defer { phone.finish() }
        let report = try #require(phone.outbox.entries().first { $0.report != nil })
        let photo = try #require(phone.outbox.entries().first { $0.photo != nil })
        try phone.outbox.confirm(report.record.record, systemFields: Data([1]), as: report.writer)
        try phone.outbox.notePictureGone(named: photo.name, as: photo.writer)
        var row = CrewJobRow(id: report.name, name: "Pat", result: CrewStopResult(try #require(report.report)))
        phone.outbox.noteTold(by: row)
        #expect(phone.outbox.photosGoing().map(\.photos) == [1])
        row.photosGivenUp = 1
        phone.outbox.noteTold(by: row)
        #expect(phone.outbox.photosGoing().isEmpty)
    }

    /// Two clients of one name are two jobs.
    @Test func twoStopsOfOneNameAreBothNamed() async throws {
        let phone = try await Phone()
        defer { phone.finish() }
        let context = try #require(phone.sync.container?.mainContext)
        let store = try phone.startRoute()
        let route = try #require(try context.fetch(FetchDescriptor<PlowRoute>()).first { $0.name == "Monday" })
        for stop in route.sortedStops { stop.clientName = "Pat" }
        for (index, stop) in route.sortedStops.prefix(2).enumerated() {
            let name = CrewStopReport.recordName(runID: try #require(store.runID).uuidString, stopID: stop.id.uuidString)
            try phone.outbox.save(CrewJobDraft(customItemNames: ["Raked"], savedAt: phone.harness.now + Double(index),
                                               stopID: stop.id.uuidString, clientName: "Pat"), for: name)
        }
        context.delete(route)
        try context.save()
        store.validate()
        #expect(phone.outbox.enteredAtEnd == ["Pat", "Pat"])
        let lost = try #require(phone.outbox.lost.first)
        #expect(lost.title == CrewRunCopy.unshared(route: "Monday"))
        #expect(lost.text.contains("The jobs you entered at Pat and Pat"))
        phone.outbox.lostWasSaid(lost)
        #expect(try phone.outbox.files.readLost().isEmpty)
    }

    /// Record Job open on a job already recorded: the crew ending under it
    /// saves the change, which goes with that job.
    @Test func aChangeOpenInTheRecapIsKept() async throws {
        let phone = try await phone(jobs: 1)
        defer { phone.finish() }
        let report = try #require(phone.outbox.entries().compactMap(\.report).first)
        let form = CrewJobForm(services: [], ticked: [], quantities: [:], customItemNames: [], notes: "")
        let open = CrewRecordedJob(id: report.recordName, stopID: report.stopID, clientName: report.clientName, form: form,
                                   isReceived: false)
        open.form.newItem = "Raked"
        open.form.expectPhotos(1)
        phone.outbox.openChange = open
        await remove(phone)
        #expect(phone.outbox.openChange == nil)
        #expect(phone.outbox.entry(named: report.recordName)?.report?.customItemNames == ["Raked"])
        // The photo that hadn't loaded is named.
        #expect(CrewEndingCopy.text(try #require(phone.sync.ending)).contains("\(report.clientName) (1 photo)"))
    }

    /// The same, with a photo taken off that iCloud has by now: what was
    /// typed is saved, and only the photo is said, as staying.
    @Test func aPhotoThatStaysIsNotSaidToBeUnsent() async throws {
        let phone = try await phone(jobs: 1, photos: 1)
        defer { phone.finish() }
        let report = try #require(phone.outbox.entries().compactMap(\.report).first)
        let photo = try #require(phone.outbox.entries().first { $0.photo != nil })
        try phone.outbox.confirm(photo.record.record, systemFields: Data([1]), as: photo.writer)
        phone.outbox.lostWasSaid()
        let open = CrewRecordedJob(id: report.recordName, stopID: report.stopID, clientName: report.clientName,
                                   form: CrewJobForm(services: [], report: report, photos: phone.outbox.jobPhotos(of: report.recordName)),
                                   isReceived: false)
        open.form.removePhoto(try #require(open.form.photos.first).id)
        open.form.newItem = "Raked"
        phone.outbox.openChange = open
        phone.outbox.keepOpenChange()
        #expect(phone.outbox.entry(named: report.recordName)?.report?.customItemNames == ["Raked"])
        let lost = try #require(phone.outbox.lost.first)
        #expect(phone.outbox.lost.count == 1 && lost.title == CrewRunCopy.photoStaysTitle, "\(phone.outbox.lost)")
        #expect(lost.text == "A photo at Lot 0 couldn't be changed, because it was already on its way.")
    }

    // MARK: Lost work is said, whatever comes between

    /// A phone with a job and two photos saved at Lot 1, on a route still going.
    func phoneWithAJobSaved() async throws -> Phone {
        let phone = try await Phone.readingStops()
        let store = try phone.startRoute()
        store.completeShownStop()
        let job = CrewJobAtStop(at: try #require(store.currentStop), run: store.runID, catalog: [], outbox: phone.outbox)
        job.form.addPhotos(2)
        #expect(CrewJobSaving.save(job.form, in: job, store: store, outbox: phone.outbox) == .saved)
        return phone
    }

    private static let lostAtLot1 = "The job entered at Lot 1 (2 photos) wasn't done yet, so it won't be sent."

    /// Removed, and back by the link before the message was read: the join
    /// ends the message, and what it named is still said, after a relaunch too.
    @Test(arguments: [Sync.zone, Sync.otherZone])
    func joiningOverAnUnreadEndingKeepsWhatWasLost(_ zone: CrewZoneIdentity) async throws {
        let phone = try await phoneWithAJobSaved()
        defer { phone.finish() }
        await remove(phone)
        #expect(phone.sync.ending?.lost.map(\.name) == ["Lot 1"])
        phone.engine.look = .there
        phone.sync.received(Sync.invite(zone: zone))
        #expect(phone.sync.ending != nil)
        #expect(await phone.sync.join() == .joined)
        #expect(phone.sync.ending == nil && phone.harness.files.readEnding() == nil)
        #expect(phone.outbox.lost.map(\.text) == [Self.lostAtLot1])
        await phone.relaunch()
        #expect(phone.outbox.lost.map(\.text) == [Self.lostAtLot1])
        phone.outbox.lostWasSaid(try #require(phone.outbox.lost.first))
        await phone.relaunch()
        #expect(phone.outbox.lost.isEmpty)
    }

    /// The crew ended, and another Apple Account came before the message was
    /// read: it says nothing of the reader, after a relaunch too.
    @Test(arguments: [CrewEnding.Reason.ended, .left], [true, false])
    func anUnreadEndingIsNotTheNextPersons(_ reason: CrewEnding.Reason, _ hasLost: Bool) async throws {
        let phone = try await hasLost ? phoneWithAJobSaved() : Phone.readingStops()
        defer { phone.finish() }
        let company = try #require(phone.sync.membership?.companyName)
        if reason == .left {
            if hasLost { try phone.store.end() }
            #expect(await phone.sync.leave(leavingJobs: true) == .left)
        } else {
            await remove(phone)
        }
        let own = try #require(phone.sync.ending)
        #expect(own.reason == reason && !own.mayBeAnothers && own.lost.isEmpty == !hasLost)
        #expect(CrewEndingCopy.title(own) == (reason == .left ? "You left \(company)'s crew" : "You're no longer on \(company)'s crew"))
        phone.harness.notices.post(name: .CKAccountChanged, object: nil)
        await CrewHelperSendTests.until("marked") { phone.sync.ending != own }
        for when in ["at once", "after a relaunch"] {
            if when == "after a relaunch" { await phone.relaunch() }
            let ending = try #require(phone.sync.ending)
            #expect(CrewEndingCopy.title(ending) == "This phone is no longer on \(company)'s crew", "\(when)")
            #expect(CrewEndingCopy.text(ending) == "Their routes are off this phone."
                + (hasLost ? " The job entered at Lot 1 (2 photos) wasn't done yet, so it won't be sent." : ""), "\(when)")
        }
    }

    /// One that ended because the Apple Account changed keeps its own words
    /// when it changes again.
    @Test func anUnreadAccountChangeKeepsItsWords() async throws {
        let phone = try await phoneWithAJobSaved()
        defer { phone.finish() }
        await remove(phone)
        var ending = try #require(phone.sync.ending)
        ending.reason = .accountChanged
        try phone.harness.files.save(ending)
        await phone.relaunch()
        #expect(phone.sync.ending == ending)
        phone.harness.notices.post(name: .CKAccountChanged, object: nil)
        await CrewHelperSendTests.until("marked") { phone.sync.ending != ending }
        let after = try #require(phone.sync.ending)
        #expect(CrewEndingCopy.title(after) == CrewEndingCopy.title(ending))
        #expect(CrewEndingCopy.text(after).hasPrefix("The Apple Account on this phone is not on "))
        #expect(CrewEndingCopy.text(after).contains("The job entered at Lot 1"))
    }

    /// No room to keep it: not joined, and the message is still there.
    @Test func joiningWaitsUntilWhatWasLostIsKept() async throws {
        let phone = try await phoneWithAJobSaved()
        defer { phone.finish() }
        await remove(phone)
        let ending = try #require(phone.sync.ending)
        phone.engine.look = .there
        phone.sync.received(Sync.invite())
        phone.isFull = true
        #expect(await phone.sync.join() == .couldNotStore)
        #expect(phone.sync.ending == ending && phone.harness.files.readEnding() == ending && phone.sync.membership == nil)
        phone.isFull = false
        #expect(await phone.sync.join() == .joined)
        #expect(phone.outbox.lost.map(\.text) == [Self.lostAtLot1])
    }

    private func isJobStillHere(_ phone: Phone) -> Bool {
        let photos = phone.outbox.files.readDrafts().values.first { $0.clientName == "Lot 1" }?.photos ?? []
        return photos.count == 2 && photos.allSatisfy {
            FileManager.default.fileExists(atPath: phone.outbox.files.draftPictureFile(photoID: $0.id).path)
        }
    }

    /// The phone is full as the route goes: its job stays until what names it
    /// is on file, PlowR ended meanwhile or not. Then it goes, said once.
    @Test(arguments: [true, false])
    func nothingGoesBeforeItIsNamedOnFile(_ isEndedMeanwhile: Bool) async throws {
        let phone = try await phoneWithAJobSaved()
        defer { phone.finish() }
        let context = try #require(phone.sync.container?.mainContext)
        phone.isFull = true
        for route in try context.fetch(FetchDescriptor<PlowRoute>()) where route.name == "Monday" { context.delete(route) }
        try context.save()
        try phone.store.validate()
        #expect(phone.outbox.lost.map { $0.stops.map(\.name) } == [["Lot 1"]] && isJobStillHere(phone))
        if isEndedMeanwhile {
            phone.engine.fetches = []
            await phone.relaunch()
            #expect(phone.outbox.lost.map { $0.stops.map(\.name) } == [["Lot 1"]] && isJobStillHere(phone))
        }
        phone.isFull = false
        phone.sync.appBecameActive()
        #expect(!isJobStillHere(phone) && phone.outbox.files.readDrafts().isEmpty)
        #expect(try phone.outbox.files.readLost().map { $0.stops.map(\.name) } == [["Lot 1"]])
        #expect(phone.outbox.lost.first?.text.contains("Lot 1 (2 photos)") == true)
    }

    /// Read while the phone is full: it goes, and isn't said again.
    @Test func readWhileThePhoneIsFullItGoes() async throws {
        let phone = try await phoneWithAJobSaved()
        defer { phone.finish() }
        let run = try #require(phone.store.runID)
        phone.isFull = true
        phone.outbox.forgetDrafts(endingRun: run)
        #expect(isJobStillHere(phone))
        phone.outbox.lostWasSaid(try #require(phone.outbox.lost.first))
        #expect(phone.outbox.files.readDrafts().isEmpty && phone.outbox.lost.isEmpty)
    }

    /// A job entered on the next run isn't one of those that go.
    @Test func theNextRunsJobStaysWhenTheLastOnesGo() async throws {
        let phone = try await phoneWithAJobSaved()
        defer { phone.finish() }
        phone.isFull = true
        phone.outbox.forgetDrafts(endingRun: try #require(phone.store.runID))
        #expect(isJobStillHere(phone))
        phone.isFull = false
        let run = UUID(), stop = UUID().uuidString
        let name = CrewStopReport.recordName(runID: run.uuidString, stopID: stop)
        try phone.outbox.save(CrewJobDraft(customItemNames: ["Raked"], savedAt: phone.harness.now, stopID: stop, clientName: "Pat"), for: name)
        phone.outbox.keepOwedLost()
        #expect(Array(phone.outbox.files.readDrafts().keys) == [name])
        #expect(try phone.outbox.files.readLost().flatMap(\.stops).map(\.name) == ["Lot 1"])
    }

    /// The crew ends on a full phone: nothing goes, and the next try says it.
    @Test func anEndingOnAFullPhoneKeepsTheJobs() async throws {
        let phone = try await phoneWithAJobSaved()
        defer { phone.finish() }
        phone.isFull = true
        phone.engine.look = .notThere
        phone.engine.handler?.handle(.zoneDeleted(Sync.zone))
        await CrewHelperSendTests.until("tried") { phone.sync.container == nil }
        #expect(phone.sync.membership != nil && phone.sync.ending == nil && isJobStillHere(phone))
        phone.isFull = false
        await phone.sync.refresh()
        #expect(phone.sync.membership == nil && !isJobStillHere(phone))
        #expect(phone.harness.files.readEnding()?.lost.map(\.name) == ["Lot 1"])
    }

    /// A phone with one job done, with a service, and nothing else entered.
    private func phoneWithAService() async throws -> Phone {
        let phone = try await phone(jobs: 1)
        let name = try #require(phone.outbox.entries().first { $0.report != nil }).name
        let service = try #require(try phone.sync.container?.mainContext.fetch(FetchDescriptor<ServiceItem>()).first)
        try phone.outbox.edit(report: name, by: CrewHelperSendTests.me) {
            $0.completedServiceIDs = [service.id.uuidString]
            $0.quantities = ["3"]
        }
        return phone
    }

    /// The crew ends on a full phone with a job unsent: what the job is told
    /// by is kept first, PlowR ended meanwhile or not.
    @Test(arguments: [true, false])
    func anEndingOnAFullPhoneKeepsWhatTheJobsAreToldBy(_ isEndedMeanwhile: Bool) async throws {
        let phone = try await phoneWithAService()
        defer { phone.finish() }
        let company = try #require(phone.sync.membership?.companyName)
        phone.isFull = true
        phone.engine.look = .notThere
        phone.engine.handler?.handle(.zoneDeleted(Sync.zone))
        await CrewHelperSendTests.until("tried") { phone.sync.container == nil }
        if isEndedMeanwhile {
            await phone.relaunch()
        }
        #expect(phone.sync.membership != nil && phone.harness.files.hasStore && phone.harness.files.readNames().isEmpty)
        phone.isFull = false
        if !isEndedMeanwhile {
            // Back to the front: at once, whatever iCloud says.
            phone.sync.appBecameActive()
            #expect(phone.harness.files.readNames().count == 1)
        }
        await phone.sync.refresh()
        #expect(phone.sync.membership == nil && !phone.harness.files.hasStore)
        let work = try #require(phone.sync.unsentToAsk)
        #expect(!company.isEmpty && CrewUnsentCopy.title(work) == "1 job didn't reach \(company)" && work.whose == .theirs)
        #expect(phone.sync.summary(of: work).text.contains("Services: Mulch: 3 bags"), "\(phone.sync.summary(of: work).text)")
    }

    /// The same as the Apple Account changes: the old copy stays shut, and
    /// goes once its names are kept.
    @Test(arguments: [true, false])
    func anAccountChangeOnAFullPhoneKeepsWhatTheJobsAreToldBy(_ isEndedMeanwhile: Bool) async throws {
        let phone = try await phoneWithAService()
        defer { phone.finish() }
        phone.isFull = true
        phone.engine.identity = CrewHelperIdentity(memberID: "_you", memberName: "Robin")
        phone.engine.handler?.handle(.switchedAccounts)
        if isEndedMeanwhile { await phone.relaunch() }
        await phone.sync.refresh()
        #expect(phone.sync.container == nil && phone.harness.files.hasStore, "never opened for somebody else")
        phone.sync.received(Sync.invite())
        #expect(await phone.sync.join() == .couldNotStore)
        // Asked already, it can be told in full.
        if let work = phone.sync.unsentToAsk { #expect(phone.sync.summary(of: work).text.contains("Mulch: 3 bags")) }
        phone.isFull = false
        phone.sync.appBecameActive()
        #expect(phone.harness.files.readNames().count == 1)
        await phone.sync.refresh()
        #expect(phone.sync.container != nil && phone.sync.membership?.memberID == "_you")
        let work = try #require(phone.sync.unsentToAsk)
        #expect(work.isOtherAccount && phone.sync.summary(of: work).text.contains("Services: Mulch: 3 bags"))
    }

    /// The Apple Account changes on a full phone, with a job of no run left.
    @Test func anAccountChangeOnAFullPhoneKeepsTheJobs() async throws {
        let phone = try await Phone.readingStops()
        defer { phone.finish() }
        let stop = UUID().uuidString
        try phone.outbox.save(CrewJobDraft(customItemNames: ["Raked"], savedAt: phone.harness.now, stopID: stop, clientName: "Pat"),
                              for: CrewStopReport.recordName(runID: UUID().uuidString, stopID: stop))
        phone.isFull = true
        phone.engine.identity = nil
        phone.engine.handler?.handle(.signedOut)
        #expect(phone.outbox.files.readDrafts().count == 1)
        phone.isFull = false
        phone.sync.appBecameActive()
        #expect(phone.outbox.files.readDrafts().isEmpty)
        #expect(try phone.outbox.files.readLost().map(\.text) == ["The job entered at Pat wasn't done yet, so it won't be sent."])
    }

    /// A store with no crew, on a full phone: a sent job's photo stays until
    /// it is named.
    @Test func anOrphanStoreStaysUntilItsPhotosAreNamed() async throws {
        let phone = try await phone(jobs: 1, photos: 1)
        defer { phone.finish() }
        let report = try #require(phone.outbox.entries().first { $0.report != nil })
        try phone.outbox.confirm(report.record.record, systemFields: Data([1]), as: report.writer)
        phone.outbox.lostWasSaid()
        phone.sync.openRouteStore?.putAway()
        phone.engine.stop()
        try FileManager.default.removeItem(at: phone.harness.files.membershipFile)
        let sync = phone.harness.sync()
        phone.isFull = true
        sync.removeOrphanStore()
        #expect(phone.harness.files.hasStore && sync.outbox.entries().contains { $0.photo != nil })
        #expect(sync.outbox.lost.isEmpty, "it is still here")
        phone.isFull = false
        sync.appBecameActive()
        #expect(!phone.harness.files.hasStore && !sync.outbox.entries().contains { $0.photo != nil || $0.report != nil })
        #expect(try phone.harness.files.readLost().map(\.text) == ["1 photo at Lot 0 wasn't sent, and is no longer on this phone."],
                "\(sync.outbox.lost)")
    }

    // MARK: Whose it is

    /// The business has the job, and not its photo: under another account
    /// the photo is counted and named, and the job never said to be unsent.
    @Test func anotherAccountsPhotoOfASentJobIsNotAJob() async throws {
        let phone = try await phone(jobs: 1, photos: 1)
        defer { phone.finish() }
        let report = try #require(phone.outbox.entries().first { $0.report != nil })
        try phone.outbox.confirm(report.record.record, systemFields: Data([1]), as: report.writer)
        phone.engine.identity = CrewHelperIdentity(memberID: "_you", memberName: "Robin")
        phone.engine.handler?.handle(.switchedAccounts)
        await phone.sync.refresh()
        #expect(phone.sync.membership?.memberID == "_you" && !phone.sync.isWorkWaiting)
        let work = try #require(phone.sync.unsentToAsk)
        #expect(work.jobs == 0 && work.photoCount == 1)
        #expect(CrewUnsentCopy.title(work) == "1 photo added earlier is still on this phone")
        let company = CrewCompany.name(work.companyName)
        #expect(CrewUnsentCopy.text(work) == "1 photo at Lot 0 hasn't been sent, but the job was. To send it, sign in to iCloud with the account that joined "
            + "\(company)'s crew, then open \(company)'s invite link again, or ask for a new one. Or share a summary, or delete it.")
        #expect(CrewUnsentCopy.deleteTitle(work) == "Delete 1 photo?")
        let summary = phone.sync.summary(of: work)
        #expect(summary.text.contains("This job was sent, but not 1 photo") && summary.pictures.count == 1)
        let lines = phone.sync.workAtRisk.deleteLines
        #expect(lines.count == 1 && lines[0].hasPrefix("1 photo at Lot 0 hasn't reached "))
    }

    /// Two people's jobs for one crew, which then ends: each is told apart,
    /// and only the last one's are "you".
    @Test func theFirstPersonsJobsAreNeverTheSecondsToAnswerFor() async throws {
        let phone = try await phone(jobs: 2)
        defer { phone.finish() }
        phone.engine.identity = CrewHelperIdentity(memberID: "_you", memberName: "Robin")
        phone.engine.handler?.handle(.switchedAccounts)
        await phone.sync.refresh()
        let you = CrewWriter(zone: Sync.zone, memberID: "_you", memberName: "Robin")
        try phone.outbox.save(phone.report(member: "_you"), by: you)
        await remove(phone)
        let work = phone.sync.unsent
        try #require(work.map(\.whose) == [.theirs, .another] && work.map(\.jobs) == [1, 2])
        #expect(CrewUnsentCopy.text(work[0]).hasPrefix("You came off the crew before it could be sent."))
        #expect(CrewUnsentCopy.title(work[1]) == "2 jobs recorded earlier are still on this phone")
        #expect(!CrewUnsentCopy.text(work[1]).contains("You"))
        // One's go, and the other's stay, with the names they are told by.
        #expect(phone.sync.workAtRisk.deleteLines.contains("2 jobs recorded earlier on this phone haven't reached "
            + "\(CrewCompany.name(work[1].companyName)). Deleting removes them for good."))
        phone.sync.delete(work[1])
        #expect(phone.sync.unsent == [work[0]] && phone.harness.files.readNames().count == 1)
        // The Apple Account changes with no crew here: who reads it isn't known.
        phone.harness.notices.post(name: .CKAccountChanged, object: nil)
        await CrewHelperSendTests.until("marked") { phone.sync.unsent.map(\.whose) == [.unknown] }
        let text = CrewUnsentCopy.text(try #require(phone.sync.unsent.first))
        #expect(text.hasPrefix("This phone came off the crew before it could be sent."))
    }

    /// A crew that ended cleanly, and then an Apple Account change with no room
    /// to write that down: still nobody's, also in a PlowR opened again. It is
    /// written once there is room.
    @Test func anAccountChangeOnAFullPhoneAfterACrewEndedIsKept() async throws {
        let phone = try await phone(jobs: 1)
        defer { phone.finish() }
        await remove(phone)
        try #require(phone.sync.unsent.map(\.whose) != [.unknown] && !phone.harness.files.areNamesSetAside)
        phone.isFull = true
        phone.harness.notices.post(name: .CKAccountChanged, object: nil)
        await CrewHelperSendTests.until("marked") { phone.sync.unsent.map(\.whose) == [.unknown] }
        await phone.relaunch()
        #expect(phone.sync.unsent.map(\.whose) == [.unknown] && phone.harness.files.areNamesSetAside)
        #expect(CrewUnsentCopy.text(try #require(phone.sync.unsent.first)).hasPrefix("This phone came off the crew"))
        #expect(phone.harness.files.readNames().count == 1, "what the job is told by is still known")
        phone.isFull = false
        phone.sync.appBecameActive()
        #expect(!phone.harness.files.areNamesSetAside && phone.harness.files.readNames().map(\.memberID) == [nil])
        #expect(phone.sync.unsent.map(\.whose) == [.unknown])
    }

    /// Said to whoever is here after an Apple Account change: not "you", and
    /// nothing is said to be sent. A route's end by itself isn't theirs.
    @Test(arguments: [true, false])
    func whatWasLostBeforeAnAccountChangeIsNotSaidToBeTheirs(_ hasWork: Bool) async throws {
        let phone = hasWork ? try await phoneWithAJobSaved() : try await Phone.readingStops()
        defer { phone.finish() }
        if !hasWork { try phone.startRoute().completeShownStop() }
        phone.outbox.forgetDrafts(endingRun: try #require(phone.store.runID))
        let before = try #require(phone.outbox.lost.first)
        #expect(phone.outbox.lost.count == 1 && before.title == "Monday is no longer shared with you")
        #expect(before.text == "Your route has ended. "
            + (hasWork ? "The job you entered at Lot 1 (2 photos) wasn't done yet, so it won't be sent. " : "")
            + "The jobs at stops you finished are saved and will be sent.")
        phone.engine.identity = nil
        phone.engine.handler?.handle(.switchedAccounts)
        #expect(phone.outbox.lost.map(\.title) == (hasWork ? ["Some work won't be sent"] : []))
        #expect(phone.outbox.lost.map(\.text) == (hasWork ? [Self.lostAtLot1] : []))
        #expect(try phone.outbox.files.readLost() == phone.outbox.lost)
    }

    // MARK: The names jobs are told by

    /// They go with the last job that needs them: sent, or deleted.
    @Test(arguments: [true, false])
    func aCrewsNamesGoWithItsLastJob(_ isSent: Bool) async throws {
        let phone = try await phone()
        defer { phone.finish() }
        await remove(phone)
        #expect(phone.harness.files.readNames().count == 1)
        if isSent {
            phone.engine.look = .there
            phone.engine.sends = .saves
            phone.sync.received(Sync.invite())
            #expect(await phone.sync.join() == .joined)
            await phone.sync.refresh()
            await CrewHelperSendTests.until("sent") { !phone.sync.isWorkWaiting }
        } else {
            phone.sync.delete(try #require(phone.sync.unsentToAsk))
        }
        await CrewHelperSendTests.until("gone") { phone.harness.files.readNames().isEmpty }
        #expect(!FileManager.default.fileExists(atPath: phone.harness.files.namesFile.path))
    }

    /// The crew ends mid-route with every job sent: its run's record goes
    /// too, and no names stay for it, on a phone too full to write its last
    /// change either. With a job unsent, both stay.
    @Test(arguments: [(true, false), (true, true), (false, false)])
    func aRunStaysOnlyForAnUnsentJob(_ isAllSent: Bool, _ isFull: Bool) async throws {
        let phone = try await Phone.readingStops()
        defer { phone.finish() }
        try phone.startRoute().completeShownStop()
        phone.outbox.releaseHeld()
        let report = try #require(phone.outbox.entries().first { $0.report != nil })
        let files = phone.harness.files
        if isAllSent { try phone.outbox.confirm(report.record.record, systemFields: Data([1]), as: report.writer) }
        #expect(phone.outbox.entries().contains { $0.run != nil && !$0.isConfirmed })
        // From an earlier time on this crew.
        try files.save([CrewWorkNames(zone: Sync.zone, companyName: "Pat")])
        phone.outbox.dropNames()
        #expect(files.readNames().isEmpty == isAllSent)
        phone.isFull = isFull
        await remove(phone)
        phone.isFull = false
        phone.sync.appBecameActive()
        #expect(files.readNames().isEmpty == isAllSent)
        #expect(phone.outbox.entries().contains { $0.run != nil } == !isAllSent)
        #expect(phone.outbox.entries().contains { $0.report != nil } == !isAllSent)
    }

    // MARK: A phone with its own business

    /// A crew run only saved blocks no business route, and comes back in crew
    /// mode; until its store opens, the business's clears nothing.
    @Test func theBusinessAndASavedCrewRunKeepOutOfEachOthersWay() async throws {
        let phone = try await Phone()
        defer { phone.finish() }
        try phone.startRoute()
        var role = UserRole.business
        var isOpen = true
        let business = ActiveRouteStore(defaults: phone.harness.defaults, surfaces: FakeRouteSurfaces())
        let stores = RouteStores(business: business, crew: { isOpen ? phone.sync.openRouteStore : nil },
                                 crewHasRunToBringBack: { phone.sync.hasRunToBringBack }, role: { role })
        #expect(stores.isAnotherRunning(than: business), "it is running")
        phone.sync.switchWillTurnOff()
        await phone.relaunch()
        #expect(phone.sync.hasRunToBringBack)
        isOpen = false
        #expect(stores.isLive(business) && !stores.isAnotherRunning(than: business))
        role = UserRole.crew
        #expect(!stores.isLive(business))
    }

    @Test func switchingToTheBusinessIsRefusedDuringACrewRoute() {
        #expect(CrewRoleSwitch.toBusiness(crewRouteRunning: true) == .finishRouteFirst)
        #expect(CrewRoleSwitch.refusal(.finishRouteFirst) == CrewSettingsCopy.finishRouteFirst)
        #expect(CrewUnsentCopy.waitingRow(jobs: 3, company: "Pat") == "3 jobs for Pat are waiting to send.")
        #expect(CrewUnsentCopy.waitingRow(jobs: 1, company: "Pat") == "1 job for Pat is waiting to send.")
    }

    // MARK: Siri

    /// Siri's Done: a done job with no services named, or what Record Job,
    /// open there, says.
    @Test(arguments: [true, false])
    func siriRecordsTheStop(_ isRecording: Bool) async throws {
        let phone = try await Phone()
        defer { phone.finish() }
        let store = try phone.startRoute()
        let stop = try #require(store.currentStop)
        if isRecording {
            let job = CrewJobAtStop(at: stop, run: store.runID, catalog: [], outbox: phone.outbox)
            job.form.newItem = "Raked"
            phone.outbox.openJob = job
        }
        phone.surfaces.calls = []
        #expect(CompleteStopAction.siri(in: store, role: UserRole.crew).completed)
        let report = try #require(phone.outbox.entries().compactMap(\.report).first)
        #expect(report.outcome == .done && report.stopID == stop.id.uuidString)
        #expect(report.customItemNames == (isRecording ? ["Raked"] : []) && report.completedServiceIDs.isEmpty)
        #expect(phone.surfaces.calls.contains("update"))
        store.end()
        #expect(phone.surfaces.calls.last == "end")
    }

    /// The phone is full: the stop isn't done, and what was typed stays.
    @Test func siriDropsNothingWhenItCantBeSaved() async throws {
        let phone = try await Phone()
        defer { phone.finish() }
        let store = try phone.startRoute()
        let job = CrewJobAtStop(at: try #require(store.currentStop), run: store.runID, catalog: [], outbox: phone.outbox)
        job.form.newItem = "Raked"
        phone.outbox.openJob = job
        phone.isFull = true
        #expect(!CompleteStopAction.siri(in: store, role: UserRole.crew).completed)
        #expect(phone.outbox.openJob === job && job.form.newItem == "Raked" && store.currentStopID == job.id)
    }

    // MARK: Words

    @Test func noStringOfItMentionsMoneyOrSnow() {
        var strings = [CrewUnsentCopy.share, CrewUnsentCopy.deleteThem, CrewUnsentCopy.later, CrewUnsentCopy.delete,
                       CrewUnsentCopy.trySending, CrewUnsentCopy.leaveAnyway, CrewUnsentCopy.endRouteFirst]
        for count in 1...2 {
            let photos = [CrewLostWork.Stop(id: "a", name: "Pat", photos: count, why: .photos)]
            let unsure = [CrewLostWork.Stop(id: "a", name: "Pat", photos: count, why: .photos, mayBeSent: true)]
            strings += [CrewRunCopy.lostText(unsure) ?? "", CrewRunCopy.notStoredText(["Pat"], byYou: count == 1) ?? "",
                        CrewUnsentCopy.sentWithout(count, change: true)]
            let left = [CrewLeftBehind(changes: count), CrewLeftBehind(photos: unsure), CrewLeftBehind(jobs: count), CrewLeftBehind(photos: photos), CrewLeftBehind(jobs: count, photos: photos)]
            strings += left.flatMap { [CrewUnsentCopy.leaveTitle($0, company: nil), CrewUnsentCopy.leaveText($0)] }
            strings.append(CrewRunCopy.lostText(photos) ?? "")
            for whose in CrewUnsentWork.Whose.allCases {
                for (jobs, some) in [(count, []), (0, photos), (count, photos)] {
                    let work = CrewUnsentWork(zone: Sync.zone, companyName: "", whose: whose, reports: [], jobs: jobs,
                                              changes: Array(repeating: "Lee", count: count), photos: some)
                    strings += [CrewUnsentCopy.title(work), CrewUnsentCopy.text(work), CrewUnsentCopy.deleteTitle(work),
                                CrewUnsentCopy.deleteText(work)]
                }
                strings += CrewWorkAtRisk(jobs: [.init(companyName: "", count: count, whose: whose)],
                                          photos: [.init(companyName: "", stops: photos)]).deleteLines
            }
            strings += [CrewUnsentCopy.waitingRow(jobs: count, photos: count, company: nil), CrewUnsentCopy.sentWithout(count),
                        CrewUnsentCopy.sendingFromBefore(jobs: count, photos: count, company: nil)]
        }
        for string in strings {
            for word in ["plow", "snow", "customer", "$", "price", "invoice", "bill"] {
                #expect(!string.lowercased().contains(word), "\(string)")
            }
        }
    }
}
