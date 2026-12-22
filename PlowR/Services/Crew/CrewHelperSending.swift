import CloudKit
import Foundation

/// Who iCloud says this person is, in the crew's container.
nonisolated struct CrewHelperIdentity: Equatable, Sendable {
    /// An account identifier: never logged, never exported.
    var memberID: String
    /// As iCloud gives it for their own place on the crew. It may be empty;
    /// nil when it couldn't be read this time.
    var memberName: String?
}

/// Why iCloud didn't save a record a helper's phone sent. None of them drops
/// the work: it stays on the phone (`CrewHelperSync`, "What iCloud answered").
nonisolated enum CrewHelperSendProblem: Error, Equatable {
    /// No connection, or busy. The engine keeps the change and tries again.
    case couldNotReach
    /// The engine keeps the change here too.
    case notSignedIn
    /// iCloud has another copy of the record than the one this was built on.
    case changedOnServer
    /// The zone is the business's, so it is their storage that is full.
    case ownersICloudFull
    case notPermitted
    case zoneNotThere
    case recordNotThere
    case tooLarge
    /// The connection went before the answer came: saved or not, nobody knows.
    case answerLost
    case other(code: Int)

    init(_ error: any Error) {
        guard let error = error as? CKError else {
            self = .other(code: (error as NSError).code)
            return
        }
        switch error.code {
        case .networkFailure, .networkUnavailable, .serviceUnavailable, .requestRateLimited, .zoneBusy,
             .accountTemporarilyUnavailable: self = .couldNotReach
        case .notAuthenticated: self = .notSignedIn
        case .serverRecordChanged: self = .changedOnServer
        case .quotaExceeded: self = .ownersICloudFull
        case .permissionFailure: self = .notPermitted
        case .zoneNotFound, .userDeletedZone: self = .zoneNotThere
        case .unknownItem: self = .recordNotThere
        case .limitExceeded: self = .tooLarge
        case .serverResponseLost: self = .answerLost
        default: self = .other(code: error.code.rawValue)
        }
    }
}

/// A record iCloud didn't save.
nonisolated struct CrewHelperFailedSave {
    var name: String
    var problem: CrewHelperSendProblem
    /// iCloud's copy, with `.changedOnServer`.
    var serverRecord: CKRecord?
}

/// The last check before anything leaves a helper's phone. iCloud lets a
/// crew member change or delete any record in the zone, the business's
/// routes included, so the line is drawn here: only a run, a report or a
/// photo, under a name of its own kind, in the joined zone, and never a
/// delete. It relies on nothing its caller did.
nonisolated enum CrewHelperOutgoing {
    /// What a helper's phone may save.
    static let types: [CrewRecordType] = [.run, .stopReport, .photo]
    /// A picture is slow on a weak signal: a few at a time.
    static let photosAtATime = 3

    static func allows(_ change: CKSyncEngine.PendingRecordZoneChange, in zone: CrewZoneIdentity) -> Bool {
        guard case .saveRecord(let id) = change, CrewZoneIdentity(id.zoneID) == zone else { return false }
        return types.contains { $0.id(fromName: id.recordName) != nil }
    }

    static func allows(_ record: CKRecord, in zone: CrewZoneIdentity) -> Bool {
        guard CrewZoneIdentity(record.recordID.zoneID) == zone,
              let type = CrewRecordType(rawValue: record.recordType), types.contains(type) else { return false }
        return type.id(fromName: record.recordID.recordName) != nil
    }

    /// The next to send of `names`: every run and report first, and only
    /// when none is left, photos.
    static func next(of names: [String]) -> [String] {
        let work = names.filter { !isPhoto($0) }
        return work.isEmpty ? Array(names.prefix(photosAtATime)) : work
    }

    static func isPhoto(_ name: String) -> Bool { CrewRecordType.photo.id(fromName: name) != nil }
}
