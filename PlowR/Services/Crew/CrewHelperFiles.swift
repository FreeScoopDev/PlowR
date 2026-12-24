import Foundation

/// What a helper's phone keeps of the crew it joined: `membership.json`,
/// written only once the helper has joined.
///
/// Read field by field, each missing one at its default, so a file written
/// before a field was added keeps everything else. A file that is missing,
/// or is read and isn't a membership, is no membership, and the copy it
/// would have ended is deleted at launch (`removeOrphanStore`). A file that
/// can't be read yet (a locked phone after a restart) is never "no
/// membership": its copy is kept, and nothing is decided from it
/// (`CrewMembershipRead.cannotReadYet`).
nonisolated struct CrewMembership: Codable, Equatable {
    /// The joined zone, by name and owner name.
    var zone: CrewZoneIdentity
    /// The business, from its `business` record as last fetched. Empty
    /// until the first one arrives; then a record with another ID is another
    /// business, which the copy never takes (`CrewMaterializer`).
    var businessID = ""
    var companyName = ""
    var phone = ""
    /// The owner's PlowR Pro: helpers may run routes only while it is on.
    var crewActive = false
    /// The oldest PlowR that can run the business's routes.
    var minimumAppVersion = ""
    var joinedAt: Date
    /// A fetch of the joined zone has finished without error. Until then the
    /// copy has not been read, which is never the same as "no routes".
    var firstFetchDone = false
    /// When the last fetch that finished without error ended.
    var lastGoodFetchAt: Date?
    /// The helper's sync engine's own saved state, as it last gave it.
    var engineState: Data?
    /// Set when the iCloud account signed out or switched; cleared by a good
    /// fetch. An ending while it is set is said in the Apple Account's words.
    var accountChanged = false
    /// The app version that skipped a record of a higher format than it
    /// knows. iCloud won't send that record again once the engine's state
    /// has moved past it, so another version fetches from nothing
    /// (`launchNeedsFullFetch`).
    var skippedNewerFormatOn: String?
    /// A `business` record with another business's ID arrived: the copy is
    /// left alone until the zone holds this business again.
    var otherBusinessSeen = false
    /// Stops that arrived before their route, by record name: linked when the
    /// route arrives, never shown before.
    var heldStops: [String: CrewStoredRecord] = [:]
    /// A fetch from nothing in progress: the records it has brought so far.
    /// Kept here, because the engine saves its state as it goes, and a
    /// relaunch midway resumes without bringing those again.
    var fullFetch: CrewFullFetch?
    /// Where a check of the joined zone stands (`CrewHelperSync`, "check
    /// before wiping"). Kept, because the engine tells of a deletion once.
    var zoneCheck: CrewZoneCheck?
    /// The person left, and the copy couldn't be removed then: when it goes,
    /// that is what is said, not that the owner ended it.
    var hasLeft = false
    /// This person's own ID in the crew's container, on everything they
    /// record. Empty until iCloud said it; nothing is recorded without it.
    /// An account identifier: never logged, never exported.
    var memberID = ""
    /// Their name as iCloud gives it, which may be none.
    var memberName = ""
    /// The engine started from nothing, or the invite was accepted again,
    /// since iCloud last said who this is. An account switched meanwhile is
    /// reported by no event, so nothing is sent until iCloud says it again.
    var asksWhoThisIs = false
    /// Who they are is known and their name couldn't be read then: asked for
    /// again at each read. Nothing waits for it.
    var asksName = false
    /// They have seen what recording a route shows the business.
    var firstRouteSeen = false
    /// The crew has ended, and why, but its copy couldn't be removed yet (a
    /// full phone). It stays ended: the copy is never opened again, and its
    /// removal is tried at each launch and each time PlowR is opened.
    var endingPending: CrewEnding.Reason?
    /// A job of theirs reached the business.
    var hasSentJobs = false
    /// This phone's sent reports that iCloud said were deleted from the zone, with
    /// no receipt here for them, by record name, until a read ends well and says
    /// which to send again (`CrewHelperSync.sendGoneAgain`). Kept, because the
    /// engine tells of a deletion once; a fetch from nothing tells of none.
    var reportsGone: Set<String> = []
    /// Reports whose receipt was deleted, by name, as heard in the same read, and
    /// the version sent then: the business had it, so it isn't sent again.
    var receiptsGone: [String: Int] = [:]

    init(zone: CrewZoneIdentity, joinedAt: Date) {
        self.zone = zone
        self.joinedAt = joinedAt
    }

    /// Whether the routes can't be shown on this version: a record was
    /// skipped for its format on this version, or the business needs a newer
    /// PlowR than `appVersion`.
    /// `ignoringMinimum` leaves the second out (`CrewFeature.ignoresMinimumVersion`).
    func needsUpdate(appVersion: String, ignoringMinimum: Bool = false) -> Bool {
        if let skippedNewerFormatOn, skippedNewerFormatOn == appVersion { return true }
        return !ignoringMinimum && !CrewVersion.meets(appVersion, minimum: minimumAppVersion)
    }

    /// At launch: a record skipped on another version may be readable now,
    /// and iCloud won't send it again. Drops the engine's state, clears the
    /// mark, and starts a fetch from nothing. Returns whether it did.
    mutating func launchNeedsFullFetch(appVersion: String) -> Bool {
        guard let skippedNewerFormatOn, skippedNewerFormatOn != appVersion else { return false }
        self.skippedNewerFormatOn = nil
        startFullFetch()
        return true
    }

    /// The membership after the iCloud account signed out or switched: the
    /// copy was the previous account's, so only the zone's identity, the
    /// company name, and the "account changed" mark are kept. Who the person
    /// is belongs to the old account, and is asked again. Held stops,
    /// a fetch in progress, and the engine's state carry clients' details
    /// or the old account's place, and go. Reports heard to be gone from the zone
    /// wait again before this; the names of any that couldn't be written stay.
    func signedOut() -> CrewMembership {
        var kept = CrewMembership(zone: zone, joinedAt: joinedAt)
        kept.companyName = companyName
        kept.accountChanged = true
        kept.reportsGone = reportsGone
        kept.receiptsGone = receiptsGone
        return kept
    }

    /// Whether an ending for `reason` may be read by somebody other than who
    /// was on the crew: the Apple Account changed before it was said. When
    /// that change is the reason, its own words already say so.
    func mayEndAsAnothers(_ reason: CrewEnding.Reason) -> Bool {
        accountChanged && reason != .accountChanged
    }

    /// Drops the engine's saved state, so the next fetch brings every record
    /// and no deletions, and starts tracking what it brings. When it
    /// finishes without error, `CrewMaterializer.finishFullFetch` removes
    /// every row it didn't bring.
    mutating func startFullFetch() {
        engineState = nil
        fullFetch = CrewFullFetch()
        asksWhoThisIs = true
    }
}

