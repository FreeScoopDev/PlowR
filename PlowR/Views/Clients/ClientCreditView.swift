import SwiftData
import SwiftUI

/// A client's credit (ClientCredits): what's available, every entry given,
/// kept from a payment or used, newest first, and Give Credit. Viewing is
/// never gated; giving is a new record (`ProGate.edit`). A given entry is
/// removed with a swipe while that leaves the client's credit at zero or
/// more; otherwise it says which invoice used it.
struct ClientCreditView: View {
    let client: Client

    @Environment(\.modelContext) private var modelContext
    @Environment(\.access) private var access
    @Environment(UndoCenter.self) private var undoCenter
    @State private var gate: ProGate?
    @State private var giving = false
    @State private var refusal: String?
    /// Credit rows and payments, so the list follows changes (and iCloud).
    @Query private var credits: [ClientCredit]
    @Query private var payments: [Payment]

    init(client: Client) {
        self.client = client
        let id = client.id.uuidString
        _credits = Query(filter: #Predicate<ClientCredit> { $0.clientID == id })
        _payments = Query(filter: #Predicate<Payment> { $0.clientID == id && $0.keptAsCredit > 0 })
    }

    private var entries: [ClientCredits.Entry] {
        ClientCredits.entries(rows: credits.filter { !undoCenter.isPendingDeletion($0) }, kept: payments)
    }

    private var available: Double { ClientCredits.available(rows: credits, kept: payments) }

    var body: some View {
        List {
            Section {
                LabeledContent("Available") {
                    Text(Money.text(available))
                        .fontWeight(.semibold)
                        .foregroundStyle(available < -Payments.tolerance ? PlowRColor.Status.overdue.text : PlowRColor.ink)
                }
                Button {
                    $gate.unless(ProGate.edit(access)) { giving = true }
                } label: {
                    Label("Give Credit", systemImage: "plus.circle")
                }
            } footer: {
                if let overUsed = ClientCredits.overUsedText(available) {
                    SectionNote(verbatim: "\(overUsed). It was used on two devices before they synced; remove it from one invoice on its Payments screen.")
                } else {
                    SectionNote("Credit comes off a later invoice, after tax, like a payment: apply it from the invoice. It isn't money received.")
                }
            }
            .listRowBackground(PlowRColor.surface)

            if !entries.isEmpty {
                Section {
                    ForEach(entries) { entry in
                        row(entry)
                            .deleteDisabled(entry.credit == nil)
                    }
                    .onDelete { offsets in
                        for entry in offsets.map({ entries[$0] }) {
                            guard let row = entry.credit else { continue }
                            if let why = ClientCredits.whyNotRemove(row, in: modelContext) {
                                refusal = why
                            } else if ClientCredits.removeGiven(row, in: modelContext) {
                                try? modelContext.save()
                            }
                        }
                    }
                } header: {
                    SectionTitle("History")
                } footer: {
                    SectionNote("Swipe left to remove credit given by mistake.")
                }
                .listRowBackground(PlowRColor.surface)
            }
        }
        .plowRGrouped()
        .navigationTitle("Client Credit")
        .navigationBarTitleDisplayMode(.inline)
        .proGateSheet($gate)
        .sheet(isPresented: $giving) {
            GiveCreditView(client: client)
        }
        .alert("Can't Remove This Credit", isPresented: Binding(get: { refusal != nil },
                                                                set: { if !$0 { refusal = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(refusal ?? "")
        }
    }

    private func row(_ entry: ClientCredits.Entry) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.title)
                let detail = [entry.date.formatted(.dateTime.month(.abbreviated).day().year()),
                              entry.invoiceNumber, entry.note].filter { !$0.isEmpty }.joined(separator: " · ")
                Text(detail).font(.caption).foregroundStyle(PlowRColor.inkSecondary)
            }
            Spacer()
            Text(entry.amount < 0 ? Money.deducted(entry.amount) : Money.text(entry.amount))
                .monospacedDigit()
        }
    }
}

/// Give Credit: an amount, why (refund owed, goodwill, referral reward,
/// other), the day and a note. A new record, so it needs Pro when read only.
struct GiveCreditView: View {
    let client: Client

    @Environment(\.dismiss) private var dismiss
    @Environment(UndoCenter.self) private var undoCenter
    @State private var amount = ""
    @State private var kind: ClientCredit.Kind = .goodwill
    @State private var date = Date()
    @State private var note = ""

    private var typedAmount: Double? {
        let value = InvoiceLines.roundedToCent(InvoiceLines.price(typed: amount, default: 0))
        return value > 0 ? value : nil
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Amount") {
                        TextField("0.00", text: $amount)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                    }
                    Picker("Reason", selection: $kind) {
                        ForEach(ClientCredit.Kind.given) { Text($0.title).tag($0) }
                    }
                    DatePicker("Date", selection: $date, in: ...Date.now, displayedComponents: .date)
                    TextField("Note", text: $note)
                } footer: {
                    SectionNote(verbatim: "\(client.name.isEmpty ? "The client" : client.name) can use it on a later invoice. Giving credit isn't money paid out.")
                }
                .listRowBackground(PlowRColor.surface)
            }
            .plowRGrouped()
            .navigationTitle("Give Credit")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Give") {
                        guard let value = typedAmount else { return }
                        undoCenter.giveCredit(value, kind: kind, note: note, date: date, to: client)
                        Haptics.success()
                        dismiss()
                    }
                    .disabled(typedAmount == nil)
                }
            }
        }
        .editsNeedPro()
    }
}
