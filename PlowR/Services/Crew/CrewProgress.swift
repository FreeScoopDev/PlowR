import CloudKit
import Foundation
import SwiftData

// Where helpers are on the business's routes, and who they are: worked out
// from the runs and the share in the crew zone. Only ever shown. Nothing here
// writes to a route, a stop, or iCloud.

/// A helper's run, as the business's screens say it.
nonisolated struct CrewHelperRun: Equatable, Identifiable {
    var id: String
    /// iCloud's word for whose it is; "" when it hasn't said.
    var person: String
    var name: String
    var routeID: String
    var routeName: String
    var startedAt: Date
    var endedAt: Date?
    var done: Int
    var total: Int
    /// When the helper's phone last said where it is.
    var updatedAt: Date

    /// A position older than this says from when it is.
    static let staysCurrent: TimeInterval = 3_600

    /// A phone's clock can be ahead, but nothing on it happened after iCloud
    /// had it. The person is iCloud's word, never `memberID`.
    init(_ run: CrewRun, origin: CrewRecordOrigin, names: [String: String]) {
        func known(_ time: Date) -> Date { min(time, origin.savedAt ?? time) }
        id = run.runID
        person = origin.createdBy ?? ""
        let said = (names[person] ?? run.memberName).trimmingCharacters(in: .whitespacesAndNewlines)
        name = said.isEmpty ? CrewImportRules.unnamedHelper : said
        (routeID, routeName) = (run.routeID, run.routeName)
        (startedAt, endedAt, updatedAt) = (known(run.startedAt), run.endedAt.map { known($0) }, known(run.updatedAt))
        (done, total) = (max(0, run.completedCount), max(0, run.totalStops))
    }

    /// Not ended, and heard from: one that has said nothing for `LongRun.askAfter`
    /// was left running.
    func isRunning(at now: Date) -> Bool { endedAt == nil && now.timeIntervalSince(updatedAt) < LongRun.askAfter }

    var isAllDone: Bool { total > 0 && done >= total }

    /// "stop 4 of 12"
    var stop: String { total > 0 ? "stop \(min(done + 1, total)) of \(total)" : "stop \(done + 1)" }

    func isCurrent(at now: Date) -> Bool { now.timeIntervalSince(updatedAt) <= Self.staysCurrent }

    /// "stop 4 of 12 · as of 2:14 PM", or "all 12 stops done".
    func position(at now: Date) -> String {
        if isAllDone { return total == 1 ? "1 stop done" : "all \(total) stops done" }
        return isCurrent(at: now) ? stop : "\(stop) · as of \(CrewProgress.time(updatedAt, now: now))"
    }
}

