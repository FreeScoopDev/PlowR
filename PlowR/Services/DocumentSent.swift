import Foundation
import SwiftData
import SwiftUI
import UIKit

/// An invoice or proposal sent to its client: from then the client shows
/// "Awaiting Response" on their page, until the business taps Mark
/// Responded. An invoice is sent with Mark Sent; any document, by sharing
/// its PDF to someone from the share sheet (Messages, Mail, AirDrop...)
/// with its Mark Sent switch on (DocumentShareView).
///
/// A text sent from the client's page used to set it, and sending a
/// document didn't. Texts don't set it now.
enum DocumentSent {
    /// Marks an invoice sent now: when, a due date on the business's terms
    /// if it has none (how a contract's installment gets its date), and its
    /// client awaiting a response. The one place for it: the document, the
    /// documents list, the edit screen and the route's service recorder all
    /// mark invoices sent.
    ///
    /// An invoice is never due before the day it's sent: a draft due on an
    /// earlier day (due on receipt, made Monday and sent Thursday) is due the
    /// day it's sent, or it would be overdue the moment it went out. A due
    /// date on or after that day is left as it is.
    ///
    /// A draft's date (InvoiceDates) moves to the moment it's sent, unless the
    /// business set it by hand; re-sending a sent invoice never moves it.
    static func markSent(_ proposal: Proposal, in context: ModelContext, now: Date = .now,
                         calendar: Calendar = .current) {
        let wasDraft = proposal.invoiceSentAt == nil && proposal.invoicePaidAt == nil && proposal.voidedAt == nil
        // A draft's default date moves to the day it's sent (Joe); one the
        // business set by hand is kept, and a sent invoice's never moves.
        if wasDraft, InvoiceDates.followsSendDay(proposal) {
            proposal.invoiceDate = now
        }
        // Before it's marked sent: the rule reads whether it was a draft.
        if let due = InvoiceDates.dueOnSend(proposal, now: now, calendar: calendar, in: context) {
            proposal.invoiceDueDate = due
        }
        proposal.invoiceSentAt = now
        awaitResponse(clientID: proposal.clientID, in: context, now: now)
    }

    /// A document shared to someone (`isSend`) with the share sheet's Mark as
    /// Sent switch on (`toClient`): its client is awaiting a response, and a
    /// draft invoice is sent (Joe's call: it used to stay a draft, with no
    /// due date). With the switch off, a copy that isn't going to the client
    /// (to a partner, an accountant, the business's own files), nothing
    /// changes (Joe's call too). Nor for a paid invoice (shareCanMark).
    ///
    /// Email and Text on the document's page come here too, once Mail or
    /// Messages says it went (DocumentSends.composerFinished). Each time it
    /// goes to the client is kept on it (`channel`, `recipient`: a
    /// DocumentSend); a copy that isn't, isn't.
    static func shared(_ proposal: Proposal, toClient: Bool, via channel: DocumentSendChannel = .share,
                       recipient: String = "", in context: ModelContext, now: Date = .now) {
        guard toClient, shareCanMark(proposal.invoiceStatus) else { return }
        if proposal.invoiceStatus == .draft {
            markSent(proposal, in: context, now: now)
        } else {
            awaitResponse(clientID: proposal.clientID, in: context, now: now)
        }
        DocumentSends.record(proposal, via: channel, recipient: recipient, in: context, now: now)
    }

    /// What a saved document's share sheet does when the PDF was sent to
    /// someone, given its Mark Sent switch and the app it went by (Mail is
    /// kept as an email, Messages as a text): `shared`. The one place the
    /// document's page and a client's document list wire it.
    static func shareHandler(for proposal: Proposal,
                             in context: ModelContext) -> (_ toClient: Bool, _ activity: UIActivity.ActivityType?) -> Void {
        { toClient, activity in
            shared(proposal, toClient: toClient, via: DocumentSends.channel(for: activity), in: context)
            // Kept now, not left to autosave: the send and the sent mark.
            if toClient { try? context.save() }
        }
    }

