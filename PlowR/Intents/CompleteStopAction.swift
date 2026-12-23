import Foundation

/// Completing the stop you're at from outside the route screen: Siri's
/// "Complete current stop" and Control Center's Complete Stop. Both go
/// through ActiveRouteStore, like the screen, so they work whether or not the
/// route screen is open, and a visit is never credited to a client who wasn't
/// visited.
///
/// Siri used to reach the stop only through the route screen, while it was
/// showing: it opened the notify prompt instead of completing, did nothing on
/// the last stop, and said "Stop marked complete." either way. Control Center
/// only opened the app.
enum CompleteStopAction {
    struct Reply: Equatable {
        var text: String
        /// A stop was completed. Otherwise the text says why not.
        var completed: Bool
    }

    /// Siri, on the store of the role this phone is in (`RouteStores`).
    static func siri(in stores: RouteStores, role: String?) -> Reply {
        guard let store = stores.store(for: role) else { return noRoute }
        return siri(in: store, role: role)
    }

    /// Control Center, the same way.
    static func controlCenter(stopID: UUID, in stores: RouteStores, role: String?) -> String? {
        guard let store = stores.store(for: role) else { return nil }
        return controlCenter(stopID: stopID, in: store, role: role)
    }

    /// Siri's "Complete current stop in PlowR": the stop the route has as
    /// current, read before `run` re-checks the route, so a change iCloud
    /// brings in meanwhile is caught.
    static func siri(in store: ActiveRouteStore, role: String?) -> Reply {
        guard UserRole.runsRoutes(role) else { return noRoute }
        let reply = run(in: store, expecting: store.currentStopID, role: role)
        // Done from outside the app: its tip isn't needed.
        if reply.completed { PlowRTips.done(SiriTip(), SiriTip.completedFromOutside) }
        return reply
    }

    /// Control Center's Complete Stop (CompleteStopControlIntent, run in the
    /// app), with the stop its widget showed. What the route screen should
    /// say, or nil: the stop was completed, or there's no route screen to say
    /// it on.
    ///
    /// Not held back until sign-in is confirmed: opened from Control Center
    /// with PlowR closed, Apple hasn't answered the sign-in check yet, and the
    /// tap would be lost. A route in progress was started by the business
    /// signed in on this device.
    static func controlCenter(stopID: UUID, in store: ActiveRouteStore, role: String?) -> String? {
        guard UserRole.runsRoutes(role) else { return nil }
        // The control stays put and redraws for the next stop: a second tap
        // a moment after the first may be a bounce (CompletionLockout).
        let reply = run(in: store, expecting: stopID, guardingRepeat: true, role: role)
        if reply.completed { PlowRTips.done(SiriTip(), SiriTip.completedFromOutside) }
        // A route left running: the route screen, which the control opens,
        // asks itself whether to continue it.
        if store.isLongRunQuestionOpen { return nil }
        return reply.completed || !store.isActive ? nil : reply.text
    }

    /// Completes the current stop if it's `stopID`, the one the caller saw
    /// (Siri: the store's current stop; Control Center: the one the widget
    /// showed), and says what happened, for Siri to read out.
    /// `guardingRepeat`: Control Center's (`completeCurrentStop(guardingRepeat:)`).
    static func run(in store: ActiveRouteStore, expecting stopID: UUID?, guardingRepeat: Bool = false,
                    role: String? = nil) -> Reply {
        let changed = role == UserRole.crew ? changedForCrew : changed
        store.validate()
        guard store.isActive else { return noRoute }
        // Running for hours (LongRun): the driver says first, in PlowR,
        // whether it goes on. Completing now would record those hours.
        store.checkLongRun()
        if store.isLongRunQuestionOpen {
            return Reply(text: LongRun.siriReply(runStartedAt: store.runStartedAt), completed: false)
        }
        // Moved on another device since the user last looked: completing now
        // would credit whoever is current, maybe not the client they're at.
        guard !store.stopChangedUnseen else { return changed }
        // Completed already: a second tap on Control Center, whose widget
        // still showed it. Not "changed on another device".
        if let stopID, store.isBehindCurrentStop(stopID) {
            let name = store.sortedStops.first { $0.id == stopID }?.clientName ?? ""
            return Reply(text: name.isEmpty ? "That stop is already done." : "\(name) is already done.",
                         completed: false)
        }
        guard let stopID, let stop = store.currentStop else {
            return Reply(text: "Every stop on this route is already done.", completed: false)
        }
        let done = stop.clientName.isEmpty ? "That stop" : stop.clientName
        switch store.completeCurrentStop(expecting: stopID, guardingRepeat: guardingRepeat) {
        case .advanced:
            let next = store.currentStop?.clientName ?? ""
            return Reply(text: next.isEmpty ? "\(done) is done." : "\(done) is done. Next: \(next).", completed: true)
        case .finishedLastStop:
            return Reply(text: "\(done) is done. That was the last stop: end the route in PlowR when you're ready.",
                         completed: true)
        case .allStopsAlreadyDone:
            return Reply(text: "Every stop on this route is already done.", completed: false)
        case .noActiveRoute:
            return noRoute
        case .stopChanged:
            return changed
        case .longRunQuestionOpen:
            return Reply(text: LongRun.siriReply(runStartedAt: store.runStartedAt), completed: false)
        case .tooSoon:
            return Reply(text: "A stop was completed a moment ago, so \(done) wasn't. Tap again to complete it.",
                         completed: false)
        case .notRecorded:
            return Reply(text: "PlowR couldn't save that, so the stop isn't marked done. Open PlowR and try again.",
                         completed: false)
        }
    }

    private static let noRoute = Reply(text: "No route is in progress.", completed: false)

    /// A helper's route is changed by the business, not on a device of theirs.
    private static let changedForCrew = Reply(
        text: "The route changed, so no stop was marked complete. Check the stop you're at in PlowR.", completed: false)

    private static let changed = Reply(
        text: "The route changed on another device, so no stop was marked complete. Check the stop you're at in PlowR.",
        completed: false)
}
