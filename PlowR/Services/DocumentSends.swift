import Foundation
import MessageUI
import SwiftData
import UIKit

/// How a document went to its client (DocumentSend.channel).
enum DocumentSendChannel: String, CaseIterable {
    case email, text, share

    /// "Emailed", "Texted", "Shared": the document page's line ("Emailed Nov 30").
    nonisolated var pastTense: String {
        switch self {
        case .email: "Emailed"
        case .text: "Texted"
        case .share: "Shared"
        }
    }
}

/// What Mail's or Messages' composer said when it closed. Only `.sent`
/// is a send: a draft saved in Mail, a cancel or a failure records nothing.
enum ComposerResult: Equatable {
    case sent, saved, cancelled, failed

    init(_ result: MFMailComposeResult) {
        switch result {
        case .sent: self = .sent
        case .saved: self = .saved
        case .failed: self = .failed
        default: self = .cancelled
        }
    }

    init(_ outcome: MessageOutcome) {
        switch outcome {
        case .sent: self = .sent
        case .failed: self = .failed
        case .cancelled: self = .cancelled
        }
    }
}

/// Each time a document goes to its client is kept on it (DocumentSend):
/// Email and Text on its page, and a share to the client (Mark Sent on).
/// The document's page shows the latest ("Emailed Nov 30") and lists them.
enum DocumentSends {

    /// Before a document goes out, by Share, Email or Text: a draft is
    /// dated today (InvoiceDates), then the client's credit is offered
    /// (ClientCredits). Returns the offer to ask first, or nil when it can
    /// go now. Either way the PDF is written after this, so the one sent
    /// shows both.
    ///
    /// A draft's due date is settled here too (InvoiceDates.dueOnSend): one
    /// with none takes the business's terms, one already past is due today.
    /// Marking it sent used to do that after the PDF and the message were
    /// made, so the client was told a date the invoice no longer had.
    static func prepare(_ document: Proposal, in context: ModelContext, now: Date = .now,
                        calendar: Calendar = .current) -> ClientCredits.SendOffer? {
        InvoiceDates.prepareToShare(document, now: now, calendar: calendar)
        if document.invoiceStatus(now: now, calendar: calendar) == .draft,
           let due = InvoiceDates.dueOnSend(document, now: now, calendar: calendar, in: context) {
            document.invoiceDueDate = due
        }
        return ClientCredits.offerBeforeSending(document, in: context)
    }

    /// Keeps one send on `document`.
    @discardableResult
    static func record(_ document: Proposal, via channel: DocumentSendChannel, recipient: String,
                       in context: ModelContext, now: Date = .now) -> DocumentSend {
        let send = DocumentSend(operatorID: document.operatorID, sentAt: now, channel: channel.rawValue,
                                recipient: recipient.trimmingCharacters(in: .whitespacesAndNewlines))
        context.insert(send)
        send.document = document
        return send
    }

    /// Mail or Messages closed after Email or Text on `document`. Sent: it
    /// counts as sent to the client (DocumentSent.shared: a draft is marked
    /// sent, the client awaits a response), the send is kept, and a text
    /// goes in the client's Timeline (TextLog). Saved as a draft, cancelled
    /// or failed: nothing. Returns whether it was recorded.
    @discardableResult
    static func composerFinished(_ result: ComposerResult, document: Proposal, via channel: DocumentSendChannel,
                                 recipient: String, body: String, in context: ModelContext,
                                 now: Date = .now) -> Bool {
        guard result == .sent, !document.isDeleted else { return false }
        DocumentSent.sentToClient(document, via: channel, recipient: recipient, in: context, now: now)
        if channel == .text, let id = UUID(uuidString: document.clientID) {
            TextLog.record(.document, body: body, to: [id], in: context, now: now)   // saves
        } else {
            try? context.save()
        }
        return true
    }

    /// The number to text: the client's on file, or the document's copy when
    /// that's empty or the client is gone.
    nonisolated static func phone(onFile: String?, copy: String) -> String {
        let onFile = (onFile ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return onFile.isEmpty ? copy.trimmingCharacters(in: .whitespacesAndNewlines) : onFile
    }

    /// What a share sheet's activity was: Mail an email, Messages a text,
    /// anything else (AirDrop, another app) a share.
    nonisolated static func channel(for activity: UIActivity.ActivityType?) -> DocumentSendChannel {
        switch activity {
        case .some(.mail): .email
        case .some(.message): .text
        default: .share
        }
    }

    /// The document's sends still in the store, newest first.
    static func history(of document: Proposal) -> [DocumentSend] {
        (document.sends ?? [])
            .filter { !$0.isDeleted && $0.modelContext != nil }
            .sorted { $0.sentAt != $1.sentAt ? $0.sentAt > $1.sentAt : $0.id.uuidString < $1.id.uuidString }
    }

    /// The document page's line: its latest send ("Emailed Nov 30"), or for
    /// one sent before sends were kept (or marked sent by hand) "Sent Nov 30".
    /// Nil for one never sent.
    static func latestLine(for document: Proposal, now: Date = .now, locale: Locale = .current,
                           calendar: Calendar = .current) -> String? {
        if let latest = history(of: document).first {
            let verb = DocumentSendChannel(rawValue: latest.channel)?.pastTense ?? "Sent"
            return "\(verb) \(day(latest.sentAt, now: now, locale: locale, calendar: calendar))"
        }
        guard let sent = document.invoiceSentAt else { return nil }
        return "Sent \(day(sent, now: now, locale: locale, calendar: calendar))"
    }

    /// One send in the list: "Emailed", with the date and time.
    static func title(of send: DocumentSend) -> String {
        DocumentSendChannel(rawValue: send.channel)?.pastTense ?? "Sent"
    }

    /// "Nov 30", with the year when it isn't this year's.
    nonisolated static func day(_ date: Date, now: Date, locale: Locale, calendar: Calendar) -> String {
        var style = Date.FormatStyle(locale: locale, calendar: calendar).month(.abbreviated).day()
        if calendar.component(.year, from: date) != calendar.component(.year, from: now) { style = style.year() }
        style.timeZone = calendar.timeZone
        return date.formatted(style)
    }
}
