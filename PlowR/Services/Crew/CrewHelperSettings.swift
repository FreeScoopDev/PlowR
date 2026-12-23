import Foundation

// Crew mode's Settings, leaving, the endings, and the rows a phone with its
// own business shows while on a crew: the decisions as values a test can
// check, and the words for each.

// MARK: - Switching between the business and the crew

/// Switching the phone between its business and crew mode.
enum CrewRoleSwitch {
    enum Outcome: Equatable {
        /// The role to store.
        case switched(to: String)
        /// A route is running: "Finish or end your route first."
        case finishRouteFirst
        /// The crew file can't be read now (a phone not unlocked since it
        /// started, or a file that won't read): nothing to switch to yet.
        case cantOpenCrew
    }

    /// To crew mode (the business-mode row, the sign-in screen's way back).
    /// Refused while a business route runs: it can't be left running behind
    /// crew mode.
    static func toCrew(onCrew: Bool, businessRouteRunning: Bool) -> Outcome {
        guard onCrew else { return .cantOpenCrew }
        guard !businessRouteRunning else { return .finishRouteFirst }
        return .switched(to: UserRole.crew)
    }

    /// To the business (Switch to My Business, or Use PlowR for My Own
    /// Business, which then shows the sign-in screen). Refused while a crew
    /// route runs, likewise.
    static func toBusiness(crewRouteRunning: Bool) -> Outcome {
        crewRouteRunning ? .finishRouteFirst : .switched(to: UserRole.business)
    }

    /// What a refused switch says, wherever it was asked: nil when it wasn't.
    static func refusal(_ outcome: Outcome) -> String? {
        switch outcome {
        case .switched: nil
        case .finishRouteFirst: CrewSettingsCopy.finishRouteFirst
        case .cantOpenCrew: CrewModeCopy.storeProblem(company: nil)
        }
    }
}

/// What is told that the role changed: the weather refresh (tests pass
/// their own).
@MainActor
protocol RoleChangeListener: AnyObject {
    func roleChanged()
}

extension WeatherRefresh: RoleChangeListener {}

/// What runs again whenever the stored role changes, either way and by any
/// path: the app's one hook on the stored role (`PlowRApp`) calls it, and
/// joining, a switch, an ending, and a fallback all change the role by
/// writing it there. The business's reminders, its weather alert, and its
/// import's map pins each check for the business only when they next run,
/// so they are run at once: pending reminders go on the way into crew mode
/// and come back on the way out.
@MainActor
struct RoleChangeWork {
    let auth: AuthManager
    var reminders: AppNotifications = .shared
    var weather: any RoleChangeListener = WeatherRefresh.shared
    var importPins: () -> Void

    /// Runs everything when the role really changed; the reminders are
    /// planned for `new`, not for whatever the preferences hold yet.
    func roleChanged(from old: String, to new: String) {
        guard UserRole.resolved(old) != UserRole.resolved(new) else { return }
        reminders.rebuild(for: auth, role: new)
        weather.roleChanged()
        importPins()
    }
}

// MARK: - Crew mode's Settings

/// The Crew section's status line.
enum CrewSettingsStatus: Equatable {
    case upToDate(Date)
    case checking
    case couldNotCheck
    case lapsed
    /// The crew is over, and its copy is still to be removed.
    case endingPending(CrewEnding, isFull: Bool)
    /// Nothing to say (reading for the first time, an update needed, iCloud
    /// needed: the Routes tab says those).
    case none

    /// "Checking…" only while a check is awaited; then a failed read, the
    /// owner's Pro, and the time of the last good read.
    static func make(status: CrewHelperSync.Status, isChecking: Bool, crewActive: Bool) -> CrewSettingsStatus {
        if case .endingPending(let ending, let isFull) = status { return .endingPending(ending, isFull: isFull) }
        if isChecking { return .checking }
        switch status {
        case .stale: return .couldNotCheck
        case .upToDate(let asOf): return crewActive ? .upToDate(asOf) : .lapsed
        case .notAMember, .reading, .unread, .needsUpdate, .needsICloud, .endingPending, .ended: return .none
        }
    }

    func text(company: String?, now: Date = Date()) -> String? {
        switch self {
        case .upToDate(let asOf): CrewModeCopy.upToDate(asOf: asOf, now: now)
        case .checking: CrewSettingsCopy.checking
        case .couldNotCheck: CrewSettingsCopy.couldNotCheck
        case .lapsed: CrewModeCopy.lapsed(company: company)
        case .endingPending(let ending, let isFull):
            "\(CrewEndingCopy.pendingTitle(ending)). \(CrewEndingCopy.pendingText(isFull: isFull))"
        case .none: nil
        }
    }
}