/// The words for it.
nonisolated enum CrewProgress {
    /// Each person's latest of `runs`.
    private static func latest(_ runs: [CrewHelperRun]) -> [CrewHelperRun] {
        Dictionary(grouping: runs) { $0.person.isEmpty ? $0.id : $0.person }.values
            .compactMap { $0.max { ($0.startedAt, $0.updatedAt) < ($1.startedAt, $1.updatedAt) } }
            .sorted { ($0.startedAt, $0.id) < ($1.startedAt, $1.id) }
    }

    /// Each person's latest run of `route` still going. A later one that has
    /// ended doesn't end an earlier one: it may be on their other device.
    static func running(_ route: UUID, _ runs: [CrewHelperRun], at now: Date) -> [CrewHelperRun] {
        latest(runs.filter { $0.routeID == route.uuidString && $0.isRunning(at: now) })
    }

    /// What a route's row and page say of its helpers; none: nothing to say.
    static func lines(for route: UUID, _ runs: [CrewHelperRun], at now: Date, calendar: Calendar = .current) -> [String] {
        let running = running(route, runs, at: now)
        if running.count > 1 { return [title(running)] }
        if let run = running.first { return ["\(run.name) · \(run.position(at: now))"] }
        return latest(runs.filter { $0.routeID == route.uuidString }).compactMap { run in
            guard let endedAt = run.endedAt, calendar.isDate(endedAt, inSameDayAs: now) else { return nil }
            let done = run.total > 0 ? " · \(min(run.done, run.total)) of \(run.total) done" : ""
            return "\(run.name)\(done) · ended \(CrewModeCopy.time(endedAt, now: now))"
        }
    }

    /// "Mike is running this route"
    /// Those with no name known are counted, not each called a helper:
    /// "Mike and a helper", "2 helpers".
    static func title(_ running: [CrewHelperRun]) -> String {
        var names = running.map(\.name).filter { $0 != CrewImportRules.unnamedHelper }
        let unnamed = running.count - names.count
        if unnamed == 1 { names.append(names.isEmpty ? CrewImportRules.unnamedHelper : "a helper") }
        if unnamed > 1 { names.append("\(unnamed) helpers") }
        return "\(names.formatted(.list(type: .and))) \(running.count == 1 ? "is" : "are") running this route"
    }

    /// A time today, or a day and time before, with no year: a run not heard
    /// from for twelve hours is never said.
    static func time(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        let time = date.formatted(date: .omitted, time: .shortened)
        return calendar.isDate(date, inSameDayAs: now) ? time : "\(date.formatted(.dateTime.month(.abbreviated).day())) at \(time)"
    }

    /// Under the title, before the owner starts the same route.
    static func startMessage(_ running: [CrewHelperRun], at now: Date, calendar: Calendar = .current) -> String {
        func told(_ run: CrewHelperRun, _ who: String, _ have: String, _ are: String, _ were: String) -> String {
            let place = if run.isAllDone {
                "\(have) finished \(run.total == 1 ? "the 1 stop" : "all \(run.total) stops")"
            } else if run.isCurrent(at: now) {
                "\(are) on \(run.stop)"
            } else {
                "\(were) on \(run.stop) as of \(time(run.updatedAt, now: now, calendar: calendar))"
            }
            // Before today the time begins with its date.
            let began = calendar.isDate(run.startedAt, inSameDayAs: now) ? "started at" : "started"
            return "\(who) \(began) \(time(run.startedAt, now: now, calendar: calendar)) and \(place)."
        }
        if running.count == 1, let run = running.first {
            return told(run, "They", "have", "are", "were") + " If you both record the same stop, PlowR keeps both jobs and asks which to bill."
        }
        let firstUnnamed = running.first { $0.name == CrewImportRules.unnamedHelper }?.id
        return running.map { run in
            let isAnother = run.name == CrewImportRules.unnamedHelper && run.id != firstUnnamed
            return told(run, isAnother ? "Another helper" : run.name, "has", "is", "was")
        }.joined(separator: " ")
            + " If two of you record the same stop, PlowR keeps both jobs and asks which to bill."
    }

    /// Under a helper's name on the Helpers list. `job`: their latest in the
    /// Service Log, for a run this phone never had.
    static func helperLine(_ person: String, _ runs: [CrewHelperRun], kept: CrewLastRun?, job: CrewLastRun?, at now: Date,
                           calendar: Calendar = .current) -> String {
        let theirs = runs.filter { $0.person == person }
        // A later one that has ended may be from their other device, as in `running`.
        if let run = latest(theirs.filter { $0.isRunning(at: now) }).first {
            return "Running \(run.routeName.isEmpty ? "a route" : run.routeName) · \(run.position(at: now))"
        }
        var last = (theirs.map { CrewLastRun($0) } + [kept].compactMap { $0 }).max { $0.startedAt < $1.startedAt }
        if let job, last.map({ calendar.startOfDay(for: job.startedAt) > calendar.startOfDay(for: $0.startedAt) }) ?? true { last = job }
        guard let last else { return "No runs yet" }
        let day = last.startedAt.formatted(.dateTime.month(.abbreviated).day())
        return "Last run: \(last.routeName.isEmpty ? day : "\(last.routeName), \(day)")"
    }
}

/// The last run of a helper's that this phone knew of, kept once the run itself
/// has left iCloud (`CrewCleanup`).
nonisolated struct CrewLastRun: Codable, Equatable {
    var routeName: String
    var startedAt: Date

    init(routeName: String, startedAt: Date) { (self.routeName, self.startedAt) = (routeName, startedAt) }
    init(_ run: CrewHelperRun) { self.init(routeName: run.routeName, startedAt: run.startedAt) }

    /// The run of the latest job of each of `people` in the Service Log. Not one
    /// whose time can't be right: a phone's clock set ahead would beat every real run.
    @MainActor
    static func fromJobs(of people: [String], operatorID: String, at now: Date, in context: ModelContext) -> [String: CrewLastRun] {
        var found: [String: CrewLastRun] = [:]
        for person in Set(people) where !person.isEmpty {
            var fetch = FetchDescriptor<ServiceRecord>(
                predicate: #Predicate { $0.performedByID == person && $0.operatorID == operatorID && $0.performedAt <= now },
                sortBy: [SortDescriptor(\.performedAt, order: .reverse)])
            fetch.fetchLimit = 50
            while found[person] == nil, let jobs = try? context.fetch(fetch), !jobs.isEmpty {
                found[person] = jobs.lazy.filter { !$0.crewReviews.contains(.clock) }
                    .map { CrewLastRun(routeName: $0.routeName, startedAt: $0.runDay ?? $0.performedAt) }
                    .first { $0.startedAt <= now }
                fetch.fetchOffset = (fetch.fetchOffset ?? 0) + jobs.count
            }
        }
        return found
    }
}

