import Foundation
import SwiftData

/// Payment reminders: who has an overdue invoice and when they were last
/// reminded (Send Reminders), what a reminder says, and the record of one
/// that went. The one place for all three, so Send Reminders, Documents'
/// list and an invoice's own page write and keep the same reminder.
///
/// PlowR only writes it. Each one opens in Messages or Mail, and nothing
/// goes until the user taps Send there.
enum InvoiceReminders {

    /// How a reminder goes.
    enum Channel: String, CaseIterable, Identifiable {
        case text, email

        var id: String { rawValue }

        /// The button on Send Reminders.
        var title: String {
            switch self {
            case .text: "Text"
            case .email: "Email"
            }
        }

        /// The button where it sits among a document's other actions.
        var actionTitle: String { "\(title) Reminder" }

        var symbol: PlowRSymbol {
            switch self {
            case .text: .text
            case .email: .email
            }
        }

        var logKind: TextLog.Kind {
            switch self {
            case .text: .invoiceReminder
            case .email: .invoiceReminderEmail
            }
        }
    }

    // MARK: - Who

    /// One client with an overdue invoice.
    struct Row: Identifiable {
        let clientID: String
        /// Nil when they were deleted and their invoices kept.
        let client: Client?
        let name: String
        /// Their overdue invoices, the most overdue first.
        let invoices: [Proposal]
        /// What those add up to: balances, not totals.
        let owed: Double
        /// Days past due of the most overdue one.
        let daysLate: Int
        /// Their newest reminder, about any invoice.
        let lastReminded: Date?
        var id: String { clientID }
    }

    /// Every client with an overdue invoice: never reminded first, then the
    /// longest since a reminder, by day (the screen shows days); ties by the
    /// latest payer, then the most owed. Sample clients are left out, as the
    /// notifications leave them out.
    static func rows(_ documents: [Proposal], clients: [Client], sent: [SentText], operatorID: String,
                     now: Date = .now, calendar: Calendar = .current) -> [Row] {
        let byID = Dictionary(clients.map { ($0.id.uuidString, $0) }, uniquingKeysWith: { first, _ in first })
        let reminded = lastReminded(sent)
        return MoneyOwed.summary(documents, operatorID: operatorID, now: now, calendar: calendar).clients
            .compactMap { owing -> Row? in
                let client = byID[owing.clientID]
                if let client, SampleData.isSample(client) { return nil }
                let overdue = owing.invoices.filter { $0.invoiceStatus(now: now, calendar: calendar) == .overdue }
                guard let due = overdue.first?.invoiceDueDate else { return nil }
                return Row(clientID: owing.clientID, client: client,
                           name: client.map(\.name).flatMap { $0.isEmpty ? nil : $0 } ?? owing.name,
                           invoices: overdue, owed: Payments.owed(overdue),
                           daysLate: InvoiceTerms.daysLate(due, now: now, calendar: calendar),
                           lastReminded: reminded[owing.clientID])
            }
            .sorted { first, second in
                let firstDay = first.lastReminded.map { calendar.startOfDay(for: $0) } ?? .distantPast
                let secondDay = second.lastReminded.map { calendar.startOfDay(for: $0) } ?? .distantPast
                if firstDay != secondDay { return firstDay < secondDay }
                if first.daysLate != second.daysLate { return first.daysLate > second.daysLate }
                if first.owed != second.owed { return first.owed > second.owed }
                return first.clientID < second.clientID
            }
    }

    // MARK: - Last reminded

    /// Each client's newest reminder, texted or emailed, by client ID.
    static func lastReminded(_ sent: [SentText]) -> [String: Date] {
        let kinds = Set(Channel.allCases.map(\.logKind.rawValue))
        return sent.filter { kinds.contains($0.kind) }
            .reduce(into: [:]) { newest, reminder in
                newest[reminder.clientID] = max(newest[reminder.clientID] ?? .distantPast, reminder.sentAt)
            }
    }

    /// The day of a reminder: "today", or "Dec 3" (with the year when it
    /// isn't this one).
    static func day(_ date: Date, now: Date = .now, locale: Locale = .current,
                    calendar: Calendar = .current) -> String {
        calendar.isDate(date, inSameDayAs: now)
            ? "today" : DocumentSends.day(date, now: now, locale: locale, calendar: calendar)
    }

    /// A row's "Reminded Today" or "Reminded Dec 3".
    static func remindedText(_ date: Date, now: Date = .now, locale: Locale = .current,
                             calendar: Calendar = .current) -> String {
        "Reminded " + (calendar.isDate(date, inSameDayAs: now)
            ? "Today" : day(date, now: now, locale: locale, calendar: calendar))
    }

    // MARK: - How they can be reached

