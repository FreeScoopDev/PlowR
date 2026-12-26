import CloudKit
import Foundation
import SwiftData
import Testing
@testable import PlowR

/// Where helpers are on the business's routes, as its screens say it; the
/// question before starting a route a helper is running; iCloud full; last runs;
/// and who left. Driven through `CrewSync` and a fake engine.
@MainActor
struct CrewProgressTests {
    private typealias Crew = CrewImporterTests.Crew
    private let route = UUID(), other = UUID()
    /// 2 PM here, so that hours before and after are the same day.
    private let now = Calendar.current.date(bySettingHour: 14, minute: 0, second: 0, of: Date(timeIntervalSince1970: 1_800_000_000)) ?? .now
    private let owner = CrewParticipant(id: "owner", isOwner: true, acceptance: .accepted, name: "Owner")
    private let mike = CrewParticipant(id: "p-mike", acceptance: .accepted, name: "Mike", userRecordID: "_mike")
    private let dana = CrewParticipant(id: "p-dana", acceptance: .accepted, name: "Dana", userRecordID: "_dana")

    private func run(_ person: String = "Mike", on route: UUID? = nil, done: Int = 3, of total: Int = 12, started: Double = 300,
                     heard: Double = 5, ended: Double? = nil, name: String = "Monday Mornings") -> CrewHelperRun {
        let made = CrewRun(runID: UUID().uuidString, routeID: (route ?? self.route).uuidString, routeName: name, memberID: "x", memberName: person,
                           startedAt: now - started * 60, endedAt: ended.map { now - $0 * 60 }, completedCount: done, totalStops: total,
                           updatedAt: now - heard * 60)
        return CrewHelperRun(made, origin: CrewRecordOrigin(createdBy: "_" + person), names: [:])
    }
    private func time(_ minutesAgo: Double) -> String { (now - minutesAgo * 60).formatted(date: .omitted, time: .shortened) }
    private func lines(_ runs: CrewHelperRun...) -> [String] { CrewProgress.lines(for: route, runs, at: now) }

    // MARK: Each thing a row says

    @Test func aRouteSaysWhereItsHelperIs() {
        #expect(lines(run()) == ["Mike · stop 4 of 12"])
        #expect(lines(run(heard: 60)) == ["Mike · stop 4 of 12"])
        #expect(lines(run(heard: 61)) == ["Mike · stop 4 of 12 · as of \(time(61))"])
        #expect(lines(run(started: 800, heard: 719)) == ["Mike · stop 4 of 12 · as of \(time(719))"])
        #expect(lines(run(started: 800, heard: 720)).isEmpty)
        #expect(lines(run(done: 12)) == ["Mike · all 12 stops done"])
        #expect(lines(run(done: 12, heard: 200)) == ["Mike · all 12 stops done"])
        #expect(lines(run(done: 1, of: 1)) == ["Mike · 1 stop done"])
        #expect(lines(run(done: 11, ended: 20)) == ["Mike · 11 of 12 done · ended \(time(20))"])
        #expect(lines(run(done: 11, started: 2_000, heard: 1_500, ended: 1_500)).isEmpty, "ended yesterday")
        #expect(lines(run(), run("Pat", started: 200)) == ["Mike and Pat are running this route"])
        #expect(lines(run(), run("Pat", started: 200), run("Lee", started: 100)) == ["Mike, Pat, and Lee are running this route"])
        #expect(lines(run(on: other)).isEmpty)
        #expect(lines().isEmpty)
        #expect(lines(run("")) == ["A helper · stop 4 of 12"])
        #expect(lines(run(of: 0)) == ["Mike · stop 4"])
    }

    /// A person's own earlier run says nothing once there is a later one, unless
    /// the earlier is still going: started and ended on their other device, the
    /// later one doesn't end it.
    @Test func onlyEachPersonsLatestRunCounts() {
        #expect(lines(run(done: 2, started: 400, heard: 390), run(done: 5, started: 60, ended: 10)) == ["Mike · stop 3 of 12 · as of \(time(390))"])
        let going = CrewProgress.running(route, [run(done: 2, started: 300, heard: 5), run(done: 5, started: 60, ended: 59)], at: now)
        #expect(going.map(\.done) == [2])
        #expect(lines(run(done: 2, started: 400, ended: 390), run(done: 5, started: 60)) == ["Mike · stop 6 of 12"])
        #expect(lines(run(done: 9, ended: 30), run("Pat", started: 100)) == ["Pat · stop 4 of 12"])
    }

    /// A phone whose clock is ahead doesn't stay current for good.
    @Test func nothingHappenedAfterICloudHadIt() {
        let ahead = CrewRun(runID: "r", routeID: route.uuidString, memberID: "x", memberName: "Mike", startedAt: now, completedCount: 1,
                            totalStops: 4, updatedAt: now + 86_400)
        let run = CrewHelperRun(ahead, origin: CrewRecordOrigin(createdBy: "_mike", savedAt: now - 7_200), names: ["_mike": "Michael"])
        #expect(lines(run) == ["Michael · stop 2 of 4 · as of \(time(120))"])
    }

    @Test func theQuestionSaysWhoAndWhere() {
        let one = run(started: 530)
        #expect(CrewProgress.title([one]) == "Mike is running this route")
        #expect(CrewProgress.startMessage([one], at: now) == "They started at \(time(530)) and are on stop 4 of 12. If you both record the same stop, PlowR keeps both jobs and asks which to bill.")
        #expect(CrewProgress.startMessage([run(done: 12, started: 530)], at: now).hasPrefix("They started at \(time(530)) and have finished all 12 stops. If you both"))
        #expect(CrewProgress.startMessage([run(done: 1, of: 1, started: 530)], at: now).hasPrefix("They started at \(time(530)) and have finished the 1 stop. "))
        #expect(CrewProgress.startMessage([one, run("Pat", done: 0, started: 30)], at: now) == "Mike started at \(time(530)) and is on stop 4 of 12. Pat started at \(time(30)) and is on stop 1 of 12. If two of you record the same stop, PlowR keeps both jobs and asks which to bill.")
    }

