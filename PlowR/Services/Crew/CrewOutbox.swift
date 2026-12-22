import Foundation
import OSLog

/// Who recorded a piece of work, and for which crew: on every file of the
/// outbox, and the only one it may ever be sent as. None until iCloud has
/// said who this person is (`CrewMembership.memberID`).
nonisolated struct CrewWriter: Equatable {
    var zone: CrewZoneIdentity
    var memberID: String
    var memberName: String

    init(zone: CrewZoneIdentity, memberID: String, memberName: String) {
        self.zone = zone
        self.memberID = memberID
        self.memberName = memberName
    }

    init?(_ membership: CrewMembership?) {
        guard let membership, !membership.memberID.isEmpty else { return nil }
        self.init(zone: membership.zone, memberID: membership.memberID, memberName: membership.memberName)
    }
}

/// One record this phone made for the business: a run, a stop's report, or a
/// photo, with how far it has got. One file each (`outbox/<record name>.json`),
/// so a damaged one costs one record.
nonisolated struct CrewOutboxEntry: Codable, Equatable {
    enum State: String, Codable {
        /// Just completed: Undo can still take it back, until `heldUntil`.
        case held
        case waiting
        /// iCloud handed the record back as saved, just as it is here.
        case sent
        /// The business's PlowR took it in: it isn't changed from here again.
        case received
    }

    var record: CrewStoredRecord
    var state: State
    var heldUntil: Date?
    /// The crew and the person it was made for (`CrewWriter`).
    var zone: CrewZoneIdentity
    var memberID: String
    var madeAt: Date
    var sentAt: Date?
    /// The business's receipt came. The state follows once nothing newer waits.
    var receivedAt: Date?
    /// iCloud's own bookkeeping for the record, once it was saved: needed to
    /// save it again (`CrewCloudRecord.systemFields`).
    var systemFields: Data?
    /// Why iCloud didn't take it when it was last sent. Such work isn't
    /// queued again by every change here, only when PlowR is opened, the
    /// routes are read, or someone asks.
    var problem: Problem?
    /// How often iCloud refused a photo as too large: at `tooLargeAtMost`
    /// it isn't tried again.
    var tooLargeCount = 0
    /// A photo whose picture is no longer on the phone: there is nothing to send.
    var pictureIsGone = false
    /// When the business took in the version of this report that this one
    /// replaced, a pass (`CrewOutbox.save`): that receipt isn't for this one.
    var passReceivedAt: Date?
    /// It replaced a pass, and iCloud hasn't confirmed it yet: a receipt
    /// that comes now is for the pass.
    var replacesPass = false
    /// A photo that can't be sent, and the helper has seen that it wasn't.
    /// Until then it keeps its report, which says whose place it was of.
    var isToldNotSent = false

    enum Problem: String, Codable {
        case ownersICloudFull, notPermitted, couldNotSend
    }

    static let tooLargeAtMost = 2
    var isGivenUp: Bool { !isConfirmed && (pictureIsGone || tooLargeCount >= Self.tooLargeAtMost) }

    var name: String { record.name }
    var run: CrewRun? { try? CrewRun(record: record.record) }
    var report: CrewStopReport? { try? CrewStopReport(record: record.record) }
    var photo: CrewPhoto? { try? CrewPhoto(record: record.record) }

    func isHeld(at now: Date) -> Bool {
        guard state == .held, let heldUntil else { return false }
        return now <= heldUntil
    }

    /// iCloud has it as it stands. Anything else is this phone's only copy.
    var isConfirmed: Bool { state == .sent || state == .received }

    var writer: CrewWriter {
        CrewWriter(zone: zone, memberID: memberID, memberName: run?.memberName ?? report?.memberName ?? "")
    }

    func isBy(_ writer: CrewWriter) -> Bool { zone == writer.zone && memberID == writer.memberID }

    /// Where it stands, for the helper.
    enum Status: Equatable { case held, waiting, sent, received, notSent }

    /// "Not sent" is work iCloud hasn't confirmed, made for another crew or
    /// as another person than this phone is on now: back on that crew as
    /// that person, it is waiting again. While who this is isn't known yet,
    /// it waits. A photo iCloud won't take is "not sent" too, and so is one
    /// with no report to go with (`CrewOutbox.status(of:on:)`, which asks).
    func status(on membership: CrewMembership?, at now: Date, hasItsReport: Bool = true) -> Status {
        switch state {
        case .sent: return .sent
        case .received: return .received
        case .held, .waiting:
            guard !isGivenUp, hasItsReport, let membership, membership.zone == zone,
                  membership.memberID.isEmpty || membership.memberID == memberID else { return .notSent }
            return isHeld(at: now) ? .held : .waiting
        }
    }
}

