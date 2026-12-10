import SwiftData
import SwiftUI

/// Every client with an overdue invoice, one row and one message each, with
/// when they were last reminded (InvoiceReminders). Text and Email open the
/// message in Messages or Mail: the user sends each one. Free, and open when
/// the plan is read only: it's getting paid.
struct SendRemindersView: View {
    @Environment(AuthManager.self) private var authManager
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var typeSize
    @Query private var allProposals: [Proposal]
    @Query private var allClients: [Client]
    @Query private var allProfiles: [BusinessProfile]
    @Query private var allPaymentMethods: [PaymentMethod]
    @Query private var sentTexts: [SentText]
    @State private var draft: InvoiceReminders.Draft?
    /// What "late" and "Reminded Today" count from: moved on at midnight and
    /// when the app comes back.
    @State private var now = Date.now

    private var rows: [InvoiceReminders.Row] {
        InvoiceReminders.rows(allProposals, clients: allClients, sent: sentTexts,
                              operatorID: authManager.userID, now: now)
    }

    var body: some View {
        let rows = rows
        List {
            if rows.isEmpty {
                ContentUnavailableView("No One Is Overdue", systemImage: "checkmark.seal",
                                       description: Text("Clients with an invoice past its due date and still owed show here."))
                    .listRowBackground(Color.clear)   // the empty state sits on the page
            } else {
                Section {
                    ForEach(rows) { row in
                        reminderRow(row)
                    }
                } footer: {
                    SectionNote("Each client gets one message about all their overdue invoices. It opens in Messages or Mail, and you tap Send. The date is when you last reminded the client, about any invoice.")
                }
                .listRowBackground(PlowRColor.surface)
            }
        }
        .plowRGrouped()
        .navigationTitle("Send Reminders")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                HelpToolbarButton(screen: .documents)
            }
        }
        .reminderComposer($draft)
        // A reminder just recorded is later than the page's `now`.
        .onChange(of: sentTexts.count) { now = .now }
        .onChange(of: scenePhase) { _, phase in if phase == .active { now = .now } }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
            now = .now
        }
    }

    @ViewBuilder
    private func reminderRow(_ row: InvoiceReminders.Row) -> some View {
        let channels = InvoiceReminders.channels(for: row.client)
        if channels.isEmpty {
            // No way to reach them here: what's missing, and where to add it.
            if let client = row.client {
                NavigationLink { ClientPageView(client: client) } label: { details(row, missing: true) }
            } else if let invoice = row.invoices.first {
                // Deleted, their invoices kept: there's no page to open.
                NavigationLink { ProposalDetailView(proposal: invoice) } label: { details(row, missing: true) }
            }
        } else {
            VStack(alignment: .leading, spacing: PlowRLayout.space2) {
                details(row, missing: false)
                let layout = typeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(spacing: PlowRLayout.space2))
                    : AnyLayout(HStackLayout(spacing: PlowRLayout.space2))
                layout {
                    ForEach(channels) { channel in
                        Button { remind(row, by: channel) } label: {
                            Label(channel.title, systemImage: channel.symbol.name)
                                .labelStyle(.titleAndIcon)
                        }
                        .buttonStyle(.plowRSecondary)
                        .accessibilityLabel("\(channel.title) \(row.name) a Reminder")
                    }
                }
            }
            .padding(.vertical, PlowRLayout.space1)
        }
    }

    private func details(_ row: InvoiceReminders.Row, missing: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            // Side by side, or the amount under the name at the largest sizes.
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
                : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: PlowRLayout.space2))
            layout {
                Text(row.name)
                    .fontWeight(.semibold)
                    .fixedSize(horizontal: false, vertical: true)   // wraps, never cut off
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(Money.text(row.owed))
                    .fontWeight(.semibold)
                    .layoutPriority(1)
            }
            Text(lateness(row))
                .font(.caption)
                .foregroundStyle(PlowRColor.Status.overdue.text)
            if let date = row.lastReminded {
                Text(InvoiceReminders.remindedText(date, now: now))
                    .font(.caption)
                    .foregroundStyle(PlowRColor.inkSecondary)
            }
            if missing {
                Label(InvoiceReminders.missing(for: row.client), systemImage: PlowRSymbol.warning.name)
                    .labelStyle(.titleAndIcon)
                    .font(.caption)
                    .foregroundStyle(PlowRColor.Status.owed.text)
                    .padding(.top, 2)
            }
        }
        .accessibilityElement(children: .combine)
        // The line between rows starts at the name, not at a button's label.
        .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
    }

    /// "1 overdue invoice, 15 days late" or "3 overdue invoices, oldest 45 days late".
    private func lateness(_ row: InvoiceReminders.Row) -> String {
        let days = "\(row.daysLate) day\(row.daysLate == 1 ? "" : "s") late"
        return row.invoices.count == 1 ? "1 overdue invoice, \(days)"
                                       : "\(row.invoices.count) overdue invoices, oldest \(days)"
    }

    private func remind(_ row: InvoiceReminders.Row, by channel: InvoiceReminders.Channel) {
        guard let client = row.client else { return }
        draft = InvoiceReminders.draft(channel, to: client, about: row.invoices,
                                       profiles: allProfiles, methods: allPaymentMethods)
        PlowRTips.reminderOpened()
    }
}

/// The way in to Send Reminders, on Documents' Overdue filter and Money
/// Owed: a row saying how many clients are overdue. For a Section shown only
/// when someone is.
struct SendRemindersLink: View {
    let clientCount: Int

    var body: some View {
        NavigationLink { SendRemindersView() } label: {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Send Reminders").fontWeight(.semibold)
                    Text(clientCount == 1 ? "1 client is overdue" : "\(clientCount) clients are overdue")
                        .font(.caption)
                        .foregroundStyle(PlowRColor.inkSecondary)
                }
            } icon: {
                Image(systemName: PlowRSymbol.reminder.name).foregroundStyle(PlowRColor.brand)
            }
        }
    }
}

/// When a client was last reminded, on an invoice's page. Theirs, about any
/// invoice, not this invoice's, and it says so. Nothing when never. A view
/// of its own so its lookup is made only for an invoice still in the store.
struct LastRemindedLine: View {
    private let clientID: String
    @Query private var texts: [SentText]

    init(clientID: String) {
        self.clientID = clientID
        _texts = Query(filter: #Predicate<SentText> { $0.clientID == clientID })
    }

    var body: some View {
        if let date = InvoiceReminders.lastReminded(texts)[clientID] {
            Label("Client last reminded \(InvoiceReminders.day(date)) (any invoice)",
                  systemImage: PlowRSymbol.reminder.name)
                .font(.footnote)
                .foregroundStyle(PlowRColor.inkSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
