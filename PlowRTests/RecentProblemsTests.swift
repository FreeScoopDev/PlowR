import CloudKit
import Foundation
import SwiftData
import Testing
@testable import PlowR

/// PlowR's last 20 problems: kept in preferences, oldest dropped first,
/// there after a relaunch, gone with the preferences domain; recorded by
/// each place PlowR already reports a failure, in its own words plus the
/// error's domain and code, never the error's description.
@MainActor
struct RecentProblemsTests {
    final class Defaults {
        let suite = "RecentProblemsTests-\(UUID().uuidString)"
        let defaults: UserDefaults
        init() throws { defaults = try #require(UserDefaults(suiteName: suite)) }
        deinit { UserDefaults.standard.removePersistentDomain(forName: suite) }
    }

    struct Described: LocalizedError {
        var errorDescription: String?
    }

    static let start = Date(timeIntervalSinceReferenceDate: 813_000_000)

    @Test func keepsTheLastTwentyNewestFirst() throws {
        let d = try Defaults()
        let problems = RecentProblems(defaults: d.defaults)
        for index in 0..<25 {
            problems.record(.save, "Problem \(index)", now: Self.start.addingTimeInterval(Double(index)))
        }
        let entries = problems.entries
        #expect(entries.count == 20)
        // The oldest five went first.
        #expect(entries.first?.message == "Problem 24")
        #expect(entries.last?.message == "Problem 5")
    }

    @Test func survivesARelaunch() throws {
        let d = try Defaults()
        RecentProblems(defaults: d.defaults).record(.calendar, "Couldn't update", now: Self.start)
        let relaunched = RecentProblems(defaults: d.defaults)
        #expect(relaunched.entries == [RecentProblems.Entry(date: Self.start, area: .calendar, message: "Couldn't update")])
    }

    @Test func goesWithThePreferencesDomain() throws {
        let d = try Defaults()
        let problems = RecentProblems(defaults: d.defaults)
        problems.record(.share, "Couldn't make a PDF to share")
        #expect(problems.entries.count == 1)
        // What Delete Account & Data does to the preferences.
        d.defaults.removePersistentDomain(forName: d.suite)
        #expect(problems.entries.isEmpty)
        #expect(RecentProblems(defaults: d.defaults).entries.isEmpty)
    }

    @Test func theSameProblemAgainIsCountedNotAdded() throws {
        let d = try Defaults()
        let problems = RecentProblems(defaults: d.defaults)
        problems.record(.pins, "A", now: Self.start)
        problems.record(.iCloud, "B", now: Self.start.addingTimeInterval(1))
        problems.record(.iCloud, "B", now: Self.start.addingTimeInterval(2))
        problems.record(.iCloud, "B", now: Self.start.addingTimeInterval(3))
        var entries = problems.entries
        #expect(entries.map(\.message) == ["B", "A"])
        #expect(entries.first?.count == 3)
        #expect(entries.first?.date == Self.start.addingTimeInterval(3))
        // An older one again moves up, with its count.
        problems.record(.pins, "A", now: Self.start.addingTimeInterval(4))
        entries = problems.entries
        #expect(entries.map(\.message) == ["A", "B"])
        #expect(entries.first?.count == 2)
    }

    @Test func onlyTheDomainAndCodeOfAnError() throws {
        let d = try Defaults()
        let problems = RecentProblems(defaults: d.defaults)
        let error = NSError(domain: "NSCocoaErrorDomain", code: 640,
                            userInfo: [NSLocalizedDescriptionKey: "Pat Doe Invoice.pdf couldn't be saved"])
        problems.record(.share, "Couldn't save a file to share", error: error)
        #expect(problems.entries.first?.message == "Couldn't save a file to share (NSCocoaErrorDomain 640)")
    }

