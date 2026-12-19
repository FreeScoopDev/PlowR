import Foundation

/// A crew invite as a plain value: what PlowR reads from the share's
/// metadata when someone taps an invite link, so the join rules can be
/// tested without CloudKit. The metadata object itself stays beside it, in
/// memory, for the accept call; nothing here is stored until the helper
/// joins (`CrewMembership`), and the people on the share are never part of
/// it.
nonisolated struct CrewInvite: Equatable {
    /// This person's place on the share, as iCloud gives it.
    enum Status: Equatable {
        /// Invited, not joined yet: Join accepts.
        case pending
        /// Already joined with this Apple Account (a second device, a
        /// reinstall): Join sets up without accepting again.
        case accepted
        /// Taken off the share.
        case removed
        case unknown
    }

    /// What this person may do in the zone, as iCloud gives it. A helper's
    /// build writes nothing whatever it says.
    enum Permission: Equatable {
        case none
        case readOnly
        case readWrite
        case unknown
    }

    /// Why PlowR won't use an invite: it accepts only shares its own owner
    /// side made, a zone-wide share of the `PlowRCrew` zone in the crew
    /// container.
    enum Refusal: Equatable {
        case otherContainer
        case otherZone
        case notZoneWide
    }

    var containerID: String
    var zoneName: String
    /// The iCloud account the zone belongs to. In the shared database every
    /// owner's zone is called `PlowRCrew`, so this tells them apart. An
    /// account identifier: never logged, exported, or put in a fixture
    /// taken from a real account.
    var zoneOwnerName: String
    /// The share's title (`CrewCopy.shareTitle`): "<Company> crew".
    var shareTitle: String
    /// The owner's name as iCloud gives it.
    var ownerName: String
    /// Whether the share covers the whole zone (`CKRecordNameZoneWideShare`).
    var isZoneWide: Bool
    var status: Status
    /// Whether the person tapping is the share's owner: their own link.
    var isOwner: Bool
    var permission: Permission

    /// Why PlowR can't use this invite, or nil when it can.
    var refusal: Refusal? {
        if containerID != CrewSync.containerID { return .otherContainer }
        if zoneName != CrewSync.zoneName { return .otherZone }
        if !isZoneWide { return .notZoneWide }
        return nil
    }

    /// The business's name from the share's title, before its own record
    /// has been fetched: the title without its " crew" ending. Nil when the
    /// title gives none, including "PlowR crew", which is what a business
    /// with no name writes (never "PlowR" as a company).
    var companyName: String? {
        let title = shareTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard title != CrewCopy.shareTitle(companyName: "") else { return nil }
        // With a space in front, a title of just "crew" ends in " crew" too.
        let padded = " " + title
        let suffix = " crew"
        let name = padded.hasSuffix(suffix) ? String(padded.dropLast(suffix.count)) : padded
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// The zone the invite is for.
    var zone: CrewZoneIdentity { CrewZoneIdentity(name: zoneName, ownerName: zoneOwnerName) }
}

/// A joined zone: its name and its owner's account name, which together are
/// the zone's ID in the helper's shared database.
nonisolated struct CrewZoneIdentity: Codable, Equatable, Hashable {
    var name: String
    var ownerName: String
}
