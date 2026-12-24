import CloudKit
import Foundation
import SwiftData
import Testing
@testable import PlowR

/// A helper's copy that may not be opened again (its crew is over, or it is
/// another person's), when that is hard to write down or to finish: a full
/// phone, a copy that can't be read, a damaged membership. And what is said
/// meanwhile.
@MainActor
struct CrewClosedCopyTests {
    typealias Phone = CrewHelperSendTests.Phone
    typealias Sync = CrewHelperSyncTests

    /// A phone with one job done, with a service, on a route since ended.
    private func phoneWithAService() async throws -> Phone {
        let phone = try await Phone.readingStops()
        let store = try phone.startRoute()
        store.completeShownStop()
        store.end()
        phone.outbox.releaseHeld()
        let service = try #require(try phone.sync.container?.mainContext.fetch(FetchDescriptor<ServiceItem>()).first)
        try phone.outbox.edit(report: try report(phone).name, by: CrewHelperSendTests.me) {
            $0.completedServiceIDs = [service.id.uuidString]
            $0.quantities = ["3"]
        }
        return phone
    }

    private func report(_ phone: Phone) throws -> CrewOutboxEntry {
        try #require(phone.outbox.entries().first { $0.report != nil })
    }

    private func isTold(_ phone: Phone) -> Bool {
        phone.sync.unsent.first.map { phone.sync.summary(of: $0).text.contains("Services: Mulch: 3 bags") } == true
    }

    private func end(_ phone: Phone) async {
        phone.engine.look = .notThere
        phone.engine.handler?.handle(.zoneDeleted(Sync.zone))
        await CrewHelperSendTests.until("tried") { phone.sync.container == nil }
    }

    // MARK: The mark

    private func files() throws -> CrewHelperFiles {
        let files = CrewHelperFiles(root: FileManager.default.temporaryDirectory.appending(path: "CrewClosedCopyTests-\(UUID().uuidString)", directoryHint: .isDirectory))
        var member = CrewMembership(zone: Sync.zone, joinedAt: Date(timeIntervalSince1970: 5_000))
        member.companyName = "Pat"
        member.memberID = "_me"
        member.firstFetchDone = true
        member.engineState = Data([7])
        try files.save(member)
        return files
    }

    /// The room kept for it is used, once there is none.
    @Test func aMarkIsSavedInTheRoomKeptForIt() throws {
        var files = try files()
        defer { try? FileManager.default.removeItem(at: files.root) }
        try files.keepSpare()
        #expect(try Data(contentsOf: files.spareFile).count == CrewHelperFiles.spareSize)
        let write = files.writeWork, spare = files.spareFile
        files.writeWork = {
            if FileManager.default.fileExists(atPath: spare.path) { throw CocoaError(.fileWriteOutOfSpace) }
            try write($0, $1)
        }
        var member = try #require(files.readMembership().membership)
        member.endingPending = .left
        try files.saveMark(member)
        #expect(files.readMembership() == .member(member) && !files.isMembershipSetAside)
        #expect(!FileManager.default.fileExists(atPath: spare.path))
    }

    /// With no room at all, the file's name says it, whatever it said before.
    @Test func aMarkWithNoRoomIsInTheFilesName() throws {
        var files = try files()
        defer { try? FileManager.default.removeItem(at: files.root) }
        let write = files.writeWork
        files.writeWork = { _, _ in throw CocoaError(.fileWriteOutOfSpace) }
        var member = try #require(files.readMembership().membership)
        for reason in [CrewEnding.Reason.ended, .left, .accountChanged] {
            member.endingPending = reason
            try files.saveMark(member)
            let read = try #require(files.readMembership().membership)
            #expect(read.endingPending == reason && read.companyName == "Pat" && read.hasLeft == (reason == .left))
            #expect(files.isMembershipSetAside && !read.accountChanged)
        }
        member.endingPending = nil
        try files.saveMark(member.signedOut())
        let other = try #require(files.readMembership().membership)
        #expect(other.accountChanged && other.engineState == nil && other.memberID.isEmpty && !other.firstFetchDone)
        // There is room again: written whole, and its other name goes.
        files.writeWork = write
        try files.save(other)
        #expect(files.readMembership() == .member(other) && !files.isMembershipSetAside)
        try files.wipeCopy()
        #expect(files.readMembership() == .none)
    }