/// Someone who joined the crew, as the share last had them.
nonisolated struct CrewPerson: Codable, Equatable, Identifiable {
    var id: String
    var userRecordID: String?
    /// "" when nothing said it.
    var name: String

    func isSame(as other: CrewParticipant) -> Bool {
        id == other.id || userRecordID != nil && userRecordID == other.userRecordID
    }

    /// Said on the Crew screen until the owner dismisses it.
    var leftNotice: String {
        name.isEmpty ? "A helper is no longer on your crew. Work they already sent stays in your records."
            : "\(name) is no longer on your crew. Work \(name) already sent stays in your records."
    }
}

nonisolated extension CrewSyncState {
    /// iCloud's list of who is on the crew. Whoever had joined and isn't on it
    /// has left, unless the owner took them off here (`isOwnersDoing`). With no
    /// owner on it there is no share: only the owner can have ended that.
    mutating func hearShare(_ people: [CrewParticipant], isOwnersDoing: (CrewPerson) -> Bool) {
        guard people.contains(where: \.isOwner) else {
            joined = []
            return
        }
        let listed = people.filter { !$0.isOwner && $0.acceptance != .removed }
        let before = joined ?? []
        for person in before where !listed.contains(where: { person.isSame(as: $0) }) && !isOwnersDoing(person) {
            left.removeAll { $0.id == person.id }
            left.append(person)
        }
        let here = listed.filter { one in
            one.acceptance == .accepted || one.acceptance == .unknown && before.contains { $0.isSame(as: one) }
        }
        joined = here.map { one in
            // A later list may leave out the ID an earlier one gave.
            let userID = one.userRecordID ?? before.first { $0.id == one.id }?.userRecordID
            let known = [one.name, userID.flatMap { names[$0] } ?? "", one.phone ?? "", one.email ?? ""]
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            return CrewPerson(id: one.id, userRecordID: userID, name: known.first { !$0.isEmpty } ?? "")
        }
        left.removeAll { person in here.contains { person.isSame(as: $0) } }
    }

    /// Whether a run's person is still on the crew, for what is shown of it. With
    /// anyone on it whose ID iCloud hasn't said, it may be them.
    func isOnCrew(_ person: String) -> Bool {
        guard let joined, !person.isEmpty else { return true }
        return joined.contains { $0.userRecordID == nil || $0.userRecordID == person }
    }

    /// The runs here of the zone there is now, but for the owner's own, which
    /// iCloud says were made by the account signed in here.
    var helperRuns: [CrewHelperRun] {
        inbox.values.compactMap { item in
            guard item.stored.type == CrewRecordType.run.rawValue, !runsOver.contains(item.stored.name),
                  item.origin.createdBy != CKCurrentUserDefaultName, let run = try? CrewRun(record: item.record) else { return nil }
            return CrewHelperRun(run, origin: item.origin, names: names)
        }
    }

    /// `run` leaves the inbox: its person's last one is still said.
    mutating func keepLast(_ run: CrewRun, _ origin: CrewRecordOrigin) {
        let run = CrewHelperRun(run, origin: origin, names: names)
        guard !run.person.isEmpty, run.person != CKCurrentUserDefaultName, !runsOver.contains(CrewRecordType.run.name(run.id)),
              lastRuns[run.person].map({ $0.startedAt < run.startedAt }) ?? true else { return }
        lastRuns[run.person] = CrewLastRun(run)
    }

    /// The zone is forgotten, and its crew with it. The runs stay for the work
    /// that waits here, and are nobody's progress any more.
    mutating func forgetCrew() {
        (joined, left, lastRuns) = (nil, [], [:])
        runsOver = Set(inbox.values.filter { $0.stored.type == CrewRecordType.run.rawValue }.map(\.stored.name))
    }
}