/// Why the outbox didn't take something. A file that can't be written throws
/// its own error.
nonisolated enum CrewOutboxRefusal: Error, Equatable {
    /// Made by another person, or for another crew, than its writer.
    case notTheWritersOwn
    /// The business has it.
    case received
    case notThere
    /// A photo iCloud has: a helper's phone never deletes there.
    case alreadySent
    /// The report has as many photos as it may (`CrewOutbox.photosAtMost`).
    case tooManyPhotos
    case badName
}

nonisolated extension CrewOutboxEntry {
    /// Read field by field, as `CrewMembership` is: a file written before a
    /// field was added is still a job. Whose it is and the record itself
    /// have no default.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        record = try container.decode(CrewStoredRecord.self, forKey: .record)
        zone = try container.decode(CrewZoneIdentity.self, forKey: .zone)
        memberID = try container.decode(String.self, forKey: .memberID)
        state = try container.decodeIfPresent(State.self, forKey: .state) ?? .waiting
        heldUntil = try container.decodeIfPresent(Date.self, forKey: .heldUntil)
        madeAt = try container.decodeIfPresent(Date.self, forKey: .madeAt) ?? .distantPast
        sentAt = try container.decodeIfPresent(Date.self, forKey: .sentAt)
        receivedAt = try container.decodeIfPresent(Date.self, forKey: .receivedAt)
        systemFields = try container.decodeIfPresent(Data.self, forKey: .systemFields)
        problem = try? container.decodeIfPresent(Problem.self, forKey: .problem)
        tooLargeCount = try container.decodeIfPresent(Int.self, forKey: .tooLargeCount) ?? 0
        pictureIsGone = try container.decodeIfPresent(Bool.self, forKey: .pictureIsGone) ?? false
        passReceivedAt = try container.decodeIfPresent(Date.self, forKey: .passReceivedAt)
        replacesPass = try container.decodeIfPresent(Bool.self, forKey: .replacesPass) ?? false
        isToldNotSent = try container.decodeIfPresent(Bool.self, forKey: .isToldNotSent) ?? false
    }
}

// MARK: - The files