    @Test func joiningKeepsRoomForAMark() async throws {
        let harness = try Sync.Harness()
        defer { harness.finish() }
        _ = try await harness.joined()
        #expect(FileManager.default.fileExists(atPath: harness.files.spareFile.path))
        try harness.files.wipeCopy()
        #expect(!FileManager.default.fileExists(atPath: harness.files.spareFile.path))
    }

    /// Only the spare's room is left: the mark is on file, whole.
    @Test(arguments: [true, false])
    func theSparesRoomIsEnoughForEitherMark(_ isEnding: Bool) async throws {
        let phone = try await phoneWithAService()
        defer { phone.finish() }
        let files = phone.harness.files
        // What names the jobs can't be written; the membership can, once the spare has gone.
        phone.isFull = true
        phone.fitsWhenFull = { $0 == files.membershipFile && !FileManager.default.fileExists(atPath: files.spareFile.path) }
        if isEnding {
            await end(phone)
        } else {
            phone.engine.handler?.handle(.switchedAccounts)
        }
        let member = try #require(files.readMembership().membership)
        #expect(!files.isMembershipSetAside && member.endingPending == (isEnding ? .ended : nil) && member.accountChanged == !isEnding)
        #expect(files.hasStore && phone.sync.container == nil)
    }

    // MARK: An ending that waits

    /// A crew that is over is never "already on it": its invite finishes the
    /// ending first, or says that it can't.
    @Test func joiningAgainFinishesTheEndingFirst() async throws {
        let phone = try await phoneWithAService()
        defer { phone.finish() }
        phone.isFull = true
        await end(phone)
        phone.engine.look = .there
        phone.sync.received(Sync.invite(status: .accepted))
        #expect(await phone.sync.join() == .couldNotStore)
        #expect(phone.sync.container == nil && phone.sync.membership?.endingPending == .ended)
        #expect(!phone.sync.knowsWho && !phone.sync.isWorkWaiting && phone.sync.waiting.jobs == 0)
        phone.isFull = false
        #expect(await phone.sync.join() == .joined)
        #expect(phone.sync.activeMembership != nil && phone.sync.ending == nil)
    }

    /// Leave, with the ending still to finish, does that and asks iCloud nothing.
    @Test func leavingAgainOnlyFinishesTheEnding() async throws {
        let phone = try await phoneWithAService()
        defer { phone.finish() }
        phone.isFull = true
        await end(phone)
        #expect(await phone.sync.leave() == .couldNotRemove)
        phone.isFull = false
        #expect(await phone.sync.leave() == .hadEnded)
        #expect(phone.engine.leaves.isEmpty && phone.sync.ending?.reason == .ended)
    }

    /// Deleting the jobs that wait may be what makes the room.
    @Test func deletingTheJobsFinishesTheEnding() async throws {
        let phone = try await phoneWithAService()
        defer { phone.finish() }
        phone.isFull = true
        await end(phone)
        let work = try #require(phone.sync.unsentToAsk)
        phone.isFull = false
        phone.sync.delete(work)
        #expect(phone.sync.membership == nil && !phone.harness.files.hasStore && phone.sync.ending?.reason == .ended)
    }

