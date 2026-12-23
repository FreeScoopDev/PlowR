import Foundation

// A helper running a route: the decisions behind crew mode's run screens as
// values a test can check, and the words for each. No price anywhere.

// MARK: - Start Route

/// What Start Route comes to.
enum CrewStart: Equatable {
    case start
    /// The sheet that says what the business sees, once, then iOS's
    /// question about location.
    case showFirstRoute
    /// The business's PlowR Pro has ended.
    case proEnded
    /// Another route of this phone's is in progress.
    case finishFirst(route: String?)
    /// iCloud hasn't said who this is, so nothing could be recorded.
    case notKnownYet
    case someoneElse(CrewRun)
    case ownElsewhere(CrewRun)
    /// The routes aren't on screen any more (an update is needed), or the
    /// route has no stops left: nothing to say here.
    case nothing

    struct Facts {
        var stopCount = 1
        var canRun = true
        var crewActive = true
        /// The route in progress on this phone, "" when its name isn't known.
        var runningRoute: String?
        var knowsWho = true
        var others: [CrewRun] = []
        var ownElsewhere: [CrewRun] = []
        /// Run It Too, or Start Here, was tapped.
        var startsAnyway = false
        var firstRouteSeen = true
    }

    static func decide(route: UUID, _ facts: Facts, now: Date) -> CrewStart {
        guard facts.canRun, facts.stopCount > 0 else { return .nothing }
        if !facts.crewActive { return .proEnded }
        if let running = facts.runningRoute { return .finishFirst(route: running.isEmpty ? nil : running) }
        if !facts.knowsWho { return .notKnownYet }
        if !facts.startsAnyway {
            if let run = latest(facts.others, of: route, now: now) { return .someoneElse(run) }
            if let run = latest(facts.ownElsewhere, of: route, now: now) { return .ownElsewhere(run) }
        }
        return facts.firstRouteSeen ? .start : .showFirstRoute
    }

    /// The run of `route` heard from last, unless that was so long ago that
    /// it was left running (`LongRun.askAfter`).
    private static func latest(_ runs: [CrewRun], of route: UUID, now: Date) -> CrewRun? {
        runs.filter {
            $0.routeID == route.uuidString && $0.endedAt == nil && now.timeIntervalSince($0.updatedAt) <= LongRun.askAfter
        }.max { $0.updatedAt < $1.updatedAt }
    }

    /// The alert's title, nil when there is nothing to say.
    var title: String? {
        switch self {
        case .start, .showFirstRoute, .nothing: nil
        case .proEnded: "Can't start this route"
        case .finishFirst(let route): "Finish or end \(route ?? "your route") first."
        case .notKnownYet: "Couldn't start yet"
        case .someoneElse(let run):
            "\(run.memberName.isEmpty ? "Someone on the crew" : run.memberName) is running this route"
        case .ownElsewhere: "You started this route on another device"
        }
    }

    func text(company: String?, now: Date) -> String? {
        switch self {
        case .start, .showFirstRoute, .nothing, .finishFirst: return nil
        case .proEnded:
            return "\(CrewCompany.capitalized(company))'s PlowR Pro has ended. You can still see the routes, and the jobs at stops you finished are still sent."
        case .notKnownYet:
            return "PlowR needs to reach iCloud once before your first route. Check your connection, then try again."
        case .someoneElse(let run):
            let stop = min(run.completedCount + 1, max(run.totalStops, 1))
            return "They started at \(CrewModeCopy.time(run.startedAt, now: now)) and are on stop \(stop) of \(run.totalStops). If you both record the same stop, \(CrewCompany.name(company)) gets both."
        case .ownElsewhere(let run):
            return "It was last updated at \(CrewModeCopy.time(run.updatedAt, now: now)). Start it here too?"
        }
    }

    /// The button that goes on, beside Cancel; nil: OK alone.
    var goOn: String? {
        switch self {
        case .someoneElse: "Run It Too"
        case .ownElsewhere: "Start Here"
        case .notKnownYet: CrewModeCopy.tryAgain
        case .start, .showFirstRoute, .proEnded, .finishFirst, .nothing: nil
        }
    }
}

// MARK: - The run screen

/// What the run screen says when a tap didn't do what it said.
enum CrewRunMessage: Equatable {
    case routeChanged
    /// The stop was done while Record Job was open at it.
    case stopDone
    case notSaved
    /// Can't Service was saved once the route wasn't at its stop any more.
    case reasonLost(name: String, isDone: Bool)

