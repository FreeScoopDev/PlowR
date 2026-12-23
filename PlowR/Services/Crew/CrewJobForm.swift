import Foundation
import SwiftData

/// What a helper entered in Record Job at a stop not completed yet. Services
/// and notes are on the stop too, but the stop can leave the route and come
/// back with neither; how many, what isn't on the list, and photos have no
/// place there. Names and counts only.
nonisolated struct CrewJobDraft: Codable, Equatable {
    /// How many, by service ID.
    var quantities: [String: String] = [:]
    var customItemNames: [String] = []
    var savedAt: Date
    /// The stop, by ID and by the name to say: its row may be gone when a
    /// route that left is spoken of.
    var stopID = ""
    var clientName = ""
    /// It says what was done: a service, something not on the list, or a
    /// change to a job recorded earlier on this run.
    var isWork = true
    var hasNotes = false
    /// The services ticked and the notes; nil in one written before they were
    /// kept here, which has them on its stop alone.
    var services: [String]?
    var notes: String?
    /// Chosen here and in no report yet. Their pictures are files beside this
    /// one (`CrewHelperFiles.draftPicturesFolder`).
    var photos: [CrewJobPhoto] = []
    /// What a report took from the stop, once one has; nil until then.
    var used: Used?
    /// A later save came once the route had left the stop: its helper was
    /// told that it won't be sent, and what it said isn't kept.
    var isMissed = false
    /// The stop was done by then, each time: that is why.
    var missedWasDone = true
    /// How many photos were new on it.
    var missedPhotos = 0

    /// The stop keeps these after the visit they tell of.
    struct Used: Codable, Equatable {
        var services: [String] = []
        var notes = ""
    }

    /// Something is lost if the stop is never done. One marked as used with
    /// no report here was undone, and the mark couldn't be taken off.
    func isEntered(hasReport: Bool) -> Bool { (isWork || hasNotes || !photos.isEmpty) && (used == nil || !hasReport) }

    /// Its photos aside, whether it says anything that `report` doesn't.
    func saysMore(than report: CrewStopReport) -> Bool {
        services.map { Set($0) != Set(report.completedServiceIDs) } ?? false || quantities != report.quantitiesByService
            || customItemNames != report.customItemNames || notes.map { $0 != report.notes } ?? false
    }
}

nonisolated extension CrewJobDraft {
    /// Read field by field, as `CrewOutboxEntry` is: all the drafts are in
    /// one file, and one written before a field was added costs none of them.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        quantities = try container.decodeIfPresent([String: String].self, forKey: .quantities) ?? [:]
        customItemNames = try container.decodeIfPresent([String].self, forKey: .customItemNames) ?? []
        savedAt = try container.decodeIfPresent(Date.self, forKey: .savedAt) ?? .distantPast
        stopID = try container.decodeIfPresent(String.self, forKey: .stopID) ?? ""
        clientName = try container.decodeIfPresent(String.self, forKey: .clientName) ?? ""
        isWork = try container.decodeIfPresent(Bool.self, forKey: .isWork) ?? true
        hasNotes = try container.decodeIfPresent(Bool.self, forKey: .hasNotes) ?? false
        used = try container.decodeIfPresent(Used.self, forKey: .used)
        isMissed = try container.decodeIfPresent(Bool.self, forKey: .isMissed) ?? false
        services = try container.decodeIfPresent([String].self, forKey: .services)
        notes = try container.decodeIfPresent(String.self, forKey: .notes)
        photos = try container.decodeIfPresent([CrewJobPhoto].self, forKey: .photos) ?? []
        missedWasDone = try container.decodeIfPresent(Bool.self, forKey: .missedWasDone) ?? true
        missedPhotos = try container.decodeIfPresent(Int.self, forKey: .missedPhotos) ?? 0
    }
}

/// What Record Job was told on this visit to a stop. The one rule for what
/// Done adds, on the button and in the report, and for whether the stop may
/// still be passed.
struct CrewVisitWork {
    /// Record Job's last save here; nil when it wasn't saved on this visit.
    let draft: CrewJobDraft?
    private let isTicked: Bool
    /// An earlier visit on this run has a done report.
    private let isDoneBefore: Bool