    @Test func recordingFromManyThreadsAtOnceLosesNothing() async throws {
        let d = try Defaults()
        let problems = RecentProblems(defaults: d.defaults)
        await withTaskGroup(of: Void.self) { group in
            for index in 0..<20 {
                group.addTask { problems.record(.save, "P\(index)") }
            }
        }
        #expect(problems.entries.count == 20)
    }

    /// Delete Account & Data removes the standard preferences domain: the
    /// app's list, and the plan's last answer, must be kept there.
    @Test func theAppKeepsItInStandardPreferences() async throws {
        #expect(RecentProblems.defaults(underTests: false) === UserDefaults.standard)
        // Under tests, a suite of its own, never the test host's.
        #expect(RecentProblems.shared.defaults !== UserDefaults.standard)
        #expect(Subscription.shared.defaults === UserDefaults.standard)
    }

    @Test func aProblemTakingTurnsDoesNotPushAnEarlierOneOut() throws {
        let d = try Defaults()
        let problems = RecentProblems(defaults: d.defaults)
        problems.record(.save, "A", now: Self.start)
        for index in 0..<30 {
            problems.record(.iCloud, index.isMultiple(of: 2) ? "B" : "C", now: Self.start.addingTimeInterval(Double(index + 1)))
        }
        let entries = problems.entries
        #expect(entries.map(\.message) == ["C", "B", "A"])
        #expect(entries.first?.count == 15 && entries[1].count == 15)
    }

    @Test func instancesOnOneKeyLoseNothing() async throws {
        let d = try Defaults()
        let first = RecentProblems(defaults: d.defaults), second = RecentProblems(defaults: d.defaults)
        await withTaskGroup(of: Void.self) { group in
            for index in 0..<10 {
                group.addTask { first.record(.save, "F\(index)") }
                group.addTask { second.record(.calendar, "S\(index)") }
            }
        }
        #expect(first.entries.count == 20)
    }

    // MARK: - The places that record

    @Test func aFailedSaveIsRecordedWithoutItsWords() throws {
        let d = try Defaults()
        let problems = RecentProblems(defaults: d.defaults)
        let failure = SaveOrAlert.attempt(line: "Pat Doe's visit wasn't saved.",
                                          save: { throw Described(errorDescription: "12 Elm St.store is locked") },
                                          problems: problems)
        // The alert still says what it said.
        #expect(failure?.message == "Pat Doe's visit wasn't saved. 12 Elm St.store is locked")
        let entry = try #require(problems.entries.first)
        #expect(entry.area == .save)
        #expect(entry.message.hasPrefix("A save failed ("))
        #expect(!entry.message.contains("Pat") && !entry.message.contains("Elm"))
        // A save that works records nothing.
        #expect(SaveOrAlert.attempt(line: "x", save: {}, problems: problems) == nil)
        #expect(problems.entries.count == 1)
    }

    @Test func aFileThatCouldNotBeWrittenIsRecorded() throws {
        let d = try Defaults()
        let problems = RecentProblems(defaults: d.defaults)
        let url = FileManager.default.temporaryDirectory.appending(path: "Pat Doe INV-0042.pdf")
        let result = ShareFile.write(Data([1]), to: url, kind: .pdf, problems: problems) { _, _ in
            throw CocoaError(.fileWriteOutOfSpace, userInfo: [NSFilePathErrorKey: url.path])
        }
        guard case .failure(let failure) = result else { Issue.record("wrote"); return }
        #expect(failure.title == "Couldn't Make the PDF")
        let entry = try #require(problems.entries.first)
        #expect(entry.area == .share)
        #expect(entry.message == "Couldn't make a PDF to share (NSCocoaErrorDomain \(CocoaError.fileWriteOutOfSpace.rawValue))")
    }

