import MessageUI
import SwiftUI
import UniformTypeIdentifiers

/// A file attached in Mail's or Messages' composer.
struct ComposerAttachment {
    let data: Data
    let fileName: String
    /// The PDF's type, the one attachment PlowR sends.
    var mimeType = "application/pdf"
    var typeIdentifier = UTType.pdf.identifier
}

/// Mail's composer, addressed and filled in. Nothing is sent until the user
/// taps Send in it; `onFinish` says what became of it (ComposerResult).
struct MailComposer: UIViewControllerRepresentable {
    let to: [String]
    let subject: String
    let body: String
    var attachment: ComposerAttachment?
    let onFinish: (ComposerResult) -> Void

    /// Whether Mail can send here: false with no mail account set up.
    static var canSend: Bool { MFMailComposeViewController.canSendMail() }

    func makeCoordinator() -> Coordinator { Coordinator(onFinish: onFinish) }

    func makeUIViewController(context: Context) -> MFMailComposeViewController {
        let controller = MFMailComposeViewController()
        controller.setToRecipients(to)
        controller.setSubject(subject)
        controller.setMessageBody(body, isHTML: false)
        if let attachment {
            controller.addAttachmentData(attachment.data, mimeType: attachment.mimeType, fileName: attachment.fileName)
        }
        controller.mailComposeDelegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: MFMailComposeViewController, context: Context) {}

    final class Coordinator: NSObject, MFMailComposeViewControllerDelegate {
        let onFinish: (ComposerResult) -> Void

        init(onFinish: @escaping (ComposerResult) -> Void) { self.onFinish = onFinish }

        func mailComposeController(_ controller: MFMailComposeViewController,
                                   didFinishWith result: MFMailComposeResult, error: Error?) {
            let outcome = ComposerResult(result)
            controller.dismiss(animated: true) { self.onFinish(outcome) }
        }
    }
}

extension MessageComposer {
    /// Whether a text can be sent from here, for the route screen's offers to
    /// text a client: false on a device with no Messages, and in a simulator.
    static var canSendText: Bool {
        #if DEBUG
        if DemoLaunch.saysCanText { return true }
        #endif
        return MFMessageComposeViewController.canSendText()
    }

    /// Whether Messages can send a text with a PDF here: false on a device
    /// with no Messages, or one that can't attach files.
    static var canSendDocument: Bool {
        MFMessageComposeViewController.canSendText()
            && MFMessageComposeViewController.canSendAttachments()
            && MFMessageComposeViewController.isSupportedAttachmentUTI(UTType.pdf.identifier)
    }
}
