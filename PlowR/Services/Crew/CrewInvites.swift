import CloudKit
import OSLog
import UIKit

/// Where a crew invite arrives: someone tapped a crew share's link and iOS
/// opened PlowR with it (`CKSharingSupported` in Info.plist). It only waits
/// here for the person's own Join (`CrewHelperSync`); with crew sharing off
/// (every release build, `CrewFeature`) nothing is read from it or kept.
enum CrewInvites {
    /// The one entry point, from the scene delegate (or the app delegate,
    /// where iOS uses it).
    static func received(_ metadata: CKShare.Metadata) {
        #if DEBUG
        Logger(subsystem: "Scoops.PlowR", category: "Crew").debug("A crew invite arrived.")
        #endif
        guard CrewFeature.isAvailable else { return }
        let invite = CrewInvite(metadata)
        if CrewHelperSync.shared.received(invite) { CrewInviteMetadata.hold(metadata, for: invite) }
    }
}

/// PlowR's app delegate, for what SwiftUI's lifecycle has no hook for: it
/// names `CrewSceneDelegate` as every app window's scene delegate, which is how
/// iOS hands over a crew invite. Nothing else: notifications, links and
/// background tasks keep the paths they had.
final class PlowRAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, configurationForConnecting connectingSceneSession: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        Self.sceneConfiguration(for: connectingSceneSession.role, own: connectingSceneSession.configuration)
    }

    /// The configuration a scene gets: an app window gets SwiftUI's with our
    /// scene delegate class added; any other role (an external display, a
    /// CarPlay or widget scene) keeps the session's own (`own`).
    static func sceneConfiguration(for role: UISceneSession.Role, own: UISceneConfiguration) -> UISceneConfiguration {
        guard role == .windowApplication else { return own }
        let configuration = UISceneConfiguration(name: nil, sessionRole: role)
        configuration.delegateClass = CrewSceneDelegate.self
        return configuration
    }

    func application(_ application: UIApplication, userDidAcceptCloudKitShareWith metadata: CKShare.Metadata) {
        CrewInvites.received(metadata)
    }
}

/// Receives a crew invite for a window: while PlowR runs, or in what a
/// launch hands the scene when it wasn't running. Nothing else on purpose: SwiftUI keeps handling everything else for the
/// scene, including links (`onOpenURL`, `onContinueUserActivity`). A method
/// added here for URLs or user activities would take them from SwiftUI
/// (`CrewInviteTests` checks none is).
final class CrewSceneDelegate: NSObject, UIWindowSceneDelegate {
    /// Reads the invite and nothing else: no window is made, and links and
    /// activities in `connectionOptions` are left to SwiftUI.
    func scene(_ scene: UIScene, willConnectTo session: UISceneSession,
               options connectionOptions: UIScene.ConnectionOptions) {
        if let metadata = connectionOptions.cloudKitShareMetadata { CrewInvites.received(metadata) }
    }

    func windowScene(_ windowScene: UIWindowScene, userDidAcceptCloudKitShareWith cloudKitShareMetadata: CKShare.Metadata) {
        CrewInvites.received(cloudKitShareMetadata)
    }
}
