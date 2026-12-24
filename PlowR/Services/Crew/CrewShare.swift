import CloudKit
import Foundation

/// One person on the crew zone's share, as iCloud lists them: reduced to
/// what the Helpers list needs, so the rules are tested without iCloud.
nonisolated struct CrewParticipant: Equatable {
    enum Acceptance: Equatable {
        case pending, accepted, removed, unknown
    }

    /// Their participant ID on the share. Never logged.
    var id: String
    var isOwner = false
    var acceptance: Acceptance
    /// Their name as iCloud gives it; empty until they join, usually.
    var name = ""
    /// What the invitation went to.
    var email: String?
    var phone: String?
    /// Their iCloud ID in the crew container: the one iCloud puts on the
    /// records they make (`CrewRecordOrigin.createdBy`). nil until iCloud
    /// knows who they are. Never logged.
    var userRecordID: String?
}

/// A helper on the Helpers list: someone invited or joined, never the owner.
nonisolated struct CrewMember: Equatable, Identifiable {
    var id: String
    /// Their name, or the phone number or email the invite went to.
    var name: String
    var hasJoined: Bool
    /// As `CrewParticipant.userRecordID`: whose runs are theirs.
    var userRecordID: String?

    var standing: String { hasJoined ? "Joined" : "Invited" }
}

nonisolated enum CrewMembers {
    /// The Helpers list from the share's people: the owner left out, anyone
    /// removed left out, everyone else counted whether or not they joined.
    /// In name order, so every owner device shows the same list.
    static func list(from participants: [CrewParticipant]) -> [CrewMember] {
        participants
            .filter { !$0.isOwner && $0.acceptance != .removed }
            .map { CrewMember(id: $0.id, name: name(of: $0), hasJoined: $0.acceptance == .accepted, userRecordID: $0.userRecordID) }
            .sorted {
                let order = $0.name.localizedCaseInsensitiveCompare($1.name)
                return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
            }
    }

    private static func name(of participant: CrewParticipant) -> String {
        for candidate in [participant.name, participant.phone ?? "", participant.email ?? ""] {
            let text = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { return text }
        }
        return "Helper"
    }
}

/// iCloud's copy of the crew zone's share at one moment: its people, and
/// the share itself for the store that made the copy (nil from a fake).
struct CrewShareCopy {
    var participants: [CrewParticipant]
    var share: CKShare?
}

/// What the system's sharing sheet needs to invite people to the share.
struct CrewInvitation: Identifiable {
    let id = UUID()
    let share: CKShare
    let container: CKContainer
    let title: String
}

enum CrewShareError: Error {
    /// iCloud has a newer copy of the share than the one a save started from.
    case changed
}

/// The share work that reaches iCloud. The app's is `CloudCrewShareStore`;
/// tests and the simulator's sample launch pass a fake.
@MainActor
protocol CrewShareStore: AnyObject {
    /// iCloud's latest copy of the crew zone's share; nil when there is no
    /// share (never made, or deleted from the system's sheet) or no zone.
    func fetch() async throws -> CrewShareCopy?
    /// Makes the zone's share, for people the owner names only.
    func create(title: String) async throws -> CrewShareCopy
    /// Saves `copy` with one person taken off. Throws
    /// `CrewShareError.changed` when iCloud's copy is newer than `copy`.
    func save(_ copy: CrewShareCopy, removing participantID: String) async throws -> CrewShareCopy
    /// For the system's sheet; nil when there is nothing to present.
    func invitation(for copy: CrewShareCopy) -> CrewInvitation?
}

/// The rules of share work, over a `CrewShareStore`: a share is made only
/// when there is none, and a change always starts from iCloud's latest copy.
@MainActor
final class CrewShares {
    private let store: any CrewShareStore
    /// Everyone on the share when `members` last read it.
    private(set) var people: [CrewParticipant] = []

    init(store: any CrewShareStore) {
        self.store = store
    }

    /// Everyone invited or joined. No share: nobody.
    func members() async throws -> [CrewMember] {
        people = try await store.fetch()?.participants ?? []
        return CrewMembers.list(from: people)
    }

    /// The share to invite people to: iCloud's, or a new one when there is
    /// none (the first invite, or after the share was deleted).
    func shareForInvite(title: String) async throws -> CrewShareCopy {
        if let existing = try await store.fetch() { return existing }
        return try await store.create(title: title)
    }

    func invitation(for copy: CrewShareCopy) -> CrewInvitation? {
        store.invitation(for: copy)
    }

