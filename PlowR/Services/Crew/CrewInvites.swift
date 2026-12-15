import CloudKit
import OSLog
import UIKit

/// Where a crew invite arrives: someone tapped a crew share's link and iOS
/// opened PlowR with it (`CKSharingSupported` in Info.plist). Accepting it
/// comes later with crew mode; for now it is only noted, in a Debug log.
enum CrewInvites {
    /// The one entry point, from the scene delegate (or the app delegate,
    /// where iOS uses it).
    static func received(_ metadata: CKShare.Metadata) {
        noteArrival()
    }

    /// How many invites arrived since launch (for tests and the Debug log).
    private(set) static var arrivals = 0

    static func noteArrival() {
        arrivals += 1
        #if DEBUG
        Logger(subsystem: "Scoops.PlowR", category: "Crew")
            .debug("A crew invite arrived; this build doesn't accept invites yet.")
        #endif
    }
}

/// PlowR's app delegate, for what SwiftUI's lifecycle has no hook for: it
/// names `CrewSceneDelegate` as every window's scene delegate, which is how
/// iOS hands over a crew invite. Nothing else: notifications, links and
/// background tasks keep the paths they had.
final class PlowRAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, configurationForConnecting connectingSceneSession: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        Self.sceneConfiguration(for: connectingSceneSession.role)
    }

    /// The configuration every scene gets: SwiftUI's, with our scene
    /// delegate class added.
    static func sceneConfiguration(for role: UISceneSession.Role) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: nil, sessionRole: role)
        configuration.delegateClass = CrewSceneDelegate.self
        return configuration
    }

    func application(_ application: UIApplication, userDidAcceptCloudKitShareWith metadata: CKShare.Metadata) {
        CrewInvites.received(metadata)
    }
}

/// Receives a crew invite for a window. It implements that one method and
/// nothing else on purpose: SwiftUI keeps handling everything else for the
/// scene, including links (`onOpenURL`, `onContinueUserActivity`). A method
/// added here for URLs or user activities would take them from SwiftUI
/// (`CrewInviteTests` checks none is).
final class CrewSceneDelegate: NSObject, UIWindowSceneDelegate {
    func windowScene(_ windowScene: UIWindowScene, userDidAcceptCloudKitShareWith cloudKitShareMetadata: CKShare.Metadata) {
        CrewInvites.received(cloudKitShareMetadata)
    }
}
