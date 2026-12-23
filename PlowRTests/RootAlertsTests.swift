import Foundation
import Testing
@testable import PlowR

/// Which of the root's alerts is up, and what OK and the join window do to it.
@MainActor
struct RootAlertsTests {
    typealias Sync = CrewHelperSyncTests

    private func work(_ name: String) -> CrewLostWork {
        CrewLostWork(ended: .leftover, stops: [.init(id: name, name: name, why: .notDone)])
    }

    private func next(_ sync: CrewHelperSync, isJoining: Bool = false) -> RootAlert? {
        RootAlerts.next(refusal: nil, crew: .init(sync, isJoining: isJoining), link: nil)
    }

    /// Off the crew with work lost, and the invite tapped with that message
    /// up: it goes unread, comes back if they don't join, and once they have,
    /// only the work is said, once.
    @Test func joiningOverTheEndingSaysWhatWasLostOnce() async throws {
        let phone = try await CrewUnsentTests().phoneWithAJobSaved()
        defer { phone.finish() }
        let sync = phone.sync
        phone.engine.look = .notThere
        phone.engine.handler?.handle(.zoneDeleted(Sync.zone))
        await CrewHelperSendTests.until("ended") { sync.membership == nil }
        let ending = try #require(sync.ending)
        var alerts = RootAlerts()
        alerts.show(try #require(next(sync)))
        #expect(alerts.shown == .ending(ending))

        // The join window opens over it.
        var isHidden = alerts.hideStale(.init(sync, isJoining: true))
        #expect(isHidden && alerts.shown == nil)
        #expect(sync.ending == ending && phone.harness.files.readEnding() == ending, "nobody read it")
        #expect(next(sync, isJoining: true) == nil)
        // Not Now: still owed.
        #expect(next(sync) == .ending(ending))

        phone.engine.look = .there
        sync.received(Sync.invite())
        #expect(await sync.join() == .joined)
        var read: [String] = []
        while let alert = next(sync), read.count < 5 {
            alerts.show(alert)
            isHidden = alerts.hideStale(.init(sync, isJoining: false))
            #expect(!isHidden)
            let onScreen = alerts.read()
            let shown = try #require(onScreen)
            shown.wasRead(by: sync)
            read.append("\(shown.title) \(shown.message ?? "")")
        }
        #expect(read.filter { $0.contains("Lot 1 (2 photos)") }.count == 1, "\(read)")
        #expect(!read.contains { $0.contains("no longer on") }, "\(read)")
        #expect(alerts.shown == nil && sync.outbox.lost.isEmpty)
    }

    /// OK is about the one on screen: what came since is still owed.
    @Test func aNewerAlertWaitsForTheOneShown() async throws {
        let phone = try await CrewHelperSendTests.Phone()
        defer { phone.finish() }
        let sync = phone.sync
        #expect(phone.outbox.take(work("Pat").stops))
        var alerts = RootAlerts()
        alerts.show(try #require(next(sync)))
        #expect(phone.outbox.take(work("Lee").stops))
        let isHidden = alerts.hideStale(.init(sync, isJoining: false))
        #expect(!isHidden)
        alerts.show(.lost(work("Lee")))
        #expect(alerts.shown == .lost(work("Pat")))
        alerts.read()?.wasRead(by: sync)
        #expect(alerts.shown == nil && next(sync) == .lost(work("Lee")))
    }

    /// Said another way by now (another Apple Account): the old words go.
    @Test func wordsThatNoLongerHoldAreReplaced() async throws {
        let phone = try await CrewHelperSendTests.Phone()
        defer { phone.finish() }
        let sync = phone.sync
        #expect(phone.outbox.take(work("Pat").stops))
        var alerts = RootAlerts()
        alerts.show(try #require(next(sync)))
        phone.outbox.lostMayBeAnothers()
        let isHidden = alerts.hideStale(.init(sync, isJoining: false))
        #expect(isHidden)
        #expect(next(sync)?.message == "The job entered at Pat wasn't done yet, so it won't be sent.")
    }

    /// First first; the join window holds back only what it may make untrue.
    @Test func theOrder() throws {
        let link = RootAlert.link(try #require(URL(string: "https://example.com")), title: "a", message: "b")
        let ending = CrewEnding(companyName: "Pat", reason: .ended)
        let notice = CrewHelperSync.Notice.leaveOwed(companyName: "Pat")
        var crew = RootAlerts.Crew(isJoining: false, ending: ending, notice: notice, lost: [work("Pat")])
        #expect(RootAlerts.next(refusal: .finishRouteFirst, crew: crew, link: link) == .refusal(.finishRouteFirst))
        #expect(RootAlerts.next(refusal: nil, crew: crew, link: link) == .ending(ending))
        crew.isJoining = true
        #expect(RootAlerts.next(refusal: nil, crew: crew, link: link) == .notice(notice))
        crew.notice = nil
        #expect(RootAlerts.next(refusal: nil, crew: crew, link: link) == link)
        crew = .init(isJoining: false, lost: [work("Pat")])
        #expect(RootAlerts.next(refusal: nil, crew: crew, link: link) == .lost(work("Pat")))
        for alert in [RootAlert.refusal(.finishRouteFirst), .notice(.couldNotRemove(companyName: "Pat")), link] {
            var alerts = RootAlerts()
            alerts.show(alert)
            let isHidden = alerts.hideStale(.init(isJoining: true))
            #expect(!isHidden && alerts.shown == alert)
        }
    }
}
