import Foundation

/// Whether crew sharing exists in this build: the one gate every crew row,
/// screen, switch, and string asks, and everything `CrewSync` does.
///
/// In a release build it is the constant `releaseValue`, false until the
/// whole feature works (helpers can join, run a route, and their work
/// lands in the owner's records). Turning crew sharing on for everyone is
/// changing that one constant, in the release that ships it: no remote
/// flag, no hidden setting. In a Debug build it is the stored setting under
/// Settings > Developer, which only makes the feature visible: it never
/// starts sharing. For any one business, sharing starts with the owner's
/// own tap (`CrewSync.startSharing`).
enum CrewFeature {
    /// What a release build answers.
    static let releaseValue = false
    /// The version that turned crew sharing on, set with `releaseValue` and never
    /// after: `CrewSync.minimumAppVersion` is this one. nil while it is off.
    static let turnedOnInVersion: String? = nil
    /// The Debug setting, in standard preferences.
    static let switchKey = "crewSyncDebugOn"

    static var isAvailable: Bool { isAvailable(defaults: .standard) }

    static func isAvailable(defaults: UserDefaults) -> Bool {
        #if DEBUG
        return defaults.bool(forKey: switchKey)
        #else
        return releaseValue
        #endif
    }

    /// `-PlowRCrewAnyVersion YES`: a Debug build older than the version the
    /// business asks for shows its routes all the same, for device checks
    /// before that version exists. Always false in a release build.
    static func ignoresMinimumVersion(defaults: UserDefaults = .standard) -> Bool {
        #if DEBUG
        return defaults.bool(forKey: "PlowRCrewAnyVersion")
        #else
        return false
        #endif
    }

    /// How long what crew sent stays in iCloud once the business has it
    /// (`CrewCleanup`): seven days. `-PlowRCrewCleanupMinutes 5` in a Debug
    /// launch makes it that long instead, for device checks, and never longer
    /// than the seven days. Never read in a release build.
    nonisolated static func keepsWork(arguments: [String]) -> TimeInterval {
        let week: TimeInterval = 7 * 86_400
        #if DEBUG
        guard let index = arguments.firstIndex(of: "-PlowRCrewCleanupMinutes"), index + 1 < arguments.count,
              let minutes = Int(arguments[index + 1]), minutes > 0 else { return week }
        return min(Double(minutes) * 60, week)
        #else
        return week
        #endif
    }

    #if DEBUG
    /// `-PlowRStoreCrewSwitch YES` (or NO) stores the setting, for a test
    /// phone where nobody is signed in, so Settings can't be reached. Unlike
    /// `-crewSyncDebugOn YES` it outlives the launch.
    static func storeSwitch(fromLaunch arguments: [String], defaults: UserDefaults = .standard) {
        guard let index = arguments.firstIndex(of: "-PlowRStoreCrewSwitch"), index + 1 < arguments.count else { return }
        switch arguments[index + 1] {
        case "YES": defaults.set(true, forKey: switchKey)
        case "NO": defaults.set(false, forKey: switchKey)
        default: break
        }
    }
    #endif
}

/// App versions compared number by number, so 2.10.0 is above 2.9.0. A
/// part that is missing or isn't a number counts as 0: "2.1" is "2.1.0",
/// and empty text is the lowest version there is.
nonisolated enum CrewVersion {
    static func compare(_ a: String, _ b: String) -> ComparisonResult {
        let left = parts(a), right = parts(b)
        for index in 0..<max(left.count, right.count) {
            let l = index < left.count ? left[index] : 0
            let r = index < right.count ? right[index] : 0
            if l != r { return l < r ? .orderedAscending : .orderedDescending }
        }
        return .orderedSame
    }

    /// Whether `version` is at least `minimum`: a PlowR this old or newer
    /// can run the routes.
    static func meets(_ version: String, minimum: String) -> Bool {
        compare(version, minimum) != .orderedAscending
    }

    private static func parts(_ version: String) -> [Int] {
        version.split(separator: ".", omittingEmptySubsequences: false).map { Int($0.prefix { $0.isNumber }) ?? 0 }
    }
}