    /// Email or Text went (Mail or Messages said sent, or their share-sheet
    /// stand-in sent it): sent to the client, as `shared` with the switch on.
    /// A document sharing can't mark (an invoice credit paid in full while
    /// it was being sent) changes nothing, but the send is still kept: the
    /// client has it.
    static func sentToClient(_ proposal: Proposal, via channel: DocumentSendChannel, recipient: String,
                             in context: ModelContext, now: Date = .now) {
        if shareCanMark(proposal.invoiceStatus) {
            shared(proposal, toClient: true, via: channel, recipient: recipient, in: context, now: now)
        } else {
            DocumentSends.record(proposal, via: channel, recipient: recipient, in: context, now: now)
        }
    }

    /// The builder's preview shared a document not saved yet. Sent to the
    /// client (`toClient`), its client is awaiting a response now, and the
    /// builder saves it as shared (true; saveBuilt), which marks an invoice
    /// sent. A copy that isn't going to the client changes nothing.
    static func sharedBeforeSave(clientID: String, toClient: Bool, in context: ModelContext,
                                 now: Date = .now) -> Bool {
        guard toClient else { return false }
        awaitResponse(clientID: clientID, in: context, now: now)
        return true
    }

    /// Whether sharing a document with `status` can mark anything: every one
    /// but a paid invoice, a receipt, with nothing owed or awaited. The share
    /// sheet shows its Mark Sent switch only then.
    nonisolated static func shareCanMark(_ status: InvoiceStatus) -> Bool {
        status != .paid && status != .void
    }

    /// What the share sheet says its Mark Sent switch does, for a document
    /// with `status` going (or, switched off, not going) to `clientName`.
    nonisolated static func shareNote(status: InvoiceStatus, clientName: String, toClient: Bool) -> String {
        let who = clientName.isEmpty ? "the client" : clientName
        guard toClient else { return "For a copy that isn't going to \(who): nothing is marked" }
        return status == .draft ? "Sharing it marks the invoice sent and \(who) as Awaiting Response"
                                : "Sharing it marks \(who) as Awaiting Response"
    }

    /// Marks an invoice paid now. A payment is the client's response, so it
    /// ends "Awaiting Response" (Joe's call).
    static func markPaid(_ proposal: Proposal, in context: ModelContext, now: Date = .now) {
        proposal.invoicePaidAt = now
        guard let client = Clients.of(proposal, in: context),
              client.lastMessageSentAt != nil else { return }
        // Never earlier than a response already marked: a payment recorded
        // late, dated when it came, mustn't bring "Awaiting Response" back.
        client.clientRespondedAt = max(client.clientRespondedAt ?? .distantPast, now)
    }

    /// Whether a document the builder saves is the one its preview shared:
    /// the same document (going back to the form builds a new one), still
    /// with the number the client saw (saving renumbers it if another
    /// invoice took that number meanwhile). Only then is it saved as shared.
    static func wasSharedBeforeSave(_ proposal: Proposal, sharedID: UUID?, sharedNumber: String) -> Bool {
        proposal.id == sharedID && proposal.invoiceNumber == sharedNumber
    }

    /// Saves a document the builder made; `sharedID` and `sharedNumber` are
    /// what its preview shared to the client (sharedBeforeSave), if anything.
    /// In this order: the invoice's
    /// number is confirmed before it's inserted (inserted, it would count as
    /// taking its own number), and whether it's the one shared is decided
    /// after, since a renumbered invoice isn't the one the client has.
    static func saveBuilt(_ proposal: Proposal, sharedID: UUID?, sharedNumber: String,
                          sharedVia channel: DocumentSendChannel = .share, sharedAt: Date? = nil,
                          in context: ModelContext, now: Date = .now) {
        // Numbered when built, so the preview shows it. If another invoice has
        // taken that number since (synced from another device), take the next.
        if proposal.isInvoice {
            proposal.invoiceNumber = InvoiceNumbering.confirmed(proposal.invoiceNumber,
                                                                operatorID: proposal.operatorID, in: context)
        }
        // Insert items first so the cascade inverse relationship doesn't double-insert them
        for item in (proposal.lineItems ?? []) { context.insert(item) }
        proposal.lineItems = proposal.lineItems   // re-affirm relationship after explicit inserts
        context.insert(proposal)
        if wasSharedBeforeSave(proposal, sharedID: sharedID, sharedNumber: sharedNumber) {
            shared(proposal, toClient: true, via: channel, in: context, now: now)
            // Kept as sent when the preview shared it, not when it was saved.
            if let sharedAt, let send = DocumentSends.history(of: proposal).first { send.sentAt = min(sharedAt, now) }
        }
    }

