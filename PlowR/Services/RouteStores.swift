import Foundation

/// The phone's route stores, and the one place that says which is live.
///
/// The Live Activity, the widget, Control Center's control, the watched
/// job-site areas and Siri are each one per phone, so only one store may
/// drive them. A store that isn't live keeps its own run and checkpoint and
/// touches none of them: an idle store otherwise clears every Live Activity
/// and replaces the watched areas, wiping out the other's run.
///
/// Until crew mode has a store of its own there is only the business's, and
/// it is always live.
final class RouteStores {
    static let shared: RouteStores = RouteStores(business: .shared)

    let business: ActiveRouteStore
    /// Crew mode's store, or nil while it has none open.
    private let crew: () -> ActiveRouteStore?
    /// The stored role (`UserRole.key`).
    private let role: () -> String?

    init(business: ActiveRouteStore,
         crew: @escaping () -> ActiveRouteStore? = { nil },
         role: @escaping () -> String? = { UserDefaults.standard.string(forKey: UserRole.key) }) {
        self.business = business
        self.crew = crew
        self.role = role
    }

    /// Crew mode's while the phone is in crew mode with its store open;
    /// otherwise the business's.
    var live: ActiveRouteStore {
        guard let crew = crew(), role() == UserRole.crew else { return business }
        return crew
    }

    func isLive(_ store: ActiveRouteStore) -> Bool { live === store }

    /// Whether a store other than `store` has a run: one at a time on a phone.
    func isAnotherRunning(than store: ActiveRouteStore) -> Bool {
        [business, crew()].contains { other in
            guard let other else { return false }
            return other !== store && other.isActive
        }
    }

    /// The store Siri and Control Center act on for `role`; nil when that
    /// role has none. Never the business's for a phone in crew mode.
    func store(for role: String?) -> ActiveRouteStore? {
        switch role {
        case UserRole.business: business
        case UserRole.crew: crew()
        default: nil
        }
    }
}