    @Test func theWordsWhileAnEndingWaits() {
        let ended = CrewEnding(companyName: "Pat", reason: .ended)
        #expect(CrewEndingCopy.pendingTitle(ended) == "You're no longer on Pat's crew")
        #expect(CrewEndingCopy.pendingText(isFull: true)
            == "This phone is out of space, so their routes couldn't be removed yet. Free up space, then open PlowR again.")
        let status = CrewHelperSync.Status.endingPending(ended, isFull: true)
        #expect(CrewRoutesScreen.make(status: status, routeCount: 2, crewActive: true) == .init(main: .endingPending(ended, isFull: true)))
        #expect(CrewSettingsStatus.make(status: status, isChecking: true, crewActive: true) == .endingPending(ended, isFull: true))
        #expect(CrewLeaveResult.make(.couldNotRemove, status: status) == .copyStayed(isFull: true))
        #expect(CrewLeaveResult.make(.couldNotRemove, status: .notAMember) == .copyStayed(isFull: false))
        for isFull in [true, false] {
            for reason in [CrewEnding.Reason.ended, .left, .accountChanged] {
                let title = CrewEndingCopy.pendingTitle(.init(companyName: "Pat", reason: reason))
                #expect(!(title + CrewEndingCopy.pendingText(isFull: isFull)).contains("off this phone"))
            }
        }
        for reason in [CrewEnding.Reason.ended, .left] {
            #expect(CrewEndingCopy.pendingTitle(.init(companyName: "Pat", reason: reason, mayBeAnothers: true))
                == "This phone is no longer on Pat's crew")
        }
        #expect(CrewEndingCopy.pendingTitle(.init(companyName: "Pat", reason: .accountChanged))
            == "The Apple Account on this phone is not on Pat's crew")
        // Only where room is the trouble.
        #expect(!CrewEndingCopy.pendingText(isFull: false).contains("space"))
    }

    /// What was on file as theirs before the phone filled up, and then
    /// another Apple Account: nothing of it is said to be the reader's.
    @Test func whatWasOnFileIsNotTheNextPersonsEither() async throws {
        let phone = try await phoneWithAService()
        defer { phone.finish() }
        let files = phone.harness.files
        phone.outbox.lostWasSaid()
        #expect(phone.outbox.take([.init(id: "x", name: "Lee", why: .notDone)]))
        #expect(phone.outbox.lost.map(\.text) == ["The job you entered at Lee wasn't done yet, so it won't be sent."])
        phone.isFull = true
        phone.fitsWhenFull = { $0 == files.namesFile }
        await end(phone)
        #expect(files.readNames().first?.memberID == "_me" && phone.sync.membership?.endingPending == .ended)
        phone.fitsWhenFull = { _ in false }
        phone.harness.notices.post(name: .CKAccountChanged, object: nil)
        await CrewHelperSendTests.until("marked") { phone.sync.membership?.memberID.isEmpty == true }
        for when in ["at once", "after a relaunch"] {
            if when == "after a relaunch" { await phone.relaunch() }
            #expect(phone.sync.unsent.map(\.whose) == [.unknown], "\(when)")
            #expect(phone.outbox.lost.map(\.text) == ["The job entered at Lee wasn't done yet, so it won't be sent."], "\(when)")
        }
    }

    /// Read by whoever is signed in now: an ending that waits because the
    /// Apple Account changed says that, though who was on the crew is gone.
    @Test func anAccountChangesEndingThatWaitsSaysSo() async throws {
        let phone = try await phoneWithAService()
        defer { phone.finish() }
        phone.engine.identity = nil
        phone.engine.handler?.handle(.switchedAccounts)
        phone.isFull = true
        phone.engine.look = .notThere
        await phone.sync.refresh()
        let member = try #require(phone.sync.membership)
        #expect(member.endingPending == .accountChanged && member.accountChanged && member.memberID.isEmpty)
        guard case .endingPending(let ending, _) = phone.sync.status else { return #expect(Bool(false), "waits") }
        #expect(CrewEndingCopy.pendingTitle(ending) == "The Apple Account on this phone is not on \(member.companyName)'s crew")
        phone.isFull = false
        await phone.relaunch()
        #expect(phone.sync.ending?.reason == .accountChanged && phone.sync.ending?.mayBeAnothers == false)
    }

    // MARK: A copy that can't be read

    /// A service whose name couldn't be read isn't said to be off the list.
    @Test func aServiceThatCouldntBeReadIsNotCalledRemoved() async throws {
        let phone = try await phoneWithAService()
        defer { phone.finish() }
        phone.isFull = true
        await end(phone)
        phone.harness.storeFails = true
        await phone.relaunch()
        let work = try #require(phone.sync.unsentToAsk)
        #expect(phone.sync.summary(of: work).text.contains("Services: A service PlowR couldn't read: 3"))
        // Read again, and not there.
        phone.harness.storeFails = false
        phone.isFull = false
        try phone.outbox.edit(report: try report(phone).name, by: CrewHelperSendTests.me) { $0.completedServiceIDs = ["gone"] }
        phone.sync.appBecameActive()
        #expect(phone.sync.summary(of: try #require(phone.sync.unsentToAsk)).text.contains("Services: A service no longer on the list: 3"))
    }

    /// Its services aren't "none": nothing goes until they are known.
    @Test(arguments: [true, false])
    func aCopyThatWontOpenIsNotOneWithNoServices(_ isEnding: Bool) async throws {
        let phone = try await phoneWithAService()
        defer { phone.finish() }
        phone.isFull = true
        if isEnding { await end(phone) } else { phone.engine.handler?.handle(.switchedAccounts) }
        // PlowR is opened again, then has room, and the copy can't be opened.
        phone.harness.storeFails = true
        await phone.relaunch()
        phone.isFull = false
        phone.sync.appBecameActive()
        await phone.sync.refresh()
        #expect(phone.harness.files.hasStore && phone.harness.files.readNames().allSatisfy { !$0.services.isEmpty })
        if isEnding {
            guard case .endingPending(_, isFull: false) = phone.sync.status else { return #expect(Bool(false), "\(phone.sync.status)") }
        }
        phone.harness.storeFails = false
        phone.sync.appBecameActive()
        await phone.sync.refresh()
        #expect(phone.harness.files.readNames().first?.services.values.map(\.name) == ["Mulch"])
        if isEnding { #expect(phone.sync.membership == nil && isTold(phone)) }
    }

    // MARK: Work open as it closes

    /// A change being made to a job that was sent makes it one to send: with
    /// its services, as the Apple Account goes.
    @Test func workOpenAsTheAccountChangesIsNamedWithItsServices() async throws {
        let phone = try await phoneWithAService()
        defer { phone.finish() }
        let entry = try report(phone)
        try phone.outbox.confirm(entry.record.record, systemFields: Data([1]), as: entry.writer)
        #expect(!phone.sync.isWorkWaiting)
        let sent = try #require(entry.report)
        let open = CrewRecordedJob(id: entry.name, stopID: sent.stopID, clientName: sent.clientName,
                                   form: CrewJobForm(services: [], report: sent, photos: []), isReceived: false)
        open.form.newItem = "Raked"
        phone.outbox.openChange = open
        phone.engine.identity = CrewHelperIdentity(memberID: "_you", memberName: "Robin")
        phone.engine.handler?.handle(.switchedAccounts)
        // Before anything is read again.
        #expect(phone.harness.files.readNames().first?.services.values.map(\.name) == ["Mulch"])
        await phone.sync.refresh()
        let work = try #require(phone.sync.unsentToAsk)
        #expect(work.changes == ["Lot 0"])
        let text = phone.sync.summary(of: work).text
        #expect(text.contains("Services: Mulch") && text.contains("Also: Raked"), "\(text)")
    }

    // MARK: A damaged membership

    /// What the unsent jobs are told by is kept before the copy goes.
    @Test(arguments: [true, false])
    func aDamagedMembershipGoesAfterTheNames(_ isFullAtFirst: Bool) async throws {
        let phone = try await phoneWithAService()
        defer { phone.finish() }
        let files = phone.harness.files
        phone.sync.openRouteStore?.putAway()
        phone.engine.stop()
        try Data("{".utf8).write(to: files.membershipFile)
        let sync = phone.harness.sync()
        phone.isFull = isFullAtFirst
        sync.removeOrphanStore()
        if isFullAtFirst {
            #expect(files.hasStore && files.readNames().isEmpty)
            phone.isFull = false
            sync.appBecameActive()
        }
        #expect(!files.hasStore && files.readMembership() == .none)
        let work = try #require(sync.unsentToAsk)
        #expect(sync.summary(of: work).text.contains("Services: Mulch: 3 bags"), "\(sync.summary(of: work).text)")
    }

    /// A copy that won't open stays, and so do its photos: they aren't said to
    /// be gone until they are.
    @Test func photosStillHereAreNotSaidToBeGone() async throws {
        let phone = try await phoneWithAService()
        defer { phone.finish() }
        let files = phone.harness.files
        phone.outbox.lostWasSaid()
        // Beside the job not sent, one that was, with a photo that wasn't.
        let me = CrewHelperSendTests.me
        let sent = phone.report("lee")
        try phone.outbox.save(sent, by: me)
        try phone.outbox.add(CrewPhoto(photoID: "p", reportID: sent.recordName, isBefore: true, takenAt: phone.harness.now),
                             picture: Data([9]), by: me)
        try phone.outbox.confirm(sent.record, systemFields: Data([1]), as: me)
        phone.sync.openRouteStore?.putAway()
        phone.engine.stop()
        try Data("{".utf8).write(to: files.membershipFile)
        phone.harness.storeFails = true
        let sync = phone.harness.sync()
        sync.removeOrphanStore()
        #expect(files.hasStore && FileManager.default.fileExists(atPath: files.pictureFile(photoID: "p").path))
        #expect(sync.outbox.lost.isEmpty)
        #expect(try files.readLost().isEmpty)
        let work = try #require(sync.unsent.first { $0.jobs == 1 })
        #expect(sync.summary(of: work).text.contains("A service PlowR couldn't read"))
        phone.harness.storeFails = false
        sync.appBecameActive()
        #expect(!files.hasStore && !FileManager.default.fileExists(atPath: files.pictureFile(photoID: "p").path))
        #expect(sync.outbox.lost.map(\.text) == ["1 photo at Pat wasn't sent, and is no longer on this phone."])
    }

    // MARK: A photo that may have gone

    private func work(jobs: Int = 0, photos: [CrewLostWork.Stop] = [], mayBePartlySent: Bool = false) -> CrewUnsentWork {
        CrewUnsentWork(zone: Sync.zone, companyName: "Pat", whose: .theirs, reports: [], jobs: jobs, photos: photos, mayBePartlySent: mayBePartlySent)
    }

    @Test func nothingSaysNeverSentOfAPhotoThatMayHaveGone() {
        let unsure = CrewLostWork.Stop(id: "a", name: "Lee", photos: 1, why: .photos, mayBeSent: true)
        let sure = CrewLostWork.Stop(id: "b", name: "Kim", photos: 1, why: .photos)
        #expect(CrewUnsentCopy.deleteText(work(jobs: 1, photos: [unsure])) == "They may not have been sent. This can't be undone.")
        #expect(CrewUnsentCopy.deleteText(work(photos: [sure, unsure])) == "They may not have been sent. This can't be undone.")
        #expect(CrewUnsentCopy.deleteText(work(photos: [unsure])) == "It may not have been sent. This can't be undone.")
        #expect(CrewUnsentCopy.deleteText(work(jobs: 2, mayBePartlySent: true)) == "They may not have been sent. This can't be undone.")
        #expect(CrewUnsentCopy.deleteText(work(jobs: 1, photos: [sure])) == "They were never sent. This can't be undone.")
        #expect(CrewUnsentCopy.deleteText(work(jobs: 1)) == "It was never sent. This can't be undone.")
        #expect(CrewUnsentCopy.title(work(jobs: 2, photos: [unsure])) == "2 jobs and 1 photo may not have reached Pat")
        #expect(CrewUnsentCopy.title(work(jobs: 2, photos: [sure])) == "2 jobs and 1 photo didn't reach Pat")
        #expect(CrewUnsentCopy.sentWithout(0, unsure: 1) == "This job was sent. 1 photo may not have been.")
        #expect(CrewUnsentCopy.sentWithout(1, unsure: 1, change: true)
            == "This job was sent, but not its last change or 1 photo. 1 photo may not have been.")
    }

    /// Through the outbox: a photo handed to iCloud, with no answer.
    @Test func aPhotoWithNoAnswerIsUnsureInTheSummaryAndTheDelete() async throws {
        let phone = try await Phone.readingStops()
        defer { phone.finish() }
        let store = try phone.startRoute()
        let job = CrewJobAtStop(at: try #require(store.currentStop), run: store.runID, catalog: [], outbox: phone.outbox)
        job.form.addPhotos(1)
        #expect(CrewJobSaving.save(job.form, in: job, store: store, outbox: phone.outbox) == .saved)
        store.completeShownStop()
        store.end()
        phone.outbox.releaseHeld()
        let photo = try #require(phone.outbox.entries().first { $0.photo != nil })
        try phone.outbox.noteHandedOver(true, named: photo.name)
        await end(phone)
        let unsent = try #require(phone.sync.unsentToAsk)
        #expect(unsent.jobs == 1 && unsent.mayBePartlySent)
        #expect(CrewUnsentCopy.deleteText(unsent) == "It may not have been sent. This can't be undone.")

        // The same, of a job that was sent and changed since.
        let entry = try report(phone)
        try phone.outbox.confirm(entry.record.record, systemFields: Data([1]), as: entry.writer)
        try phone.outbox.edit(report: entry.name, by: entry.writer) { $0.notes = "Later" }
        let changed = try #require(phone.sync.unsent.first)
        let text = phone.sync.summary(of: changed).text
        #expect(text.contains("This job was sent, but not its last change. 1 photo may not have been."), "\(text)")
    }

    // MARK: "You haven't left yet"

    /// Joined again, it goes: from what is owed, and off the screen.
    @Test func havingJoinedAgainNothingSaysTheyHaventLeft() async throws {
        let harness = try Sync.Harness()
        defer { harness.finish() }
        let sync = try await harness.joined()
        sync.start()
        await sync.refresh()
        harness.engine.leaveAnswer = .couldNotAsk
        #expect(await sync.leaveAndDelete() == .leaveOwed)
        let notice = try #require(sync.notice)
        var alerts = RootAlerts()
        alerts.show(.notice(notice))
        harness.engine.fetches = [.events(Sync.fullRead())]
        sync.received(Sync.invite(zone: Sync.otherZone))
        #expect(await sync.join() == .joined)
        #expect(sync.notice == notice, "still on that one")
        #expect(await sync.leave() != .left)
        harness.engine.leaveAnswers = [Sync.otherZone: .left]
        #expect(await sync.leave() == .left)
        sync.dismissEnding()
        sync.received(Sync.invite())
        #expect(await sync.join() == .joined)
        #expect(sync.notice == nil)
        let isHidden = alerts.hideStale(.init(sync, isJoining: false))
        #expect(isHidden && alerts.shown == nil)
    }

    // MARK: Jobs already sent

    /// Accepting the invite again, as the same person, forgets none of it.
    @Test func jobsSentAreStillKnownAfterJoiningAgain() async throws {
        let phone = try await phoneWithAService()
        defer { phone.finish() }
        phone.engine.sends = .saves
        _ = await phone.sync.sendNow()
        phone.harness.now += 30 * 86_400
        phone.outbox.tidy(afterRead: true)
        #expect(phone.sync.hasSentJobs && !phone.outbox.entries().contains { $0.report != nil })
        phone.sync.received(Sync.invite())
        #expect(await phone.sync.join() == .joined)
        await phone.sync.refresh()
        #expect(phone.sync.membership?.memberID == "_me" && phone.sync.membership?.asksWhoThisIs == false)
        #expect(phone.sync.hasSentJobs)
        #expect(phone.harness.files.readMembership().membership?.hasSentJobs == true)
    }

    /// Leave Crew & Delete says that they stay, if any were sent, tidied away
    /// since or not.
    @Test func jobsSentAreSaidToStay() async throws {
        let phone = try await phoneWithAService()
        defer { phone.finish() }
        #expect(!phone.sync.hasSentJobs)
        phone.engine.sends = .saves
        _ = await phone.sync.sendNow()
        #expect(phone.sync.hasSentJobs)
        phone.harness.now += 30 * 86_400
        phone.outbox.tidy(afterRead: true)
        #expect(!phone.outbox.entries().contains { $0.report != nil })
        await phone.relaunch()
        #expect(phone.sync.hasSentJobs)
        let line = "Jobs you already sent stay with Pat, with your name on them."
        #expect(CrewSettingsCopy.deleteLines(company: "Pat", businessSignedIn: false, hasSent: true).contains(line))
        #expect(!CrewSettingsCopy.deleteLines(company: "Pat", businessSignedIn: false).contains(line))
        let over = CrewSettingsCopy.deleteLines(company: "Pat", businessSignedIn: false, isOver: true)
        #expect(over == ["This deletes Pat's routes from this phone."])
        // Another person's aren't "you".
        phone.engine.identity = nil
        phone.engine.handler?.handle(.switchedAccounts)
        await phone.sync.refresh()
        #expect(!phone.sync.hasSentJobs)
    }
}