    init(at stop: RouteStop, draft: CrewJobDraft?, isDoneBefore: Bool = false) {
        self.draft = draft
        self.isDoneBefore = isDoneBefore
        isTicked = !(draft?.services ?? stop.completedServiceIDs).isEmpty
    }

    /// `startedAt`: when the stop became current. A save that a report took
    /// belongs to an earlier visit, once the route has moved on and come back.
    init(at stop: RouteStop, run: UUID?, startedAt: Date?, outbox: CrewOutbox) {
        let name = CrewStopReport.recordName(runID: run?.uuidString ?? "", stopID: stop.id.uuidString)
        let earlier = outbox.entry(named: name).flatMap { $0.isMovedPast(startedAt: startedAt) ? $0.report : nil }
        let draft = outbox.draft(for: name).flatMap { $0.used != nil && earlier != nil ? nil : $0 }
        self.init(at: stop, draft: draft, isDoneBefore: earlier?.outcome == .done)
    }

    /// Nobody has said what was done. A note alone doesn't, nor does a photo.
    private var saysNothing: Bool { !isTicked && draft?.isWork != true }
    /// Done records the expected services only while nobody has said what
    /// was done, on this visit or an earlier one.
    var takesExpectedServices: Bool { saysNothing && !isDoneBefore }
    /// Can't Service and Below Trigger would drop work entered here. A note
    /// goes in their report too, and photos go with it.
    var mayPass: Bool { saysNothing }

    /// Puts what was entered on the stop's own row, where the report is made
    /// from: a stop taken off the route and put back comes with neither.
    func putBack(on stop: RouteStop) {
        if let services = draft?.services { stop.completedServiceIDs = services }
        if let notes = draft?.notes { stop.completedNotes = notes }
    }
}

extension CrewOutboxEntry {
    /// Whether the route had moved on from the stop after this was written,
    /// and has come back to it since. Its timer starts again then; it goes on
    /// from the same start when PlowR was ended between writing the report
    /// and saving that the route moved on.
    func isMovedPast(startedAt: Date?) -> Bool {
        report?.startedAt != startedAt.map { CrewValue.wholeMilliseconds($0) }
    }
}

