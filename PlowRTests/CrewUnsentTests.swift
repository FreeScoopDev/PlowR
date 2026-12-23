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
        #expect(phone.sync.jobsWaiting == count && phone.sync.unsent.isEmpty)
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
        #expect(phone.sync.jobsWaiting == 0 && phone.sync.ending != nil)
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
            await CrewHelperSendTests.until("sent") { phone.sync.jobsWaiting == 0 }
            #expect(phone.engine.inICloud.values.filter { $0.recordType == "CrewStopReport" }.count == 2)
            #expect(phone.sync.notice == .sendingFromBefore(companyName: phone.sync.membership?.companyName ?? "", jobs: 2))
            #expect(phone.sync.unsent.isEmpty)
        } else {
            _ = await phone.sync.sendNow()
            #expect(phone.engine.inICloud.isEmpty)
            #expect(phone.sync.notice == nil)
            let work = try #require(phone.sync.unsentToAsk)
            #expect(work.isOtherAccount && work.jobs == 2)
            #expect(CrewUnsentCopy.title(work) == "2 jobs were recorded with another Apple Account")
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
        #expect(phone.sync.unsentToAsk?.jobs == 2 && phone.sync.jobsWaiting == 0)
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
        #expect(phone.sync.jobsWaiting == (canGo ? 1 : 0))
        let risk = phone.sync.workAtRisk
        #expect(risk.jobs.isEmpty && risk.deleteLines.count == 1)
        #expect(risk.deleteLines.first?.hasPrefix("1 photo at Lot 0 hasn't reached ") == true)
        if canGo {
            guard case .jobsWaiting(let left) = await phone.sync.leave() else { return #expect(Bool(false), "asked") }
            #expect(left == CrewLeftBehind(photos: risk.photos))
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
        #expect(CrewLeaveResult.make(.jobsWaiting(CrewLeftBehind(jobs: 2))) == .jobsWaiting(CrewLeftBehind(jobs: 2)))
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
        #expect(phone.outbox.files.readLost().isEmpty)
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
        #expect(CrewUnsentCopy.waitingRow(3, company: "Pat") == "3 jobs for Pat are waiting to send.")
        #expect(CrewUnsentCopy.waitingRow(1, company: "Pat") == "1 job for Pat is waiting to send.")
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
            let left = [CrewLeftBehind(jobs: count), CrewLeftBehind(photos: photos), CrewLeftBehind(jobs: count, photos: photos)]
            strings += left.flatMap { [CrewUnsentCopy.leaveTitle($0, company: nil), CrewUnsentCopy.leaveText($0)] }
            strings.append(CrewRunCopy.lostText(photos) ?? "")
            for isOther in [true, false] {
                let work = CrewUnsentWork(zone: Sync.zone, companyName: "", isOtherAccount: isOther,
                                          reports: (0..<count).map(String.init))
                strings += [CrewUnsentCopy.title(work), CrewUnsentCopy.text(work), CrewUnsentCopy.deleteTitle(count),
                            CrewUnsentCopy.deleteText(count)]
                strings += CrewWorkAtRisk(jobs: [.init(companyName: "", count: count, isOtherAccount: isOther)],
                                          photos: photos).deleteLines
            }
            strings += [CrewUnsentCopy.waitingRow(count, company: nil), CrewUnsentCopy.sendingFromBefore(count, company: nil)]
        }
        for string in strings {
            for word in ["plow", "snow", "customer", "$", "price", "invoice", "bill"] {
                #expect(!string.lowercased().contains(word), "\(string)")
            }
        }
    }
}