extension CrewMembership {
    nonisolated init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        zone = try container.decode(CrewZoneIdentity.self, forKey: .zone)
        joinedAt = try container.decodeIfPresent(Date.self, forKey: .joinedAt) ?? .distantPast
        businessID = try container.decodeIfPresent(String.self, forKey: .businessID) ?? ""
        companyName = try container.decodeIfPresent(String.self, forKey: .companyName) ?? ""
        phone = try container.decodeIfPresent(String.self, forKey: .phone) ?? ""
        crewActive = try container.decodeIfPresent(Bool.self, forKey: .crewActive) ?? false
        minimumAppVersion = try container.decodeIfPresent(String.self, forKey: .minimumAppVersion) ?? ""
        firstFetchDone = try container.decodeIfPresent(Bool.self, forKey: .firstFetchDone) ?? false
        lastGoodFetchAt = try container.decodeIfPresent(Date.self, forKey: .lastGoodFetchAt)
        engineState = try container.decodeIfPresent(Data.self, forKey: .engineState)
        accountChanged = try container.decodeIfPresent(Bool.self, forKey: .accountChanged) ?? false
        skippedNewerFormatOn = try container.decodeIfPresent(String.self, forKey: .skippedNewerFormatOn)
        otherBusinessSeen = try container.decodeIfPresent(Bool.self, forKey: .otherBusinessSeen) ?? false
        heldStops = try container.decodeIfPresent([String: CrewStoredRecord].self, forKey: .heldStops) ?? [:]
        fullFetch = try container.decodeIfPresent(CrewFullFetch.self, forKey: .fullFetch)
        zoneCheck = try container.decodeIfPresent(CrewZoneCheck.self, forKey: .zoneCheck)
        hasLeft = try container.decodeIfPresent(Bool.self, forKey: .hasLeft) ?? false
        memberID = try container.decodeIfPresent(String.self, forKey: .memberID) ?? ""
        memberName = try container.decodeIfPresent(String.self, forKey: .memberName) ?? ""
        asksWhoThisIs = try container.decodeIfPresent(Bool.self, forKey: .asksWhoThisIs) ?? false
        asksName = try container.decodeIfPresent(Bool.self, forKey: .asksName) ?? false
        firstRouteSeen = try container.decodeIfPresent(Bool.self, forKey: .firstRouteSeen) ?? false
        endingPending = try container.decodeIfPresent(CrewEnding.Reason.self, forKey: .endingPending)
        hasSentJobs = try container.decodeIfPresent(Bool.self, forKey: .hasSentJobs) ?? false
        reportsGone = try container.decodeIfPresent(Set<String>.self, forKey: .reportsGone) ?? []
        receiptsGone = try container.decodeIfPresent([String: Int].self, forKey: .receiptsGone) ?? [:]
    }
}

