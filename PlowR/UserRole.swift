import Foundation

/// The role, kept in preferences under `key`. A business runs routes; a
/// client finds a business and requests work. Client Mode is hidden (Joe,
/// 2026-11-30): nothing new asks for a role, and an empty one (a new
/// install) becomes a business (`resolved`). A device already in client
/// mode stays there until its own menu switches back.
nonisolated enum UserRole {
    static let key = "userRole"
    /// Stored on every business's device since the first version: a new
    /// value would send them all back to the role screen.
    static let business = "operator"
    static let client = "client"
    /// A helper's phone showing a business's shared routes (crew mode). Set
    /// by joining a crew; with no crew behind it the app falls back to the
    /// business and writes that role (`CrewModeGate`).
    static let crew = "crew"

    /// Whether a phone in this role runs routes, so Siri and Control Center
    /// may act on one: a business, or a helper in crew mode.
    static func runsRoutes(_ role: String?) -> Bool { role == business || role == crew }

    /// Whether Settings offers Find Services Near Me and Switch to Client
    /// Mode. Off: Client Mode is hidden, not deleted, and its screens still
    /// build (RoleSelectionView, Views/ClientMode).
    static let offersClientMode = false

    /// The role a stored value stands for: none stored is a business.
    static func resolved(_ stored: String) -> String {
        stored.isEmpty ? business : stored
    }
}