    /// Takes `member` off the share: their routes leave their phone, or
    /// their invitation stops working. Starts from iCloud's latest copy,
    /// and once more from a newer one if iCloud's changed meanwhile. Gives
    /// back the list after.
    func remove(_ member: CrewMember) async throws -> [CrewMember] {
        var triedAgain = false
        while true {
            guard let latest = try await store.fetch() else { return [] }
            guard latest.participants.contains(where: { $0.id == member.id && !$0.isOwner }) else {
                // Already gone (removed on another device).
                return CrewMembers.list(from: latest.participants)
            }
            do {
                let saved = try await store.save(latest, removing: member.id)
                return CrewMembers.list(from: saved.participants)
            } catch CrewShareError.changed where !triedAgain {
                triedAgain = true
            }
        }
    }
}

/// The app's share store: the crew container's private database. Made only
/// when this device knows a crew zone (`CrewModel`), so never in a release
/// build, under tests, or in the offline demo.
final class CloudCrewShareStore: CrewShareStore {
    private lazy var container = CKContainer(identifier: CrewSync.containerID)
    private let zoneID = CKRecordZone.ID(zoneName: CrewSync.zoneName, ownerName: CKCurrentUserDefaultName)

    private var shareID: CKRecord.ID {
        CKRecord.ID(recordName: CKRecordNameZoneWideShare, zoneID: zoneID)
    }

    func fetch() async throws -> CrewShareCopy? {
        do {
            guard let share = try await container.privateCloudDatabase.record(for: shareID) as? CKShare else {
                return nil
            }
            return Self.copy(of: share)
        } catch let error as CKError where Self.saysNothingThere(error) {
            return nil
        }
    }

    func create(title: String) async throws -> CrewShareCopy {
        let share = CKShare(recordZoneID: zoneID)
        // Only people the owner names; nobody can ask to join. No picture:
        // the business's logo is never shared.
        share.publicPermission = .none
        share[CKShare.SystemFieldKey.title] = title
        return try await save(share)
    }

    func save(_ copy: CrewShareCopy, removing participantID: String) async throws -> CrewShareCopy {
        guard let share = copy.share else { return copy }
        for participant in share.participants
        where participant.role != .owner && participant.participantID == participantID {
            share.removeParticipant(participant)
        }
        return try await save(share)
    }

    func invitation(for copy: CrewShareCopy) -> CrewInvitation? {
        guard let share = copy.share else { return nil }
        let title = (share[CKShare.SystemFieldKey.title] as? String) ?? CrewCopy.shareTitle(companyName: "")
        return CrewInvitation(share: share, container: container, title: title)
    }

    private func save(_ share: CKShare) async throws -> CrewShareCopy {
        do {
            let (saved, _) = try await container.privateCloudDatabase.modifyRecords(saving: [share], deleting: [])
            guard let result = saved[share.recordID] else { throw CKError(.internalError) }
            let record = try result.get()
            return Self.copy(of: (record as? CKShare) ?? share)
        } catch let error as CKError where error.code == .serverRecordChanged {
            throw CrewShareError.changed
        }
    }

    private static func saysNothingThere(_ error: CKError) -> Bool {
        error.code == .unknownItem || error.code == .zoneNotFound || error.code == .userDeletedZone
    }

    private static func copy(of share: CKShare) -> CrewShareCopy {
        CrewShareCopy(participants: participants(of: share), share: share)
    }

    /// The people on `share`, however it was come by.
    static func participants(of share: CKShare) -> [CrewParticipant] {
        share.participants.map { participant(from: $0) }
    }

    private static func participant(from participant: CKShare.Participant) -> CrewParticipant {
        let identity = participant.userIdentity
        let name = identity.nameComponents.map { PersonNameComponentsFormatter.localizedString(from: $0, style: .default) }
        let acceptance: CrewParticipant.Acceptance
        switch participant.acceptanceStatus {
        case .pending: acceptance = .pending
        case .accepted: acceptance = .accepted
        case .removed: acceptance = .removed
        case .unknown: acceptance = .unknown
        @unknown default: acceptance = .unknown
        }
        return CrewParticipant(id: participant.participantID, isOwner: participant.role == .owner,
                               acceptance: acceptance, name: name ?? "",
                               email: identity.lookupInfo?.emailAddress, phone: identity.lookupInfo?.phoneNumber,
                               userRecordID: identity.userRecordID?.recordName)
    }
}
