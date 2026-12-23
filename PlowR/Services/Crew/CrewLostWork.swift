import Foundation

/// What a helper entered in Record Job and can't be sent any more, because
/// its run ended with no End Route from them. Kept in `lost-jobs.json` until
/// it has been said: the run may end with no screen up, or while PlowR is
/// closed, and its drafts and pictures go at once.
nonisolated struct CrewLostWork: Codable, Equatable {
    struct Stop: Codable, Equatable {
        enum Why: String, Codable {
            /// Entered, and the stop was never done.
            case notDone
            /// Saved once the stop was done.
            case alreadyDone
            /// Saved while the route wasn't at the stop.
            case late
            /// A change to a job already recorded, which couldn't be stored
            /// on the phone.
            case notStored
            /// Typed in Can't Service, and not saved.
            case reason
            /// Only photos: their job was sent.
            case photos
            /// A photo taken off, or given another label, which iCloud had
            /// by then: the rest of the change was kept.
            case photoStayed
        }

        /// The stop's ID: two clients may have the same name.
        var id: String
        var name: String
        var photos = 0
        var why: Why
        /// Entered by somebody else, or by who isn't known: never said to
        /// be what the person reading it entered.
        var mayBeAnothers = false
        /// Photos that iCloud was handed and hasn't answered for: whether
        /// they were sent isn't known.
        var mayBeSent = false
    }

    /// Why its run ended.
    enum Ended: String, Codable {
        /// Its route isn't shared with this phone any more.
        case unshared
        /// Another Apple Account's: nothing here says whose.
        case otherAccount
        /// Found with no run it belongs to.
        case leftover
    }

    var runID: String?
    var routeName = ""
    var ended = Ended.unshared
    var stops: [Stop] = []

    /// Nothing to say: a run that ended by its route going is said anyway.
    var isSilent: Bool { stops.isEmpty && (ended != .unshared || routeName.isEmpty) }

    /// The same, for whoever reads it. Under another Apple Account the
    /// route's end isn't theirs to hear of, and none of its jobs is sent.
    var mayBeAnothers: CrewLostWork {
        CrewLostWork(runID: runID, routeName: routeName, ended: .otherAccount, stops: stops.mayBeAnothers)
    }

    /// The stops lost for `why`, each with its photos.
    @MainActor func names(_ why: Stop.Why) -> [String] { stops.names(why) }

    @MainActor var title: String {
        switch ended {
        case .unshared where !routeName.isEmpty: CrewRunCopy.unshared(route: routeName)
        case .unshared, .leftover, .otherAccount:
            !stops.isEmpty && stops.allSatisfy { $0.why == .photoStayed } ? CrewRunCopy.photoStaysTitle : CrewRunCopy.lostTitle
        }
    }

    @MainActor var text: String {
        if ended == .unshared, !routeName.isEmpty { return CrewRunCopy.unsharedText(stops) }
        return CrewRunCopy.lostText(stops) ?? ""
    }
}

extension [CrewLostWork.Stop] {
    /// The same, for whoever reads it.
    nonisolated var mayBeAnothers: [CrewLostWork.Stop] {
        map { stop in
            var stop = stop
            stop.mayBeAnothers = true
            return stop
        }
    }

    func names(_ why: CrewLostWork.Stop.Why) -> [String] {
        filter { $0.why == why }.map { CrewRunCopy.job(at: $0.name, photos: $0.photos) }
    }
}

nonisolated extension CrewLostWork.Stop {
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        photos = try container.decodeIfPresent(Int.self, forKey: .photos) ?? 0
        why = try container.decode(Why.self, forKey: .why)
        mayBeAnothers = try container.decodeIfPresent(Bool.self, forKey: .mayBeAnothers) ?? false
        mayBeSent = try container.decodeIfPresent(Bool.self, forKey: .mayBeSent) ?? false
    }
}

nonisolated extension CrewLostWork {
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        runID = try container.decodeIfPresent(String.self, forKey: .runID)
        routeName = try container.decodeIfPresent(String.self, forKey: .routeName) ?? ""
        ended = (try? container.decodeIfPresent(Ended.self, forKey: .ended)) ?? .leftover
        stops = try container.decodeIfPresent([Stop].self, forKey: .stops) ?? []
    }
}

/// Can't Service, open at a stop: what is picked and typed there, kept here
/// so that a run ending under it can name its stop.
@MainActor
@Observable
final class CrewReasonAtStop: Identifiable {
    nonisolated let id: UUID
    let run: UUID?
    let clientName: String
    @ObservationIgnored private let opened: CantService.Draft
    var draft: CantService.Draft

    /// Something is picked or typed that wasn't when it opened, or was left
    /// from a try that couldn't be saved.
    var isEntered: Bool { !draft.note.isEmpty || draft.preset != opened.preset }

    init(stopID: UUID, run: UUID?, clientName: String, draft: CantService.Draft? = nil) {
        id = stopID
        self.run = run
        self.clientName = clientName
        let blank = CantService.Draft(stopID: stopID, preset: CantService.presets[0], note: "")
        opened = blank
        self.draft = draft ?? blank
    }
}

nonisolated extension CrewHelperFiles {
    var lostFile: URL { root.appending(path: Self.lostName) }

    /// Throws when it is there and can't be read now: nothing may replace it.
    func readLost() throws -> [CrewLostWork] {
        guard fileManager.fileExists(atPath: lostFile.path) else { return [] }
        let data = try readData(lostFile)
        return (try? JSONDecoder().decode([CrewLostWork].self, from: data)) ?? []
    }

    func save(_ lost: [CrewLostWork]) throws {
        guard !lost.isEmpty else { return try removeIfPresent(lostFile) }
        try prepare()
        try writeWork(JSONEncoder().encode(lost), lostFile)
    }
}