/// What a Leave Crew tap came to, as the screen says it. Left and already
/// ended are said by the ending message (`CrewEndingCopy`), from the app's
/// root, since crew mode goes with the crew.
enum CrewLeaveResult: Equatable {
    /// Said by the ending message.
    case endingSays
    /// iCloud couldn't be asked: still on the crew, nothing wiped.
    case notLeft
    /// Off the crew, but the copy is still here; tried again each time PlowR
    /// is opened. `isFull`: for lack of room.
    case copyStayed(isFull: Bool)
    case routeRunning
    /// Asked about by themselves: Try Sending Again, Leave Anyway, Cancel.
    case jobsWaiting(CrewLeftBehind)

    /// `status`: the sync's, after it.
    static func make(_ outcome: CrewHelperSync.LeaveOutcome, status: CrewHelperSync.Status) -> CrewLeaveResult {
        switch outcome {
        case .left, .hadEnded, .notAMember: .endingSays
        case .notLeft: .notLeft
        case .couldNotRemove:
            if case .endingPending(_, isFull: true) = status { .copyStayed(isFull: true) } else { .copyStayed(isFull: false) }
        case .routeRunning: .routeRunning
        case .jobsWaiting(let left): .jobsWaiting(left)
        }
    }

    func title(company: String?) -> String? {
        switch self {
        case .endingSays: nil
        case .notLeft: "Couldn't reach iCloud"
        case .copyStayed: CrewEndingCopy.title(.init(companyName: company ?? "", reason: .left))
        case .routeRunning: CrewUnsentCopy.endRouteFirst
        case .jobsWaiting(let left): CrewUnsentCopy.leaveTitle(left, company: company)
        }
    }

    func text(company: String?) -> String? {
        switch self {
        case .endingSays, .routeRunning: nil
        case .jobsWaiting(let left): CrewUnsentCopy.leaveText(left)
        case .notLeft: "You have not left \(CrewCompany.name(company))'s crew. Check your connection, then try again."
        case .copyStayed(let isFull): CrewEndingCopy.pendingText(isFull: isFull)
        }
    }
}

enum CrewSettingsCopy {
    static let crewSection = "Crew"
    static let callOffice = "Call the Office"
    static let checking = "Checking…"
    static let couldNotCheck = "Couldn't check for changes"
    static let switchToBusiness = "Switch to My Business"
    static let useForOwnBusiness = "Use PlowR for My Own Business"
    static let leaveCrew = "Leave Crew"
    static let deleteAccount = "Delete Account & Data…"
    static let finishRouteFirst = "Finish or end your route first."

    static func leaveTitle(company: String?) -> String { "Leave \(CrewCompany.name(company))'s crew?" }

    /// Leaving puts the person back to invited on the owner's list: the same
    /// link brings them back until the owner removes them. Nothing here
    /// says leaving takes them off that list.
    static func leaveText(company: String?) -> String {
        "Their routes come off this phone. \(comeBack(company: company))"
    }

    static func comeBack(company: String?) -> String {
        "You can come back with the same invite link until \(CrewCompany.name(company)) removes you from their crew."
    }

    // The helper's Delete Account & Data.

    static let leaveAndDelete = "Leave Crew & Delete"

    /// `hasSent`: jobs of theirs were sent. `isOver`: they are off the crew
    /// already, and only its copy is still here.
    static func deleteLines(company: String?, businessSignedIn: Bool, risk: CrewWorkAtRisk = CrewWorkAtRisk(),
                            hasSent: Bool = false, isOver: Bool = false) -> [String] {
        [
            isOver ? "This deletes \(CrewCompany.name(company))'s routes from this phone."
                : "This takes you off \(CrewCompany.name(company))'s crew and deletes their routes from this phone."
        ] + risk.deleteLines + [
            hasSent ? sentJobsStay(company: company) : nil,
            isOver ? nil : comeBack(company: company),
            businessSignedIn ? ownBusinessNotDeleted : nil
        ].compactMap { $0 }
    }

    static func sentJobsStay(company: String?) -> String {
        "Jobs you already sent stay with \(CrewCompany.name(company)), with your name on them."
    }

    /// So "Leave Crew & Delete" can't be read as deleting the business too.
    static let ownBusinessNotDeleted = "Your own business is not deleted. To delete it, switch to My Business first."