/// Record Job's form, as values: what was done at a stop, with no price.
nonisolated struct CrewJobForm: Equatable {
    /// A service on the form. Made from the catalog without its price.
    struct Service: Equatable, Identifiable {
        let id: String
        let name: String
        /// "bags", for a service counted in units; nil for any other.
        let unitLabel: String?
    }

    /// Expected first, then the rest of the active catalog.
    let services: [Service]
    private(set) var ticked: [String]
    var quantities: [String: String]
    private(set) var customItemNames: [String]
    /// Typed under Something Else and not added to the list yet.
    var newItem = ""
    var notes: String
    /// In the order they were added.
    private(set) var photos: [CrewJobPhoto]
    /// Library photos picked and still being read, by an ID of their own.
    private(set) var arrivals: [UUID] = []
    var arriving: Int { arrivals.count }
    /// Photos that couldn't be added, until the next is.
    private(set) var notAdded = 0
    /// Of the photos in the outbox: those taken off here, and those given
    /// another label.
    private(set) var removed: [String] = []
    private(set) var relabeled: Set<String> = []

    init(services: [Service], ticked: [String], quantities: [String: String], customItemNames: [String], notes: String,
         photos: [CrewJobPhoto] = []) {
        self.photos = photos
        self.services = services
        self.ticked = ticked
        self.quantities = quantities
        self.customItemNames = customItemNames
        self.notes = notes
    }

    /// From a report made before.
    init(services: [Service], report: CrewStopReport, photos: [CrewJobPhoto] = []) {
        self.init(services: services, ticked: report.completedServiceIDs, quantities: report.quantitiesByService,
                  customItemNames: report.customItemNames, notes: report.notes, photos: photos)
    }

    // MARK: Photos

    /// How many more the job may have.
    var photosLeft: Int { max(0, CrewJobPhoto.atMost - photos.count - arriving) }

    /// `count` were picked, and are being read.
    @discardableResult
    mutating func expectPhotos(_ count: Int) -> [UUID] {
        let new = (0..<count).map { _ in UUID() }
        arrivals += new
        notAdded = 0
        return new
    }

    /// Not waited for any more: that one, or all.
    mutating func stopWaiting(for id: UUID? = nil) {
        arrivals.removeAll { id == nil || $0 == id }
    }

    /// The one expected as `id`, or the first; nil: it couldn't be read. One
    /// not waited for any more is left out.
    mutating func arrived(_ photo: CrewJobPhoto?, as id: UUID? = nil) {
        if let id, !arrivals.contains(id) { return }
        if let id = id ?? arrivals.first { stopWaiting(for: id) }
        guard let photo, photos.count < CrewJobPhoto.atMost else {
            notAdded += 1
            return
        }
        photos.append(photo)
    }

    mutating func removePhoto(_ id: String) {
        guard let photo = photos.first(where: { $0.id == id }) else { return }
        photos.removeAll { $0.id == id }
        if photo.isReported { removed.append(id) }
    }

    mutating func setLabel(_ label: String, ofPhoto id: String) {
        guard let index = photos.firstIndex(where: { $0.id == id }), photos[index].label != label else { return }
        photos[index].label = label
        if photos[index].isReported { relabeled.insert(id) }
    }

    /// Those on it that weren't on `opened`, with any still being read.
    func newPhotos(since opened: CrewJobForm) -> Int {
        let known = Set(opened.photos.map(\.id))
        return photos.filter { !known.contains($0.id) }.count + arriving
    }

    /// The form's services: the active ones, those in `expected` first, and
    /// any in `kept` (ticked before) whatever the catalog says of them now.
    @MainActor
    static func services(_ catalog: [ServiceItem], expected: [String], kept: [String]) -> [Service] {
        let shown = catalog.filter { $0.isActive || kept.contains($0.id.uuidString) }
            .sorted { ($0.sortOrder, $0.name) < ($1.sortOrder, $1.name) }
        let first = shown.filter { expected.contains($0.id.uuidString) }
        let rest = shown.filter { !expected.contains($0.id.uuidString) }
        return (first + rest).map { item in
            let unit = item.unitLabel.trimmingCharacters(in: .whitespaces)
            return Service(id: item.id.uuidString, name: item.name,
                           unitLabel: item.unitType == "perUnit" ? (unit.isEmpty ? "units" : unit) : nil)
        }
    }

    func isTicked(_ service: Service) -> Bool { ticked.contains(service.id) }

    mutating func toggle(_ service: Service) {
        if let index = ticked.firstIndex(of: service.id) {
            ticked.remove(at: index)
        } else {
            ticked.append(service.id)
        }
    }

    mutating func addNewItem() {
        let name = newItem.trimmingCharacters(in: .whitespacesAndNewlines)
        newItem = ""
        guard !name.isEmpty, !customItemNames.contains(name) else { return }
        customItemNames.append(name)
    }

    mutating func removeItem(_ name: String) { customItemNames.removeAll { $0 == name } }

    /// As Save takes it: a name still being typed counts, and a count is
    /// kept only for a service that is ticked and counted.
    var saved: CrewJobForm {
        var form = self
        form.addNewItem()
        let counted = Set(services.filter { $0.unitLabel != nil }.map(\.id))
        form.quantities = quantities
            .mapValues { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { id, count in !count.isEmpty && ticked.contains(id) && counted.contains(id) }
        form.notes = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        return form
    }

    /// Both as Save takes them.
    func saysTheSame(as other: CrewJobForm) -> Bool {
        let (one, two) = (saved, other.saved)
        return Set(one.ticked) == Set(two.ticked) && one.quantities == two.quantities
            && one.customItemNames == two.customItemNames && one.notes == two.notes
            && one.photos == two.photos && one.arriving == two.arriving
    }

    /// Cancel asks first: something entered since `opened` would be lost.
    func asksToDiscard(since opened: CrewJobForm) -> Bool { !saysTheSame(as: opened) }

    func apply(to report: inout CrewStopReport) {
        let form = saved
        // A name in the report already stays, whatever the catalog says now.
        if form.ticked != report.completedServiceIDs {
            let listed = Dictionary(form.services.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
            report.serviceNames = report.names(of: form.ticked, catalog: listed)
        }
        report.completedServiceIDs = form.ticked
        report.quantities = form.ticked.map { form.quantities[$0] ?? "" }
        report.customItemNames = form.customItemNames
        report.notes = form.notes
    }
}

nonisolated extension CrewStopReport {
    /// What `services` are called, for `serviceNames`: as this report has
    /// them, else as `catalog` does.
    func names(of services: [String], catalog: [String: String]) -> [String] {
        let known = Dictionary(zip(completedServiceIDs, serviceNames), uniquingKeysWith: { first, _ in first }).filter { !$0.value.isEmpty }
        return services.map { known[$0] ?? catalog[$0] ?? "" }
    }

    var quantitiesByService: [String: String] {
        Dictionary(zip(completedServiceIDs, quantities), uniquingKeysWith: { first, _ in first }).filter { !$0.value.isEmpty }
    }
}

/// The jobs entered in Record Job and not done, by their stops' names, each
/// with how many photos go with it (`CrewOutbox.said`).
struct CrewEnteredJobs: Hashable {
    /// At stops still ahead, in the route's order.
    var ahead: [String] = []
    /// At stops the route is past without doing them: the business moved them.
    var behind: [String] = []
    /// At stops that left the route: they can't be finished any more.
    var removed: [String] = []
    /// At stops already done when Record Job was saved: the job recorded
    /// there is sent without these. Photos that came too late at a stop
    /// ahead again (Undo) too: finishing it doesn't send them.
    var tooLate: [String] = []
    /// What was saved while the route wasn't at the stop, which is done now
    /// or ahead again: sent with nothing.
    var late: [String] = []
}

extension ActiveRouteStore {
    /// The stops ahead with a job entered in Record Job and not done.
    func stopsEntered(in outbox: CrewOutbox) -> [RouteStop] {
        guard let runID else { return [] }
        let entered = Set(outbox.enteredNotDone(run: runID).map(\.stopID))
        return entered.isEmpty ? [] : stopsAhead.filter { entered.contains($0.id.uuidString) }
    }

    /// Every such job of the run, wherever its stop is now. `withOpen`: what
    /// Record Job says and hasn't saved too, for a run that ends under it.
    func jobsEntered(in outbox: CrewOutbox, withOpen: Bool = false) -> CrewEnteredJobs {
        guard let runID else { return CrewEnteredJobs() }
        let drafts = outbox.enteredNotDone(run: runID)
        let missed = outbox.missed(run: runID)
        let open = withOpen ? outbox.unsavedOpenJob(run: runID) : nil
        guard !drafts.isEmpty || !missed.notDone.isEmpty || !missed.done.isEmpty || open != nil else { return CrewEnteredJobs() }
        let onRoute = Set(sortedStops.map(\.id.uuidString))
        let ahead = stopsEntered(in: outbox)
        let aheadIDs = Set(ahead.map(\.id.uuidString))
        let byStop = Dictionary(drafts.map { ($0.stopID, $0) }, uniquingKeysWith: { first, _ in first })
        func names(_ drafts: [CrewJobDraft], isMissed: Bool = false, _ isWanted: (String) -> Bool) -> [String] {
            drafts.filter { isWanted($0.stopID) }.map { outbox.said($0, isMissed: isMissed, withOpen: withOpen) }
        }
        var jobs = CrewEnteredJobs(
            ahead: ahead.compactMap { byStop[$0.id.uuidString] }.map { outbox.said($0, isAhead: true, withOpen: withOpen) },
            behind: names(drafts) { !aheadIDs.contains($0) && onRoute.contains($0) }
                + names(missed.notDone, isMissed: true) { onRoute.contains($0) },
            removed: names(drafts) { !onRoute.contains($0) } + names(missed.notDone, isMissed: true) { !onRoute.contains($0) },
            tooLate: names(missed.done.filter(\.missedWasDone), isMissed: true) { _ in true }
                + photosTooLateAhead(in: outbox).filter(\.missedWasDone).map { outbox.said($0, isMissed: true) },
            late: names(missed.done.filter { !$0.missedWasDone }, isMissed: true) { _ in true }
                + photosTooLateAhead(in: outbox).filter { !$0.missedWasDone }.map { outbox.said($0, isMissed: true) })
        if let (job, isDone) = open {
            let name = CrewRunCopy.job(at: job.clientName, photos: job.newPhotoCount)
            if isDone {
                jobs.tooLate.append(name)
            } else if !onRoute.contains(job.id.uuidString) {
                jobs.removed.append(name)
            } else if isBehindCurrentStop(job.id) {
                jobs.behind.append(name)
            } else {
                jobs.ahead.append(name)
            }
        }
        return jobs
    }

    /// The jobs entered at stops ahead that photos came too late for.
    private func photosTooLateAhead(in outbox: CrewOutbox) -> [CrewJobDraft] {
        guard let runID else { return [] }
        let ahead = Set(stopsAhead.map(\.id.uuidString))
        return outbox.enteredNotDone(run: runID).filter { $0.missedPhotos > 0 && ahead.contains($0.stopID) }
    }

    /// The stops of `CrewEnteredJobs.tooLate`, in its order, with
    /// `withOpen`: the run is about to end.
    func stopsTooLate(in outbox: CrewOutbox) -> [String] {
        guard let runID else { return [] }
        let open = outbox.unsavedOpenJob(run: runID).flatMap { $0.isDone ? $0.job.id.uuidString : nil }
        return (outbox.missed(run: runID).done + photosTooLateAhead(in: outbox)).filter(\.missedWasDone).map(\.stopID)
            + [open].compactMap { $0 }
    }

    /// Those of `CrewEnteredJobs.late`, likewise.
    func stopsLate(in outbox: CrewOutbox) -> [String] {
        guard let runID else { return [] }
        return (outbox.missed(run: runID).done + photosTooLateAhead(in: outbox)).filter { !$0.missedWasDone }.map(\.stopID)
    }
}

/// Record Job, open at the stop the route is at: the stop by ID and name, as
/// its row may be gone by Save, and the form as it opened and as it is now.
@MainActor
@Observable
final class CrewJobAtStop: Identifiable {
    nonisolated let id: UUID
    let run: UUID?
    let clientName: String
    private(set) var opened: CrewJobForm
    var form: CrewJobForm
    /// The business had the stop's job when it opened: to look at only.
    let isReceived: Bool

    /// What the form says now is kept: only what comes after is new.
    func wasKept() {
        opened = form
        opened.stopWaiting()
    }

    var isChanged: Bool { !form.saysTheSame(as: opened) }
    /// Photos no save has: the others were entered or sent before.
    var newPhotoCount: Int { form.newPhotos(since: opened) }

    init(at stop: RouteStop, run: UUID?, catalog: [ServiceItem], outbox: CrewOutbox) {
        id = stop.id
        self.run = run
        clientName = stop.clientName
        isReceived = outbox.isWithBusiness(stop.id, run: run)
        let form = CrewJobSaving.form(for: stop, run: run, catalog: catalog, outbox: outbox)
        opened = form
        self.form = form
    }
}

/// Record Job, open on a job already recorded (the recap): kept by the
/// outbox, so that a crew ending under it saves what it can and names the rest.
@MainActor
@Observable
final class CrewRecordedJob: Identifiable {
    /// The report's name.
    nonisolated let id: String
    let stopID: String
    let clientName: String
    let opened: CrewJobForm
    var form: CrewJobForm
    let isReceived: Bool

    var isChanged: Bool { !form.saysTheSame(as: opened) }

    init(id: String, stopID: String, clientName: String, form: CrewJobForm, isReceived: Bool) {
        self.id = id
        self.stopID = stopID
        self.clientName = clientName
        opened = form
        self.isReceived = isReceived
        self.form = form
    }
}

/// Record Job's saves: at the stop the route is at, and on a job already
/// recorded.
@MainActor
enum CrewJobSaving {
    enum Outcome: Equatable {
        case saved
        /// Not the stop the route is at any more: what was entered isn't
        /// kept, and `jobsEntered` names the stop, or `enteredAtEnd` once
        /// the run is over.
        case stopChanged
        /// The same, as the stop was done while the form was open (Siri or
        /// Control Center).
        case stopDone
        /// It couldn't be written on this phone.
        case notSaved
        /// The business has the job: its office changes it from now on.
        case received
        /// Saved, but for a photo taken off or given another label, which
        /// iCloud has by now, or may have.
        case photoStays
    }

    /// What the form opens with at `stop`: what was entered on this visit,
    /// else what an earlier one on this run recorded.
    static func form(for stop: RouteStop, run: UUID?, catalog: [ServiceItem], outbox: CrewOutbox) -> CrewJobForm {
        let name = CrewStopReport.recordName(runID: run?.uuidString ?? "", stopID: stop.id.uuidString)
        let earlier = outbox.entry(named: name)?.report.flatMap { $0.outcome == .done ? $0 : nil }
        // One a report took is in that report, with any change made since.
        let draft = outbox.draft(for: name).flatMap { $0.used != nil && earlier != nil ? nil : $0 }
        let recorded = draft == nil ? earlier : nil
        let ticked = recorded?.completedServiceIDs ?? draft?.services ?? stop.completedServiceIDs
        // Those with no report are what a try cut short left, and still here.
        let reported = outbox.entry(named: name) == nil ? [] : outbox.jobPhotos(of: name)
        let entered = (draft?.photos ?? []).filter { photo in !reported.contains { $0.id == photo.id } }
        return CrewJobForm(
            services: CrewJobForm.services(catalog, expected: StopServices.expected(for: stop, client: nil), kept: ticked),
            ticked: ticked, quantities: draft?.quantities ?? recorded?.quantitiesByService ?? [:],
            customItemNames: draft?.customItemNames ?? recorded?.customItemNames ?? [],
            notes: recorded?.notes ?? draft?.notes ?? stop.completedNotes, photos: reported + entered)
    }

    /// Kept for Done, which writes the report. The file first: nothing is
    /// shown as entered that isn't on the phone.
    static func save(_ form: CrewJobForm, in job: CrewJobAtStop, store: ActiveRouteStore, outbox: CrewOutbox) -> Outcome {
        store.validate()
        let isChanged = !form.saysTheSame(as: job.opened)
        func isDone(_ run: UUID) -> Bool {
            outbox.entry(named: CrewStopReport.recordName(runID: run.uuidString, stopID: job.id.uuidString))?.report?.outcome == .done
        }
        // Another run than it was opened on: that one is over too.
        guard let run = store.runID, run == job.run else {
            if isChanged {
                outbox.noteAtEnd(job, photos: form.newPhotos(since: job.opened), isDone: job.run.map(isDone) ?? false)
            }
            return .stopChanged
        }
        let name = CrewStopReport.recordName(runID: run.uuidString, stopID: job.id.uuidString)
        guard let stop = store.currentStop, stop.id == job.id else {
            // With nothing changed on the form, nothing is lost.
            if isChanged {
                do {
                    try outbox.noteMissed(name, stopID: job.id.uuidString, clientName: job.clientName, at: store.currentTime,
                                          photos: form.newPhotos(since: job.opened), wasDone: isDone(run))
                } catch {
                    return .notSaved
                }
            }
            // The business can move a stop behind the route with nothing done there.
            return store.isBehindCurrentStop(job.id) && isDone(run) ? .stopDone : .stopChanged
        }
        // The business got the job while the form was open.
        if outbox.isWithBusiness(job.id, run: run) {
            guard isChanged else { return .received }
            do {
                try outbox.noteMissed(name, stopID: job.id.uuidString, clientName: job.clientName, at: store.currentTime,
                                      photos: form.newPhotos(since: job.opened))
            } catch {
                return .notSaved
            }
            return .received
        }
        let form = form.saved
        do {
            try outbox.save(draft(form, of: job, isDone: isDone(run), at: store.currentTime), for: name)
        } catch {
            return .notSaved
        }
        stop.completedServiceIDs = form.ticked
        stop.completedNotes = form.notes
        do { try stop.modelContext?.save() } catch { return .notSaved }
        return changeReportedPhotos(form, of: name, outbox: outbox)
    }

    private static func draft(_ form: CrewJobForm, of job: CrewJobAtStop, isDone: Bool, at time: Date) -> CrewJobDraft {
        CrewJobDraft(quantities: form.quantities, customItemNames: form.customItemNames, savedAt: time,
                     stopID: job.id.uuidString, clientName: job.clientName,
                     isWork: !form.ticked.isEmpty || !form.customItemNames.isEmpty || isDone,
                     hasNotes: !form.notes.isEmpty, services: form.ticked, notes: form.notes,
                     photos: form.photos.filter { !$0.isReported })
    }

    /// Save, with nobody to tap it: the stop is done from outside PlowR, or
    /// the copy closes. A photo still being read stays new on the form while
    /// that is open; closed, it is noted as late (`keepOpenWork`).
    static func keep(_ job: CrewJobAtStop, isDone: Bool, at time: Date, outbox: CrewOutbox) throws {
        guard let run = job.run else { throw CrewOutboxRefusal.notThere }
        let name = CrewStopReport.recordName(runID: run.uuidString, stopID: job.id.uuidString)
        // Too late, where the business has the job.
        if outbox.isWithBusiness(job.id, run: run) {
            if job.isChanged {
                try outbox.noteMissed(name, stopID: job.id.uuidString, clientName: job.clientName, at: time,
                                      photos: job.newPhotoCount - job.form.arriving)
            }
            return job.wasKept()
        }
        let form = job.form.saved
        try outbox.save(draft(form, of: job, isDone: isDone, at: time), for: name)
        guard changeReportedPhotos(form, of: name, outbox: outbox) != .notSaved else { throw CrewOutboxRefusal.notThere }
        job.wasKept()
    }

    /// What the form did to photos in the outbox already. At once, at a stop
    /// done before too: one taken off shouldn't be sent meanwhile.
    private static func changeReportedPhotos(_ form: CrewJobForm, of name: String, outbox: CrewOutbox) -> Outcome {
        guard !form.removed.isEmpty || !form.relabeled.isEmpty else { return .saved }
        guard let writer = outbox.entry(named: name)?.writer else { return .notSaved }
        var stays = false
        func change(_ work: () throws -> Void) -> Bool {
            do { try work() } catch CrewOutboxRefusal.alreadySent { stays = true } catch { return false }
            return true
        }
        var isSaved = true
        for id in form.removed where !change({ try outbox.removePhoto(id, by: writer) }) { isSaved = false }
        for photo in form.photos where form.relabeled.contains(photo.id) {
            if !change({ try outbox.setLabel(photo.label, ofPhoto: photo.id, by: writer) }) { isSaved = false }
        }
        return !isSaved ? .notSaved : stays ? .photoStays : .saved
    }

    /// A change to a job recorded before, sent again if it had been.
    static func save(_ form: CrewJobForm, to name: String, outbox: CrewOutbox) -> Outcome {
        guard let writer = outbox.entry(named: name)?.writer else { return .notSaved }
        // The photos first, and off again if the rest can't be written: the
        // form is still open then, and has them.
        var added: [String] = []
        do {
            // One here already is from this form's last try.
            for photo in form.photos
            where !photo.isReported && outbox.entry(named: CrewRecordType.photo.name(photo.id)) == nil {
                guard let picture = photo.picture else { throw CrewOutboxRefusal.notThere }
                try outbox.add(photo.record(for: name), picture: picture, by: writer, replacing: form.removed)
                added.append(CrewRecordType.photo.name(photo.id))
            }
            try outbox.edit(report: name, by: writer) { form.apply(to: &$0) }
        } catch {
            outbox.withdraw(photos: added)
            return error as? CrewOutboxRefusal == .received ? .received : .notSaved
        }
        outbox.clearMissed(name)
        let outcome = changeReportedPhotos(form, of: name, outbox: outbox)
        if outcome == .notSaved { outbox.withdraw(photos: added) }
        return outcome
    }
}
