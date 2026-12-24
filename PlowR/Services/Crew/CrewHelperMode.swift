import Foundation

// Crew mode's decisions, kept out of the views so each can be tested as a
// value: the join window's steps, what the Routes screen shows, whether
// the stored role shows crew mode, and the words for each.

/// The business's name as crew mode says it: the name from its `business`
/// record, else the invite's (the share's title without " crew"), else
/// "this business".
enum CrewCompany {
    static let fallback = "this business"

    static func name(_ known: String?) -> String {
        let trimmed = (known ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? fallback : trimmed
    }

    /// The same, at the start of a sentence or as a title.
    static func capitalized(_ known: String?) -> String {
        let name = name(known)
        return name.prefix(1).uppercased() + name.dropFirst()
    }
}

// MARK: - Joining

/// What the join window shows instead of the join screen.
enum CrewJoinMessage: Equatable {
    /// The owner tapped their own invite link.
    case ownLink
    /// This phone is on another business's crew.
    case onAnotherCrew(other: String)
    case signInToICloud
    /// Has Join, to try again.
    case couldNotReach
    /// iCloud refused the invite.
    case refused
    /// Not a crew invite PlowR made.
    case notPlowR
    /// This phone couldn't get ready for the crew: its crew file can't be
    /// read yet, another crew's ended copy couldn't be removed, or the new
    /// membership couldn't be saved. Has Join, to try again.
    case couldNotStore
    /// Joined, and stayed in the business: its route is running.
    case finishRouteFirst
    /// The crew this phone was on had ended without its hearing, and is now
    /// off it: said first, then the invite is asked about (OK).
    case crewEnded(CrewEnding)

    /// Whether the message offers Join again (and Not Now) rather than OK.
    var offersJoin: Bool { self == .couldNotReach || self == .couldNotStore }
}

/// Where the join window is.
enum CrewJoinStep: Equatable {
    /// Looking at the crew this phone is already on, before asking.
    case checking
    /// The join screen, with its buttons.
    case asking
    case joining
    case message(CrewJoinMessage)
    /// Finished: the window closes.
    case closed
}

/// Which join button was tapped.
enum CrewJoinChoice: Equatable {
    /// No business signed in on this phone: the one Join.
    case join
    case joinAndSwitch
    case joinAndStay
}

/// What joining does to the role.
enum CrewRoleChange: Equatable {
    case none
    case toCrew
}

/// The join window's rules, as pure functions.
enum CrewJoinFlow {
    /// The first step for an invite, from what this phone already knows:
    /// nothing is asked of iCloud and nothing is accepted for it.
    static func first(for invite: CrewInvite, joinedZone: CrewZoneIdentity?) -> CrewJoinStep {
        if invite.refusal != nil { return .message(.notPlowR) }
        if invite.isOwner { return .message(.ownLink) }
        // On a crew: either this one already (nothing to join), or another,
        // which is checked before anything is said.
        if let joinedZone, joinedZone != invite.zone || invite.status == .accepted { return .checking }
        return .asking
    }

    /// The buttons the join screen offers.
    static func choices(businessSignedIn: Bool) -> [CrewJoinChoice] {
        businessSignedIn ? [.joinAndSwitch, .joinAndStay] : [.join]
    }

    /// What a pre-Join look found: nil (nothing in the way) asks.
    static func afterLook(_ outcome: CrewHelperSync.JoinOutcome?, businessSignedIn: Bool)
        -> (step: CrewJoinStep, role: CrewRoleChange) {
        guard let outcome else { return (.asking, .none) }
        return after(outcome, choice: nil, businessSignedIn: businessSignedIn, businessRouteRunning: false)
    }