    /// Nil when the route moved on, or the tap was a repeat, or the long-run
    /// question is up and says it.
    static func after(_ result: ActiveRouteStore.CompletionResult) -> CrewRunMessage? {
        switch result {
        case .notRecorded: .notSaved
        case .stopChanged: .routeChanged
        case .advanced, .finishedLastStop, .noActiveRoute, .allStopsAlreadyDone, .longRunQuestionOpen, .tooSoon: nil
        }
    }

    static func after(_ saving: CrewJobSaving.Outcome) -> CrewRunMessage? {
        switch saving {
        case .saved, .received, .photoStays: nil
        case .stopChanged: .routeChanged
        case .stopDone: .stopDone
        case .notSaved: .notSaved
        }
    }

    var title: String {
        switch self {
        case .routeChanged: "This route changed"
        case .stopDone, .reasonLost(_, isDone: true): "Stop already done"
        case .reasonLost: "This route changed"
        case .notSaved: StopNotSaved.title
        }
    }

    /// `behind` and `removed`: the stops the route is past, and those that
    /// left it, with a job entered there. `tooLate`: those already done at a
    /// save (`CrewEnteredJobs`).
    func text(company: String?, behind: [String] = [], removed: [String] = [], tooLate: [String] = [],
              late: [String] = []) -> String {
        switch self {
        case .routeChanged:
            ["\(CrewCompany.capitalized(company)) changed this route. Check the stop you're at before you mark it done.",
             CrewRunCopy.notDoneText(behind), CrewRunCopy.removedText(removed), CrewRunCopy.tooLateText(tooLate),
             CrewRunCopy.lateText(late)]
                .compactMap { $0 }.joined(separator: " ")
        case .stopDone:
            ["This stop was marked done while Record Job was open.", CrewRunCopy.tooLateText(tooLate), CrewRunCopy.lateText(late)]
                .compactMap { $0 }.joined(separator: " ")
        case .reasonLost(let name, let isDone):
            [isDone ? "This stop was marked done while Can't Service was open."
                : "\(CrewCompany.capitalized(company)) changed this route. Check the stop you're at before you mark it done.",
             CrewRunCopy.reasonText([name])].compactMap { $0 }.joined(separator: " ")
        case .notSaved: StopNotSaved.text
        }
    }
}

/// The run screen's main button: what the tap records.
enum CrewDoneButton {
    /// The expected services Done records: those on the active catalog, and
    /// only while nobody has said what was done (`CrewVisitWork`).
    @MainActor
    static func services(at stop: RouteStop, work: CrewVisitWork, catalog: [ServiceItem]) -> [ServiceItem] {
        guard work.takesExpectedServices else { return [] }
        let expected = StopServices.expected(for: stop, client: nil)
        return catalog.filter { $0.isActive && expected.contains($0.id.uuidString) }
            .sorted { ($0.sortOrder, $0.name) < ($1.sortOrder, $1.name) }
    }

    /// The label's forms, longest first (`OneTapServices.doneTitles`).
    static func titles(_ names: [String]) -> [String] {
        names.isEmpty ? ["Done"] : OneTapServices.doneTitles(names)
    }
}

/// What happened at a stop of a run, from its report. The report is what the
/// business gets, so it wins over anything else kept on the phone's stop.
enum CrewStopResult: Equatable {
    case done(minutes: Int)
    case belowTrigger
    case cantService(reason: String)
    case notDone

    init(_ report: CrewStopReport?) {
        switch report?.outcome {
        case .done: self = .done(minutes: report?.minutes ?? 0)
        case .belowTrigger: self = .belowTrigger
        case .cantService: self = .cantService(reason: report?.cantServiceReason ?? "")
        case nil: self = .notDone
        }
    }

    var text: String {
        switch self {
        case .done(let minutes): minutes > 0 ? "Done · \(minutes) min" : "Done"
        case .belowTrigger: "Below trigger"
        case .cantService(let reason): reason.isEmpty ? "Couldn't service" : "Couldn't service: \(reason)"
        case .notDone: "Not done"
        }
    }

    var isDone: Bool { if case .done = self { true } else { false } }
}

// MARK: - What was sent

