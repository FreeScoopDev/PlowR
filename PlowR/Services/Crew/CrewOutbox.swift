import Foundation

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
    /// Why the last try to send it failed.
    var problem: String?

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

    func isBy(_ writer: CrewWriter) -> Bool { zone == writer.zone && memberID == writer.memberID }

    /// Where it stands, for the helper.
    enum Status: Equatable { case held, waiting, sent, received, notSent }

    /// "Not sent" is never stored: it is work iCloud hasn't confirmed, made
    /// for another crew or as another person than this phone is on now. Back
    /// on that crew as that person, it is waiting again. While who this is
    /// isn't known yet, it waits.
    func status(on membership: CrewMembership?, at now: Date) -> Status {
        switch state {
        case .sent: return .sent
        case .received: return .received
        case .held, .waiting:
            guard let membership, membership.zone == zone,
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
        problem = try container.decodeIfPresent(String.self, forKey: .problem)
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

    /// How long confirmed work stays listed on the phone.
    static let keepsSentWork: TimeInterval = 7 * 24 * 60 * 60

    init(files: CrewHelperFiles, now: @escaping () -> Date = Date.init) {
        self.files = files
        self.now = now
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

    /// What may be sent as `writer`, in order: runs and reports, then
    /// photos. Never another crew's or person's, and nothing Undo can still
    /// take back.
    func toSend(as writer: CrewWriter) -> [CrewOutboxEntry] {
        let time = now()
        let waiting = entries().filter { !$0.isConfirmed && !$0.isHeld(at: time) && $0.isBy(writer) }
        let isPhoto = { (entry: CrewOutboxEntry) in entry.record.type == CrewRecordType.photo.rawValue }
        return waiting.filter { !isPhoto($0) } + waiting.filter(isPhoto)
    }

    // MARK: Recording

    func save(_ run: CrewRun, by writer: CrewWriter) throws {
        guard run.memberID == writer.memberID else { throw CrewOutboxRefusal.notTheWritersOwn }
        try put(run.record, by: writer, heldUntil: nil)
    }

    /// Returns the report that was there before for the same stop and run:
    /// the route came back to the stop, or PlowR was ended after writing it
    /// and before the route moved on.
    @discardableResult
    func save(_ report: CrewStopReport, by writer: CrewWriter, heldUntil: Date? = nil) throws -> CrewOutboxEntry? {
        guard report.memberID == writer.memberID else { throw CrewOutboxRefusal.notTheWritersOwn }
        return try put(report.record, by: writer, heldUntil: heldUntil)
    }

    @discardableResult
    private func put(_ record: CrewRecord, by writer: CrewWriter, heldUntil: Date?) throws -> CrewOutboxEntry? {
        let before = try files.readWork(named: record.name)
        if let before { try check(before, for: writer) }
        var entry = CrewOutboxEntry(record: CrewStoredRecord(record), state: heldUntil == nil ? .waiting : .held,
                                    heldUntil: heldUntil, zone: writer.zone, memberID: writer.memberID,
                                    madeAt: before?.madeAt ?? now())
        entry.systemFields = before?.systemFields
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
        if entry.state == .sent {
            entry.state = .waiting
            entry.sentAt = nil
        }
        try write(entry)
    }

    /// A photo of a report here, with its picture (a JPEG, already shrunk).
    func add(_ photo: CrewPhoto, picture: Data, by writer: CrewWriter) throws {
        guard let report = try files.readWork(named: photo.reportID), report.report != nil else { throw CrewOutboxRefusal.notThere }
        try check(report, for: writer)
        guard try files.readWork(named: photo.recordName) == nil else { throw CrewOutboxRefusal.alreadySent }
        let file = files.pictureFile(photoID: photo.photoID)
        try files.prepareOutbox()
        try files.writeWork(picture, file)
        do {
            try put(photo.record, by: writer, heldUntil: nil)
        } catch {
            try? files.removeIfPresent(file)
            throw error
        }
    }

    /// Takes off a photo iCloud never had.
    func removePhoto(_ photoID: String, by writer: CrewWriter) throws {
        guard let entry = try files.readWork(named: CrewRecordType.photo.name(photoID)) else { return }
        guard entry.isBy(writer) else { throw CrewOutboxRefusal.notTheWritersOwn }
        guard !entry.isConfirmed, entry.systemFields == nil else { throw CrewOutboxRefusal.alreadySent }
        try files.removeWork(named: entry.name)
        revision += 1
    }

    /// Undo: takes the report of a completion back, and puts back `before`,
    /// the one it replaced, with what iCloud and the business said since.
    func withdraw(report name: String, restoring before: CrewOutboxEntry?) throws {
        let current = try files.readWork(named: name)
        guard current?.isConfirmed != true else { throw CrewOutboxRefusal.alreadySent }
        if var before {
            before.systemFields = current?.systemFields ?? before.systemFields
            before.receivedAt = current?.receivedAt ?? before.receivedAt
            if before.state == .sent, before.receivedAt != nil { before.state = .received }
            try write(before)
        } else {
            try files.removeWork(named: name)
            revision += 1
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

    private func check(_ entry: CrewOutboxEntry, for writer: CrewWriter) throws {
        guard entry.isBy(writer) else { throw CrewOutboxRefusal.notTheWritersOwn }
        guard entry.state != .received, entry.receivedAt == nil else { throw CrewOutboxRefusal.received }
    }

    private func write(_ entry: CrewOutboxEntry) throws {
        try files.save(entry)
        revision += 1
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
        }
        try write(entry)
    }

    /// The business's receipt for a report. A change still waiting here is
    /// sent first.
    func markReceived(report name: String, as writer: CrewWriter) throws {
        guard var entry = try files.readWork(named: name), entry.report != nil, entry.isBy(writer),
              entry.receivedAt == nil else { return }
        entry.receivedAt = now()
        if entry.state == .sent { entry.state = .received }
        try write(entry)
    }

    // MARK: Tidying

    /// Removes work iCloud confirmed `keepsSentWork` ago (a report not
    /// before its photos have gone too), and the pictures of sent photos
    /// whose run has ended. Nothing unconfirmed is touched.
    func tidy() {
        let time = now()
        let all = files.readWork()
        guard !all.isEmpty else { return }
        let byName = Dictionary(all.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        let owedPhotos = Set(all.filter { !$0.isConfirmed }.compactMap { $0.photo?.reportID })
        for entry in all where entry.isConfirmed {
            if let sentAt = entry.sentAt, time.timeIntervalSince(sentAt) > Self.keepsSentWork,
               !owedPhotos.contains(entry.name) {
                try? files.removeWork(named: entry.name)
            } else if let photo = entry.photo, let runID = byName[photo.reportID]?.report?.runID,
                      byName[CrewRecordType.run.name(runID)]?.run?.endedAt != nil {
                try? files.removeIfPresent(files.pictureFile(photoID: photo.photoID))
            }
        }
        files.removeStrayPictures()
        revision += 1
    }
}