    static let leaving = "Leaving…"

    // Business mode, on a crew.

    static func crewRoutesRow(company: String?) -> String { "\(CrewCompany.capitalized(company))'s Crew Routes" }

    /// What pauses in crew mode, said before switching.
    static func crewRoutesFooter(company: String?) -> String {
        "Your own reminders, Siri shortcuts, and weather alerts are paused while you're looking at \(CrewCompany.name(company))'s routes."
    }

    static func deleteEverythingLine(company: String?) -> String {
        "You also leave \(CrewCompany.name(company))'s crew, and their routes come off this phone."
    }

    static func removeFromDeviceLine(company: String?) -> String {
        "\(CrewCompany.capitalized(company))'s routes come off this device too. You stay on their crew; tap your invite link to get them back."
    }

    // The sign-in screen, on a crew.

    /// The way back; with the crew's name unknown (its file can't be read),
    /// "your crew".
    static func backToCrew(company: String?) -> String {
        let known = (company ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return known.isEmpty ? "Back to Your Crew" : "Back to \(known)'s Crew"
    }

    // A request link in crew mode, with a business signed in.

    static let requestTitle = "Switch to Your Business First"
    static let requestText = "This request is for your own business. Switch to My Business in Settings, then tap the link again."
}

/// The message when a membership ends, said once (`ended.json`).
enum CrewEndingCopy {
    static func title(_ ending: CrewEnding) -> String {
        let company = ending.companyName
        if ending.mayBeAnothers { return "This phone is no longer on \(CrewCompany.name(company))'s crew" }
        switch ending.reason {
        case .ended: return "You're no longer on \(CrewCompany.name(company))'s crew"
        case .left: return "You left \(CrewCompany.name(company))'s crew"
        case .accountChanged: return "\(CrewCompany.capitalized(company))'s routes are off this phone"
        }
    }

    /// The crew is over, and its copy couldn't be removed yet. Nothing is
    /// said of their routes being gone.
    static func pendingTitle(_ ending: CrewEnding) -> String {
        ending.reason == .accountChanged
            ? "The Apple Account on this phone is not on \(CrewCompany.name(ending.companyName))'s crew" : title(ending)
    }

    static func pendingText(isFull: Bool) -> String {
        isFull ? "This phone is out of space, so their routes couldn't be removed yet. Free up space, then open PlowR again."
            : "Their routes couldn't be removed from this phone yet. Open PlowR again to try once more."
    }

    /// Why, then what went with the crew.
    static func text(_ ending: CrewEnding) -> String {
        [reason(ending), CrewRunCopy.lostText(ending.lost)]
            .compactMap { $0 }.joined(separator: " ")
    }

    private static func reason(_ ending: CrewEnding) -> String {
        let company = ending.companyName
        if ending.mayBeAnothers { return "Their routes are off this phone." }
        switch ending.reason {
        case .ended:
            return "\(CrewCompany.capitalized(company)) removed you or stopped sharing. Their routes are off this phone."
        case .left:
            return "Their routes are off this phone. \(CrewSettingsCopy.comeBack(company: company))"
        case .accountChanged:
            return "The Apple Account on this phone is not on \(CrewCompany.name(company))'s crew. If you changed accounts, sign in to iCloud with the one that joined, then tap the invite link again. "
                + "That account may still be on \(CrewCompany.name(company))'s crew: to leave it, do the same, then choose Leave Crew."
        }
    }
}

/// What the helper's Leave Crew & Delete left to say.
enum CrewNoticeCopy {
    static func title(_ notice: CrewHelperSync.Notice) -> String {
        switch notice {
        case .leaveOwed: "Couldn't reach iCloud"
        case .couldNotRemove: "Couldn't finish deleting"
        case .sendingFromBefore(let company, let jobs, let photos, let changes):
            CrewUnsentCopy.sendingFromBefore(jobs: jobs, changes: changes, photos: photos, company: company)
        }
    }

    static func text(_ notice: CrewHelperSync.Notice) -> String? {
        switch notice {
        case .sendingFromBefore: nil
        case .leaveOwed(let company):
            "\(CrewCompany.capitalized(company))'s routes are off this phone, but you haven't left their crew yet. PlowR tries again each time it opens with a connection."
        case .couldNotRemove(let company):
            "Some of \(CrewCompany.name(company))'s routes may still be on this phone. Open PlowR again to try once more."
        }
    }
}
