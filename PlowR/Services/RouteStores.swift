import Foundation

/// The phone's route stores, and the one place that says which is live.
///
/// The Live Activity, the widget, Control Center's control, the watched
/// job-site areas and Siri are each one per phone, so only one store may
/// drive them. A store that isn't live keeps its own run and checkpoint and
/// touches none of them: an idle store otherwise clears every Live Activity
/// and replaces the watched areas, wiping out the other's run.
///
/// Crew mode's store is `CrewHelperSync`'s, open only while this phone is on
/// a crew whose routes were read; until then, and in every release build
/// (`CrewFeature`), there is only the business's, and it is always live.
///
/// **One run at a time.** A run counts from its start until its checkpoint
/// goes (`ActiveRouteStore.hasRun`): one saved and not restored yet, because
/// its database can't be read, still stops the other store starting. A crew
/// store that is closed has no say, or a helper signed out of iCloud mid-run
/// couldn't run their own business; its saved run then waits until the
/// business's is over (`mustWaitToRestore`).
final class RouteStores {
    static let shared: RouteStores = RouteStores(
        business: .shared, crew: { CrewFeature.isAvailable ? CrewHelperSync.shared.openRouteStore : nil },
        crewHasRunToBringBack: { CrewFeature.isAvailable && CrewHelperSync.shared.hasRunToBringBack })

    let business: ActiveRouteStore
    /// Crew mode's store, or nil while it has none open.
    private let crew: () -> ActiveRouteStore?
    /// A crew run is saved whose store isn't open yet.
    private let crewHasRunToBringBack: () -> Bool
    /// The stored role (`UserRole.key`).
    private let role: () -> String?

    init(business: ActiveRouteStore,
         crew: @escaping () -> ActiveRouteStore? = { nil },
         crewHasRunToBringBack: @escaping () -> Bool = { false },
         role: @escaping () -> String? = { UserDefaults.standard.string(forKey: UserRole.key) }) {
        self.business = business
        self.crew = crew
        self.crewHasRunToBringBack = crewHasRunToBringBack
        self.role = role
    }

    /// Crew mode's while the phone is in crew mode with its store open;
    /// otherwise the business's.
    var live: ActiveRouteStore {
        guard let crew = crew(), role() == UserRole.crew else { return business }
        return crew
    }

    /// Neither is, in crew mode, while a crew run is saved and its store isn't
    /// open yet: at launch the business's, idle, would take the helper's Live
    /// Activity and watched areas away.
    func isLive(_ store: ActiveRouteStore) -> Bool {
        guard live === store else { return false }
        return store !== business || role() != UserRole.crew || crew() != nil || !crewHasRunToBringBack()
    }

    /// Whether a store other than `store` has a run: one at a time on a phone.
    /// A crew run only saved counts for nothing in business mode, where it
    /// can't come back, or be ended: it waits (`mustWaitToRestore`).
    func isAnotherRunning(than store: ActiveRouteStore) -> Bool {
        if store !== business { return business.hasRun }
        guard let crew = crew() else { return false }
        return role() == UserRole.crew ? crew.hasRun : crew.isActive
    }

    /// Whether `store` must leave its saved run saved for now: crew mode's
    /// does while the business has one, and until the phone is in crew mode.
    /// The business's never waits, so two saved runs can't each wait for the
    /// other.
    func mustWaitToRestore(_ store: ActiveRouteStore) -> Bool {
        store !== business && (business.hasRun || role() != UserRole.crew)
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
