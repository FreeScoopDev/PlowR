import Foundation

/// What the app's root has to say: a refused switch (just tapped), a crew
/// that ended (kept in `ended.json` until seen), what the helper's delete
/// left, what went with a run that ended by itself, or a request that can't
/// open here.
enum RootAlert: Equatable {
    case refusal(CrewRoleSwitch.Outcome)
    case ending(CrewEnding)
    case notice(CrewHelperSync.Notice)
    case lost(CrewLostWork)
    case link(URL, title: String, message: String)

    var title: String {
        switch self {
        case .refusal(let outcome): CrewRoleSwitch.refusal(outcome) ?? ""
        case .ending(let ending): CrewEndingCopy.title(ending)
        case .notice(let notice): CrewNoticeCopy.title(notice)
        case .lost(let work): work.title
        case .link(_, let title, _): title
        }
    }

    var message: String? {
        switch self {
        case .refusal: nil
        case .ending(let ending): CrewEndingCopy.text(ending)
        case .notice(let notice): CrewNoticeCopy.text(notice)
        case .lost(let work): work.text
        case .link(_, _, let message): message
        }
    }

    /// OK on a crew message: it is seen, and not said again. Only the one
    /// that was shown, whatever else there is to say by then.
    func wasRead(by sync: CrewHelperSync) {
        switch self {
        case .ending(let ending): if sync.ending == ending { sync.dismissEnding() }
        case .notice(let notice): if sync.notice == notice { sync.dismissNotice() }
        case .lost(let work): sync.outbox.lostWasSaid(work)
        case .refusal, .link: break
        }
    }
}

/// Which of the root's alerts is up, and which is next.
struct RootAlerts: Equatable {
    /// What a helper's sync has to say, as it stands.
    struct Crew: Equatable {
        /// The join window is up: it says an ending itself, and what it
        /// comes to may make one here untrue.
        var isJoining: Bool
        var ending: CrewEnding?
        var notice: CrewHelperSync.Notice?
        var lost: [CrewLostWork] = []
    }

    /// The one on screen, as it was when it came up: OK is about it.
    private(set) var shown: RootAlert?

    /// First first.
    static func next(refusal: CrewRoleSwitch.Outcome?, crew: Crew, link: RootAlert?) -> RootAlert? {
        if let refusal { return .refusal(refusal) }
        if !crew.isJoining, let ending = crew.ending { return .ending(ending) }
        if let notice = crew.notice { return .notice(notice) }
        if !crew.isJoining, let work = crew.lost.first { return .lost(work) }
        return link
    }

    /// Never in place of one that is up.
    mutating func show(_ alert: RootAlert) {
        if shown == nil { shown = alert }
    }

    /// OK: the one that was read.
    mutating func read() -> RootAlert? {
        defer { shown = nil }
        return shown
    }

    /// Takes a crew message off the screen unread when the join window opens
    /// over it, or when it is no longer what there is to say (another Apple
    /// Account, or a message that says it too). Still owed, it comes back.
    /// True when it did.
    mutating func hideStale(_ crew: Crew) -> Bool {
        let isStale = switch shown {
        case .ending(let ending): crew.isJoining || crew.ending != ending
        case .lost(let work): crew.isJoining || !crew.lost.contains(work)
        // "You haven't left yet", once they are off it or on it again.
        case .notice(.leaveOwed(let company)): crew.notice != .leaveOwed(companyName: company)
        case .refusal, .notice, .link, nil: false
        }
        if isStale { shown = nil }
        return isStale
    }
}

extension RootAlerts.Crew {
    init(_ sync: CrewHelperSync, isJoining: Bool) {
        self.init(isJoining: isJoining, ending: sync.ending, notice: sync.notice, lost: sync.outbox.lost)
    }
}