/// Where a set of jobs stands, counted from their files. Never from what a
/// send answered: that says nothing of one still held for Undo.
struct CrewJobCounts: Equatable {
    var total = 0
    var sent = 0
    /// Held for Undo, or on the phone until iCloud confirms it.
    var waiting = 0
    /// Those of `waiting` that were sent, and changed here since.
    var changesWaiting = 0
    /// Photos that wait, of any job.
    var photosWaiting = 0
    /// Why the waiting jobs wait, or with none, the photos.
    var problem: CrewOutboxEntry.Problem?
    /// This phone isn't signed in to iCloud.
    var isSignedOut = false

    /// The jobs among `entries`, and the photos that wait.
    @MainActor
    init(_ entries: [CrewOutboxEntry], outbox: CrewOutbox, membership: CrewMembership?, isSignedOut: Bool) {
        self.isSignedOut = isSignedOut
        var photosProblem: CrewOutboxEntry.Problem?
        for entry in entries where entry.photo != nil && [.held, .waiting].contains(outbox.status(of: entry, on: membership)) {
            photosWaiting += 1
            photosProblem = Self.first(photosProblem, entry.problem)
        }
        for entry in entries where entry.report != nil {
            total += 1
            switch outbox.status(of: entry, on: membership) {
            case .sent, .received: sent += 1
            case .held:
                waiting += 1
                changesWaiting += entry.isUnsentChange ? 1 : 0
            case .waiting:
                waiting += 1
                changesWaiting += entry.isUnsentChange ? 1 : 0
                problem = Self.first(problem, entry.problem)
            case .notSent: break
            }
        }
        if waiting == 0 { problem = photosProblem }
    }

    init(total: Int = 0, sent: Int = 0, waiting: Int = 0, changesWaiting: Int = 0, photosWaiting: Int = 0,
         problem: CrewOutboxEntry.Problem? = nil, isSignedOut: Bool = false) {
        self.changesWaiting = changesWaiting
        self.photosWaiting = photosWaiting
        self.total = total
        self.sent = sent
        self.waiting = waiting
        self.problem = problem
        self.isSignedOut = isSignedOut
    }

    /// The one to say when jobs wait for different reasons: what somebody
    /// has to do something about comes before what PlowR tries again.
    private static func first(_ one: CrewOutboxEntry.Problem?, _ other: CrewOutboxEntry.Problem?) -> CrewOutboxEntry.Problem? {
        let order: [CrewOutboxEntry.Problem] = [.ownersICloudFull, .notPermitted, .couldNotSend]
        return order.first { $0 == one || $0 == other }
    }

    /// Something other than the connection holds the waiting jobs, or
    /// photos, up.
    var hasProblem: Bool { isAnythingWaiting && (isSignedOut || problem != nil) }

    /// A job or a photo waits: another try may send it.
    var isAnythingWaiting: Bool { waiting > 0 || photosWaiting > 0 }

    /// The photos still to go once every job has, and why when something but
    /// the connection is in the way; nil: none, or jobs wait too, and their
    /// line is said.
    func photosLine(company: String?) -> String? {
        guard waiting == 0, photosWaiting > 0 else { return nil }
        return line(CrewRunCopy.photos(photosWaiting), company: company,
                    safe: photosWaiting == 1 ? "Your photo is safe on this phone." : "Your photos are safe on this phone.")
    }

    /// The Routes screen's line about jobs waiting, or else photos; nil with
    /// neither.
    func line(company: String?) -> String? {
        guard waiting > 0 else { return photosLine(company: company) }
        let what = waiting == changesWaiting ? "change" : "job"
        return line(waitingJobs, company: company,
                    safe: waiting == 1 ? "Your \(what) is safe on this phone." : "Your \(what)s are safe on this phone.")
    }

    /// "1 job", "1 job change", or both.
    private var waitingJobs: String {
        CrewUnsentCopy.what(jobs: waiting - changesWaiting, changes: changesWaiting, photos: 0)
    }

    /// Settings' line: how many wait, or else photos.
    func shortLine(company: String?) -> String? {
        waiting > 0 ? CrewRunCopy.waiting(waitingJobs) : photosLine(company: company)
    }

    private func line(_ jobs: String, company: String?, safe: String) -> String {
        if isSignedOut { return "Sign in to iCloud in the Settings app to send \(jobs)." }
        switch problem {
        case .ownersICloudFull:
            return "\(CrewCompany.capitalized(company))'s iCloud storage is full, so \(jobs) can't be sent yet. Let them know. \(safe)"
        case .notPermitted:
            return "This phone isn't allowed to send \(waiting > 0 ? "jobs" : "photos") to \(CrewCompany.name(company)). Ask them to remove you and invite you again. \(safe)"
        case .couldNotSend: return "Couldn't send \(jobs) yet. PlowR will keep trying."
        case nil: return "\(jobs) waiting to send."
        }
    }