    /// Whether finishing the share sheet with `activity` sent the document
    /// to someone: Messages, Mail, AirDrop or another app. Copying, printing
    /// or keeping it (Photos, Files, Notes, Books, a cloud drive...) isn't.
    nonisolated static func isSend(_ activity: UIActivity.ActivityType?) -> Bool {
        guard let activity else { return false }
        let id = activity.rawValue.lowercased()
        return !notSending.contains(activity.rawValue) && !keepingApps.contains { id.hasPrefix($0) }
    }

    nonisolated static let notSending: Set<String> = [
        UIActivity.ActivityType.copyToPasteboard.rawValue,
        UIActivity.ActivityType.print.rawValue,
        UIActivity.ActivityType.saveToCameraRoll.rawValue,
        UIActivity.ActivityType.addToReadingList.rawValue,
        UIActivity.ActivityType.assignToContact.rawValue,
        UIActivity.ActivityType.markupAsPDF.rawValue,
        UIActivity.ActivityType.openInIBooks.rawValue,
        UIActivity.ActivityType.sharePlay.rawValue,
        UIActivity.ActivityType.collaborationCopyLink.rawValue,
    ]

    /// Apps that keep the file rather than send it, by the start of their
    /// share extensions' IDs (lowercased).
    nonisolated static let keepingApps = [
        "com.apple.uikit.activity.remoteopeninapplication",   // opening it in another app (Preview, Books...)
        "com.apple.documentmanageruicore",   // Save to Files
        "com.apple.clouddocsui",             // iCloud Drive
        "com.apple.mobilenotes",             // Notes
        "com.apple.reminders",
        "com.apple.freeform",
        "com.apple.ibooks",                  // Books
        "com.apple.shortcuts",
        "com.getdropbox.",
        "com.google.drive",
        "com.microsoft.skydrive",            // OneDrive
    ]

    /// The client with `clientID` is awaiting a response.
    static func awaitResponse(clientID: String, in context: ModelContext, now: Date = .now) {
        // Match by UUID: a #Predicate on `id` clashes with SwiftData's own id.
        guard let client = try? context.fetch(FetchDescriptor<Client>())
            .first(where: { $0.id.uuidString == clientID }) else { return }
        client.lastMessageSentAt = now
        client.clientRespondedAt = nil
    }

    static let textStampsClearedKey = "awaitingResponseTextStampsCleared"

    /// Once, at the first launch of this version: "Awaiting Response" set by
    /// texts from a client's page would now read as a document sent, so it
    /// starts clear and only documents set it. Kept where an invoice marked
    /// sent explains it: another device with this version already marked it.
    static func clearTextStamps(in context: ModelContext, defaults: UserDefaults = .standard) {
        guard !defaults.bool(forKey: textStampsClearedKey),
              let clients = try? context.fetch(FetchDescriptor<Client>()),
              let documents = try? context.fetch(FetchDescriptor<Proposal>()) else { return }
        for client in clients where client.lastMessageSentAt != nil || client.clientRespondedAt != nil {
            let id = client.id.uuidString
            if let stamp = client.lastMessageSentAt, documents.contains(where: {
                $0.clientID == id && $0.invoiceSentAt.map { abs($0.timeIntervalSince(stamp)) < 1 } == true
            }) { continue }
            client.lastMessageSentAt = nil
            client.clientRespondedAt = nil
        }
        try? context.save()
        defaults.set(true, forKey: textStampsClearedKey)
    }
}