    /// Over an hour old, a position is said as it was, as on the route's row.
    @Test func theQuestionSaysWhenAnOldPositionIsFrom() {
        let old = run(started: 530, heard: 180)
        #expect(CrewProgress.startMessage([old], at: now) == "They started at \(time(530)) and were on stop 4 of 12 as of \(time(180)). If you both record the same stop, PlowR keeps both jobs and asks which to bill.")
        #expect(CrewProgress.startMessage([old, run("Pat", done: 0, started: 30)], at: now) == "Mike started at \(time(530)) and was on stop 4 of 12 as of \(time(180)). Pat started at \(time(30)) and is on stop 1 of 12. If two of you record the same stop, PlowR keeps both jobs and asks which to bill.")
        #expect(CrewProgress.startMessage([run(started: 530, heard: 60)], at: now).contains("are on stop 4 of 12. "))
        #expect(CrewProgress.startMessage([run(done: 12, started: 530, heard: 180)], at: now).contains("and have finished all 12 stops. "))
    }

    /// Asked at 2 PM of runs from before midnight, whose times carry a date.
    @Test func theQuestionAcrossMidnight() {
        // The day with no year: nothing unheard from for twelve hours is said.
        func dated(_ minutesAgo: Double) -> String {
            let date = now - minutesAgo * 60
            return "\(date.formatted(.dateTime.month(.abbreviated).day())) at \(date.formatted(date: .omitted, time: .shortened))"
        }
        #expect(!dated(860).contains(now.formatted(.dateTime.year())))
        let late = run(started: 860), old = run("Pat", started: 900, heard: 100)
        #expect(CrewProgress.startMessage([late], at: now).hasPrefix("They started \(dated(860)) and are on stop 4 of 12. "))
        #expect(CrewProgress.startMessage([old, late], at: now).hasPrefix("Pat started \(dated(900)) and was on stop 4 of 12 as of \(time(100)). Mike started \(dated(860)) and is on stop 4 of 12. "))
        // Heard before midnight too.
        let night = now - 13 * 3_600
        #expect(CrewProgress.startMessage([run(started: 860, heard: 850)], at: night).hasPrefix("They started \(dated(860)) and were on stop 4 of 12 as of \(dated(850)). "))
        #expect(CrewProgress.lines(for: route, [run(started: 860, heard: 850)], at: night) == ["Mike · stop 4 of 12 · as of \(dated(850))"])
    }

    /// Those with no name known are counted, not each called a helper.
    @Test func thoseWithNoNameAreCounted() {
        let mike = run(), pat = run("Pat"), one = run(""), two = run("")
        #expect(CrewProgress.title([one]) == "A helper is running this route")
        #expect(CrewProgress.title([one, two]) == "2 helpers are running this route")
        #expect(CrewProgress.title([one, mike]) == "Mike and a helper are running this route")
        #expect(CrewProgress.title([one, mike, two, pat]) == "Mike, Pat, and 2 helpers are running this route")
        #expect(CrewProgress.title([mike, pat]) == "Mike and Pat are running this route")
        // Nor are two of them told of as if they were one.
        let both = CrewProgress.startMessage([one, mike, two], at: now)
        #expect(both.components(separatedBy: "A helper started ").count == 2, "\(both)")
        #expect(both.components(separatedBy: "Another helper started ").count == 2, "\(both)")
    }

    @Test func aHelpersLineSaysTheirRunOrTheirLast() {
        func line(_ runs: [CrewHelperRun], kept: CrewLastRun? = nil, job: CrewLastRun? = nil) -> String {
            CrewProgress.helperLine("_Mike", runs, kept: kept, job: job, at: now)
        }
        func day(_ days: Double) -> String { (now - days * 86_400).formatted(.dateTime.month(.abbreviated).day()) }
        func last(_ name: String, _ days: Double) -> CrewLastRun { CrewLastRun(routeName: name, startedAt: now - days * 86_400) }
        #expect(line([run()]) == "Running Monday Mornings · stop 4 of 12")
        #expect(line([run(heard: 120)]) == "Running Monday Mornings · stop 4 of 12 · as of \(time(120))")
        #expect(line([run(started: 200, ended: 100)]) == "Last run: Monday Mornings, \(day(0))")
        #expect(line([run(started: 2 * 1_440, heard: 2 * 1_440)], kept: last("Old", 9)) == "Last run: Monday Mornings, \(day(2))")
        #expect(line([], kept: last("Hillside", 9)) == "Last run: Hillside, \(day(9))")
        #expect(line([], kept: last("Hillside", 9), job: last("North End", 3)) == "Last run: North End, \(day(3))")
        #expect(line([], kept: last("Hillside", 3), job: last("Renamed", 3)) == "Last run: Hillside, \(day(3))")
        #expect(line([], job: last("", 3)) == "Last run: \(day(3))")
        #expect(line([run("Pat")]) == "No runs yet")
        // Two phones: the run still going, not the later one that has ended.
        let going = run(done: 2, started: 300, heard: 5), over = run(done: 5, started: 60, ended: 50)
        #expect(line([over, going]) == "Running Monday Mornings · stop 3 of 12")
    }

    // MARK: Through crew sync