    /// The recap's line that sums the run up: "All" only when iCloud has
    /// confirmed every one.
    func proof(company: String?) -> String? {
        guard total > 0 else { return nil }
        if sent == total {
            return total == 1 ? "1 job sent to \(CrewCompany.name(company))."
                : "All \(total) jobs sent to \(CrewCompany.name(company))."
        }
        if waiting > 0, hasProblem { return line(company: company) }
        if changesWaiting > 0 {
            // The jobs were sent; what was changed since waits.
            var jobs = self
            jobs.sent += changesWaiting
            jobs.waiting -= changesWaiting
            jobs.changesWaiting = 0
            let changes = CrewUnsentCopy.what(jobs: 0, changes: changesWaiting, photos: 0)
            return [jobs.proof(company: company), CrewRunCopy.waiting(changes) + "."].compactMap { $0 }.joined(separator: " ")
        }
        let sentLine = "\(sent) of \(CrewRunCopy.jobs(total)) sent."
        if waiting == 0 { return sentLine }
        if sent == 0, waiting == total {
            return total == 1 ? "1 job is waiting for a connection. It's safe on this phone."
                : "\(total) jobs are waiting for a connection. They're safe on this phone."
        }
        return sentLine + (waiting == 1 ? " 1 is waiting for a connection." : " \(waiting) are waiting for a connection.")
    }
}

/// One job, or one stop with none, as the recap and Sent Work list it.
struct CrewJobRow: Identifiable, Equatable {
    /// Its report's name, or the stop's ID when there is none.
    let id: String
    let name: String
    let result: CrewStopResult
    /// What was done, from the catalog's names and the names typed in.
    var work: [String] = []
    var status: CrewOutboxEntry.Status?
    var photoCount = 0
    var photosSent = 0
    /// Photos iCloud won't take, or whose picture is gone.
    var photosGivenUp = 0
    /// The business has the job, and not its last change.
    var isChange = false

    /// "Waiting to send" while Undo can still take it back, too.
    func state(company: String?) -> String? {
        switch status {
        case .held, .waiting: "Waiting to send"
        case .sent: "Sent"
        case .received: "Received by \(CrewCompany.name(company))"
        case .notSent: isChange ? "Last change not sent" : "Not sent"
        case nil: nil
        }
    }

    var photos: String? {
        guard photoCount > 0 else { return nil }
        let sent = "\(CrewRunCopy.photos(photoCount)) · \(photosSent) sent"
        return photosGivenUp == 0 ? sent : "\(sent) · \(photosGivenUp) can't be sent"
    }

    /// A done job may be added to until the business has it; then it opens
    /// to say so.
    var opensJob: Bool { result.isDone && status != nil && status != .notSent }

    @MainActor
    static func make(_ entry: CrewOutboxEntry, among entries: [CrewOutboxEntry], names: [String: String],
                     outbox: CrewOutbox, membership: CrewMembership?) -> CrewJobRow? {
        guard let report = entry.report else { return nil }
        let its = entries.filter { $0.photo?.reportID == entry.name }
        let photos = its.map { outbox.status(of: $0, on: membership) }
        return CrewJobRow(id: entry.name, name: report.clientName, result: CrewStopResult(report),
                          work: report.completedServiceIDs.compactMap { names[$0] } + report.customItemNames,
                          status: outbox.status(of: entry, on: membership), photoCount: photos.count,
                          photosSent: photos.filter { $0 == .sent || $0 == .received }.count,
                          photosGivenUp: its.filter(\.isGivenUp).count, isChange: entry.isUnsentChange)
    }
}

/// A run that ended, as its recap needs it: taken before the route store
/// lets go of it.
struct CrewRecap: Hashable {
    struct Stop: Hashable {
        let id: String
        let name: String
    }

    let runID: String
    let routeName: String
    let stops: [Stop]
    /// Behind the current stop: done, passed, or couldn't be serviced.
    let stopsDone: Int
    /// The jobs entered and never done, which went with the run.
    let jobs: CrewEnteredJobs
    /// The stops of `jobs.tooLate`, in its order.
    let stopsTooLate: [String]
    /// Those of `jobs.late`, likewise.
    let stopsLate: [String]