nonisolated extension CrewHelperFiles {
    private static let namesAllowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_")

    private func workFile(_ name: String) throws -> URL {
        guard !name.isEmpty, name.unicodeScalars.allSatisfy(Self.namesAllowed.contains) else { throw CrewOutboxRefusal.badName }
        return outboxFolder.appending(path: name + ".json")
    }

    func pictureFile(photoID: String) -> URL { picturesFolder.appending(path: photoID + ".jpg") }

    /// Nil when there is none, or it is damaged (it can be written again).
    /// Throws when it is there and can't be read now: nothing may replace it.
    func readWork(named name: String) throws -> CrewOutboxEntry? {
        let file = try workFile(name)
        guard fileManager.fileExists(atPath: file.path) else { return nil }
        let data = try readData(file)
        return try? JSONDecoder().decode(CrewOutboxEntry.self, from: data)
    }

    /// Everything that can be read, oldest first. A damaged file is left out,
    /// and left where it is.
    func readWork() -> [CrewOutboxEntry] {
        let files = (try? fileManager.contentsOfDirectory(at: outboxFolder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }
            .compactMap { try? JSONDecoder().decode(CrewOutboxEntry.self, from: readData($0)) }
            .sorted { ($0.madeAt, $0.name) < ($1.madeAt, $1.name) }
    }

    func save(_ entry: CrewOutboxEntry) throws {
        let file = try workFile(entry.name)
        try prepareOutbox()
        try writeWork(JSONEncoder().encode(entry), file)
    }

    /// The record's file, and a photo's picture.
    func removeWork(named name: String) throws {
        try removeIfPresent(workFile(name))
        if let photoID = CrewRecordType.photo.id(fromName: name) { try removeIfPresent(pictureFile(photoID: photoID)) }
    }

    /// An ending: what iCloud confirmed goes with the copy. A file that can't
    /// be read may be unsent work, so it stays, as unconfirmed work does.
    func removeConfirmedWork() throws {
        for entry in readWork() where entry.isConfirmed { try removeWork(named: entry.name) }
        removeStrayPictures()
    }

    /// Pictures with no record (PlowR was ended between the two), and any
    /// file whose name can't be a record's. One that can't be removed now is
    /// tried again next time; it never stops an ending.
    func removeStrayPictures() {
        let pictures = (try? fileManager.contentsOfDirectory(at: picturesFolder, includingPropertiesForKeys: nil)) ?? []
        for picture in pictures {
            let name = CrewRecordType.photo.name(picture.deletingPathExtension().lastPathComponent)
            if let file = try? workFile(name), fileManager.fileExists(atPath: file.path) { continue }
            try? removeIfPresent(picture)
        }
    }
}

// MARK: - The outbox

/// The work a helper records on this phone, kept until the business has it.
/// It takes only the three kinds of record a helper makes, each its writer's
/// own; it never reaches iCloud itself, and holds no price. Every change is
/// on disk when a call returns, or the call throws and nothing changed.
///
/// Work iCloud hasn't confirmed is removed only by the helper: Undo, taking
/// a photo off again, or an erase.
@Observable
final class CrewOutbox {
    /// Goes up with every change, so a screen reading the outbox follows it.
    private(set) var revision = 0
    @ObservationIgnored let files: CrewHelperFiles
    @ObservationIgnored private let now: () -> Date
    /// Called after every change (`CrewHelperSync` sends what it can).
    @ObservationIgnored var changed: () -> Void = {}
    /// Whether a record was handed to iCloud and its answer hasn't come
    /// (`CrewHelperSync`).
    @ObservationIgnored var isOnItsWay: (String) -> Bool = { _ in false }
    /// Runs that couldn't be written, the latest of each, by record name.
    @ObservationIgnored private var owed: [String: (run: CrewRun, writer: CrewWriter)] = [:]

    /// How long confirmed work stays listed on the phone.
    static let keepsSentWork: TimeInterval = 7 * 24 * 60 * 60
    /// Photos of one job: they are stored in the business's iCloud.
    static let photosAtMost = 6
    private static let log = Logger(subsystem: "Scoops.PlowR", category: "Crew")

    init(files: CrewHelperFiles, now: @escaping () -> Date = Date.init) {
        self.files = files
        self.now = now
    }

    // MARK: Record Job, before the stop is completed

    /// What was entered for the report `name`, if anything.
    func draft(for name: String) -> CrewJobDraft? {
        _ = revision
        return files.readDrafts()[name]
    }

    /// Kept until its run is over: Undo may bring the stop back.
    func save(_ draft: CrewJobDraft, for name: String) throws {
        var drafts = files.readDrafts()
        drafts[name] = draft
        try files.save(drafts)
        revision += 1
    }

    /// Notes that a report took the draft `name`, with what it took from the
    /// stop; nil takes that back (Undo).
    func markDraft(_ name: String, used: CrewJobDraft.Used?) {
        var drafts = files.readDrafts()
        guard drafts[name] != nil, drafts[name]?.used != used else { return }
        drafts[name]?.used = used
        do { try files.save(drafts) } catch { Self.log.error("A helper's entered job couldn't be marked") }
        revision += 1
    }

    /// The jobs entered on `run` that no report has taken, first entered
    /// first, whether or not their stops are still on the route.
    func enteredNotDone(run: UUID) -> [CrewJobDraft] {
        _ = revision
        return drafts(of: run).filter { $1.isEntered(hasReport: hasReport($0)) }.map(\.value).sorted { $0.savedAt < $1.savedAt }
    }

    /// Record Job was saved for the report `name` once the route had left the
    /// stop. What an earlier save there said stays.
    func noteMissed(_ name: String, stopID: String, clientName: String, at time: Date) throws {
        var draft = draft(for: name)
            ?? CrewJobDraft(savedAt: time, stopID: stopID, clientName: clientName, isWork: false, used: .init())
        draft.isMissed = true
        try save(draft, for: name)
    }

    /// Those of `run`, by whether their stop has a done report. Not one that
    /// `enteredNotDone` has already.
    func missed(run: UUID) -> (done: [CrewJobDraft], notDone: [CrewJobDraft]) {
        _ = revision
        let missed = drafts(of: run).filter { $1.isMissed && !$1.isEntered(hasReport: hasReport($0)) }
            .sorted { $0.value.savedAt < $1.value.savedAt }
        func isDone(_ name: String) -> Bool { entry(named: name)?.report?.outcome == .done }
        return (missed.filter { isDone($0.key) }.map(\.value), missed.filter { !isDone($0.key) }.map(\.value))
    }

    private func drafts(of run: UUID) -> [String: CrewJobDraft] {
        files.readDrafts().filter { $0 == CrewStopReport.recordName(runID: run.uuidString, stopID: $1.stopID) }
    }

    /// One that is there and can't be read now counts.
    private func hasReport(_ name: String) -> Bool {
        do { return try files.readWork(named: name) != nil } catch { return true }
    }

    /// Record Job, open at the stop the route is at; nil: closed. Kept here,
    /// not by the screen, so that a run ending under it can name its stop.
    var openJob: CrewJobAtStop?

    /// `openJob`, when `run` ending now loses what it says: nil with nothing
    /// changed on it, or with its stop named already for an earlier save.
    func unsavedOpenJob(run: UUID) -> (job: CrewJobAtStop, isDone: Bool)? {
        guard let job = openJob, job.isChanged else { return nil }
        let name = CrewStopReport.recordName(runID: run.uuidString, stopID: job.id.uuidString)
        if let draft = draft(for: name), draft.isMissed || draft.isEntered(hasReport: hasReport(name)) { return nil }
        return (job, entry(named: name)?.report?.outcome == .done)
    }

    /// The stops, by name, whose entered jobs went with the run that ended
    /// last, for a run its helper didn't end.
    @ObservationIgnored private(set) var enteredAtEnd: [String] = []
    /// Likewise, those saved when the stop was already done.
    @ObservationIgnored private(set) var tooLateAtEnd: [String] = []

    /// A run is over: what was entered and never done goes with it.
    func forgetDrafts(endingRun run: UUID) {
        let missed = missed(run: run)
        enteredAtEnd = (enteredNotDone(run: run) + missed.notDone).map(\.clientName)
        tooLateAtEnd = missed.done.map(\.clientName)
        if let open = unsavedOpenJob(run: run) { noteAtEnd(open.job.clientName, isDone: open.isDone) }
        forgetDrafts()
    }

    /// Also for a Save tapped with the run already over.
    func noteAtEnd(_ clientName: String, isDone: Bool) {
        guard !(enteredAtEnd + tooLateAtEnd).contains(clientName) else { return }
        if isDone { tooLateAtEnd.append(clientName) } else { enteredAtEnd.append(clientName) }
    }

    func forgetDrafts() {
        openJob = nil
        try? files.removeIfPresent(files.draftsFile)
        revision += 1
    }

    // MARK: Reading

    func entry(named name: String) -> CrewOutboxEntry? {
        _ = revision
        return try? files.readWork(named: name)
    }

    func entries() -> [CrewOutboxEntry] {
        _ = revision
        return files.readWork()
    }

    /// The photos of a report, by record name.
    func photos(of report: String) -> Set<String> {
        Set(entries().filter { $0.photo?.reportID == report }.map(\.name))
    }

    /// Where `entry` stands, for the helper: a photo by its report too.
    func status(of entry: CrewOutboxEntry, on membership: CrewMembership?) -> CrewOutboxEntry.Status {
        entry.status(on: membership, at: now(), hasItsReport: hasItsReport(entry) { self.entry(named: $0) })
    }

    /// A photo goes only with its report here, readable, and the same
    /// person's: without it, it never can. The one place that says so, for
    /// what is sent and for what is shown. True of any other record.
    private func hasItsReport(_ entry: CrewOutboxEntry, report: (String) -> CrewOutboxEntry?) -> Bool {
        guard entry.record.type == CrewRecordType.photo.rawValue else { return true }
        guard let photo = entry.photo, let its = report(photo.reportID) else { return false }
        return its.report != nil && its.isBy(entry.writer)
    }

    /// What may be sent as `writer`, in order: runs and reports, then
    /// photos. Never another crew's or person's, and nothing Undo can still
    /// take back. A photo only while its report is here too, and readable.
    func toSend(as writer: CrewWriter) -> [CrewOutboxEntry] {
        let time = now()
        let all = entries()
        let reports = Dictionary(all.filter { $0.report != nil }.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        let waiting = all.filter { isSendable($0, as: writer, at: time) { reports[$0] } }
        let isPhoto = { (entry: CrewOutboxEntry) in entry.record.type == CrewRecordType.photo.rawValue }
        return waiting.filter { !isPhoto($0) } + waiting.filter(isPhoto)
    }

    /// The same, for one name.
    func toSend(named name: String, as writer: CrewWriter) -> CrewOutboxEntry? {
        guard let entry = entry(named: name), isSendable(entry, as: writer, at: now(), report: { self.entry(named: $0) }) else {
            return nil
        }
        return entry
    }

    private func isSendable(_ entry: CrewOutboxEntry, as writer: CrewWriter, at time: Date,
                            report: (String) -> CrewOutboxEntry?) -> Bool {
        !entry.isConfirmed && !entry.isGivenUp && !entry.isHeld(at: time) && entry.isBy(writer)
            && hasItsReport(entry, report: report)
    }

    /// When the next report of `writer`'s that Undo can still take back may
    /// be sent; nil when none is held.
    func nextHoldEnds(as writer: CrewWriter) -> Date? {
        let time = now()
        return entries().filter { $0.isBy(writer) && $0.isHeld(at: time) }.compactMap(\.heldUntil).min()
    }

    /// A hold ran out: nothing on disk says so, but what may be sent changed.
    func holdEnded() { noteChange() }

    private func noteChange() {
        revision += 1
        changed()
    }

    // MARK: Recording

    func save(_ run: CrewRun, by writer: CrewWriter) throws {
        guard run.memberID == writer.memberID else { throw CrewOutboxRefusal.notTheWritersOwn }
        // Before writing, which writes what is owed too: this one is newer.
        owed[run.recordName] = nil
        try put(run.record, by: writer, heldUntil: nil)
    }

    /// As `save`, for a run, which nothing waits on: one that can't be
    /// written now (a full disk) is kept in memory and written with the next
    /// change here, or when PlowR is next opened.
    func keep(_ run: CrewRun, by writer: CrewWriter) {
        do {
            try save(run, by: writer)
        } catch is CrewOutboxRefusal {
            Self.log.error("A helper's run was refused")
        } catch {
            Self.log.error("A helper's run couldn't be stored yet")
            owed[run.recordName] = (run, writer)
        }
    }

    /// Writes the runs owed.
    func keepOwedRuns() {
        // Taken out first: each write that works comes back here.
        let runs = owed
        owed = [:]
        for (name, one) in runs where owed[name] == nil { keep(one.run, by: one.writer) }
    }

    /// An erase: nothing owed may be written back after it.
    func forgetOwedRuns() { owed = [:] }

    /// Ends every run left open here but `kept`, the one this phone would
    /// bring back: PlowR was ended before its last write got to the disk.
    /// It ended when it was last written about, as far as anyone can know.
    func endRunsLeftOpen(except kept: () -> UUID?) {
        let open = entries().filter { $0.run != nil && $0.run?.endedAt == nil && owed[$0.name] == nil }
        guard !open.isEmpty else { return }
        let keptName = kept().map { CrewRecordType.run.name($0.uuidString) }
        for entry in open where entry.name != keptName {
            guard var run = entry.run else { continue }
            run.endedAt = run.updatedAt
            keep(run, by: entry.writer)
        }
    }

    /// Returns the report that was there before for the same stop and run:
    /// the route came back to the stop, or PlowR was ended after writing it
    /// and before the route moved on.
    ///
    /// The business having it refuses a change, but for one: a stop it was
    /// told was passed, and is done after all. Work done is never left out,
    /// so the done report takes the pass's place and is sent.
    @discardableResult
    func save(_ report: CrewStopReport, by writer: CrewWriter, heldUntil: Date? = nil) throws -> CrewOutboxEntry? {
        guard report.memberID == writer.memberID else { throw CrewOutboxRefusal.notTheWritersOwn }
        return try put(report.record, by: writer, heldUntil: heldUntil, isDone: report.outcome == .done)
    }

    @discardableResult
    private func put(_ record: CrewRecord, by writer: CrewWriter, heldUntil: Date?,
                     isDone: Bool = false) throws -> CrewOutboxEntry? {
        let before = try files.readWork(named: record.name)
        let passed = isDone && before?.report.map { $0.outcome != .done } == true
        if let before { try check(before, for: writer, evenReceived: passed) }
        var entry = CrewOutboxEntry(record: CrewStoredRecord(record), state: heldUntil == nil ? .waiting : .held,
                                    heldUntil: heldUntil, zone: writer.zone, memberID: writer.memberID,
                                    madeAt: before?.madeAt ?? now())
        entry.systemFields = before?.systemFields
        entry.replacesPass = passed || before?.replacesPass == true
        entry.passReceivedAt = passed ? before?.receivedAt : before?.passReceivedAt
        try write(entry)
        return before
    }

    /// Changes a report made before. One iCloud has waits to be sent again;
    /// one still held stays held.
    func edit(report name: String, by writer: CrewWriter, _ change: (inout CrewStopReport) -> Void) throws {
        guard var entry = try files.readWork(named: name), let before = entry.report else { throw CrewOutboxRefusal.notThere }
        try check(entry, for: writer)
        var report = before
        change(&report)
        guard report != before else { return }
        guard report.recordName == name, report.memberID == writer.memberID else { throw CrewOutboxRefusal.notTheWritersOwn }
        entry.record = CrewStoredRecord(report.record)
        entry.problem = nil
        if entry.state == .sent {
            entry.state = .waiting
            entry.sentAt = nil
        }
        try write(entry)
    }

    /// A photo of a report here, with its picture (a JPEG), made no larger
    /// than the business's own job photos are (`PhotoSize`). At most
    /// `photosAtMost` for one report.
    func add(_ photo: CrewPhoto, picture: Data, by writer: CrewWriter) throws {
        guard let report = try files.readWork(named: photo.reportID), report.report != nil else { throw CrewOutboxRefusal.notThere }
        try check(report, for: writer)
        guard try files.readWork(named: photo.recordName) == nil else { throw CrewOutboxRefusal.alreadySent }
        guard photos(of: photo.reportID).count < Self.photosAtMost else { throw CrewOutboxRefusal.tooManyPhotos }
        let file = files.pictureFile(photoID: photo.photoID)
        try files.prepareOutbox()
        try files.writeWork(PhotoSize.shrunk(picture, .photo) ?? picture, file)
        do {
            try put(photo.record, by: writer, heldUntil: nil)
        } catch {
            try? files.removeIfPresent(file)
            throw error
        }
    }

    /// Takes off a photo iCloud never had. One on its way counts as there:
    /// taken off now, it could stay in iCloud with nothing here to say so.
    func removePhoto(_ photoID: String, by writer: CrewWriter) throws {
        guard let entry = try files.readWork(named: CrewRecordType.photo.name(photoID)) else { return }
        guard entry.isBy(writer) else { throw CrewOutboxRefusal.notTheWritersOwn }
        guard !entry.isConfirmed, entry.systemFields == nil, !isOnItsWay(entry.name) else {
            throw CrewOutboxRefusal.alreadySent
        }
        try files.removeWork(named: entry.name)
        noteChange()
    }

    /// Undo: takes the report of a completion back, and puts back `before`,
    /// the one it replaced, with what iCloud and the business said since.
    func withdraw(report name: String, restoring before: CrewOutboxEntry?) throws {
        let current = try files.readWork(named: name)
        guard current?.isConfirmed != true else { throw CrewOutboxRefusal.alreadySent }
        if var before {
            before.systemFields = current?.systemFields ?? before.systemFields
            before.receivedAt = current?.receivedAt ?? before.receivedAt ?? current?.passReceivedAt
            if before.state == .sent, before.receivedAt != nil { before.state = .received }
            try write(before)
        } else {
            try files.removeWork(named: name)
            noteChange()
        }
    }

    /// Nothing held can be undone any more (the route moved on, the run is
    /// over, or PlowR was opened again): it waits to be sent. One that can't
    /// be written now does so by itself when its time is up.
    func releaseHeld(except kept: String? = nil) {
        for var entry in files.readWork() where entry.state == .held && entry.name != kept {
            entry.state = .waiting
            entry.heldUntil = nil
            try? write(entry)
        }
    }

    private func check(_ entry: CrewOutboxEntry, for writer: CrewWriter, evenReceived: Bool = false) throws {
        guard entry.isBy(writer) else { throw CrewOutboxRefusal.notTheWritersOwn }
        guard evenReceived || (entry.state != .received && entry.receivedAt == nil) else { throw CrewOutboxRefusal.received }
    }

    private func write(_ entry: CrewOutboxEntry) throws {
        try files.save(entry)
        noteChange()
        // There is room again.
        if !owed.isEmpty { keepOwedRuns() }
    }

    // MARK: What iCloud and the business said

    /// iCloud handed `saved` back as saved. Changed here since it was sent,
    /// it still waits: only its bookkeeping is kept, for the next save.
    func confirm(_ saved: CrewRecord, systemFields: Data, as writer: CrewWriter) throws {
        guard var entry = try files.readWork(named: saved.name), entry.isBy(writer) else { return }
        entry.systemFields = systemFields
        entry.problem = nil
        if !entry.isConfirmed, !entry.isHeld(at: now()), entry.record.record.matchesServerCopy(saved) {
            entry.state = entry.receivedAt == nil ? .sent : .received
            entry.heldUntil = nil
            entry.sentAt = now()
            entry.replacesPass = false
        }
        try write(entry)
    }

    /// iCloud's bookkeeping for a record it has, and nothing more: it says
    /// neither that this version was saved nor that it wasn't. Nil: iCloud
    /// has no such record, so the next save makes it anew. False when there
    /// is no such work here.
    @discardableResult
    func keepBookkeeping(_ systemFields: Data?, named name: String, in zone: CrewZoneIdentity) throws -> Bool {
        guard var entry = try files.readWork(named: name), entry.zone == zone else { return false }
        guard entry.systemFields != systemFields else { return true }
        entry.systemFields = systemFields
        try write(entry)
        return true
    }

    /// iCloud didn't take it: it waits, and says why.
    func note(_ problem: CrewOutboxEntry.Problem, named name: String, as writer: CrewWriter) throws {
        guard var entry = try files.readWork(named: name), entry.isBy(writer), !entry.isConfirmed,
              entry.problem != problem else { return }
        entry.problem = problem
        try write(entry)
    }

    /// A photo's picture is gone from the phone: it can never be sent.
    func notePictureGone(named name: String, as writer: CrewWriter) throws {
        guard var entry = try files.readWork(named: name), entry.isBy(writer), !entry.isConfirmed,
              !entry.pictureIsGone else { return }
        entry.pictureIsGone = true
        entry.problem = .couldNotSend
        try write(entry)
    }

    /// The helper has seen, beside these reports, how many of their photos
    /// went: those that never can may go when their reports do (`tidy`).
    func noteToldNotSent(of reports: Set<String>) {
        for var entry in entries() where entry.isGivenUp && !entry.isToldNotSent {
            guard let photo = entry.photo, reports.contains(photo.reportID) else { continue }
            entry.isToldNotSent = true
            try? write(entry)
        }
    }

    /// iCloud refused a photo as too large. It is made smaller once; true
    /// when it should be sent again. Refused again, or no smaller, it isn't.
    func shrinkRefusedPhoto(named name: String, as writer: CrewWriter) throws -> Bool {
        guard var entry = try files.readWork(named: name), entry.isBy(writer), !entry.isConfirmed,
              let photo = entry.photo else { return false }
        entry.tooLargeCount += 1
        if !entry.isGivenUp {
            let file = files.pictureFile(photoID: photo.photoID)
            if let smaller = PhotoSize.smaller(try files.readData(file)) {
                try files.writeWork(smaller, file)
            } else {
                entry.tooLargeCount = CrewOutboxEntry.tooLargeAtMost
            }
        }
        try write(entry)
        return !entry.isGivenUp
    }

    /// The business's receipt for a report. A change still waiting here is
    /// sent first.
    func markReceived(report name: String, as writer: CrewWriter) throws {
        try markReceived(report: name, in: writer.zone, importedAt: now())
    }

    /// Whoever's report it is: the name is that one report's, and the
    /// business has it. `importedAt` is the receipt's own time: one for a
    /// pass this report has replaced since doesn't count for it.
    func markReceived(report name: String, in zone: CrewZoneIdentity, importedAt: Date) throws {
        guard var entry = try files.readWork(named: name), entry.report != nil, entry.zone == zone,
              entry.receivedAt == nil else { return }
        if entry.replacesPass {
            guard entry.passReceivedAt.map({ $0 < importedAt }) ?? true else { return }
            entry.passReceivedAt = importedAt
        } else {
            if let passReceivedAt = entry.passReceivedAt, importedAt <= passReceivedAt { return }
            entry.receivedAt = importedAt
            if entry.state == .sent { entry.state = .received }
        }
        try write(entry)
    }

    // MARK: Tidying

    /// Removes work iCloud confirmed `keepsSentWork` ago (a report not
    /// before its photos have gone too, or the helper has seen that they
    /// can't, and then with those), and the pictures of sent photos whose
    /// run has ended. Nothing else unconfirmed is touched.
    func tidy() {
        let time = now()
        let all = files.readWork()
        guard !all.isEmpty else { return }
        let byName = Dictionary(all.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        let photos = Dictionary(grouping: all.filter { !$0.isConfirmed && $0.photo != nil }, by: { $0.photo?.reportID ?? "" })
        for entry in all where entry.isConfirmed {
            if let sentAt = entry.sentAt, time.timeIntervalSince(sentAt) > Self.keepsSentWork,
               photos[entry.name, default: []].allSatisfy({ $0.isGivenUp && $0.isToldNotSent }) {
                for photo in photos[entry.name, default: []] { try? files.removeWork(named: photo.name) }
                try? files.removeWork(named: entry.name)
            } else if let photo = entry.photo, let runID = byName[photo.reportID]?.report?.runID,
                      byName[CrewRecordType.run.name(runID)]?.run?.endedAt != nil {
                try? files.removeIfPresent(files.pictureFile(photoID: photo.photoID))
            }
        }
        files.removeStrayPictures()
        noteChange()
    }
}
