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
    /// The latest version of the report the business said it took in, and
    /// when it did. Only that one or an older one reads as received.
    var receivedRevision: Int?
    var receivedAt: Date?
    /// That receipt says the business couldn't read it and made nothing of it: it
    /// isn't sent again, and reads as sent, never as received.
    var wasNotRead = false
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
    /// The last version of this report that was a pass, where a done one has
    /// taken its place (`CrewOutbox.save`): a receipt for that one or an
    /// older one doesn't say that the business has the job.
    var passRevision: Int?
    /// It replaced a pass, and iCloud hasn't confirmed it yet.
    var replacesPass = false
    /// iCloud has what it says, under an older number (Undo put it back):
    /// "sent" is true of it, and it still goes again, so that the business's
    /// receipt can name the version it is now.
    var isRenumbered = false
    /// A photo that can't be sent, and the helper has seen that it wasn't.
    /// Until then it keeps its report, which says whose place it was of.
    var isToldNotSent = false
    /// A photo handed to iCloud with no answer yet, on file so that PlowR
    /// ending meanwhile doesn't forget it: it may be in iCloud already.
    var isHandedOver = false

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

    /// There is something for iCloud to save, if only the number.
    var needsSending: Bool { !isConfirmed || isRenumbered }

    /// The business has it, a change made here since or not: its office
    /// changes it from now on. Not a done job whose receipt was for a pass.
    var isWithBusiness: Bool { !wasNotRead && receivedRevision.map { $0 > passRevision ?? -1 } ?? false }

    /// The business has this very version, or a newer one, or has said that it
    /// couldn't read it.
    var isCovered: Bool {
        guard let receivedRevision, let report else { return false }
        return receivedRevision >= report.revision
    }

    /// iCloud has it, or was handed it and hasn't answered.
    var mayBeSent: Bool { isConfirmed || systemFields != nil || isHandedOver }

    /// A report iCloud or the business has, changed here since: only the
    /// change waits. The business may have it when iCloud no longer does.
    /// Not a done job in place of a pass, which the business hasn't heard of.
    var isUnsentChange: Bool { !isConfirmed && report != nil && (isWithBusiness || (systemFields != nil && !replacesPass)) }

    /// A job or a photo that somebody must still be asked about if it can't
    /// go. One that can't be read may be. A run alone isn't: it says only
    /// where its route had got to.
    var isUnsentWork: Bool { !isConfirmed && !isGivenUp && record.type != CrewRecordType.run.rawValue }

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
        receivedRevision = try container.decodeIfPresent(Int.self, forKey: .receivedRevision)
        passRevision = try container.decodeIfPresent(Int.self, forKey: .passRevision)
        isRenumbered = try container.decodeIfPresent(Bool.self, forKey: .isRenumbered) ?? false
        replacesPass = try container.decodeIfPresent(Bool.self, forKey: .replacesPass) ?? false
        isToldNotSent = try container.decodeIfPresent(Bool.self, forKey: .isToldNotSent) ?? false
        isHandedOver = try container.decodeIfPresent(Bool.self, forKey: .isHandedOver) ?? false
        wasNotRead = try container.decodeIfPresent(Bool.self, forKey: .wasNotRead) ?? false
        if record.type == CrewRecordType.stopReport.rawValue, record.fields["revision"] == nil {
            let old = try decoder.container(keyedBy: OldKeys.self)
            countVersions(passWasReceived: try old.decodeIfPresent(Date.self, forKey: .passReceivedAt) != nil)
        }
    }

    private enum OldKeys: String, CodingKey { case passReceivedAt }

    /// A file from before versions were counted. What iCloud or the business
    /// was given had no number, which reads as 0; what came after it is 1.
    private mutating func countVersions(passWasReceived: Bool) {
        if state == .received {
            receivedRevision = 0
            return
        }
        if receivedAt == nil {
            if passWasReceived || replacesPass {
                passRevision = 0
            } else if state == .sent || systemFields == nil {
                return
            }
        }
        if receivedAt != nil || passWasReceived { receivedRevision = 0 }
        record.fields["revision"] = .whole(1)
        isRenumbered = state == .sent
    }

    /// Gives a report still to go a number above `theirs`, iCloud's copy of
    /// it, if that says something else: this phone lost count (its file was
    /// damaged, or removed by an Undo while iCloud had the job). False: it
    /// needs none.
    @discardableResult
    mutating func number(above theirs: CrewRecord) -> Bool {
        guard needsSending, var report, theirs.type == record.type else { return false }
        let number = theirs.whole("revision") ?? 0
        let isSame = record.record.saysTheSame(as: theirs)
        guard isSame ? number > report.revision : number >= report.revision else { return false }
        report.revision = isSame ? number : number + 1
        record = CrewStoredRecord(report.record)
        return true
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

    /// The same, or nil when any file there can't be read.
    func readAllWork() -> [CrewOutboxEntry]? {
        let files = (try? fileManager.contentsOfDirectory(at: outboxFolder, includingPropertiesForKeys: nil)) ?? []
        let all = readWork()
        return all.count == files.filter { $0.pathExtension == "json" }.count ? all : nil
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
    /// be read may be unsent work, so it stays, as an unconfirmed report does,
    /// with its photos. A photo goes with its confirmed report, sent or not:
    /// the ending names it first (`CrewOutbox.photosGoing`). A run whose jobs
    /// have all gone goes too: nobody would ever be asked about it.
    func removeConfirmedWork() throws {
        let all = readWork()
        for entry in all where entry.isConfirmed {
            for photo in all where photo.photo?.reportID == entry.name { try removeWork(named: photo.name) }
            try removeWork(named: entry.name)
        }
        if let left = readAllWork() {
            let runs = Set(left.compactMap { $0.report?.runID })
            for entry in left {
                if let run = entry.run, !runs.contains(run.runID) { try removeWork(named: entry.name) }
            }
        }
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

nonisolated extension CrewLostWork.Stop {
    /// `photos`, none of them confirmed, of the job `report`: those that
    /// certainly weren't sent, then those that may have been.
    static func photos(_ photos: [CrewOutboxEntry], of report: CrewStopReport,
                       mayBeSent: (CrewOutboxEntry) -> Bool = { $0.mayBeSent }) -> [CrewLostWork.Stop] {
        let unsure = photos.filter(mayBeSent).count
        return [(photos.count - unsure, false), (unsure, true)].filter { $0.0 > 0 }.map {
            .init(id: report.stopID, name: report.clientName, photos: $0.0, why: .photos, mayBeSent: $0.1)
        }
    }
}

private nonisolated extension CrewStopReport {
    /// `before`, a done report with no departure, and nothing more than one.
    func onlyAddsDeparture(to before: CrewStopReport) -> Bool {
        guard before.outcome == .done, before.leftAt == nil, leftAt != nil else { return false }
        var rest = self
        rest.leftAt = nil
        return rest == before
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
    /// Whether work with the run or report given was certainly entered by
    /// the person here now; nil: there is no such record (`CrewHelperSync`).
    @ObservationIgnored var isTheirs: (CrewOutboxEntry?) -> Bool = { _ in true }
    /// Runs that couldn't be written, the latest of each, by record name.
    @ObservationIgnored private var owed: [String: (run: CrewRun, writer: CrewWriter)] = [:]

    /// How long confirmed work stays listed on the phone.
    static let keepsSentWork: TimeInterval = 7 * 24 * 60 * 60
    static let photosAtMost = CrewJobPhoto.atMost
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

    /// Whether `job`'s stop has a done report on its run.
    func isDone(_ job: CrewJobAtStop) -> Bool { isDone(job.id, run: job.run) }

    /// Whether the business has the done job of `stop`: nothing entered there
    /// can go any more. Not one it was told was passed, which may still be done.
    func isWithBusiness(_ stop: UUID, run: UUID?) -> Bool {
        isDoneWithBusiness(CrewStopReport.recordName(runID: run?.uuidString ?? "", stopID: stop.uuidString))
    }

    /// The same, by the job's record name.
    func isDoneWithBusiness(_ name: String) -> Bool { isDoneWithBusiness(entry(named: name)) }

    private func isDoneWithBusiness(_ entry: CrewOutboxEntry?) -> Bool {
        entry?.isWithBusiness == true && entry?.report?.outcome == .done
    }

    func isDone(_ stop: UUID, run: UUID?) -> Bool {
        entry(named: CrewStopReport.recordName(runID: run?.uuidString ?? "", stopID: stop.uuidString))?.report?.outcome == .done
    }

    /// Kept until its run is over: Undo may bring the stop back. The
    /// pictures of its new photos first, so none is listed without one.
    func save(_ draft: CrewJobDraft, for name: String) throws {
        let before = files.readDrafts()
        var drafts = before
        drafts[name] = draft
        do {
            for photo in draft.photos {
                if let picture = photo.picture { try files.saveDraftPicture(picture, photoID: photo.id) }
            }
            try files.save(drafts)
        } catch {
            files.removeDraftPictures(notIn: before)
            throw error
        }
        files.removeDraftPictures(notIn: drafts)
        revision += 1
    }

    /// Notes that a report took the draft `name`, with what it took from the
    /// stop; nil takes that back (Undo). False when it couldn't be written.
    @discardableResult
    func markDraft(_ name: String, used: CrewJobDraft.Used?) -> Bool {
        change(name) { $0.used = used }
    }

    /// The job was changed after a save there came too late: what it says
    /// now is what its helper wants sent.
    @discardableResult
    func clearMissed(_ name: String) -> Bool {
        change(name) {
            $0.isMissed = false
            $0.missedWasDone = true
            $0.missedPhotos = 0
        }
    }

    private func change(_ name: String, _ change: (inout CrewJobDraft) -> Void) -> Bool {
        var drafts = files.readDrafts()
        guard let before = drafts[name] else { return true }
        var draft = before
        change(&draft)
        guard draft != before else { return true }
        drafts[name] = draft
        defer { revision += 1 }
        do {
            try files.save(drafts)
            return true
        } catch {
            Self.log.error("A helper's entered job couldn't be marked")
            return false
        }
    }

    /// The jobs entered on `run` that no report has taken, first entered
    /// first, whether or not their stops are still on the route.
    func enteredNotDone(run: UUID) -> [CrewJobDraft] {
        _ = revision
        return drafts(of: run).filter { $1.isEntered(hasReport: hasReport($0)) }.map(\.value).sorted { $0.savedAt < $1.savedAt }
    }

    /// Record Job was saved for the report `name` once the route had left the
    /// stop. What an earlier save there said stays. `photos`: how many were
    /// new on it.
    /// `wasDone`: the stop was done by then, which is why.
    func noteMissed(_ name: String, stopID: String, clientName: String, at time: Date, photos: Int = 0,
                    wasDone: Bool = true) throws {
        var draft = draft(for: name)
            ?? CrewJobDraft(savedAt: time, stopID: stopID, clientName: clientName, isWork: false, used: .init())
        draft.missedWasDone = wasDone && (!draft.isMissed || draft.missedWasDone)
        draft.isMissed = true
        draft.missedPhotos += photos
        try save(draft, for: name)
    }

    /// The business has the done job `name`, so what was entered for it and is
    /// in no report yet can't go with it: said, as other late work is. With
    /// nothing in it that the job hasn't, there is nothing to say.
    func noteTooLate(_ name: String) throws {
        guard var draft = files.readDrafts()[name], draft.used == nil, let report = try files.readWork(named: name)?.report else { return }
        let new = try draft.photos.filter { try files.readWork(named: CrewRecordType.photo.name($0.id)) == nil }.count
        draft.used = .init(services: draft.services ?? [], notes: draft.notes ?? "")
        if new > 0 || draft.saysMore(than: report) {
            draft.isMissed = true
            draft.missedPhotos += new
        }
        try save(draft, for: name)
    }

    /// Can't Service, saved at a stop the business has the job of: its reason
    /// goes nowhere.
    func noteReasonLost(at stop: UUID, clientName: String, run: UUID) {
        note(.init(id: stop.uuidString, name: clientName, why: .reason), run: run)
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
        files.readDrafts().filter { isDraft($0, $1, of: run) }
    }

    private func isDraft(_ name: String, _ draft: CrewJobDraft, of run: UUID) -> Bool {
        name == CrewStopReport.recordName(runID: run.uuidString, stopID: draft.stopID)
    }

    /// One that is there and can't be read now counts.
    private func hasReport(_ name: String) -> Bool {
        do { return try files.readWork(named: name) != nil } catch { return true }
    }

    /// Record Job, open at the stop the route is at; nil: closed. Kept here,
    /// not by the screen, so that a run ending under it can name its stop.
    var openJob: CrewJobAtStop?
    /// Can't Service, likewise.
    var openReason: CrewReasonAtStop?
    /// A reason whose save couldn't be stored, there again when Can't Service
    /// is next opened at its stop.
    var unsavedReason: CrewReasonAtStop?
    /// Those that would go unsaid with `run`, or with any: not one whose stop
    /// was finished another way since.
    private func reasonsEntered(run: UUID?) -> [CrewReasonAtStop] {
        let kept = unsavedReason.flatMap { $0.id == openReason?.id || isDone($0.id, run: $0.run) ? nil : $0 }
        return [openReason, kept].compactMap { $0 }.filter { $0.isEntered && (run == nil || $0.run == run) }
    }
    /// Record Job, open on a job already recorded.
    var openChange: CrewRecordedJob?

    /// The screens go with the copy: a change being made to a recorded job is
    /// saved, as it still goes with that job, or named.
    func keepOpenChange() {
        guard let change = openChange else { return }
        openChange = nil
        guard change.isChanged, !change.isReceived else { return }
        let arriving = change.form.arriving
        let mayBeAnothers = !isTheirs(entry(named: change.id))
        func say(_ why: CrewLostWork.Stop.Why, photos: Int = 0) {
            note(CrewLostWork(ended: .leftover, stops: [
                .init(id: change.stopID, name: change.clientName, photos: photos, why: why, mayBeAnothers: mayBeAnothers)
            ]))
        }
        let outcome = CrewJobSaving.save(change.form, to: change.id, outbox: self)
        let isSaved = [.saved, .photoStays].contains(outcome)
        if outcome == .photoStays { say(.photoStayed) }
        guard !isSaved || arriving > 0 else { return }
        say(outcome == .notSaved ? .notStored : .late, photos: isSaved ? arriving : change.form.newPhotos(since: change.opened))
    }

    /// `openJob`, when `run` ending now loses what it says: nil with nothing
    /// changed on it, or with its stop named already for an earlier save.
    func unsavedOpenJob(run: UUID) -> (job: CrewJobAtStop, isDone: Bool)? {
        guard let job = openJob, job.run == run, job.isChanged else { return nil }
        let name = CrewStopReport.recordName(runID: run.uuidString, stopID: job.id.uuidString)
        if let draft = draft(for: name), draft.isMissed || draft.isEntered(hasReport: hasReport(name)) { return nil }
        return (job, entry(named: name)?.report?.outcome == .done)
    }

    /// `draft`'s stop as every message names it, with the photos that go with
    /// what was entered there. `isMissed`: only what came too late does.
    /// `isAhead`: only what finishing the stop would send, so what came too
    /// late is said by itself. `withOpen`: what Record Job, open there, has
    /// besides, too.
    func said(_ draft: CrewJobDraft, isMissed: Bool = false, isAhead: Bool = false, withOpen: Bool = false) -> String {
        CrewRunCopy.job(at: draft.clientName, photos: photosSaid(of: draft, isMissed: isMissed, isAhead: isAhead, withOpen: withOpen))
    }

    private func photosSaid(of draft: CrewJobDraft, isMissed: Bool = false, isAhead: Bool = false, withOpen: Bool = false) -> Int {
        let open = withOpen && openJob?.id.uuidString == draft.stopID ? openJob?.newPhotoCount ?? 0 : 0
        return (isMissed ? 0 : draft.photos.count) + (isAhead ? 0 : draft.missedPhotos) + open
    }

    /// What went with runs that ended with no End Route here, oldest first,
    /// until each is said (`lost-jobs.json`).
    private(set) var lost: [CrewLostWork] = []
    /// The stops, by name, whose entered jobs went with the last such run.
    var enteredAtEnd: [String] { lost.last?.names(.notDone) ?? [] }
    /// Likewise, those saved when the stop was already done.
    var tooLateAtEnd: [String] { lost.last?.names(.alreadyDone) ?? [] }

    /// `lost` holds what the file had: until it could be read, nothing
    /// replaces it.
    @ObservationIgnored private var isLostRead = false
    /// The file says what `lost` does.
    @ObservationIgnored private var isLostKept = true
    /// Entered jobs in `lost` go once that is on file, or was said: which,
    /// and the reports' names, but for the stop, of their runs.
    @ObservationIgnored private var clearsDrafts = false
    @ObservationIgnored private var namedDrafts: Set<String> = []
    @ObservationIgnored private var endedRuns: Set<Substring> = []

    /// What was lost and not said before PlowR was last closed.
    func loadLost() {
        guard !isLostRead, let before = try? files.readLost() else { return }
        isLostRead = true
        lost = before + lost.filter { !before.contains($0) }
    }

    /// It was said: `work`, or all of it.
    func lostWasSaid(_ work: CrewLostWork? = nil) {
        loadLost()
        lost = work.map { said in lost.filter { $0 != said } } ?? []
        saveLost()
    }

    /// The recap of the run says it.
    func lostWasSaid(run: String) {
        loadLost()
        lost.removeAll { $0.runID == run }
        saveLost()
    }

    /// Somebody else may be the one to read it. A route's end alone is
    /// nothing to them.
    func lostMayBeAnothers() {
        loadLost()
        let marked = lost.map(\.mayBeAnothers).filter { !$0.isSilent }
        guard marked != lost else { return }
        lost = marked
        saveLost()
    }

    /// The crew is over, and its message is still to come: nothing says that
    /// the jobs done "will be sent", nor that one route went.
    func lostWithTheCrew() {
        loadLost()
        let marked = lost.map { work in
            guard work.ended == .unshared else { return work }
            var work = work
            work.ended = .leftover
            return work
        }.filter { !$0.isSilent }
        guard marked != lost else { return }
        lost = marked
        saveLost()
    }

    /// What an ending not read yet names, once that ending is over, or the
    /// photos about to go. False: it couldn't be written, so nothing of it
    /// goes, and it isn't said here.
    func take(_ stops: [CrewLostWork.Stop]) -> Bool {
        loadLost()
        let before = lost
        guard !note(CrewLostWork(ended: .leftover, stops: stops)) else { return true }
        lost = before
        return false
    }

    /// Whether everything in `lost` is on file.
    @discardableResult
    private func note(_ work: CrewLostWork) -> Bool {
        loadLost()
        if !work.isSilent, !lost.contains(work) {
            lost.append(work)
            isLostKept = false
        }
        return isLostKept || saveLost()
    }

    /// Entered jobs go only once this worked.
    @discardableResult
    private func saveLost() -> Bool {
        loadLost()
        isLostKept = false
        guard isLostRead else { return false }
        do {
            try files.save(lost)
        } catch {
            Self.log.error("What went with a helper's run couldn't be kept")
            return false
        }
        isLostKept = true
        removeNamedDrafts()
        return true
    }

    /// There may be room again: what couldn't be written is, and the jobs it
    /// names go.
    func keepOwedLost() {
        if !isLostKept || clearsDrafts { saveLost() }
    }

    /// A run is over: what was entered and never done goes with it.
    func forgetDrafts(endingRun run: UUID, as ended: CrewLostWork.Ended = .unshared) {
        let name = entry(named: CrewRecordType.run.name(run.uuidString))?.run?.routeName ?? ""
        // Any other run's here had nothing to end it.
        let others = draftStops(files.readDrafts().filter { !isDraft($0, $1, of: run) && !namedDrafts.contains($0) })
        note(CrewLostWork(ended: .leftover, stops: others))
        note(CrewLostWork(runID: run.uuidString, routeName: name, ended: ended, stops: stopsLost(run: run)))
        clearDrafts(of: run)
    }

    /// What was entered on a run that is no longer here to end.
    func forgetLeftDrafts() {
        guard openJob != nil || openReason != nil || unsavedReason != nil || files.fileManager.fileExists(atPath: files.draftsFile.path)
                || files.fileManager.fileExists(atPath: files.draftPicturesFolder.path) else { return }
        note(CrewLostWork(ended: .leftover, stops: stopsLost(run: nil, exceptNamed: true)))
        clearDrafts()
    }

    /// What was entered and is in no report, on any run, as the screen that
    /// deletes it names it.
    func enteredNow() -> [CrewLostWork.Stop] {
        _ = revision
        return stopsLost(run: nil)
    }

    /// What goes with `run`, or with any run at all: a stop once.
    /// `exceptNamed`: but for what `lost` has already.
    private func stopsLost(run: UUID?, exceptNamed: Bool = false) -> [CrewLostWork.Stop] {
        var stops = draftStops((run.map(drafts(of:)) ?? files.readDrafts()).filter { !exceptNamed || !namedDrafts.contains($0.key) })
        if let run = run ?? openJob?.run, let open = unsavedOpenJob(run: run) {
            stops.append(.init(id: open.job.id.uuidString, name: open.job.clientName, photos: open.job.newPhotoCount,
                               why: open.isDone ? .alreadyDone : .notDone, mayBeAnothers: mayBeAnothers(run: run)))
        }
        for reason in reasonsEntered(run: run) {
            stops.append(.init(id: reason.id.uuidString, name: reason.clientName, why: .reason,
                               mayBeAnothers: mayBeAnothers(run: reason.run)))
        }
        return stops
    }

    /// The stops of `drafts` with something no report has.
    private func draftStops(_ drafts: [String: CrewJobDraft]) -> [CrewLostWork.Stop] {
        let drafts = drafts.sorted { $0.value.savedAt < $1.value.savedAt }
        guard !drafts.isEmpty else { return [] }
        let runs = files.readWork().filter { $0.run != nil }
        func mayBeAnothers(_ name: String) -> Bool {
            !isTheirs(runs.first { name.hasPrefix(CrewStopReport.recordName(runID: $0.run?.runID ?? "", stopID: "")) })
        }
        var stops: [CrewLostWork.Stop] = []
        for (name, draft) in drafts where draft.isEntered(hasReport: hasReport(name)) {
            stops.append(.init(id: draft.stopID, name: draft.clientName, photos: photosSaid(of: draft, withOpen: true), why: .notDone,
                               mayBeAnothers: mayBeAnothers(name)))
        }
        for (name, draft) in drafts where draft.isMissed && !draft.isEntered(hasReport: hasReport(name)) {
            let isDone = entry(named: name)?.report?.outcome == .done
            stops.append(.init(id: draft.stopID, name: draft.clientName,
                               photos: photosSaid(of: draft, isMissed: true, withOpen: true),
                               why: !isDone ? .notDone : draft.missedWasDone ? .alreadyDone : .late,
                               mayBeAnothers: mayBeAnothers(name)))
        }
        return stops
    }

    private func mayBeAnothers(run: UUID?) -> Bool {
        !isTheirs(run.flatMap { entry(named: CrewRecordType.run.name($0.uuidString)) })
    }

    /// Also for a Save tapped with the run already over.
    func noteAtEnd(_ job: CrewJobAtStop, photos: Int = 0, isDone: Bool) {
        note(.init(id: job.id.uuidString, name: job.clientName, photos: photos, why: isDone ? .alreadyDone : .notDone), run: job.run)
    }

    private func note(_ stop: CrewLostWork.Stop, run: UUID?) {
        loadLost()
        var stop = stop
        stop.mayBeAnothers = mayBeAnothers(run: run)
        if let index = lost.lastIndex(where: { $0.runID != nil && $0.runID == run?.uuidString }) {
            guard !lost[index].stops.contains(where: { $0.id == stop.id && $0.why != .reason }) else { return }
            lost[index].stops.append(stop)
            saveLost()
        } else {
            note(CrewLostWork(runID: run?.uuidString, ended: .leftover, stops: [stop]))
        }
    }

    /// The copy closes with `run` saved to come back: what Record Job says is
    /// kept with what was saved before, and what can't be is named.
    /// `currentStop`: the one the route is at.
    func keepOpenWork(run: UUID, currentStop: UUID?) {
        defer {
            openJob = nil
            openReason = nil
            unsavedReason = nil
        }
        for reason in reasonsEntered(run: nil) {
            note(.init(id: reason.id.uuidString, name: reason.clientName, why: .reason), run: nil)
        }
        guard let job = openJob, job.isChanged else { return }
        guard job.run == run else {
            return note(.init(id: job.id.uuidString, name: job.clientName, photos: job.newPhotoCount, why: .notDone), run: job.run)
        }
        let name = CrewStopReport.recordName(runID: run.uuidString, stopID: job.id.uuidString)
        let isDone = entry(named: name)?.report?.outcome == .done
        do {
            if job.id == currentStop {
                try CrewJobSaving.keep(job, isDone: isDone, at: now(), outbox: self)
                // Photos still being read have nowhere to come to any more.
                if job.newPhotoCount > 0 {
                    try noteMissed(name, stopID: job.id.uuidString, clientName: job.clientName, at: now(),
                                   photos: job.newPhotoCount, wasDone: false)
                }
            } else {
                try noteMissed(name, stopID: job.id.uuidString, clientName: job.clientName, at: now(),
                               photos: job.newPhotoCount, wasDone: isDone)
            }
        } catch {
            note(.init(id: job.id.uuidString, name: job.clientName, photos: job.newPhotoCount,
                       why: isDone ? .alreadyDone : .notDone), run: nil)
        }
    }

    /// Those of `run`, and of any other with a draft here: once `lost`, which
    /// names them, is on file. Until then they stay (`keepOwedLost`).
    private func clearDrafts(of run: UUID? = nil) {
        openJob = nil
        openReason = nil
        unsavedReason = nil
        clearsDrafts = true
        let drafts = files.readDrafts()
        namedDrafts.formUnion(drafts.keys)
        endedRuns.formUnion(drafts.map { $0.dropLast($1.stopID.count) })
        if let run { endedRuns.insert(CrewStopReport.recordName(runID: run.uuidString, stopID: "")[...]) }
        if isLostKept { removeNamedDrafts() }
        revision += 1
    }

    private func removeNamedDrafts() {
        guard clearsDrafts else { return }
        // Photos put in the outbox for a report that was never written, or
        // was undone (PlowR was ended between the two), whether or not their
        // helper took them off since: they can never be sent.
        for entry in files.readWork() {
            guard let report = entry.photo?.reportID, endedRuns.contains(where: { report.hasPrefix($0) }), !hasReport(report) else { continue }
            try? files.removeWork(named: entry.name)
        }
        endedRuns = []
        // A run started since has its own.
        let kept = files.readDrafts().filter { !namedDrafts.contains($0.key) }
        if kept.isEmpty {
            for item in [files.draftsFile, files.draftPicturesFolder] { try? files.removeIfPresent(item) }
        } else {
            do { try files.save(kept) } catch { return }
            files.removeDraftPictures(notIn: kept)
        }
        namedDrafts = []
        clearsDrafts = false
        revision += 1
    }

    /// The photos an ending removes with their sent jobs, by stop
    /// (`CrewHelperFiles.removeConfirmedWork`): not sent yet, or never to be
    /// and nobody was told. `among`: only the jobs it takes.
    /// `withChanged`: those of a job whose last change waits too, which only
    /// a delete takes.
    func photosGoing(among isIncluded: (CrewOutboxEntry) -> Bool = { _ in true }, withChanged: Bool = false) -> [CrewLostWork.Stop] {
        let all = entries()
        return all.filter { ($0.isConfirmed || (withChanged && $0.isUnsentChange)) && isIncluded($0) }.compactMap(\.report).flatMap { report in
            CrewLostWork.Stop.photos(all.filter {
                $0.photo?.reportID == report.recordName && !$0.isConfirmed && !($0.isGivenUp && $0.isToldNotSent)
            }, of: report) { self.mayBeInICloud($0) }
        }
    }

    /// The same, for work with no ending to say it. False: it isn't on file,
    /// so nothing it names may go.
    func notePhotosGoing() -> Bool { take(photosGoing()) }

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

    /// The photos in the outbox for `report`, oldest first.
    func jobPhotos(of report: String) -> [CrewJobPhoto] {
        entries().compactMap(\.photo).filter { $0.reportID == report }.map { CrewJobPhoto($0) }
    }

    /// Where a photo on Record Job's form stands.
    enum PhotoStanding { case onPhone, onItsWay, sent, cantBeSent }

    func standing(of photo: CrewJobPhoto) -> PhotoStanding {
        guard photo.isReported else { return .onPhone }
        // Only a photo iCloud has is ever tidied away.
        guard let entry = entry(named: CrewRecordType.photo.name(photo.id)) else { return .sent }
        if entry.isConfirmed || entry.systemFields != nil { return .sent }
        if mayBeInICloud(entry) { return .onItsWay }
        return entry.isGivenUp ? .cantBeSent : .onPhone
    }

    /// Where the picture of a photo on the form is, once it is a file.
    func pictureFile(of photo: CrewJobPhoto) -> URL {
        photo.isReported ? files.pictureFile(photoID: photo.id) : files.draftPictureFile(photoID: photo.id)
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
        entry.needsSending && !entry.isGivenUp && !entry.isHeld(at: time) && entry.isBy(writer)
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

    /// The crew ended: as `CrewHelperFiles.removeConfirmedWork`, nothing is
    /// written of a run that has no job here.
    func forgetOwedRunsWithNoJob() {
        let runs = Set(files.readWork().compactMap { $0.report?.runID })
        owed = owed.filter { runs.contains($0.value.run.runID) }
    }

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
        var report = report
        let before = try files.readWork(named: report.recordName)?.report
        report.revision = before.map { $0.record.saysTheSame(as: report.record) ? $0.revision : $0.revision + 1 } ?? 1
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
        entry.passRevision = passed ? before?.report?.revision : before?.passRevision
        entry.receivedRevision = before?.receivedRevision
        entry.receivedAt = before?.receivedAt
        entry.wasNotRead = before?.wasNotRead == true
        try write(entry)
        return before
    }

    /// Changes a report made before. One iCloud has waits to be sent again;
    /// one still held stays held. A done job the business has takes one
    /// change: when its helper left, where that wasn't known. PlowR notes it
    /// after Done, so the receipt is often here first.
    func edit(report name: String, by writer: CrewWriter, _ change: (inout CrewStopReport) -> Void) throws {
        guard var entry = try files.readWork(named: name), let before = entry.report else { throw CrewOutboxRefusal.notThere }
        var report = before
        change(&report)
        try check(entry, for: writer, evenReceived: report.onlyAddsDeparture(to: before))
        guard report != before else { return }
        guard report.recordName == name, report.memberID == writer.memberID else { throw CrewOutboxRefusal.notTheWritersOwn }
        report.revision = before.revision + 1
        entry.record = CrewStoredRecord(report.record)
        entry.problem = nil
        entry.isRenumbered = false
        if entry.isConfirmed {
            entry.state = .waiting
            entry.sentAt = nil
        }
        try write(entry)
    }

    /// A photo of a report here, with its picture (a JPEG), made no larger
    /// than the business's own job photos are (`PhotoSize`). At most
    /// `photosAtMost` for one report. `replacing`: photos about to be taken
    /// off, which don't count.
    func add(_ photo: CrewPhoto, picture: Data, by writer: CrewWriter, replacing removed: [String] = []) throws {
        guard let report = try files.readWork(named: photo.reportID), report.report != nil else { throw CrewOutboxRefusal.notThere }
        try check(report, for: writer)
        guard try files.readWork(named: photo.recordName) == nil else { throw CrewOutboxRefusal.alreadySent }
        let staying = photos(of: photo.reportID).subtracting(removed.map(CrewRecordType.photo.name))
        guard staying.count < Self.photosAtMost else { throw CrewOutboxRefusal.tooManyPhotos }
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

    /// The photos entered at a stop, for the report `name` that Done, or a
    /// pass, writes next: so a report on disk never lacks one. All of them or
    /// none. The entered job keeps its own pictures, for Undo. Returns their
    /// record names. One left here by a try that PlowR's ending cut short is
    /// the same photo, and any other it left was taken off since, so it goes:
    /// the report would send it. The business having the report refuses them,
    /// but for a pass that is done after all, as in `save`.
    func add(_ photos: [CrewJobPhoto], to name: String, isDone: Bool, by writer: CrewWriter, heldUntil: Date? = nil) throws -> [String] {
        let report = try files.readWork(named: name)
        if report == nil {
            let entered = Set(photos.map { CrewRecordType.photo.name($0.id) })
            for left in entries() where left.photo?.reportID == name && !entered.contains(left.name) && !mayBeInICloud(left) {
                try files.removeWork(named: left.name)
                noteChange()
            }
        }
        guard !photos.isEmpty else { return [] }
        if let report {
            try check(report, for: writer, evenReceived: isDone && report.report?.outcome != .done)
        }
        var added: [String] = []
        do {
            for photo in photos {
                let record = photo.record(for: name)
                if let there = try files.readWork(named: record.recordName) {
                    guard there.isBy(writer) else { throw CrewOutboxRefusal.notTheWritersOwn }
                    if mayBeInICloud(there) { continue }
                } else {
                    added.append(record.recordName)
                }
                try files.prepareOutbox()
                let entered = files.draftPictureFile(photoID: photo.id), picture = files.pictureFile(photoID: photo.id)
                if files.fileManager.fileExists(atPath: entered.path) {
                    try files.removeIfPresent(picture)
                    try files.fileManager.copyItem(at: entered, to: picture)
                }
                try put(record.record, by: writer, heldUntil: heldUntil)
                // No picture any more: said to be lost, and never in the way of the stop.
                if !files.fileManager.fileExists(atPath: picture.path) { try notePictureGone(named: record.recordName, as: writer) }
            }
        } catch {
            withdraw(photos: added)
            throw error
        }
        return photos.map { CrewRecordType.photo.name($0.id) }
    }

    /// Undo, or a Done that didn't go through: takes these photos out again,
    /// but for any that may be in iCloud.
    func withdraw(photos names: [String]) {
        for name in names {
            if let entry = entry(named: name), mayBeInICloud(entry) { continue }
            try? files.removeWork(named: name)
        }
        if !names.isEmpty { noteChange() }
    }

    /// iCloud has it, or was handed it and hasn't answered: taken off now, it
    /// could stay there with nothing here to say so.
    private func mayBeInICloud(_ entry: CrewOutboxEntry) -> Bool {
        entry.mayBeSent || isOnItsWay(entry.name)
    }

    private func ownPhoto(_ photoID: String, by writer: CrewWriter) throws -> CrewOutboxEntry? {
        guard let entry = try files.readWork(named: CrewRecordType.photo.name(photoID)) else { return nil }
        guard entry.isBy(writer) else { throw CrewOutboxRefusal.notTheWritersOwn }
        guard !mayBeInICloud(entry) else { throw CrewOutboxRefusal.alreadySent }
        return entry
    }

    /// Takes off a photo iCloud never had.
    func removePhoto(_ photoID: String, by writer: CrewWriter) throws {
        guard let entry = try ownPhoto(photoID, by: writer) else { return }
        try files.removeWork(named: entry.name)
        noteChange()
    }

    /// Another label for a photo iCloud never had; empty: none.
    func setLabel(_ label: String, ofPhoto photoID: String, by writer: CrewWriter) throws {
        guard var entry = try ownPhoto(photoID, by: writer), var photo = entry.photo, photo.caption != label else { return }
        photo.caption = label
        entry.record = CrewStoredRecord(photo.record)
        try write(entry)
    }

    /// A photo is about to go to iCloud (`isHandedOver`), or iCloud said that
    /// it didn't take it. Not a change to send: nothing is told of it.
    func noteHandedOver(_ isHandedOver: Bool, named name: String) throws {
        guard var entry = try files.readWork(named: name), entry.photo != nil, entry.isHandedOver != isHandedOver else { return }
        entry.isHandedOver = isHandedOver
        try files.save(entry)
        revision += 1
    }

    /// Undo: takes the report of a completion back, and puts back `before`,
    /// the one it replaced, with what iCloud and the business said since. It
    /// comes back as a new version: a number never goes down. One iCloud had
    /// already is still sent, with nothing in it to lose, and goes again.
    func withdraw(report name: String, restoring before: CrewOutboxEntry?) throws {
        let current = try files.readWork(named: name)
        guard current?.isConfirmed != true else { throw CrewOutboxRefusal.alreadySent }
        if var before {
            before.systemFields = current?.systemFields ?? before.systemFields
            before.receivedAt = current?.receivedAt ?? before.receivedAt
            before.wasNotRead = current?.wasNotRead ?? before.wasNotRead
            before.receivedRevision = [current?.receivedRevision, before.receivedRevision].compactMap { $0 }.max()
            if var report = before.report {
                report.revision = max(report.revision, current?.report?.revision ?? 0) + 1
                before.record = CrewStoredRecord(report.record)
                before.isRenumbered = before.isConfirmed
                if before.isConfirmed { before.state = .sent }
            }
            try write(before)
        } else {
            try files.removeWork(named: name)
            noteChange()
        }
    }

    /// Nothing held can be undone any more (the route moved on, the run is
    /// over, or PlowR was opened again): it waits to be sent. One that can't
    /// be written now does so by itself when its time is up.
    func releaseHeld(except kept: [String] = []) {
        for var entry in files.readWork() where entry.state == .held && !kept.contains(entry.name) {
            entry.state = .waiting
            entry.heldUntil = nil
            try? write(entry)
        }
    }

    private func check(_ entry: CrewOutboxEntry, for writer: CrewWriter, evenReceived: Bool = false) throws {
        guard entry.isBy(writer) else { throw CrewOutboxRefusal.notTheWritersOwn }
        guard evenReceived || (!entry.isWithBusiness) else { throw CrewOutboxRefusal.received }
    }

    private func write(_ entry: CrewOutboxEntry) throws {
        try files.save(entry)
        noteChange()
        // There is room again.
        if !owed.isEmpty { keepOwedRuns() }
        keepOwedLost()
    }

    // MARK: What iCloud and the business said

    /// iCloud handed `saved` back as saved. Changed here since it was sent,
    /// it still waits: its bookkeeping is kept, for the next save, and its
    /// number goes above the saved one's, which a receipt may name. With
    /// nothing changed but its number it is sent, and goes again (`isRenumbered`).
    func confirm(_ saved: CrewRecord, systemFields: Data, as writer: CrewWriter) throws {
        guard var entry = try files.readWork(named: saved.name), entry.isBy(writer) else { return }
        entry.systemFields = systemFields
        entry.problem = nil
        entry.isHandedOver = false
        if !entry.record.record.saysTheSame(as: saved) { entry.number(above: saved) }
        if entry.needsSending, !entry.isHeld(at: now()), entry.record.record.saysTheSame(as: saved) {
            entry.state = entry.isCovered && !entry.wasNotRead ? .received : .sent
            entry.isRenumbered = !entry.isCovered && entry.record.record.whole("revision") != saved.whole("revision")
            entry.heldUntil = nil
            entry.sentAt = now()
            entry.replacesPass = false
        }
        try write(entry)
    }

    /// iCloud's bookkeeping for a record it has, and nothing more: it says
    /// neither that this version was saved nor that it wasn't. Nil: iCloud
    /// has no such record, so the next save makes it anew. False when there
    /// is no such work here. `theirs`: the record itself, as iCloud has it.
    @discardableResult
    func keepBookkeeping(_ systemFields: Data?, named name: String, in zone: CrewZoneIdentity, theirs: CrewRecord? = nil) throws -> Bool {
        guard var entry = try files.readWork(named: name), entry.zone == zone else { return false }
        let isNumbered = theirs.map { entry.number(above: $0) } ?? false
        guard isNumbered || entry.systemFields != systemFields else { return true }
        entry.systemFields = systemFields
        try write(entry)
        return true
    }

    /// Whether the report `name`, gone from the zone, was sent from here with no
    /// receipt for this version. One that can't be read just now may be.
    func mayBeLastCopy(report name: String, in zone: CrewZoneIdentity) -> Bool {
        do {
            guard let entry = try files.readWork(named: name) else { return false }
            return entry.report != nil && entry.zone == zone && entry.isConfirmed && !entry.isCovered
        } catch {
            return !(error is CrewOutboxRefusal)
        }
    }

    /// iCloud no longer has the report `name`, sent from here, and no receipt says
    /// the business took this version in: this phone's copy may be the last. It
    /// waits again, as one never sent, under who recorded it: only they can send it
    /// (`isBy`). `received`: the version whose receipt was deleted. `sentAgain`: the
    /// one sent again already, which isn't twice.
    func sendAgain(report name: String, in zone: CrewZoneIdentity, received: Int?, sentAgain: Int?) throws -> SendAgain {
        guard var entry = try files.readWork(named: name), let report = entry.report, entry.zone == zone,
              entry.isConfirmed, !entry.isCovered, report.revision > received ?? -1 else { return .notNeeded }
        guard report.revision > sentAgain ?? -1 else { return .notYet }
        entry.state = .waiting
        (entry.systemFields, entry.sentAt, entry.problem) = (nil, nil, nil)
        entry.isRenumbered = false
        try write(entry)
        return .waits(revision: report.revision)
    }

    /// What became of a report that is gone from the zone.
    enum SendAgain: Equatable {
        /// It waits again, this version of it.
        case waits(revision: Int)
        /// The business had it, or it isn't one that was sent.
        case notNeeded
        /// It may be the last copy, and has been sent again already.
        case notYet
    }

    /// iCloud didn't take it: it waits, and says why.
    func note(_ problem: CrewOutboxEntry.Problem, named name: String, as writer: CrewWriter) throws {
        guard var entry = try files.readWork(named: name), entry.isBy(writer), entry.needsSending,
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

    /// The helper has read, beside these reports, that photos of theirs can't
    /// be sent: those may go when their reports do (`tidy`).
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

    /// The business's receipt for version `revision` of a report, whoever's
    /// it is: the name is that one report's. The report here reads as
    /// received only if it is that version or an older one, whatever the
    /// clocks say: `importedAt`, the business's own time, is only kept.
    /// `wasNotRead`: it only says that the business couldn't read it, by a device
    /// that knew of nothing made of it. That it has any version stands over that.
    func markReceived(report name: String, in zone: CrewZoneIdentity, revision: Int, importedAt: Date, wasNotRead: Bool = false) throws {
        guard var entry = try files.readWork(named: name), entry.report != nil, entry.zone == zone,
              entry.receivedRevision == nil || (entry.wasNotRead == wasNotRead ? revision > entry.receivedRevision ?? -1 : !wasNotRead)
        else { return }
        entry.wasNotRead = wasNotRead
        entry.receivedRevision = revision
        entry.receivedAt = importedAt
        // First: once the receipt is on file it isn't looked at again.
        if entry.isWithBusiness, entry.report?.outcome == .done { try noteTooLate(name) }
        if entry.state == .sent, entry.isCovered {
            if !wasNotRead { entry.state = .received }
            entry.isRenumbered = false
        }
        try write(entry)
    }

    /// The same, for the version here now.
    func markReceived(report name: String, as writer: CrewWriter) throws {
        guard let revision = try files.readWork(named: name)?.report?.revision else { return }
        try markReceived(report: name, in: writer.zone, revision: revision, importedAt: now())
    }

    /// `row` is on screen: if it says that photos can't be sent, their helper
    /// has been told.
    func noteTold(by row: CrewJobRow) {
        if row.photosGivenUp > 0 { noteToldNotSent(of: [row.id]) }
    }

    // MARK: Work that can't be sent from here

    /// Delete Them: the jobs of `work`, their photos, and the runs they were on.
    /// `names`: what `work` was told apart by.
    func delete(_ work: CrewUnsentWork, on membership: CrewMembership?, names: [CrewWorkNames]) throws {
        defer { noteChange() }
        let names = names.first { $0.zone == work.zone }
        for entry in files.readWork() where entry.zone == work.zone
            && CrewUnsentWork.whose(entry, on: membership, names: names) == work.whose {
            try files.removeWork(named: entry.name)
        }
        dropNames()
    }

    /// A crew with nothing unsent here has nothing to be told by its names.
    func dropNames() {
        let names = files.readNames()
        // A file that can't be read may be unsent work.
        guard !names.isEmpty, let all = files.readAllWork() else { return }
        let needed = names.filter { crew in all.contains { $0.zone == crew.zone && $0.isUnsentWork } }
        guard needed != names else { return }
        do { try files.save(needed) } catch { Self.log.error("A crew's names couldn't be removed") }
    }

    // MARK: Tidying

    /// Removes work iCloud confirmed `keepsSentWork` ago (a report not
    /// before its photos have gone too, or the helper has seen that they
    /// can't, and then with those), and the pictures of sent photos whose
    /// run has ended. Nothing else unconfirmed is touched. What no receipt
    /// covers goes only `afterRead`, a read that ended well: until then iCloud
    /// may have lost it, and this phone's copy be the last (`sendAgain`). `gone`:
    /// reports it is known to have lost, which stay until that is settled.
    func tidy(afterRead: Bool = false, gone: Set<String> = []) {
        let time = now()
        let all = files.readWork()
        guard !all.isEmpty else { return }
        let byName = Dictionary(all.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        let photos = Dictionary(grouping: all.filter { !$0.isConfirmed && $0.photo != nil }, by: { $0.photo?.reportID ?? "" })
        for entry in all where !entry.needsSending {
            let report = entry.photo.flatMap { byName[$0.reportID] } ?? entry
            if let sentAt = entry.sentAt, time.timeIntervalSince(sentAt) > Self.keepsSentWork, afterRead || report.isCovered,
               !gone.contains(report.name),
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