    init(runID: String, routeName: String, stops: [Stop], stopsDone: Int, jobs: CrewEnteredJobs = CrewEnteredJobs(),
         stopsTooLate: [String] = [], stopsLate: [String] = []) {
        self.jobs = jobs
        self.stopsTooLate = stopsTooLate
        self.stopsLate = stopsLate
        self.runID = runID
        self.routeName = routeName
        self.stops = stops
        self.stopsDone = stopsDone
    }

    @MainActor
    init?(_ store: ActiveRouteStore, outbox: CrewOutbox) {
        guard store.isActive, let run = store.runID else { return nil }
        let progress = store.progress
        self.init(runID: run.uuidString, routeName: progress.routeName,
                  stops: store.sortedStops.map { Stop(id: $0.id.uuidString, name: $0.clientName) },
                  stopsDone: progress.completedStops, jobs: store.jobsEntered(in: outbox, withOpen: true),
                  stopsTooLate: store.stopsTooLate(in: outbox), stopsLate: store.stopsLate(in: outbox))
    }

    /// What was lost with the run; nil: nothing.
    var lost: String? { lost(changedSince: []) }

    /// The same, but for the stops whose jobs were changed from the recap
    /// since: what came too late for them is what their helper said now.
    func lost(changedSince changed: Set<String>) -> String? {
        var jobs = jobs
        jobs.tooLate = zip(stopsTooLate, jobs.tooLate).filter { !changed.contains($0.0) }.map(\.1)
        jobs.late = zip(stopsLate, jobs.late).filter { !changed.contains($0.0) }.map(\.1)
        return CrewRunCopy.lostText(jobs)
    }

    var isComplete: Bool { stopsDone >= stops.count }
    var title: String { isComplete ? "Route Complete" : "Route Ended" }
    var subtitle: String? { isComplete ? nil : "\(stopsDone) of \(CrewModeCopy.stops(stops.count)) done" }

    /// The run's reports, and their photos.
    func entries(in all: [CrewOutboxEntry]) -> [CrewOutboxEntry] {
        let reports = Set(all.filter { $0.report?.runID == runID }.map(\.name))
        return all.filter { reports.contains($0.photo?.reportID ?? $0.name) }
    }

    /// The run's stops in order, then jobs at stops that left the route.
    @MainActor
    func rows(_ all: [CrewOutboxEntry], names: [String: String], outbox: CrewOutbox,
              membership: CrewMembership?) -> [CrewJobRow] {
        var jobs: [String: CrewJobRow] = [:]
        var left: [CrewJobRow] = []
        let known = Set(stops.map(\.id))
        for entry in entries(in: all) {
            guard let report = entry.report,
                  let row = CrewJobRow.make(entry, among: all, names: names, outbox: outbox, membership: membership)
            else { continue }
            if known.contains(report.stopID) { jobs[report.stopID] = row } else { left.append(row) }
        }
        return stops.map { jobs[$0.id] ?? CrewJobRow(id: $0.id, name: $0.name, result: .notDone) } + left
    }
}

/// Sent Work: the last week's jobs, and any still waiting, by day and route.
struct CrewSentWork: Identifiable, Equatable {
    let id: String
    let day: Date
    let routeName: String
    let rows: [CrewJobRow]

    @MainActor
    static func groups(_ all: [CrewOutboxEntry], names: [String: String], outbox: CrewOutbox,
                       membership: CrewMembership?, now: Date, calendar: Calendar = .current) -> [CrewSentWork] {
        let runNames = Dictionary(all.compactMap(\.run).map { ($0.runID, $0.routeName) }, uniquingKeysWith: { first, _ in first })
        // A job stays as long as a photo of it waits, or can't go: its row says so.
        let withUnsentPhotos = Set(all.filter { !$0.isConfirmed }.compactMap { $0.photo?.reportID })
        let shown = all.filter { entry in
            guard entry.report != nil else { return false }
            if withUnsentPhotos.contains(entry.name) { return true }
            guard entry.isConfirmed, let sent = entry.sentAt ?? entry.receivedAt else { return true }
            return now.timeIntervalSince(sent) <= CrewOutbox.keepsSentWork
        }
        struct Key: Hashable { let day: Date, run: String }
        let grouped = Dictionary(grouping: shown) { entry in
            Key(day: calendar.startOfDay(for: entry.report?.finishedAt ?? entry.madeAt), run: entry.report?.runID ?? "")
        }
        func last(_ entries: [CrewOutboxEntry]) -> Date { entries.compactMap { $0.report?.finishedAt }.max() ?? .distantPast }
        return grouped.sorted { ($0.key.day, last($0.value)) > ($1.key.day, last($1.value)) }.map { key, entries in
            let ordered = entries.sorted { ($0.report?.finishedAt ?? $0.madeAt) < ($1.report?.finishedAt ?? $1.madeAt) }
            return CrewSentWork(id: "\(key.day.timeIntervalSince1970)-\(key.run)", day: key.day,
                                routeName: runNames[key.run] ?? "", rows: ordered.compactMap {
                CrewJobRow.make($0, among: all, names: names, outbox: outbox, membership: membership)
            })
        }
    }