/// Sharing a document's PDF: the system share sheet, under a Mark Sent
/// switch (Joe's call). On, as sharing always was, a share that sends the
/// PDF to someone marks it sent to the client (DocumentSent.shared); off,
/// for a copy that isn't going to the client, nothing is marked. It starts
/// on every time. A paid invoice, which sharing never marks, has no switch.
/// A saved document uses `init(url:document:in:)`; the builder's preview,
/// whose document isn't saved yet, says what the switch does itself.
struct DocumentShareView: View {
    let url: URL
    let status: InvoiceStatus
    let clientName: String
    /// The message to send with it, when Email or Text fell back to the
    /// share sheet (no mail account, no Messages): Mail takes it as the
    /// body and the subject, Messages as the text.
    var message: DocumentMessage.Message?
    /// A share that sent the PDF to someone, whether the switch was on,
    /// and the app it went by.
    let onSent: (_ toClient: Bool, _ activity: UIActivity.ActivityType?) -> Void
    @State private var toClient = true

    var body: some View {
        VStack(spacing: 0) {
            if DocumentSent.shareCanMark(status) {
                Toggle(isOn: $toClient) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Mark Sent")
                        Text(DocumentSent.shareNote(status: status, clientName: clientName, toClient: toClient))
                            .font(.caption)
                            .foregroundStyle(PlowRColor.inkSecondary)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 20)
                .padding(.bottom, 8)
            }
            DocumentShareSheet(url: url, message: message) { activity in onSent(toClient, activity) }
        }
    }
}

extension DocumentShareView {
    /// Sharing a saved document: its status and client, and what a send
    /// does (DocumentSent.shareHandler), all from the document.
    /// `afterSend` runs after a share to the client is recorded (it ends
    /// an Undo of credit applied just before: the client has the amount).
    init(url: URL, document: Proposal, message: DocumentMessage.Message? = nil, in context: ModelContext,
         afterSend: (() -> Void)? = nil) {
        let handler = DocumentSent.shareHandler(for: document, in: context)
        self.init(url: url, status: document.invoiceStatus, clientName: document.clientName, message: message,
                  onSent: { toClient, activity in
                      handler(toClient, activity)
                      if toClient { afterSend?() }
                  })
    }
}

/// The system share sheet for a document's PDF. A share that sends it to
/// someone (DocumentSent.isSend) calls `onSent` with the activity.
struct DocumentShareSheet: UIViewControllerRepresentable {
    let url: URL
    var message: DocumentMessage.Message?
    let onSent: (UIActivity.ActivityType?) -> Void

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let items: [Any] = message.map { [MessageItem(message: $0), url] } ?? [url]
        let controller = UIActivityViewController(activityItems: items, applicationActivities: nil)
        handleCompletion(of: controller)
        return controller
    }

    /// The latest `onSent`: it reads the Mark Sent switch.
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {
        handleCompletion(of: controller)
    }

    private func handleCompletion(of controller: UIActivityViewController) {
        let onSent = onSent
        controller.completionWithItemsHandler = { activity, completed, _, _ in
            guard completed, DocumentSent.isSend(activity) else { return }
            DispatchQueue.main.async { onSent(activity) }
        }
    }

    /// The message beside the PDF: its body as the text, its subject as
    /// Mail's subject.
    final class MessageItem: NSObject, UIActivityItemSource {
        let message: DocumentMessage.Message

        init(message: DocumentMessage.Message) { self.message = message }

        func activityViewControllerPlaceholderItem(_ controller: UIActivityViewController) -> Any { message.body }

        /// Only Mail and Messages take the message: a file saved or
        /// AirDropped is the PDF alone.
        nonisolated static func takesMessage(_ activity: UIActivity.ActivityType?) -> Bool {
            activity == .mail || activity == .message
        }

        func activityViewController(_ controller: UIActivityViewController,
                                    itemForActivityType activityType: UIActivity.ActivityType?) -> Any? {
            Self.takesMessage(activityType) ? message.body : nil
        }

        func activityViewController(_ controller: UIActivityViewController,
                                    subjectForActivityType activityType: UIActivity.ActivityType?) -> String {
            Self.takesMessage(activityType) ? message.subject : ""
        }
    }
}