    /// The ways `client` can be reminded on this device.
    static func channels(for client: Client?, canText: Bool, canEmail: Bool) -> [Channel] {
        guard let client else { return [] }
        return Channel.allCases.filter { channel in
            (channel == .text ? canText : canEmail) && !recipient(client, channel).isEmpty
        }
    }

    /// Why there's no way to remind `client` here, for a row with no buttons.
    static func missing(for client: Client?, canText: Bool, canEmail: Bool) -> String {
        guard let client else { return "This client was deleted" }
        switch (recipient(client, .text).isEmpty, recipient(client, .email).isEmpty) {
        case (true, true): return "No phone number or email address"
        case (true, false): return "No phone number, and Mail isn't set up on this device"
        case (false, true): return "No email address, and this device can't send texts"
        case (false, false): return "This device can't send texts, and Mail isn't set up"
        }
    }

    /// The number or address a reminder goes to, or "" with none. An email
    /// counts only when it's an address, as on the client's page
    /// (RequestLink.mailLink): an import can leave "n/a" there.
    private static func recipient(_ client: Client, _ channel: Channel) -> String {
        switch channel {
        case .text: client.phone.trimmingCharacters(in: .whitespacesAndNewlines)
        case .email: RequestLink.mailLink(client.email) == nil
            ? "" : client.email.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    // MARK: - What it says

    /// A reminder written and ready to open in Messages or Mail: for one
    /// client, addressed to them alone. Kept as it was opened, so what's
    /// recorded is what the composer was given.
    struct Draft: Identifiable {
        let id = UUID()
        let channel: Channel
        let clientID: UUID
        let recipient: String
        let subject: String
        let body: String
    }

    /// The reminder to `client` about `invoices`. Any that aren't theirs are
    /// left out: one client's reminder never tells of another's invoice.
    /// `profiles` and `methods` can be every one in the store: the
    /// business's own are picked here. Nil with no invoice, or no number or
    /// address to send it to.
    static func draft(_ channel: Channel, to client: Client, about invoices: [Proposal],
                      profiles: [BusinessProfile], methods: [PaymentMethod],
                      locale: Locale = .current) -> Draft? {
        let theirs = invoices.filter { $0.clientID == client.id.uuidString }
        let recipient = recipient(client, channel)
        guard !theirs.isEmpty, !recipient.isEmpty else { return nil }
        let company = (BusinessProfiles.current(profiles, operatorID: client.operatorID)?.companyName ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let payLink = PayLink.url(in: methods.filter { $0.operatorID == client.operatorID })
        return Draft(channel: channel, clientID: client.id, recipient: recipient,
                     subject: company.isEmpty ? "Payment reminder" : "Payment reminder from \(company)",
                     body: message(about: theirs, clientName: client.name, payLink: payLink, locale: locale))
    }

    /// One invoice: its own reminder (`Proposal.reminderMessage`). More: what
    /// they add up to, then each one's number, balance and due date. Either
    /// ends with the pay link, once, on its own line as an emailed or texted
    /// invoice has it (DocumentMessage), when there is one and something to pay.
    static func message(about invoices: [Proposal], clientName: String, payLink: URL?,
                        locale: Locale = .current) -> String {
        var parts: [String]
        if invoices.count == 1, let only = invoices.first {
            parts = [only.reminderMessage(locale: locale)]
        } else {
            let name = clientName.trimmingCharacters(in: .whitespacesAndNewlines)
            let lines = invoices.map { invoice in
                let due = invoice.invoiceDueDate.map { ", due \(Proposal.reminderDay($0, locale: locale))" } ?? ""
                return "\(invoice.invoiceNumber): \(Money.text(invoice.balanceDue))\(due)"
            }
            parts = ["\(name.isEmpty ? "Hi" : "Hi \(name)"), just a friendly reminder that \(invoices.count) invoices are overdue, with a total balance of \(Money.text(Payments.owed(invoices))).",
                     lines.joined(separator: "\n"),
                     Proposal.reminderClosing]
        }
        if let payLink, Payments.owed(invoices) > 0 { parts.append(DocumentMessage.payLine(payLink)) }
        return parts.joined(separator: "\n\n")
    }

    // MARK: - Recording

    /// Messages or Mail closed on `draft`. Only one that was sent is kept
    /// (TextLog), never one cancelled, saved as a draft in Mail, or that
    /// failed. Returns whether it was.
    @discardableResult
    static func finished(_ result: ComposerResult, _ draft: Draft, in context: ModelContext,
                         now: Date = .now) -> Bool {
        guard result == .sent else { return false }
        TextLog.record(draft.channel.logKind, body: draft.body, to: [draft.clientID], in: context, now: now)
        return true
    }
}