    /// What Join (or a pre-Join look, with no choice) came to.
    static func after(_ outcome: CrewHelperSync.JoinOutcome, choice: CrewJoinChoice?, businessSignedIn: Bool,
                      businessRouteRunning: Bool) -> (step: CrewJoinStep, role: CrewRoleChange) {
        switch outcome {
        case .joined:
            switch choice {
            case .joinAndStay:
                return (.closed, .none)
            case .joinAndSwitch where businessRouteRunning:
                // Joined, but a business's route can't be left running
                // behind crew mode: they switch from Settings later.
                return (.message(.finishRouteFirst), .none)
            case .join, .joinAndSwitch, nil:
                return (.closed, .toCrew)
            }
        case .alreadyOn:
            // Crew mode opens; with a business signed in the phone stays
            // where it is, and its Settings switch leads there.
            return (.closed, businessSignedIn ? .none : .toCrew)
        case .ownLink: return (.message(.ownLink), .none)
        case .refused: return (.message(.notPlowR), .none)
        case .onAnotherCrew(let other): return (.message(.onAnotherCrew(other: other)), .none)
        // The other crew had ended and is gone from this phone: that is
        // said, then the invite is asked about as a first one.
        case .otherCrewEnded(let ending): return (.message(.crewEnded(ending)), .none)
        case .needsICloud: return (.message(.signInToICloud), .none)
        case .couldNotReach: return (.message(.couldNotReach), .none)
        case .notAccepted: return (.message(.refused), .none)
        case .couldNotStore: return (.message(.couldNotStore), .none)
        case .unavailable: return (.closed, .none)
        }
    }
}

/// The join window's words.
enum CrewJoinCopy {
    static func title(company: String?) -> String { "Join \(CrewCompany.name(company))'s Crew" }

    static func intro(company: String?) -> String {
        "\(CrewCompany.capitalized(company)) invited you to run their routes in PlowR."
    }

    static let youllSee = "The routes they share with you, and each stop's address, phone number, and notes."
    static let youWontSee = "Prices, invoices, or payments."

    static func goodToKnow(company: String?) -> [String] {
        ["\(CrewCompany.capitalized(company)) sees your name as it is on your Apple Account.",
         "It's free for you. You don't need PlowR Pro.",
         "You can leave at any time in Settings."]
    }

    /// Said only on a phone with a business signed in.
    static func ownBusiness(company: String?) -> String {
        "Your own business in PlowR is not affected, and its data stays separate. While you're looking at \(CrewCompany.name(company))'s routes, your own reminders, Siri shortcuts, and weather alerts are paused. You can switch back at any time in Settings."
    }

    static func button(_ choice: CrewJoinChoice) -> String {
        switch choice {
        case .join: "Join"
        case .joinAndSwitch: "Join and Switch to Crew"
        case .joinAndStay: "Join and Stay in My Business"
        }
    }

    static let joining = "Joining…"
    static let checking = "Checking…"

    static func title(_ message: CrewJoinMessage, company: String?) -> String {
        switch message {
        case .ownLink: "This is your own crew"
        case .onAnotherCrew(let other): "You're already on \(CrewCompany.name(other))'s crew"
        case .signInToICloud: "Sign in to iCloud first"
        case .couldNotReach: "Couldn't reach iCloud"
        case .refused: "This invite didn't work"
        case .notPlowR: "PlowR can't use this invite"
        case .couldNotStore: "Couldn't join yet"
        case .finishRouteFirst: "Finish or end your route first."
        case .crewEnded(let ending): CrewEndingCopy.title(ending)
        }
    }

    static func text(_ message: CrewJoinMessage, company: String?) -> String? {
        switch message {
        case .ownLink:
            "This link invites helpers to your routes. Send it to them from Settings > Crew."
        case .onAnotherCrew(let other):
            "PlowR runs one crew's routes at a time. To join \(CrewCompany.name(company)), leave \(CrewCompany.name(other))'s crew in Settings, then tap the invite link again."
        case .signInToICloud:
            "Joining a crew uses your Apple Account. Sign in to iCloud in the Settings app, then tap the invite link again."
        case .couldNotReach:
            "Check your connection, then tap Join again."
        case .refused:
            "It may have been sent to a different Apple Account, or \(CrewCompany.name(company)) may have cancelled it. Ask them to invite you again."
        case .notPlowR:
            "Ask the person who sent it to invite you again from Settings > Crew."
        case .couldNotStore:
            "PlowR couldn't get this phone ready for the crew. Tap Join to try again."
        case .finishRouteFirst:
            // Joined: crew mode is a switch away in Settings.
            nil
        case .crewEnded(let ending):
            CrewEndingCopy.text(ending)
        }
    }
}

/// The one crew message a build with crew sharing off shows: an invite
/// arrived that it can't open (Joe's 6a). Release builds include it.
enum CrewUpdateCopy {
    static let title = "Update PlowR"
    static let text = "This version of PlowR can't open crew invites. Update PlowR, then tap the invite link again."
    static let openAppStore = "Open the App Store"
    static let notNow = "Not Now"
    /// PlowR's page in the App Store.
    static let appStoreURL = URL(string: "https://apps.apple.com/app/id6796051098")
}

// MARK: - The role

/// What the root shows for the stored role.
enum CrewModeGate: Equatable {
    case crewMode
    /// Not crew mode. With `writeBusiness`, the stored role is "crew" with
    /// no crew behind it: it falls back to the business, and the business
    /// role is written, so everything that tests for exactly "business"
    /// (reminders, Siri, links) agrees.
    case notCrew(writeBusiness: Bool)
    /// The role is crew, and whether this phone is on a crew can't be read
    /// yet, before the first unlock: nothing is decided.
    case waiting

