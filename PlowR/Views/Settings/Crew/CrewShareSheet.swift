import CloudKit
import SwiftUI
import UIKit

/// The system's sharing sheet for the crew zone's share: the owner picks
/// people (Messages, Mail) and iOS adds them. Only people the owner names,
/// each able to send work back; no "anyone with the link". No thumbnail is
/// given, so the business's logo never goes into an invitation.
struct CrewShareSheet: UIViewControllerRepresentable {
    let invitation: CrewInvitation

    func makeCoordinator() -> Coordinator {
        Coordinator(title: invitation.title)
    }

    func makeUIViewController(context: Context) -> UICloudSharingController {
        let controller = UICloudSharingController(share: invitation.share, container: invitation.container)
        controller.availablePermissions = [.allowPrivate, .allowReadWrite]
        controller.delegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: UICloudSharingController, context: Context) {}

    final class Coordinator: NSObject, UICloudSharingControllerDelegate {
        private let title: String

        init(title: String) {
            self.title = title
        }

        func itemTitle(for csc: UICloudSharingController) -> String? { title }

        // What the sheet did is read from iCloud's copy of the share when
        // it closes (`CrewModel.refreshMembers`), whatever it reports here.
        func cloudSharingController(_ csc: UICloudSharingController, failedToSaveShareWithError error: any Error) {}
    }
}