/// What reading `membership.json` found. "Can't read yet" is never "none":
/// before the first unlock after a restart the file is there and protected,
/// and treating it as gone would delete a member's copy.
nonisolated enum CrewMembershipRead: Equatable {
    /// No file: this phone is on no crew.
    case none
    case member(CrewMembership)
    /// The file is there and was read, but isn't a membership.
    case unreadable
    /// The file could not be read now (protected data not available yet,
    /// or another read error). Nothing may be decided from it.
    case cannotReadYet

    var membership: CrewMembership? {
        if case .member(let membership) = self { return membership }
        return nil
    }
}

/// What a membership set aside is marked with, by its file's name
/// (`CrewHelperFiles.saveMark`).
nonisolated struct CrewMembershipMark: Equatable {
    var ending: CrewEnding.Reason?
    var accountChanged: Bool

    static let all: [CrewMembershipMark] = [nil, .ended, .left, .accountChanged].flatMap { ending in
        [true, false].map { CrewMembershipMark(ending: ending, accountChanged: $0) }
    }.filter { $0.ending != nil || $0.accountChanged }

    private init(ending: CrewEnding.Reason?, accountChanged: Bool) {
        self.ending = ending
        self.accountChanged = accountChanged
    }

    /// With neither, the copy still may not be opened: the account's is the
    /// one that is read again.
    init(_ membership: CrewMembership) {
        self.init(ending: membership.endingPending,
                  accountChanged: membership.accountChanged || membership.endingPending == nil)
    }

    var fileName: String {
        "membership-\(ending?.rawValue ?? "open")\(accountChanged ? "-other-account" : "").json"
    }

    /// `membership`, as it was before the mark, with it.
    func marking(_ membership: CrewMembership) -> CrewMembership {
        var marked = accountChanged ? membership.signedOut() : membership
        marked.endingPending = ending
        marked.hasLeft = ending == .left
        return marked
    }
}

/// A check of whether the joined zone is still there.
nonisolated enum CrewZoneCheck: String, Codable, Equatable {
    /// iCloud said something that may mean it is gone: ask before acting.
    case owed
    /// Asked, and it is there: deletions heard before a fetch finishes
    /// without error are old ones, and start no other check.
    case answeredThere
}

/// What a fetch from nothing has brought so far, by record name.
nonisolated struct CrewFullFetch: Codable, Equatable {
    var brought: Set<String> = []
}