    /// "Today · Monday Mornings".
    func title(now: Date, calendar: Calendar = .current) -> String {
        let when = calendar.isDate(day, inSameDayAs: now) ? "Today"
            : day.formatted(.dateTime.weekday(.wide).month(.abbreviated).day())
        return routeName.isEmpty ? when : "\(when) · \(routeName)"
    }
}

// MARK: - Words

enum CrewRunCopy {
    static let startRoute = "Start Route"
    static let noStops = "This route has no stops yet."
    static let sentWork = "Sent Work"
    static let sentWorkEmpty = "Jobs you record show up here for a week."
    static let sendNow = "Send Now"
    static let sending = "Sending…"
    static let stillWaiting = "Still waiting. PlowR will keep trying."

    static func jobs(_ count: Int) -> String { count == 1 ? "1 job" : "\(count) jobs" }
    static func photos(_ count: Int) -> String { count == 1 ? "1 photo" : "\(count) photos" }
    /// A stop with something entered, as a message that it won't be sent
    /// names it: "Pat (2 photos)".
    static func job(at name: String, photos count: Int) -> String { count == 0 ? name : "\(name) (\(photos(count)))" }
    static func waiting(_ what: String) -> String { "\(what) waiting to send" }

    static func running(stop: Int, of total: Int) -> String { "Running · stop \(stop) of \(total)" }
    static let runningAllDone = "Running · all stops done"
    static func stop(_ stop: Int, of total: Int) -> String { "Stop \(stop) of \(total)" }

    /// A run saved here, with who is signed in not known yet.
    static let runWaits = "Your route is saved on this phone. PlowR needs to reach iCloud once before you can go on with it. Check your connection, then try again."

    // The first route
    static let firstTitle = "Before your first route"
    static func firstPoints(company: String?) -> [String] {
        ["\(CrewCompany.capitalized(company)) sees what you record: the stops you finish, your notes and photos, and the times.",
         "PlowR can note when you reach and leave each job, so you don't have to. \(CrewCompany.capitalized(company)) sees those times. It never sees where you are otherwise.",
         "Your work is saved on this phone first, and sent when you have a connection."]
    }
    static let firstContinue = "Continue"
    static let notNow = "Not Now"

    // The run
    static let recordJob = "Record Job"
    static let cantService = "Can't Service"
    static let belowTrigger = "Below Trigger"
    static let endRoute = "End Route"
    static let keepGoing = "Keep Going"
    static let allStopsDone = "All stops done"
    static let endTitle = "End this route?"
    static let belowTriggerTitle = "Below trigger?"
    static let belowTriggerText = "This marks the stop as checked and not needed today. No job is recorded."
    static let markBelowTrigger = "Mark Below Trigger"

    /// A job saved in Record Job at a stop that isn't done.
    static let entered = "Job entered, not done yet"

    /// `entered`: the stops ahead with such a job, which ending the route
    /// drops. The others can't be finished (`CrewEnteredJobs`).
    static func endText(notDone names: [String], entered: [String], behind: [String] = [], removed: [String] = [],
                        tooLate: [String] = [], late: [String] = []) -> String {
        let list = OneTapServices.englishList(names)
        let notDone = names.count == 1 ? "1 stop isn't done: \(list)." : "\(names.count) stops aren't done: \(list)."
        return [notDone, enteredText(entered), notDoneText(behind), removedText(removed), tooLateText(tooLate), lateText(late),
                "The jobs at stops you finished are saved."].compactMap { $0 }.joined(separator: " ")
    }