    /// The role to store for this answer: the business when crew mode has
    /// nothing behind it, nil to leave the stored role as it is.
    var roleToStore: String? {
        self == .notCrew(writeBusiness: true) ? UserRole.business : nil
    }

    /// `onCrew` is nil when the membership can't be read. Before the first
    /// unlock that waits; once protected data is available and it still
    /// can't be read, the business shows and its role is written, so every
    /// check for exactly the business agrees. No file is touched: the crew's
    /// files stay where they are.
    static func decide(role: String, crewAvailable: Bool, onCrew: Bool?,
                       protectedDataAvailable: Bool) -> CrewModeGate {
        guard role == UserRole.crew else { return .notCrew(writeBusiness: false) }
        guard crewAvailable else { return .notCrew(writeBusiness: true) }
        switch onCrew {
        case true?: return .crewMode
        case false?: return .notCrew(writeBusiness: true)
        case nil: return protectedDataAvailable ? .notCrew(writeBusiness: true) : .waiting
        }
    }
}

// MARK: - The Routes screen

/// What crew mode's Routes screen shows, from the sync's status and the copy.
struct CrewRoutesScreen: Equatable {
    enum Main: Equatable {
        /// The first read is under way.
        case reading
        /// The first read failed, or the copy can't be opened: nothing to
        /// show, and Try Again.
        case unread
        /// Read, and the business shares no route.
        case empty
        case routes
        case needsUpdate
        case needsICloud
        /// The crew is over, and its copy couldn't be removed yet: said, and
        /// never the routes.
        case endingPending(CrewEnding, isFull: Bool)
        /// No crew (ended, or none): the root falls back.
        case none
    }

    var main: Main
    /// A later read failed: the copy is from this time.
    var staleSince: Date?
    /// The owner's PlowR Pro has ended.
    var lapsed = false
    /// The last read was good, at this time.
    var upToDateAt: Date?
    /// The copy on this phone couldn't be opened (said instead of "check
    /// your connection").
    var storeProblem = false

    /// "Known empty" only after a read that finished: before it, never.
    /// The routes (or "none shared") need the copy open: without it, a read
    /// under way shows the spinner, and anything else the could-not-read
    /// look with Try Again, never a spinner with nothing behind it.
    static func make(status: CrewHelperSync.Status, routeCount: Int, crewActive: Bool,
                     storeOpen: Bool = true, reading: Bool = false) -> CrewRoutesScreen {
        var screen = base(status: status, routeCount: routeCount, crewActive: crewActive)
        if case .unread(.couldNotStore) = status { screen.storeProblem = true }
        guard !storeOpen, screen.main == .routes || screen.main == .empty else { return screen }
        if reading { return CrewRoutesScreen(main: .reading) }
        return CrewRoutesScreen(main: .unread, storeProblem: true)
    }

    private static func base(status: CrewHelperSync.Status, routeCount: Int, crewActive: Bool) -> CrewRoutesScreen {
        switch status {
        case .ended, .notAMember: return CrewRoutesScreen(main: .none)
        case .needsICloud: return CrewRoutesScreen(main: .needsICloud)
        case .endingPending(let ending, let isFull): return CrewRoutesScreen(main: .endingPending(ending, isFull: isFull))
        case .needsUpdate: return CrewRoutesScreen(main: .needsUpdate)
        case .reading: return CrewRoutesScreen(main: .reading)
        case .unread: return CrewRoutesScreen(main: .unread)
        case .upToDate(let asOf):
            return CrewRoutesScreen(main: routeCount > 0 ? .routes : .empty, lapsed: routeCount > 0 && !crewActive,
                                    upToDateAt: asOf)
        case .stale(let asOf, _):
            return CrewRoutesScreen(main: routeCount > 0 ? .routes : .empty, staleSince: asOf,
                                    lapsed: routeCount > 0 && !crewActive)
        }
    }