    @Test func aFailedSyncIsRecordedInItsPreferences() throws {
        let d = try Defaults()
        let health = SyncHealth(defaults: d.defaults)
        let at = Self.start
        health.record(SyncEvent(kind: .exporting, started: at, ended: at, succeeded: false,
                                error: SyncError(domain: CKError.errorDomain, code: CKError.Code.quotaExceeded.rawValue)))
        health.record(SyncEvent(kind: .importing, started: at, ended: at.addingTimeInterval(5), succeeded: false,
                                error: SyncError(domain: CKError.errorDomain, code: CKError.Code.networkFailure.rawValue)))
        // A sync that works records nothing.
        health.record(SyncEvent(kind: .exporting, started: at, ended: at.addingTimeInterval(9), succeeded: true))
        let entries = RecentProblems(defaults: d.defaults).entries
        #expect(entries.map(\.message) == ["A download from iCloud failed (CKErrorDomain 4)",
                                           "An upload to iCloud failed (CKErrorDomain 25)"])
        #expect(entries.allSatisfy { $0.area == .iCloud })
    }

    @Test func aFailedCalendarUpdateIsRecorded() async throws {
        let d = try Defaults()
        let store = FakeVisitCalendarStore()
        let container = try ModelContainer(for: Schema(PlowRApp.models),
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true,
                                                                              cloudKitDatabase: .none))
        container.mainContext.autosaveEnabled = false   // see ActiveRouteStoreTests.Harness
        let sync = CalendarSync(store: store, defaults: d.defaults, now: { Self.start }, delay: .seconds(60))
        sync.configure(context: container.mainContext)
        sync.operatorID = "op"
        container.mainContext.insert(ScheduledVisit(operatorID: "op", clientID: "c", clientName: "Pat Doe",
                                                    clientAddress: "1 Main St", scheduledDate: Self.start.addingTimeInterval(86_400)))
        store.applyFails = true
        store.applyError = NSError(domain: "EKErrorDomain", code: 7,
                                   userInfo: [NSLocalizedDescriptionKey: "Pat Doe's visit couldn't be saved"])
        await sync.setEnabled(true)
        #expect(sync.problem != nil)
        let entry = try #require(RecentProblems(defaults: d.defaults).entries.first)
        #expect(entry.area == .calendar)
        #expect(entry.message == "Couldn't update the PlowR calendar (EKErrorDomain 7)")
        // The alert still has the system's words.
        #expect(sync.problem?.contains("Pat Doe") == true)
        #expect(!entry.message.contains("Pat"))
    }

    @Test func anAddressTheMapDidNotKnowIsRecordedWithoutIt() async throws {
        let d = try Defaults()
        let problems = RecentProblems(defaults: d.defaults)
        let container = try ModelContainer(for: Schema(PlowRApp.models),
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true,
                                                                              cloudKitDatabase: .none))
        container.mainContext.autosaveEnabled = false   // see ActiveRouteStoreTests.Harness
        let client = Client(name: "Pat Doe", phone: "", address: "2 Nowhere Ln", operatorID: "op")
        client.tags = [ClientImport.tag(for: Self.start)]
        container.mainContext.insert(client)
        try container.mainContext.save()
        let pins = ImportPins(lookUp: { _ in .failed(.notFound) }, pause: { _ in }, problems: problems)
        await pins.run(in: container.mainContext, operatorID: "op")
        #expect(pins.notFound.count == 1)
        let entry = try #require(problems.entries.first)
        #expect(entry.area == .pins)
        #expect(!entry.message.contains("Nowhere") && !entry.message.contains("Pat"))

        // The map refusing until it gives up is recorded too.
        let refused = Client(name: "Sam Roe", phone: "", address: "3 Hill Rd", operatorID: "op")
        refused.tags = [ClientImport.tag(for: Self.start)]
        container.mainContext.insert(refused)
        try container.mainContext.save()
        let busy = ImportPins(lookUp: { _ in .failed(.unreachable) }, pause: { _ in }, problems: problems)
        await busy.run(in: container.mainContext, operatorID: "op")
        #expect(busy.isWaiting)
        #expect(problems.entries.first?.message.hasPrefix("The map kept refusing") == true)
    }
}
