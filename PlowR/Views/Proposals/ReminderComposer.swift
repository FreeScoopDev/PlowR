import MessageUI
import SwiftData
import SwiftUI

extension InvoiceReminders {
    /// The ways `client` can be reminded here: this device's own answer.
    static func channels(for client: Client?) -> [Channel] {
        channels(for: client, canText: MFMessageComposeViewController.canSendText(), canEmail: MailComposer.canSend)
    }

    static func missing(for client: Client?) -> String {
        missing(for: client, canText: MFMessageComposeViewController.canSendText(), canEmail: MailComposer.canSend)
    }
}

extension View {
    /// Opens a payment reminder in Messages or Mail when `draft` is set, and
    /// keeps it once it's sent (InvoiceReminders.finished). Send Reminders,
    /// Documents and an invoice's page all open theirs with this.
    func reminderComposer(_ draft: Binding<InvoiceReminders.Draft?>) -> some View {
        modifier(ReminderComposer(draft: draft))
    }
}

private struct ReminderComposer: ViewModifier {
    @Binding var draft: InvoiceReminders.Draft?
    @Environment(\.modelContext) private var modelContext
    @State private var sendFailed = false

    func body(content: Content) -> some View {
        content
            .sheet(item: $draft) { draft in
                switch draft.channel {
                case .text:
                    MessageComposer(recipients: [draft.recipient], body: draft.body) { outcome in
                        finished(ComposerResult(outcome), draft)
                    }
                    .ignoresSafeArea()
                case .email:
                    MailComposer(to: [draft.recipient], subject: draft.subject, body: draft.body) { result in
                        finished(result, draft)
                    }
                    .ignoresSafeArea()
                }
            }
            .alert("Not Sent", isPresented: $sendFailed) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("Mail or Messages couldn't send the reminder, so it isn't recorded. Try again.")
            }
    }

    private func finished(_ result: ComposerResult, _ finishedDraft: InvoiceReminders.Draft) {
        draft = nil
        if InvoiceReminders.finished(result, finishedDraft, in: modelContext) {
            Haptics.success()
        } else if result == .failed {
            sendFailed = true
        }
    }
}