    /// The lines at the top, in order: stale above lapsed.
    func topLines(company: String?, now: Date = Date()) -> [String] {
        var lines: [String] = []
        if let staleSince { lines.append(CrewModeCopy.stale(company: company, asOf: staleSince, now: now)) }
        if lapsed { lines.append(CrewModeCopy.lapsed(company: company)) }
        return lines
    }
}

/// Crew mode's words.
enum CrewModeCopy {
    static func reading(company: String?) -> String { "Getting \(CrewCompany.name(company))'s routes…" }

    static func unread(company: String?) -> String {
        "Couldn't get \(CrewCompany.name(company))'s routes yet. Check your connection."
    }

    static let tryAgain = "Try Again"

    /// The copy on this phone couldn't be opened: no connection is involved.
    static func storeProblem(company: String?) -> String {
        "Couldn't open \(CrewCompany.name(company))'s routes on this phone. Try again in a moment."
    }

    static func empty(company: String?) -> String { "\(CrewCompany.capitalized(company)) hasn't shared any routes yet." }
    static let emptyDetail = "Routes show up here when they do."

    static func stale(company: String?, asOf: Date, now: Date = Date()) -> String {
        "Couldn't check for changes. Showing \(CrewCompany.name(company))'s routes as of \(time(asOf, now: now))."
    }

    static func upToDate(asOf: Date, now: Date = Date()) -> String { "Up to date as of \(time(asOf, now: now))." }

    static func lapsed(company: String?) -> String {
        "\(CrewCompany.capitalized(company))'s PlowR Pro has ended. You can still see the routes."
    }

    static let needsUpdateTitle = "Update PlowR"

    static func needsUpdate(company: String?) -> String {
        "\(CrewCompany.capitalized(company)) is using a newer PlowR. Update PlowR to keep seeing their routes."
    }

    static func needsICloud(company: String?) -> String {
        "Sign in to iCloud in the Settings app to see \(CrewCompany.name(company))'s routes."
    }

    static func stops(_ count: Int) -> String { count == 1 ? "1 stop" : "\(count) stops" }

    static func gone(route: String) -> String { "\(route) is no longer shared with you." }

    /// A time today, or a day and time before: a copy from yesterday mustn't
    /// read as this morning's.
    nonisolated static func time(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        calendar.isDate(date, inSameDayAs: now)
            ? date.formatted(date: .omitted, time: .shortened)
            : date.formatted(date: .abbreviated, time: .shortened)
    }
}

// MARK: - Screens that leave

/// A screen open in crew mode's Routes tab.
enum CrewDestination: Hashable {
    case route(id: UUID, name: String)
    case stop(id: UUID, routeName: String)
    /// The run in progress.
    case run
    case recap(CrewRecap)
    case sentWork

    /// Once the run began, came back, or is over: over, its screen closes.
    static func path(_ path: [CrewDestination], withRun isActive: Bool) -> [CrewDestination] {
        isActive ? path : path.filter { $0 != .run }
    }

    var routeName: String {
        switch self {
        case .run, .sentWork: ""
        case .recap(let recap): recap.routeName
        case .route(_, let name): name
        case .stop(_, let name): name
        }
    }
}

/// A route or stop that left the copy while open: its screens close, and
/// the alert names the route.
enum CrewOpenScreens {
    /// The path with everything from the first screen whose route or stop
    /// is gone taken off, and the gone route's name, or nil when all are
    /// still there.
    static func afterChange(_ path: [CrewDestination], routeExists: (UUID) -> Bool,
                            stopExists: (UUID) -> Bool) -> (path: [CrewDestination], goneRoute: String?) {
        for (index, screen) in path.enumerated() {
            let exists = switch screen {
            case .route(let id, _): routeExists(id)
            case .stop(let id, _): stopExists(id)
            // The run closes by itself (`CrewRoutesStack`); the other two
            // are of work kept apart from the copy.
            case .run, .recap, .sentWork: true
            }
            if !exists { return (Array(path.prefix(index)), screen.routeName) }
        }
        return (path, nil)
    }
}