    /// A business sharing with Mike and Dana, at `now`.
    private func crew(_ people: [CrewParticipant]? = nil) async throws -> Crew {
        let crew = try await Crew()
        crew.harness.now = now
        crew.sync.hearShare(people ?? [owner, mike, dana])
        return crew
    }
    private func theRun(_ crew: Crew, done: Int = 3, started: Double = 300, heard: Double = 5, ended: Double? = nil, id: String = "live",
                        by name: String = "Mike") -> CrewRun {
        CrewRun(runID: id, routeID: crew.route?.id.uuidString ?? "", routeName: "Monday", memberID: "x", memberName: name,
                startedAt: now - started * 60, endedAt: ended.map { now - $0 * 60 }, completedCount: done, totalStops: 12, updatedAt: now - heard * 60)
    }
    private func bring(_ run: CrewRun, to crew: Crew, by person: String = "_mike") {
        let record = CrewCloudRecordTests.Saved.make(run.record, by: person, changedBy: person, at: run.updatedAt)
        crew.sync.handle(.fetched(records: [record], deletions: []))
    }
    private func said(_ crew: Crew) throws -> [String] {
        CrewProgress.lines(for: try #require(crew.route).id, crew.sync.helperRuns, at: now)
    }
    private func snapshot(_ route: PlowRoute) -> [String] {
        [route.name, "\(route.sharedWithCrew)"] + route.sortedStops.map {
            "\($0.id) \($0.order) \($0.actualMinutes) \($0.completedServiceIDs) \($0.completedNotes) \($0.cantServiceReason)"
        }
    }

    /// Shown, and nothing written.
    @Test func aHelpersProgressChangesNothingOfTheRoute() async throws {
        let crew = try await crew()
        defer { crew.finish() }
        let route = try #require(crew.route), before = snapshot(route), saves = crew.harness.engine?.allSaves.count
        bring(theRun(crew), to: crew)
        await crew.sync.publishNow()
        #expect(try said(crew) == ["Mike · stop 4 of 12"])
        bring(theRun(crew, done: 12, heard: 1, ended: 1), to: crew)
        await crew.sync.publishNow()
        #expect(try said(crew) == ["Mike · 12 of 12 done · ended \(time(1))"])
        #expect(!crew.harness.context.hasChanges)
        #expect(snapshot(try #require(try crew.fresh().fetch(FetchDescriptor<PlowRoute>()).first)) == before)
        #expect(crew.harness.engine?.allSaves.count == saves)
        #expect(try crew.jobs().isEmpty)
    }

    @Test func onlyThoseOnTheCrewAreSaid() async throws {
        let crew = try await crew([owner, dana])
        defer { crew.finish() }
        bring(theRun(crew), to: crew)
        #expect(try said(crew).isEmpty)
        bring(theRun(crew, id: "own"), to: crew, by: CKCurrentUserDefaultName)
        #expect(try said(crew).isEmpty)
        crew.sync.hearShare([owner, mike, dana])
        #expect(try said(crew) == ["Mike · stop 4 of 12"])
        crew.harness.defaults.set(false, forKey: CrewSync.switchKey)
        #expect(crew.sync.helperRuns.isEmpty)
    }

    /// With anyone on the crew whose ID iCloud hasn't said, every run counts, also
    /// that of someone who seems to be another: names change and can be missing.
    @Test func withSomeoneWhoseIDIsUnknownAnyRunCounts() throws {
        var state = CrewSyncState()
        state.names = ["_mike": "Mike", "_dana": "Dana"]
        let noID = CrewParticipant(id: "p-sam", acceptance: .accepted, name: "Sam")
        state.hearShare([owner, mike, dana, noID]) { _ in false }
        state.hearShare([owner, dana, noID]) { _ in false }
        #expect(state.left.map(\.name) == ["Mike"])
        #expect(state.isOnCrew("_mike") && state.isOnCrew("_dana") && state.isOnCrew("_unknown") && state.isOnCrew(""))
        state.hearShare([owner, dana]) { _ in false }
        #expect(state.isOnCrew("_dana") && !state.isOnCrew("_mike") && !state.isOnCrew("_unknown"))
    }

    /// A later list may say less of the same person than an earlier one did.
    @Test func anIDOnceKnownIsKept() async throws {
        var state = CrewSyncState()
        state.names = ["_mike": "Mike"]
        state.hearShare([owner, mike, dana]) { _ in false }
        state.hearShare([owner, CrewParticipant(id: "p-mike", acceptance: .accepted, email: "a@example.com"), dana]) { _ in false }
        #expect(state.joined?.map(\.userRecordID) == ["_mike", "_dana"])
        #expect(state.joined?.first?.name == "Mike" && state.left.isEmpty)
        #expect(state.isOnCrew("_mike") && !state.isOnCrew("_unknown"))

        // It is for names: another person's run is asked about all the same.
        let crew = try await crew()
        defer { crew.finish() }
        crew.sync.hearShare([owner, CrewParticipant(id: "p-mike", acceptance: .accepted, email: "a@example.com"), dana])
        #expect(crew.harness.saved().joined?.map(\.userRecordID) == ["_mike", "_dana"])
        bring(theRun(crew, by: ""), to: crew, by: "_unknown")
        #expect(try said(crew).isEmpty)
        let store = makeStore(crew)
        let question = RouteStart.begin(try #require(crew.route), skipping: [], in: store, crew: crew.sync)
        #expect(question?.title == "A helper is running this route")
        #expect(!store.isActive)
    }

    /// Every row of every business is on the Routes list: one with no crew lines
    /// waits for nothing.
    @Test func onlyARowWithCrewLinesLooksAgain() throws {
        let views = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appending(path: "PlowR/Views/Routes")
        let list = try String(contentsOf: views.appending(path: "RouteListView.swift"), encoding: .utf8)
        #expect(list.matches(of: /if !crewLines\.isEmpty \{\s*CrewProgressLines\(/).count == 1)
        #expect(list.matches(of: /CrewProgressLines\(/).count == 1)
        #expect(list.matches(of: /onReceive|Timer|TimelineView|Task\.sleep/).isEmpty)
    }

    // MARK: Starting the route

    private func makeStore(_ crew: Crew) -> ActiveRouteStore {
        let store = ActiveRouteStore(defaults: crew.harness.defaults, surfaces: FakeRouteSurfaces())
        store.configure(context: crew.harness.context)
        return store
    }

    @Test func startingARouteAHelperIsRunningAsksFirst() async throws {
        let crew = try await crew()
        defer { crew.finish() }
        let store = makeStore(crew), route = try #require(crew.route), skipped = try #require(route.sortedStops.first?.id)
        route.sortedStops.last?.actualMinutes = 7
        try crew.harness.context.save()
        bring(theRun(crew), to: crew)
        var started = 0
        let question = try #require(RouteStart.begin(route, skipping: [skipped], in: store, crew: crew.sync) { started += 1 })
        #expect(question.title == "Mike is running this route")
        #expect(question.message.contains("are on stop 4 of 12"))
        #expect(!store.isActive && !store.hasRun && started == 0)
        #expect(route.sortedStops.last?.actualMinutes == 7, "the ask cleared the last run")
        question.startAnyway()
        #expect(store.isActive && started == 1)
        #expect(!store.sortedStops.contains { $0.id == skipped })
        store.end()
    }

    enum SaidLess: CaseIterable { case sameParticipant, backUnderAnother }

    /// Mike's run goes on while the list no longer says the ID it is known by.
    @Test(arguments: SaidLess.allCases) func startingAsksWhenTheListSaysLess(_ how: SaidLess) async throws {
        let crew = try await crew()
        defer { crew.finish() }
        let store = makeStore(crew)
        bring(theRun(crew), to: crew)
        if how == .backUnderAnother {
            crew.sync.hearShare([owner, dana])
            #expect(crew.sync.helpersWhoLeft.map(\.name) == ["Mike"])
        }
        let id = how == .sameParticipant ? "p-mike" : "p-new"
        crew.sync.hearShare([owner, dana, CrewParticipant(id: id, acceptance: .accepted, email: "a@example.com")])
        #expect(try said(crew) == ["Mike · stop 4 of 12"])
        let question = RouteStart.begin(try #require(crew.route), skipping: [], in: store, crew: crew.sync)
        #expect(question?.title == "Mike is running this route")
        #expect(!store.isActive)
    }

    enum NotOnTheList: CaseIterable { case listDropped, firstInvite, idCarried, gone }

    /// Who this phone has on the crew can be out of date or wrong: a run by
    /// someone not on it says nothing on the row, and is asked about.
    @Test(arguments: NotOnTheList.allCases) func startingAsksWhoeverRunsIt(_ why: NotOnTheList) async throws {
        let crew = try await crew([owner])
        defer { crew.finish() }
        var person = "_mike"
        switch why {
        case .listDropped:
            // Mike joined, and the list that says so was asked for before the sheet closed.
            let shares = FakeCrewShareStore()
            shares.participants = [owner, mike]
            shares.beforeAnswer = { [weak sync = crew.sync] in
                sync?.shareSheet = .up
                sync?.shareSheet = .closed
            }
            await CrewModel(sync: crew.sync, makeStore: { shares }).refreshMembers()
            #expect(shares.fetches == 1)
        case .firstInvite:
            crew.sync.hearShare([owner, CrewParticipant(id: "p-mike", acceptance: .pending)])
        case .idCarried:
            crew.sync.hearShare([owner, mike])
            crew.sync.hearShare([owner, CrewParticipant(id: "p-mike", acceptance: .accepted, email: "a@example.com")])
            person = "_sam"
        case .gone:
            crew.sync.hearShare([owner, mike, dana])
            crew.sync.hearShare([owner, dana])
        }
        #expect(crew.sync.hasHelpers == [.idCarried, .gone].contains(why))
        bring(theRun(crew), to: crew, by: person)
        #expect(try said(crew).isEmpty)
        let store = makeStore(crew)
        let question = RouteStart.begin(try #require(crew.route), skipping: [], in: store, crew: crew.sync)
        #expect(question?.title == "Mike is running this route")
        #expect(!store.isActive)
    }

    enum Quiet: CaseIterable { case nobody, ended, leftRunning, own, otherRoute, crewOff, noZone }

    @Test(arguments: Quiet.allCases) func itStartsAtOnceWithNobodyOnIt(_ why: Quiet) async throws {
        let crew = try await crew()
        defer { crew.finish() }
        let store = makeStore(crew)
        var run = theRun(crew)
        if why == .ended { run = theRun(crew, ended: 5) }
        if why == .leftRunning { run = theRun(crew, started: 900, heard: 800) }
        if why == .otherRoute { run.routeID = UUID().uuidString }
        if why != .nobody { bring(run, to: crew, by: why == .own ? CKCurrentUserDefaultName : "_mike") }
        if why == .noZone { crew.sync.handle(.zoneDeleted(zoneName: CrewSync.zoneName)) }
        if why == .crewOff { crew.harness.defaults.set(false, forKey: CrewSync.switchKey) }
        var started = 0
        let question = RouteStart.begin(try #require(crew.route), skipping: [], in: store, crew: crew.sync) { started += 1 }
        #expect(question == nil)
        #expect(store.isActive && started == 1)
        store.end()
    }

    @Test func aRouteDeletedMeanwhileIsNotStarted() async throws {
        let crew = try await crew()
        defer { crew.finish() }
        let store = makeStore(crew), route = try #require(crew.route)
        bring(theRun(crew), to: crew)
        let question = try #require(RouteStart.begin(route, skipping: [], in: store, crew: crew.sync))
        crew.harness.context.delete(route)
        try crew.harness.context.save()
        question.startAnyway()
        #expect(!store.isActive)
    }

    /// No screen, intent, or link starts a route by itself: only `RouteStart`,
    /// crew mode's own (which asks its own question), and Debug launches.
    @Test func everyWayInGoesThroughTheQuestion() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        var starts: [String: Int] = [:]
        var asked: [String: Int] = [:], shown: [String: Int] = [:]
        for folder in ["PlowR", "PlowRWidgets"] {
            let files = try #require(FileManager.default.enumerator(at: root.appending(path: folder), includingPropertiesForKeys: nil))
            for case let file as URL in files where file.pathExtension == "swift" && !file.path.contains("/Debug/") {
                let code = try String(contentsOf: file, encoding: .utf8)
                let name = file.lastPathComponent
                // Every `start` given something with no label, as the store's is
                // given its route, whatever either is called; and the store's
                // handed on without a call.
                let direct = code.matches(of: /\.start\(\s*(?![A-Za-z_]+\s*:|\))|[rR]oute(?:Store)?(?:\.shared)?\.start\b(?!\()/).count
                if direct > 0 { starts[name] = direct }
                let begins = code.matches(of: /RouteStart\.begin\(/).count, shows = code.matches(of: /\.asksBeforeRouteStart\(/).count
                if begins > 0 { asked[name] = begins }
                if shows > 0 { shown[name] = shows }
            }
        }
        // The last two start no route: the erase, and the Live Activity.
        #expect(starts == ["RouteStart.swift": 1, "CrewStartModel.swift": 1, "DeleteDataView.swift": 1, "ActiveRouteStore.swift": 1])
        #expect(asked == ["RouteDetailView.swift": 1, "ScheduleView.swift": 1])
        #expect(shown == asked)
    }

    // MARK: iCloud full

    private func status(_ crew: Crew, account: CKAccountStatus = .available) async -> (ICloudStatus, SyncHealth) {
        let health = SyncHealth(defaults: crew.harness.defaults), now = now
        let status = ICloudStatus(check: { account }, databaseOpened: { true }, health: health, defaults: crew.harness.defaults,
                                  notifications: NotificationCenter(), now: { now })
        await status.refresh()
        return (status, health)
    }
    private func upload(_ health: SyncHealth, _ code: CKError.Code?) {
        health.record(SyncEvent(kind: .exporting, started: now - 60, ended: now - 30, succeeded: code == nil,
                                error: code.map { SyncError(domain: CKError.errorDomain, code: $0.rawValue) }))
    }
    private func message(_ card: ICloudStatus.HomeCard?) -> String? {
        if case .blocked(let warning) = card { warning.message } else { nil }
    }

    @Test func fullICloudSaysItOnlyWithHelpers() async throws {
        let crew = try await crew()
        defer { crew.finish() }
        let (status, health) = await status(crew)
        let sentence = "Your helpers' work can't reach you until there is space. It's safe on their phones."
        #expect(status.homeCard(hasHelpers: true, crewIsFull: false) == nil)
        #expect(status.homeCard(hasHelpers: false, crewIsFull: true) == nil)
        #expect(message(status.homeCard(hasHelpers: true, crewIsFull: true))?.hasPrefix(sentence) == true)

        upload(health, .quotaExceeded)
        let plain = try #require(message(status.homeCard))
        #expect(message(status.homeCard(hasHelpers: false, crewIsFull: true)) == plain)
        #expect(message(status.homeCard(hasHelpers: true, crewIsFull: false)) == "\(plain) \(sentence)")
        // Uploads fail for another reason: that is what Home says.
        upload(health, .permissionFailure)
        let other = try #require(message(status.homeCard))
        #expect(other != plain)
        #expect(message(status.homeCard(hasHelpers: true, crewIsFull: false)) == other)
        #expect(message(status.homeCard(hasHelpers: true, crewIsFull: true)) == other)
        upload(health, nil)
        #expect(status.homeCard(hasHelpers: true, crewIsFull: false) == nil)

        let (signedOut, _) = await self.status(crew, account: .noAccount)
        #expect(signedOut.homeCard(hasHelpers: true, crewIsFull: true) == signedOut.homeCard)
    }

    @Test func crewSyncsFullICloudGoesWhenSpaceIsBack() async throws {
        let crew = try await crew()
        defer { crew.finish() }
        #expect(crew.sync.hasHelpers && !crew.sync.isICloudFull)
        func refuse() {
            crew.sync.handle(.sent(saved: [], failed: [CrewFailedSave(name: "business", problem: .quotaExceeded)], deleted: [], failedDeletes: [:]))
        }
        refuse()
        #expect(crew.sync.isICloudFull)
        crew.sync.handle(.willSend)
        #expect(crew.sync.isICloudFull, "not while the next try is under way")
        // An upload from before says nothing; a later one that worked does.
        crew.harness.uploadBegan = now - 60
        #expect(crew.sync.isICloudFull)
        crew.harness.uploadBegan = now + 60
        #expect(!crew.sync.isICloudFull)
        crew.harness.uploadBegan = nil
        refuse()
        await crew.sync.publishNow()
        let saved = try #require(crew.sync.record(named: "business"))
        crew.sync.handle(.sent(saved: [saved], failed: [], deleted: [], failedDeletes: [:]))
        #expect(!crew.sync.isICloudFull)
        crew.sync.hearShare([owner, CrewParticipant(id: "x", acceptance: .pending, email: "a@example.com")])
        #expect(!crew.sync.hasHelpers, "someone invited has no work")
    }

    // MARK: Last runs

    @Test func aLastRunOutlivesItsRecordInICloud() async throws {
        let crew = try await crew()
        defer { crew.finish() }
        func line() -> String {
            CrewProgress.helperLine("_mike", crew.sync.helperRuns, kept: crew.sync.keptLastRun(of: "_mike"), job: nil, at: crew.sync.now)
        }
        #expect(line() == "No runs yet")
        let run = theRun(crew, started: 60, heard: 10, ended: 10)
        bring(run, to: crew)
        let expected = "Last run: Monday, \((now - 3_600).formatted(.dateTime.month(.abbreviated).day()))"
        #expect(line() == expected)

        // The cleanup deletes it a week later.
        crew.harness.now = now + 8 * 86_400
        crew.harness.engine?.answer = CrewRecordsAgain(records: [CrewCloudRecordTests.Saved.make(run.record, by: "_mike", changedBy: "_mike", at: run.updatedAt)])
        crew.sync.handle(.willFetch)
        crew.sync.handle(.didFetch)
        await crew.sync.publishNow()
        await crew.sync.cleaningUp?.value
        #expect(crew.harness.engine?.allDeletes == [run.recordName])
        crew.sync.handle(.sent(saved: [], failed: [], deleted: [run.recordName], failedDeletes: [:]))
        #expect(crew.sync.received.isEmpty)
        #expect(line() == expected)
        await crew.relaunch()
        #expect(line() == expected)

        // An older run that goes later doesn't take its place.
        let older = theRun(crew, started: 5_000, heard: 4_900, ended: 4_900, id: "older")
        bring(older, to: crew)
        crew.sync.handle(.fetched(records: [], deletions: [CrewDeletedRecord(zoneName: CrewSync.zoneName, name: older.recordName, type: CrewRecordType.run.rawValue)]))
        #expect(line() == expected)
    }

    @Test func aRunThisPhoneNeverHadIsKnownByItsJobs() async throws {
        let crew = try await crew()
        defer { crew.finish() }
        for (name, days) in [("Old", 9.0), ("North End", 3)] {
            let job = ServiceRecord(operatorID: "op", sourceKey: "stop:\(name)", source: .route)
            (job.performedByID, job.routeName, job.performedAt) = ("_mike", name, now - days * 86_400)
            crew.harness.context.insert(job)
        }
        try crew.harness.context.save()
        let found = CrewLastRun.fromJobs(of: ["_mike", "_dana", ""], operatorID: "op", at: now, in: crew.harness.context)
        #expect(found.keys.sorted() == ["_mike"])
        #expect(found["_mike"]?.routeName == "North End")
        #expect(CrewLastRun.fromJobs(of: ["_mike"], operatorID: "another", at: now, in: crew.harness.context).isEmpty)
    }

    enum WrongTime: CaseIterable { case jobAhead, runAhead, clockAsked }

    @Test(arguments: WrongTime.allCases) func aJobWhoseTimeCantBeRightIsNoLastRun(_ why: WrongTime) async throws {
        let crew = try await crew()
        defer { crew.finish() }
        func add(_ name: String, days: Double) -> ServiceRecord {
            let job = ServiceRecord(operatorID: "op", sourceKey: "stop:\(UUID().uuidString)", source: .route)
            (job.performedByID, job.routeName, job.performedAt) = ("_mike", name, now - days * 86_400)
            crew.harness.context.insert(job)
            return job
        }
        _ = add("North End", days: 3)
        // More than are read at once.
        let wrong = (0..<60).map { _ in add("Wrong", days: why == .jobAhead ? -30 : 1) }
        for job in wrong {
            if why == .runAhead { job.runDay = now + 86_400 }
            if why == .clockAsked { job.addReviews([CrewReview.clock.rawValue]) }
        }
        try crew.harness.context.save()
        func found() -> String? { CrewLastRun.fromJobs(of: ["_mike"], operatorID: "op", at: now, in: crew.harness.context)["_mike"]?.routeName }
        #expect(found() == "North End")
        // The owner said the time is right.
        wrong[0].dismiss(.clock)
        #expect(found() == (why == .clockAsked ? "Wrong" : "North End"))
    }

    // MARK: Who left

    @Test func aHelperWhoLeftIsNamedOnce() async throws {
        let crew = try await crew()
        defer { crew.finish() }
        #expect(crew.sync.helpersWhoLeft.isEmpty)
        crew.sync.hearShare([owner, mike])
        let left = try #require(crew.sync.helpersWhoLeft.first)
        #expect(crew.sync.helpersWhoLeft.count == 1)
        #expect(left.leftNotice == "Dana is no longer on your crew. Work Dana already sent stays in your records.")
        // Until it is dismissed, also after a relaunch.
        crew.sync.hearShare([owner, mike])
        await crew.relaunch()
        #expect(crew.sync.helpersWhoLeft == [left])
        crew.sync.dismissLeft(left)
        crew.sync.hearShare([owner, mike])
        #expect(crew.sync.helpersWhoLeft.isEmpty)
        await crew.relaunch()
        crew.sync.hearShare([owner, mike])
        #expect(crew.sync.helpersWhoLeft.isEmpty)
    }

    @Test func whoIsBackOrNeverJoinedIsNotNamed() async throws {
        let crew = try await crew([owner, mike, dana, CrewParticipant(id: "inv", acceptance: .pending, phone: "603-555-0142")])
        defer { crew.finish() }
        crew.sync.hearShare([owner, mike])
        #expect(crew.sync.helpersWhoLeft.map(\.name) == ["Dana"])
        // Invited again, they have another place on the list.
        crew.sync.hearShare([owner, mike, CrewParticipant(id: "new", acceptance: .accepted, name: "Dana", userRecordID: "_dana")])
        #expect(crew.sync.helpersWhoLeft.isEmpty)
        // The whole share is the owner's to end.
        crew.sync.hearShare([])
        #expect(crew.sync.helpersWhoLeft.isEmpty && !crew.sync.hasHelpers)
    }

    @Test func whomTheOwnerTookOffIsNotNamed() async throws {
        let crew = try await crew()
        defer { crew.finish() }
        let store = FakeCrewShareStore()
        store.participants = [owner, mike, dana]
        let model = CrewModel(sync: crew.sync, makeStore: { store })
        await model.refreshMembers()
        let member = try #require(model.members.first { $0.name == "Dana" })
        await model.confirm(model.askToRemove(member))
        #expect(store.removed == ["p-dana"])
        crew.sync.hearShare([owner, mike])
        #expect(crew.sync.helpersWhoLeft.isEmpty)

        // iCloud says so before the removal has answered.
        let after = [owner]
        _ = await crew.sync.takingOff("p-mike") {
            crew.sync.hearShare(after)
            return []
        }
        #expect(crew.sync.helpersWhoLeft.isEmpty)

        // One that fails is no answer to who leaves later.
        crew.sync.hearShare([owner, mike])
        await #expect(throws: CocoaError.self) { _ = try await crew.sync.takingOff("p-mike") { throw CocoaError(.fileReadUnknown) } }
        crew.sync.hearShare(after)
        #expect(crew.sync.helpersWhoLeft.map(\.name) == ["Mike"])

        // In the system's own sheet.
        crew.sync.hearShare([owner, dana])
        crew.sync.shareSheet = .up
        store.participants = after
        await model.sharingSheetClosed()
        #expect(crew.sync.helpersWhoLeft.map(\.name) == ["Mike"])
        #expect(crew.sync.shareSheet == .away)
    }

    /// Dana was taken off in the system's sheet, and the read after it failed.
    @Test func theOwnersRemovalIsTheirsUntilTheListIsRead() async throws {
        let crew = try await crew()
        defer { crew.finish() }
        let store = FakeCrewShareStore()
        store.participants = [owner, mike, dana]
        let model = CrewModel(sync: crew.sync, makeStore: { store })
        await model.refreshMembers()
        crew.sync.shareSheet = .up
        store.participants = [owner, mike]
        store.fetchFails = true
        await model.sharingSheetClosed()
        store.fetchFails = false
        await model.refreshMembers()
        #expect(model.members.map(\.name) == ["Mike"] && crew.sync.helpersWhoLeft.isEmpty)
        // That list was read: who goes next goes by themselves.
        store.participants = [owner]
        await model.refreshMembers()
        #expect(crew.sync.helpersWhoLeft.map(\.name) == ["Mike"])
    }

    /// Dana is taken off in the sheet. A list asked for before it closed still
    /// has her, and answers after the one asked for at the close.
    @Test func aReadFromBeforeTheSheetClosedIsNotHeard() async throws {
        let crew = try await crew()
        defer { crew.finish() }
        let store = FakeCrewShareStore()
        store.participants = [owner, mike, dana]
        let model = CrewModel(sync: crew.sync, makeStore: { store })
        await model.refreshMembers()
        crew.sync.shareSheet = .up
        let after = [owner, mike]
        store.beforeAnswer = { [weak store, weak model] in
            store?.beforeAnswer = nil
            store?.participants = after
            await model?.sharingSheetClosed()
        }
        await model.refreshMembers()
        #expect(store.fetches == 3 && model.membersKnown)
        #expect(model.members.map(\.name) == ["Mike"])
        await model.refreshMembers()
        #expect(crew.sync.helpersWhoLeft.isEmpty && crew.sync.shareSheet == .away)
    }

    /// The same of iCloud's own fetch, which hands over a share from before the
    /// close while the list asked for at the close is still on its way.
    @Test func aFetchFromBeforeTheSheetClosedIsNotHeard() async throws {
        let crew = try await crew()
        defer { crew.finish() }
        let store = FakeCrewShareStore()
        store.participants = [owner, mike]
        let model = CrewModel(sync: crew.sync, makeStore: { store })
        // A test can't put people who joined on a real share: what is looked at
        // is that nothing of it is heard, and the removal is still the owner's.
        let share = CKShare(recordZoneID: CKRecordZone.ID(zoneName: CrewSync.zoneName))
        let shareIsGone = CrewDeletedRecord(zoneName: CrewSync.zoneName, name: share.recordID.recordName, type: CKRecord.SystemType.share)
        // What else came with it is.
        let live = theRun(crew), run = CrewCloudRecordTests.Saved.make(live.record, by: "_mike", changedBy: "_mike", at: live.updatedAt)
        crew.sync.shareSheet = .up
        crew.sync.handle(.willFetch)
        var isStillOwners = false
        store.beforeAnswer = { [weak sync = crew.sync] in
            sync?.handle(.fetched(records: [share, run], deletions: []))
            sync?.handle(.fetched(records: [], deletions: [shareIsGone]))
            isStillOwners = sync?.shareSheet == .closed && sync?.hasHelpers == true
        }
        await model.sharingSheetClosed()
        #expect(isStillOwners)
        #expect(crew.sync.helperRuns.map(\.id) == ["live"])
        #expect(crew.sync.helpersWhoLeft.isEmpty && crew.sync.shareSheet == .away)
        crew.sync.handle(.didFetch)

        // One that begins after the close is heard.
        crew.sync.shareSheet = .up
        crew.sync.shareSheet = .closed
        crew.sync.handle(.willFetch)
        crew.sync.handle(.fetched(records: [share], deletions: []))
        #expect(crew.sync.shareSheet == .away && !crew.sync.hasHelpers)
    }

    @Test(arguments: [false, true]) func aScreenGoneWithTheSheetUpHidesNobodyWhoLeavesLater(readFails: Bool) async throws {
        let crew = try await crew()
        defer { crew.finish() }
        let store = FakeCrewShareStore()
        store.participants = [owner, mike, dana]
        let model = CrewModel(sync: crew.sync, makeStore: { store })
        model.screenIsUp = true
        await model.refreshMembers()
        crew.sync.shareSheet = .up
        store.participants = [owner, mike]
        store.fetchFails = readFails
        model.screenIsUp = false
        await model.readOnScreenGone?.value
        // Nobody opens the screen again: a fetch brings the list.
        if readFails { crew.sync.hearShare([owner, mike]) }
        #expect(crew.sync.helpersWhoLeft.isEmpty)
        crew.sync.hearShare([owner])
        #expect(crew.sync.helpersWhoLeft.map(\.name) == ["Mike"])
    }

    enum Meanwhile: CaseIterable { case erased, otherAccount }

    /// The invite's answer comes once there is no crew here any more.
    @Test(arguments: Meanwhile.allCases) func anInvitesLateAnswerBringsNobodyBack(_ what: Meanwhile) async throws {
        let crew = try await crew()
        defer { crew.finish() }
        let business = try #require(crew.sync.record(named: "business"))
        crew.sync.handle(.sent(saved: [business], failed: [], deleted: [], failedDeletes: [:]))
        let store = FakeCrewShareStore()
        store.participants = [owner, mike, dana]
        let model = CrewModel(sync: crew.sync, makeStore: { store })
        model.screenIsUp = true
        store.beforeAnswer = { [weak sync = crew.sync] in
            switch what {
            case .erased: try? sync?.eraseLocalState()
            case .otherAccount: sync?.handle(.switchedAccounts)
            }
        }
        await model.continueInvite(companyName: "Summit Grounds", access: Access(plan: .pro, clientCount: 2))
        #expect(store.fetches == 1 && store.invitations == 0)
        #expect(model.members.isEmpty && !model.membersKnown && model.problem == nil)
        if what == .erased {
            #expect(!crew.harness.files.hasAny)
            // Nor any other list that was on its way.
            crew.sync.hearShare([owner, mike, dana])
            #expect(!crew.harness.files.hasAny)
        } else {
            let saved = crew.harness.saved()
            #expect(saved.joined == nil && saved.names.isEmpty)
        }
    }

    // MARK: What is kept goes with the crew

    enum Ending: CaseIterable { case stopSharing, zoneDeleted, otherAccount, erased, otherBusiness }

    @Test(arguments: Ending.allCases) func nothingKeptOutlivesTheCrew(_ ending: Ending) async throws {
        let crew = try await crew()
        defer { crew.finish() }
        let gone = theRun(crew, started: 90, ended: 80, id: "gone")
        bring(gone, to: crew)
        crew.sync.handle(.fetched(records: [], deletions: [CrewDeletedRecord(zoneName: CrewSync.zoneName, name: gone.recordName, type: CrewRecordType.run.rawValue)]))
        bring(theRun(crew), to: crew)
        crew.sync.hearShare([owner, mike])
        #expect(crew.sync.keptLastRun(of: "_mike") != nil && !crew.sync.helpersWhoLeft.isEmpty && !crew.sync.helperRuns.isEmpty)

        crew.sync.shareSheet = .up
        switch ending {
        case .stopSharing: _ = try await crew.sync.stopSharing()
        case .zoneDeleted: crew.sync.handle(.zoneDeleted(zoneName: CrewSync.zoneName))
        case .otherAccount: crew.sync.handle(.switchedAccounts)
        case .erased: try crew.sync.eraseLocalState()
        case .otherBusiness: crew.sync.operatorID = "another"
        }
        func isNothingSaid() -> Bool {
            crew.sync.helperRuns.isEmpty && crew.sync.helpersWhoLeft.isEmpty && !crew.sync.hasHelpers && crew.sync.keptLastRun(of: "_mike") == nil
        }
        #expect(isNothingSaid())
        if [.stopSharing, .zoneDeleted, .erased].contains(ending) { #expect(crew.sync.shareSheet == .away) }
        if ending == .otherBusiness {
            // Kept for its own.
            crew.sync.operatorID = "op"
            #expect(crew.sync.helpersWhoLeft.map(\.name) == ["Dana"])
            return
        }
        let saved = crew.harness.saved()
        #expect(saved.left.isEmpty && saved.lastRuns.isEmpty && saved.joined == nil)
        guard ending != .erased else {
            #expect(!crew.harness.files.hasAny)
            return
        }
        // Another crew, with the same person on it, begins with no runs.
        crew.sync.handle(.zoneSaved(zoneName: CrewSync.zoneName))
        crew.sync.hearShare([owner, mike])
        #expect(crew.sync.hasHelpers)
        #expect(crew.sync.helperRuns.isEmpty)
        #expect(crew.sync.keptLastRun(of: "_mike") == nil)
    }

    @Test func aStateFromBeforeReadsWithNobodyKnown() throws {
        let state = try JSONDecoder().decode(CrewSyncState.self, from: Data(#"{"zoneSaved":true}"#.utf8))
        #expect(state.zoneSaved && state.joined == nil && state.left.isEmpty && state.lastRuns.isEmpty && state.runsOver.isEmpty)
        #expect(state.isOnCrew("_anyone"))
    }
}