/// Where a helper's phone keeps its copy of a crew: one folder,
/// `Application Support/CrewHelper/`, data protected (readable after the
/// first unlock, for a sync in the background) and left out of device
/// backups, so a backup restored after the owner removed someone can't
/// bring the clients' details back. One crew at a time: one membership, one
/// store.
///
/// The folder is made in one place, `prepare()`, which sets the protection
/// and the backup exclusion every time: a wipe removes the folder, and the
/// exclusion with it.
nonisolated struct CrewHelperFiles {
    let root: URL
    var fileManager: FileManager = .default
    /// How a file is read: tests make it fail as a locked phone does.
    var readData: (URL) throws -> Data = { try Data(contentsOf: $0) }
    /// How recorded work is written: whole, or not at all. Tests make it
    /// fail as a full disk does.
    var writeWork: (Data, URL) throws -> Void = {
        try $0.write(to: $1, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    static let membershipName = "membership.json"
    /// Room kept from joining on, for a mark on the membership that must be
    /// saved on a full phone (`saveMark`).
    static let spareName = "spare.bin"
    static let spareSize = 64 * 1024
    static let storeName = "crew.store"
    /// Only between an ending and its message being seen (`CrewEnding`).
    static let endedName = "ended.json"
    /// Only while a leave iCloud didn't confirm is owed: the zone, nothing else.
    static let leaveOwedName = "leave-owed.json"
    /// The crew's open runs but this phone's own, as last fetched. It goes
    /// with the copy.
    static let runsName = "runs.json"
    /// What was entered in Record Job at a stop not completed yet
    /// (`CrewJobDraft`). It goes with the copy.
    static let draftsName = "job-drafts.json"
    /// The pictures of those jobs' photos. They go with it.
    static let draftPicturesName = "job-photos"
    /// Entered jobs that went with a run, until that is said (`CrewLostWork`).
    static let lostName = "lost-jobs.json"
    /// What this phone recorded, until the business has it (`CrewOutbox`).
    static let outboxName = "outbox"

    /// The app's: Application Support/CrewHelper.
    static var app: CrewHelperFiles {
        let support = (try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                     appropriateFor: nil, create: true))
            ?? FileManager.default.temporaryDirectory
        return CrewHelperFiles(root: support.appending(path: "CrewHelper", directoryHint: .isDirectory))
    }

    var membershipFile: URL { root.appending(path: Self.membershipName) }
    var spareFile: URL { root.appending(path: Self.spareName) }
    var storeFile: URL { root.appending(path: Self.storeName) }
    var endedFile: URL { root.appending(path: Self.endedName) }
    var leaveOwedFile: URL { root.appending(path: Self.leaveOwedName) }
    var runsFile: URL { root.appending(path: Self.runsName) }
    var draftsFile: URL { root.appending(path: Self.draftsName) }
    var draftPicturesFolder: URL { root.appending(path: Self.draftPicturesName, directoryHint: .isDirectory) }
    var outboxFolder: URL { root.appending(path: Self.outboxName, directoryHint: .isDirectory) }
    var picturesFolder: URL { outboxFolder.appending(path: "photos", directoryHint: .isDirectory) }

    /// The store and the files SQLite keeps beside it.
    var storeFiles: [URL] {
        ["", "-shm", "-wal"].map { root.appending(path: Self.storeName + $0) }
    }

    /// Makes the folder if it isn't there, and sets its protection and
    /// backup exclusion either way.
    func prepare() throws { try prepare(root) }

    /// The same for the outbox, inside it.
    func prepareOutbox() throws {
        for folder in [root, outboxFolder, picturesFolder] { try prepare(folder) }
    }

    private func prepare(_ url: URL) throws {
        let protection: [FileAttributeKey: Any] = [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
        if !fileManager.fileExists(atPath: url.path) {
            try fileManager.createDirectory(at: url, withIntermediateDirectories: true, attributes: protection)
        } else {
            try fileManager.setAttributes(protection, ofItemAtPath: url.path)
        }
        var folder = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
    }

    /// The membership, if any, and whether it could be read at all. One set
    /// aside (`saveMark`) has the mark its file's name says.
    func readMembership() -> CrewMembershipRead {
        let mark = fileManager.fileExists(atPath: membershipFile.path) ? nil : markSetAside
        let file = mark.map(setAsideFile) ?? membershipFile
        guard fileManager.fileExists(atPath: file.path) else { return .none }
        let data: Data
        do { data = try readData(file) } catch { return .cannotReadYet }
        guard let membership = try? JSONDecoder().decode(CrewMembership.self, from: data) else { return .unreadable }
        return .member(mark?.marking(membership) ?? membership)
    }

    func save(_ membership: CrewMembership) throws {
        try prepare()
        try writeWork(JSONEncoder().encode(membership), membershipFile)
        // It says what theirs did, and more.
        for mark in CrewMembershipMark.all { try? removeIfPresent(setAsideFile(mark)) }
    }

    // MARK: A mark that must be saved

    /// Saves a membership whose copy may not be opened again: its ending
    /// couldn't be finished, or the Apple Account changed. On a full phone it
    /// is tried once more in the spare file's room. With no room even then,
    /// the file there gets a name that says it, which needs none.
    func saveMark(_ membership: CrewMembership) throws {
        do { try save(membership) } catch {
            try? removeIfPresent(spareFile)
            do { try save(membership) } catch { try setAside(as: CrewMembershipMark(membership)) }
        }
    }

    private func setAsideFile(_ mark: CrewMembershipMark) -> URL { root.appending(path: mark.fileName) }

    private var markSetAside: CrewMembershipMark? {
        CrewMembershipMark.all.first { fileManager.fileExists(atPath: setAsideFile($0).path) }
    }

    /// The membership is known by its file's name only: to be written whole
    /// when there is room.
    var isMembershipSetAside: Bool {
        !fileManager.fileExists(atPath: membershipFile.path) && markSetAside != nil
    }

    private func setAside(as mark: CrewMembershipMark) throws {
        let isWhole = fileManager.fileExists(atPath: membershipFile.path)
        guard let from = isWhole ? membershipFile : markSetAside.map(setAsideFile) else { throw CocoaError(.fileNoSuchFile) }
        let file = setAsideFile(mark)
        guard from != file else { return }
        for old in CrewMembershipMark.all where setAsideFile(old) != from { try removeIfPresent(setAsideFile(old)) }
        try fileManager.moveItem(at: from, to: file)
    }

    /// Keeps the room for a mark, unless it is there.
    func keepSpare() throws {
        guard !fileManager.fileExists(atPath: spareFile.path) else { return }
        try prepare()
        try writeWork(Data(repeating: 0xA5, count: Self.spareSize), spareFile)
    }

    private func removeMembership() throws {
        for file in [spareFile, membershipFile] + CrewMembershipMark.all.map(setAsideFile) { try removeIfPresent(file) }
    }

    /// Whether a file couldn't be written because the phone is full.
    static func isOutOfSpace(_ error: any Error) -> Bool {
        let error = error as NSError
        if error.domain == NSCocoaErrorDomain, error.code == CocoaError.fileWriteOutOfSpace.rawValue { return true }
        if error.domain == NSPOSIXErrorDomain, [ENOSPC, EDQUOT].contains(Int32(error.code)) { return true }
        return error.underlyingErrors.contains { isOutOfSpace($0) }
    }

    /// Whether the helper's store is on this device.
    var hasStore: Bool { storeFiles.contains { fileManager.fileExists(atPath: $0.path) } }

    /// The copy and its membership, in the order an ending takes: the store
    /// and its sidecar files, then what is said about the ending
    /// (`ending`, when there is one; a failure to write it doesn't stop the
    /// wipe, and the message is still shown in this launch, unless it names
    /// what the wipe takes: that isn't removed before it is written), then the
    /// recorded work iCloud confirmed, then `membership.json`. Any other
    /// file in the folder stays, and above all work iCloud has not
    /// confirmed, with its photos: only its helper can say that it goes.
    /// The store must not be open.
    func wipeCopy(saying ending: CrewEnding? = nil) throws {
        // Its going makes room for the message, which may name the jobs entered.
        try removeStore(keepingDrafts: true)
        try? removeIfPresent(spareFile)
        if let ending {
            do { try save(ending) } catch { if !ending.lost.isEmpty { throw error } }
        }
        try removeDrafts()
        try removeConfirmedWork()
        try removeMembership()
    }

    // MARK: The crew's open runs

    /// By record name. A run this build can't read isn't listed.
    private func storedRuns() -> [String: CrewStoredRecord] {
        guard fileManager.fileExists(atPath: runsFile.path), let data = try? readData(runsFile) else { return [:] }
        return (try? JSONDecoder().decode([String: CrewStoredRecord].self, from: data)) ?? [:]
    }

    func readRuns() -> [CrewRun] {
        storedRuns().values.compactMap { try? CrewRun(record: $0.record) }.sorted { $0.startedAt < $1.startedAt }
    }

    /// Adds or replaces `open`, and takes out `over`.
    func updateRuns(with open: [String: CrewRun], over: Set<String>) throws {
        let before = storedRuns()
        var runs = before.filter { !over.contains($0.key) }
        for (name, run) in open { runs[name] = CrewStoredRecord(run.record) }
        guard runs != before else { return }
        try prepare()
        try writeWork(JSONEncoder().encode(runs), runsFile)
    }

    // MARK: Jobs entered and not completed yet

    /// By the name their reports will have.
    func readDrafts() -> [String: CrewJobDraft] {
        guard fileManager.fileExists(atPath: draftsFile.path), let data = try? readData(draftsFile) else { return [:] }
        return (try? JSONDecoder().decode([String: CrewJobDraft].self, from: data)) ?? [:]
    }

    func save(_ drafts: [String: CrewJobDraft]) throws {
        try prepare()
        try writeWork(JSONEncoder().encode(drafts), draftsFile)
    }

    func draftPictureFile(photoID: String) -> URL { draftPicturesFolder.appending(path: photoID + ".jpg") }

    func saveDraftPicture(_ picture: Data, photoID: String) throws {
        for folder in [root, draftPicturesFolder] { try prepare(folder) }
        try writeWork(picture, draftPictureFile(photoID: photoID))
    }

    /// The pictures no job in `drafts` has: taken off again, or of a save
    /// that didn't go through.
    func removeDraftPictures(notIn drafts: [String: CrewJobDraft]) {
        let kept = Set(drafts.values.flatMap(\.photos).map { draftPictureFile(photoID: $0.id).lastPathComponent })
        let pictures = (try? fileManager.contentsOfDirectory(at: draftPicturesFolder, includingPropertiesForKeys: nil)) ?? []
        for picture in pictures where !kept.contains(picture.lastPathComponent) { try? removeIfPresent(picture) }
    }

    // MARK: The ending, until it is seen

    func save(_ ending: CrewEnding) throws {
        try prepare()
        try writeWork(JSONEncoder().encode(ending), endedFile)
    }

    /// The ending not yet seen, if any. A file that can't be read now is
    /// none for now: it is read again at the next look.
    func readEnding() -> CrewEnding? {
        guard fileManager.fileExists(atPath: endedFile.path), let data = try? readData(endedFile) else { return nil }
        return try? JSONDecoder().decode(CrewEnding.self, from: data)
    }

    func removeEnding() throws { try removeIfPresent(endedFile) }

    // MARK: Leaves owed

    /// Every leave owed: written before a leave is tried, each removed when
    /// iCloud says "left" or "not there". Each holds a zone's identity and
    /// whether it belongs to another Apple Account, nothing else.
    func readLeavesOwed() -> [CrewOwedLeave] {
        guard fileManager.fileExists(atPath: leaveOwedFile.path), let data = try? readData(leaveOwedFile) else { return [] }
        if let list = try? JSONDecoder().decode([CrewOwedLeave].self, from: data) { return list }
        // The first shape, one crew alone (never in a release).
        if let one = try? JSONDecoder().decode(CrewOwedLeave.self, from: data) { return [one] }
        return []
    }

    /// Writes `leaves`, or removes the file when there are none.
    func saveLeavesOwed(_ leaves: [CrewOwedLeave]) throws {
        guard !leaves.isEmpty else { return try removeIfPresent(leaveOwedFile) }
        try prepare()
        try JSONEncoder().encode(leaves).write(to: leaveOwedFile, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    /// Owes a leave of `zone` for the account signed in now. One marked as
    /// another account's stays beside it.
    func saveLeaveOwed(_ zone: CrewZoneIdentity) throws {
        var leaves = readLeavesOwed()
        guard !leaves.contains(CrewOwedLeave(zone)) else { return }
        leaves.append(CrewOwedLeave(zone))
        try saveLeavesOwed(leaves)
    }

    /// iCloud answered for the account signed in now: that leave is done.
    /// Another account's is not.
    func removeLeaveOwed(_ zone: CrewZoneIdentity) throws {
        let leaves = readLeavesOwed()
        let kept = leaves.filter { $0 != CrewOwedLeave(zone) }
        if kept != leaves { try saveLeavesOwed(kept) }
    }

    /// Joined `zone` again: none is owed for it, whoever's.
    func removeEveryLeaveOwed(for zone: CrewZoneIdentity) throws {
        let leaves = readLeavesOwed()
        let kept = leaves.filter { $0.zone != zone }
        if kept != leaves { try saveLeavesOwed(kept) }
    }

    /// The Apple Account changed: every leave owed now is another account's.
    func markLeavesOwedAsOtherAccount() throws {
        let leaves = readLeavesOwed()
        let marked = leaves.map { CrewOwedLeave($0.zone, otherAccount: true) }
        if marked != leaves { try saveLeavesOwed(marked) }
    }

    /// At launch, before anything opens it: a store whose membership is
    /// missing, or was read and isn't one, can never be ended, so it is
    /// deleted. A membership that can't be read yet (a locked phone) keeps
    /// it. Returns whether it was deleted. Other files in the folder stay.
    /// `beforeRemoving`: names what would be lost with it; false when that
    /// couldn't be written, and then everything stays for another try.
    @discardableResult
    func removeOrphanStore(beforeRemoving: () -> Bool = { true }) throws -> Bool {
        guard hasStore else { return false }
        switch readMembership() {
        case .member, .cannotReadYet: return false
        case .none, .unreadable: break
        }
        guard beforeRemoving() else { return false }
        try removeStore()
        try removeConfirmedWork()
        // None, or a damaged one.
        try removeMembership()
        return true
    }

    /// Every erase path: the whole folder, recorded work and its photos
    /// included, except a leave still owed
    /// (`leave-owed.json`), which is kept until iCloud confirms it.
    func eraseAll() throws {
        guard fileManager.fileExists(atPath: leaveOwedFile.path) else {
            try removeIfPresent(root)
            return
        }
        let items = try fileManager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        for item in items where item.lastPathComponent != Self.leaveOwedName { try removeIfPresent(item) }
    }

    /// The copy alone, when the iCloud account changed: the store, the
    /// other helpers' runs, and jobs not completed, with their pictures. It
    /// must not be open. `keepingDrafts`: a run is saved, and comes back for
    /// the person who started it with what they had entered.
    func removeStore(keepingDrafts: Bool = false) throws {
        for file in storeFiles + [runsFile] { try removeIfPresent(file) }
        if !keepingDrafts { try removeDrafts() }
    }

    private func removeDrafts() throws {
        for file in [draftsFile, draftPicturesFolder] { try removeIfPresent(file) }
    }

    func removeIfPresent(_ url: URL) throws {
        guard fileManager.fileExists(atPath: url.path) else { return }
        try fileManager.removeItem(at: url)
    }
}

/// A leave of a crew iCloud hasn't confirmed. `otherAccount`: owed by an
/// Apple Account no longer signed in here, so asking iCloud now would ask
/// as the wrong account ("not there" would say nothing about it). Such a
/// leave is never tried and never taken as done; joining that crew again
/// or Delete Everything clears it. No account identifier is kept.
nonisolated struct CrewOwedLeave: Codable, Equatable {
    var name: String
    var ownerName: String
    var otherAccount: Bool

    init(_ zone: CrewZoneIdentity, otherAccount: Bool = false) {
        name = zone.name
        ownerName = zone.ownerName
        self.otherAccount = otherAccount
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decode(String.self, forKey: .name)
        ownerName = try container.decode(String.self, forKey: .ownerName)
        otherAccount = try container.decodeIfPresent(Bool.self, forKey: .otherAccount) ?? false
    }

    var zone: CrewZoneIdentity { CrewZoneIdentity(name: name, ownerName: ownerName) }
}

/// An ending of a helper's membership, kept in `ended.json` until the
/// person has seen it said: the company's name and why.
nonisolated struct CrewEnding: Codable, Equatable {
    enum Reason: String, Codable, Equatable {
        /// The owner removed this helper or stopped sharing.
        case ended
        case left
        /// The Apple Account on this phone changed.
        case accountChanged
    }

    var companyName: String
    var reason: Reason
    /// What was entered and went with a run the ending took, and the photos
    /// of sent jobs that hadn't gone, or couldn't.
    var lost: [CrewLostWork.Stop] = []
    /// The Apple Account on this phone changed since: who was on the crew is
    /// never said to be the person reading it. Never set with the reason
    /// `accountChanged`, which has words of its own.
    var mayBeAnothers = false
}

nonisolated extension CrewEnding {
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        companyName = try container.decode(String.self, forKey: .companyName)
        reason = try container.decode(Reason.self, forKey: .reason)
        lost = try container.decodeIfPresent([CrewLostWork.Stop].self, forKey: .lost) ?? []
        mayBeAnothers = try container.decodeIfPresent(Bool.self, forKey: .mayBeAnothers) ?? false
    }
}

/// Removes everything of a helper's copy from this device, and (Delete
/// Everything) takes this person off the crew in iCloud first.
@MainActor
protocol CrewHelperErasing {
    func eraseAll() throws
    /// Leaves the crew this phone is on, or the one a leave is owed for.
    /// Throws when iCloud didn't confirm: the leave stays owed.
    func leaveCrew() async throws
}

extension CrewHelperErasing {
    /// Files alone can't leave anything.
    func leaveCrew() async throws {}
}

extension CrewHelperFiles: CrewHelperErasing {}

/// What Delete Account & Data erases of crew on this device, through the
/// one hook `AccountEraser` calls (`CrewErasing`): the owner's crew sharing
/// (its zone, and its state here), and a helper's copy of a crew.
@MainActor
struct CrewErasers: CrewErasing {
    /// The owner's side: `CrewSync`.
    var owner: any CrewErasing
    /// A helper's copy: nothing of it is in iCloud to delete. The app's is
    /// `CrewHelperSync`, which stops before its folder goes.
    var helper: any CrewHelperErasing

    /// The app's.
    static var app: CrewErasers { CrewErasers(owner: CrewSync.shared, helper: CrewHelperSync.shared) }

    /// The owner's zone. A helper's copy has none.
    func deleteZone() async throws {
        try await owner.deleteZone()
    }

    /// The crew this phone helps on (Delete Everything): left in iCloud.
    func leaveHelpersCrew() async throws {
        try await helper.leaveCrew()
    }

    /// Both sides; the helper's is tried even when the owner's fails, and
    /// the first error is thrown.
    func eraseLocalState() throws {
        var failure: (any Error)?
        do { try owner.eraseLocalState() } catch { failure = error }
        do { try helper.eraseAll() } catch { failure = failure ?? error }
        if let failure { throw failure }
    }
}