    private static func enteredText(_ names: [String]) -> String? {
        guard !names.isEmpty else { return nil }
        let list = OneTapServices.englishList(names)
        return names.count == 1 ? "The job you entered at \(list) won't be sent unless you finish that stop first."
            : "The jobs you entered at \(list) won't be sent unless you finish those stops first."
    }

    /// `byYou`: certainly by whoever reads it.
    private static func entered(_ byYou: Bool) -> String { byYou ? "you entered" : "entered" }

    /// Those entered at stops that weren't done, and can't be now.
    static func notDoneText(_ names: [String], byYou: Bool = true) -> String? {
        guard !names.isEmpty else { return nil }
        let list = OneTapServices.englishList(names)
        return names.count == 1 ? "The job \(entered(byYou)) at \(list) wasn't done yet, so it won't be sent."
            : "The jobs \(entered(byYou)) at \(list) weren't done yet, so they won't be sent."
    }

    /// The jobs entered at stops the business took off the route.
    static func removedText(_ names: [String]) -> String? {
        guard !names.isEmpty else { return nil }
        let list = OneTapServices.englishList(names)
        return names.count == 1 ? "The job you entered at \(list) won't be sent, because that stop was removed from the route."
            : "The jobs you entered at \(list) won't be sent, because those stops were removed from the route."
    }

    /// What was entered at stops that were already done by Save.
    static func tooLateText(_ names: [String], byYou: Bool = true) -> String? {
        guard !names.isEmpty else { return nil }
        let list = OneTapServices.englishList(names)
        return names.count == 1 ? "The last changes \(entered(byYou)) at \(list) won't be sent, because that stop was already marked done."
            : "The last changes \(entered(byYou)) at \(list) won't be sent, because those stops were already marked done."
    }

    /// What was saved while the route wasn't at the stop.
    static func lateText(_ names: [String], byYou: Bool = true) -> String? {
        guard !names.isEmpty else { return nil }
        return "The last changes \(entered(byYou)) at \(OneTapServices.englishList(names)) came too late, so they won't be sent."
    }

    /// Changes to jobs already recorded that this phone couldn't store.
    static func notStoredText(_ names: [String], byYou: Bool = true) -> String? {
        guard !names.isEmpty else { return nil }
        return "The last changes \(entered(byYou)) at \(OneTapServices.englishList(names)) couldn't be saved, so they won't be sent. "
            + "This phone may be out of space."
    }

    /// Typed in Can't Service, and not saved when its run ended.
    static func reasonText(_ names: [String], byYou: Bool = true) -> String? {
        guard !names.isEmpty else { return nil }
        return "The reason \(entered(byYou)) at \(OneTapServices.englishList(names)) wasn't saved, so it won't be sent."
    }

    /// "2 photos at Pat and 1 photo at Lee", of jobs that were sent; nil: none.
    static func photosAt(_ stops: [CrewLostWork.Stop]) -> (text: String, count: Int)? {
        let stops = stops.filter { $0.why == .photos }
        guard !stops.isEmpty else { return nil }
        return (OneTapServices.englishList(stops.map { "\(photos($0.photos)) at \($0.name)" }), stops.map(\.photos).reduce(0, +))
    }

    /// A sentence for the photos that certainly weren't sent, then one for
    /// those that may have been.
    static func eachPhotosAt(_ stops: [CrewLostWork.Stop], _ say: (_ text: String, _ count: Int, _ mayBeSent: Bool) -> String) -> [String] {
        [false, true].compactMap { mayBeSent in
            photosAt(stops.filter { $0.mayBeSent == mayBeSent }).map { say($0.text, $0.count, mayBeSent) }
        }
    }

    static func photosGoneText(_ stops: [CrewLostWork.Stop]) -> String? {
        let lines = eachPhotosAt(stops) { text, count, mayBeSent in
            let how = mayBeSent ? "may not have been sent" : count == 1 ? "wasn't sent" : "weren't sent"
            return "\(text) \(how), and \(count == 1 ? "is" : "are") no longer on this phone."
        }
        return lines.isEmpty ? nil : lines.joined(separator: " ")
    }

    /// Photos taken off, or relabeled, that iCloud had already.
    static func photoStayedText(_ names: [String]) -> String? {
        guard !names.isEmpty else { return nil }
        let list = OneTapServices.englishList(names)
        return names.count == 1 ? "A photo at \(list) couldn't be changed, because it was already on its way."
            : "Photos at \(list) couldn't be changed, because they were already on their way."
    }

