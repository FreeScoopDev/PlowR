import Foundation

/// The join window's state for one invite: what it shows (`CrewJoinFlow`)
/// and what its buttons do. Only `join(_:)` can accept, and only through
/// `CrewHelperSync.join(_:)`, for this model's own invite; opening, looking, Not Now, and OK accept and
/// store nothing.
@MainActor
@Observable
final class CrewJoinModel {
    let invite: CrewInvite
    /// A business is signed in on this phone: the screen says it is
    /// untouched and offers both join buttons.
    let businessSignedIn: Bool
    private(set) var step: CrewJoinStep
    /// The join button last tapped: Join again (after "Couldn't reach
    /// iCloud") repeats it.
    private(set) var choice: CrewJoinChoice?

    @ObservationIgnored private let sync: CrewHelperSync
    @ObservationIgnored private let businessRouteRunning: () -> Bool
    @ObservationIgnored private let setRole: (String) -> Void
    /// The window closes.
    @ObservationIgnored var onClose: () -> Void = {}

    init(invite: CrewInvite, sync: CrewHelperSync, businessSignedIn: Bool,
         businessRouteRunning: @escaping () -> Bool, setRole: @escaping (String) -> Void) {
        self.invite = invite
        self.sync = sync
        self.businessSignedIn = businessSignedIn
        self.businessRouteRunning = businessRouteRunning
        self.setRole = setRole
        step = CrewJoinFlow.first(for: invite, joinedZone: sync.joinedZone())
    }

    /// The business's name as the invite gives it.
    var company: String? { invite.companyName }

    var choices: [CrewJoinChoice] { CrewJoinFlow.choices(businessSignedIn: businessSignedIn) }

    /// On opening: looks at the crew this phone is on, if it is on one.
    func begin() async {
        guard step == .checking else { return }
        apply(CrewJoinFlow.afterLook(await sync.lookBeforeJoin(invite), businessSignedIn: businessSignedIn))
    }

    /// A join button. The only way an invite is accepted.
    func join(_ choice: CrewJoinChoice) async {
        guard step == .asking || step.offersJoin else { return }
        self.choice = choice
        step = .joining
        let outcome = await sync.join(invite)
        apply(CrewJoinFlow.after(outcome, choice: choice, businessSignedIn: businessSignedIn,
                                 businessRouteRunning: businessRouteRunning()))
    }

    /// Join again, from a message that offers it: the button tapped before,
    /// or the join screen when none was.
    func joinAgain() async {
        if let choice {
            await join(choice)
        } else {
            step = sync.joinedZone() == nil ? .asking : .checking
            await begin()
        }
    }

    /// OK on "you're no longer on <Other>'s crew": seen, so not said again,
    /// and the invite is asked about.
    func acknowledgeEnding() {
        guard case .message(.crewEnded) = step else { return }
        sync.dismissEnding()
        step = sync.invite == invite ? .asking : .closed
        if step == .closed { onClose() }
    }

    /// Not Now, OK, or a swipe: the invite goes (the link can be tapped
    /// again), and nothing else happens.
    func dismiss() {
        // A crew's ending on screen has been seen.
        if case .message(.crewEnded) = step { sync.dismissEnding() }
        if sync.invite == invite { sync.dropInvite() }
        step = .closed
        onClose()
    }

    private func apply(_ next: (step: CrewJoinStep, role: CrewRoleChange)) {
        if next.role == .toCrew { setRole(UserRole.crew) }
        step = next.step
        if next.step == .closed { onClose() }
    }
}

extension CrewJoinStep {
    /// A message whose buttons are Join and Not Now.
    var offersJoin: Bool {
        if case .message(let message) = self { return message.offersJoin }
        return false
    }
}
