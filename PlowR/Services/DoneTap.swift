import Foundation

/// A moment after the route moves on in which a tap on a control that stays
/// put and redraws for the next stop (the route screen's pinned main button
/// and Complete Without Services, Control Center's Complete Stop) completes
/// nothing. Drivers tap with gloves on a dash-mounted phone: a double tap or
/// a bounce lands a fraction of a second after the first, on the same spot,
/// which by then says "Complete Stop" for the next client. Without this it
/// completed a stop never visited, offered a text to the one after, and
/// ended the first stop's Undo.
///
/// At least as long as the "Completed <client>" check shows over the card
/// (`DoneTap.checkShownFor`), so the button is back only once the card
/// shows the next stop. Undo moves the route back, and starts it too: Done
/// straight after Undo is a bounce that would take the Undo back.
///
/// The Undo bar appears with a completion, so Undo has its own, shorter
/// hold (`undoHold`): a bounce of the tap that completed doesn't undo it,
/// and the bar is easy to hit after that.
nonisolated struct CompletionLockout: Equatable {
    static let duration: TimeInterval = 1.2
    static let undoHold: TimeInterval = 0.5

    /// When the route last moved on; nil: not yet, or Undo since.
    private(set) var lastMovedOnAt: Date?

    /// When taps count again; nil when they already do.
    var endsAt: Date? { lastMovedOnAt?.addingTimeInterval(Self.duration) }

    /// Whether a tap at `now` may complete a stop. A clock set back since
    /// (`now` before the last move on) doesn't hold the button for that long.
    func allows(at now: Date) -> Bool {
        remaining(at: now) == 0
    }

    /// Whether Undo may be tapped at `now`: `undoHold` after the route moved on.
    func allowsUndo(at now: Date) -> Bool {
        guard let lastMovedOnAt else { return true }
        let since = now.timeIntervalSince(lastMovedOnAt)
        return since < 0 || since >= Self.undoHold
    }

    /// How long taps are still held from `now`: never more than `duration`,
    /// and none if the clock went back past the last move on.
    func remaining(at now: Date) -> TimeInterval {
        guard let lastMovedOnAt else { return 0 }
        let since = now.timeIntervalSince(lastMovedOnAt)
        guard since >= 0 else { return 0 }
        return max(0, Self.duration - since)
    }

    /// The route moved on (a completion, a pass) or back (Undo) at `now`.
    mutating func movedOn(at now: Date) {
        lastMovedOnAt = now
    }

    /// The route ended.
    mutating func reset() {
        lastMovedOnAt = nil
    }
}

/// What the route screen does with a tap on its main button or Complete
/// Without Services, as one function the screen runs (`run`), so a test
/// holds it: the stop completes at once, before any sheet (Joe, 2.0), then
/// the success haptic, the "Completed <client>" check and the heads-up text
/// to the next client, completing nothing, with the Undo while it's open.
enum DoneTap {
    /// How long the "Completed <client>" check shows over the card before
    /// the heads-up opens. The lockout is at least this long.
    static let checkShownFor: TimeInterval = 0.8

    /// What a tap does before anything else.
    enum Tap: Equatable {
        /// Complete the stop now. Never "open the text sheet first": the
        /// text is offered after, whoever is next.
        case completeNow
        /// Nothing: a second tap of a stop already done, or a tap inside
        /// the lockout (`CompletionLockout`).
        case ignore
    }

    /// The heads-up text after the stop is completed.
    enum HeadsUp: Equatable {
        case none
        /// Offered to the client now current; it completes nothing.
        /// `withUndo`: it carries "Completed <client> · Undo".
        case offer(withUndo: Bool)
    }

    /// What the screen shows and plays once the store has answered.
    struct Then: Equatable {
        var successHaptic = false
        /// "Completed <client>" over the card for `checkShownFor`.
        var showsCompletedCheck = false
        var opensRecap = false
        var showsRouteChanged = false
        /// The stop couldn't be written down, so it isn't done.
        var showsNotSaved = false
        var headsUp = HeadsUp.none

        /// Nothing at all: the tap was ignored, or nothing was completed.
        static let nothing = Then()
    }

    /// `stopIsBehind`: the stop the tap was for is already done (a second
    /// tap that landed before the redraw). `lockedOut`: inside the lockout.
    static func onTap(stopIsBehind: Bool, lockedOut: Bool) -> Tap {
        stopIsBehind || lockedOut ? .ignore : .completeNow
    }

    /// After `result`: `canTextNext`, the client now current can be texted
    /// (they haven't said no, they have a number, the device texts);
    /// `undoOpen`, the completion's Undo is still open.
    static func after(_ result: ActiveRouteStore.CompletionResult, canTextNext: Bool, undoOpen: Bool) -> Then {
        switch result {
        case .advanced:
            return Then(successHaptic: true, showsCompletedCheck: true,
                        headsUp: canTextNext ? .offer(withUndo: undoOpen) : .none)
        case .finishedLastStop, .allStopsAlreadyDone:
            return Then(successHaptic: true, opensRecap: true)
        case .stopChanged:
            return Then(showsRouteChanged: true)
        case .notRecorded:
            return Then(showsNotSaved: true)
        case .noActiveRoute, .longRunQuestionOpen, .tooSoon:
            // The long-run question shows itself; nothing was completed.
            return .nothing
        }
    }

    /// The tap on the button drawn for `stopID`, recording `services` (what
    /// "Done:" named): completes the stop straight away through the store,
    /// which holds the lockout too, and says what follows. `canText`: whether
    /// a stop's client can be texted.
    static func run(_ stopID: UUID, recording services: [String], in store: ActiveRouteStore,
                    canText: (RouteStop) -> Bool) -> Then {
        let tap = onTap(stopIsBehind: store.isBehindCurrentStop(stopID),
                        lockedOut: !store.completionLockout.allows(at: store.currentTime))
        guard tap == .completeNow else { return .nothing }
        let result = store.completeCurrentStop(expecting: stopID, recordingServices: services, guardingRepeat: true)
        let canTextNext: Bool
        if case .advanced = result, let next = store.currentStop { canTextNext = canText(next) } else { canTextNext = false }
        return after(result, canTextNext: canTextNext, undoOpen: store.undoOffer?.stopID == stopID)
    }
}