    static let lostTitle = "Some work won't be sent"

    /// What went with a run that ended by itself; nil: nothing.
    static func lostText(_ stops: [CrewLostWork.Stop]) -> String? {
        let entered = [true, false].flatMap { byYou -> [String?] in
            let some = stops.filter { $0.mayBeAnothers != byYou }
            return [notDoneText(some.names(.notDone), byYou: byYou), tooLateText(some.names(.alreadyDone), byYou: byYou),
                    lateText(some.names(.late), byYou: byYou), notStoredText(some.names(.notStored), byYou: byYou),
                    reasonText(some.names(.reason), byYou: byYou)]
        }
        let lost = (entered + [photoStayedText(stops.names(.photoStayed)), photosGoneText(stops)]).compactMap { $0 }
        return lost.isEmpty ? nil : lost.joined(separator: " ")
    }

    /// The same jobs once the run is over; nil: none.
    static func lostText(_ jobs: CrewEnteredJobs) -> String? {
        let lost = [notDoneText(jobs.ahead + jobs.behind), removedText(jobs.removed), tooLateText(jobs.tooLate),
                    lateText(jobs.late)].compactMap { $0 }
        return lost.isEmpty ? nil : lost.joined(separator: " ")
    }

    /// The long-run question, which offers End Route too.
    static func longRunText(runStartedAt: Date, entered: [String], behind: [String] = [], removed: [String] = [],
                            tooLate: [String] = [], late: [String] = []) -> String {
        [LongRun.question(runStartedAt: runStartedAt), enteredText(entered), notDoneText(behind), removedText(removed),
         tooLateText(tooLate), lateText(late)]
            .compactMap { $0 }.joined(separator: " ")
    }

    static func cantServiceNote(company: String?) -> String {
        "PlowR moves on to the next stop. \(CrewCompany.capitalized(company)) sees that you couldn't service this one, and why."
    }

    static func unshared(route: String) -> String { "\(route) is no longer shared with you" }
    /// `entered`: the stops with a job that was never done, and is gone.
    static func unsharedText(entered names: [String], tooLate: [String] = []) -> String {
        unsharedText(saying: [notDoneText(names), tooLateText(tooLate)])
    }

    static func unsharedText(_ stops: [CrewLostWork.Stop]) -> String { unsharedText(saying: [lostText(stops)]) }

    private static func unsharedText(saying lost: [String?]) -> String {
        (["Your route has ended."] + lost + [
         "The jobs at stops you finished are saved and will be sent."]).compactMap { $0 }.joined(separator: " ")
    }

    // Record Job
    static let services = "Services"
    static let somethingElse = "Something Else"
    static let notes = "Notes"
    static let somethingElseField = "Something not on the list"
    static func howMany(_ unit: String) -> String { "How many \(unit)?" }
    static func notesField(company: String?) -> String { "Notes for \(CrewCompany.name(company))" }
    /// Leaves a stop whose job the business has.
    static let goOn = "Continue Route"
    static func received(company: String?) -> String {
        "\(CrewCompany.capitalized(company)) has this job. To change it, call the office."
    }

    // Its photos
    static let photosTitle = "Photos"
    static let takePhoto = "Take Photo"
    static let choosePhoto = "Choose Photo"
    static let photoLimit = "\(CrewJobPhoto.atMost) photos per job. Remove one to add another."
    static let addingPhoto = "Adding photo…"
    static let stopAdding = "Stop Adding This Photo"
    static func alreadySent(company: String?) -> String { "Already sent to \(CrewCompany.name(company))." }
    static func onItsWay(company: String?) -> String { "On its way to \(CrewCompany.name(company))." }
    static let cantBeSent = "This photo can't be sent."
    /// One the helper can't change, or that won't go; nothing for the rest.
    static func photo(_ standing: CrewOutbox.PhotoStanding, company: String?) -> String {
        switch standing {
        case .onPhone: ""
        case .onItsWay: onItsWay(company: company)
        case .sent: alreadySent(company: company)
        case .cantBeSent: cantBeSent
        }
    }
    static let photoStaysTitle = "Couldn't change a photo"
    static func photoStays(company: String?) -> String { "It was already on its way to \(CrewCompany.name(company))." }
    static let discardTitle = RecordedWorkCopy.discardTitle
    static let discardText = RecordedWorkCopy.discardText
}
