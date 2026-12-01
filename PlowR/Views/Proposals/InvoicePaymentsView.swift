import SwiftData
import SwiftUI

/// An invoice's payments: what's been paid and what's still owed, each
/// payment received (swipe to take one back), client credit used on it
/// (Apply Credit, Remove), and recording a new one: all that's owed, part
/// of it, or more, with the extra asked as a tip or the client's credit.
/// Never gated: recording payments and using credit is getting paid.
struct InvoicePaymentsView: View {
    @Bindable var invoice: Proposal

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Environment(UndoCenter.self) private var undoCenter
    @Query private var allPaymentMethods: [PaymentMethod]

    @State private var amount = ""
    @State private var method = ""
    @State private var receivedAt = Date()
    @State private var note = ""
    /// What the money above the balance is: asked each time, nothing preselected.
    @State private var extraAs: Payments.Overpayment?
    @State private var creditAmount = ""
    /// Why a payment can't be taken back (its kept credit was used).
    @State private var refusal: String?

    private var methods: [String] {
        Payments.methods(allPaymentMethods.filter { $0.operatorID == invoice.operatorID })
    }

    private var typedValue: Double { InvoiceLines.roundedToCent(InvoiceLines.price(typed: amount, default: 0)) }

    /// What's typed above the balance; 0 when it isn't more.
    private var extra: Double {
        let over = InvoiceLines.roundedToCent(typedValue - invoice.balanceDue)
        return over > Payments.tolerance ? over : 0
    }

    /// The amount typed, when it's one that can be recorded: above the
    /// balance only once the extra is said to be a tip or credit.
    private var typedAmount: Double? {
        guard typedValue > 0 else { return nil }
        if extra > 0 {
            guard let extraAs else { return nil }
            if extraAs == .credit, !canKeepCredit { return nil }
        }
        return typedValue
    }

    private var canKeepCredit: Bool { Payments.canKeepAsCredit(on: invoice, in: modelContext) }

    private var clientCredit: Double { ClientCredits.available(clientID: invoice.clientID, in: modelContext) }

    private var mostToApply: Double { ClientCredits.mostToApply(to: invoice, in: modelContext) }

    private var typedCredit: Double? {
        let value = InvoiceLines.roundedToCent(InvoiceLines.price(typed: creditAmount, default: 0))
        return value > 0 && value <= mostToApply + Payments.tolerance ? value : nil
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Invoice Total") { money(invoice.total) }
                    if invoice.creditApplied > 0 {
                        LabeledContent("Client Credit") { Text(Money.deducted(invoice.creditApplied)) }
                    }
                    LabeledContent("Paid") { money(invoice.amountPaid) }
                    LabeledContent("Balance Due") {
                        money(invoice.balanceDue)
                            .fontWeight(.semibold)
                            .foregroundStyle(invoice.balanceDue > 0 ? PlowRColor.Status.owed.text : PlowRColor.Status.done.text)
                    }
                    if invoice.overpaid > 0 {
                        LabeledContent("Overpaid") { money(invoice.overpaid).foregroundStyle(PlowRColor.Status.owed.text) }
                    }
                } footer: {
                    if invoice.overpaid > 0 {
                        SectionNote("Its payments come to more than its total: one may have been recorded twice.")
                    }
                }
                .listRowBackground(PlowRColor.surface)
                // Nothing left to pay but not marked paid (edited down, say).
                if invoice.balanceDue <= 0, invoice.invoicePaidAt == nil, invoice.voidedAt == nil {
                    Section {
                        // Not asked: a full-width button on the invoice's own Payments
                        // screen, with nothing owed to record.
                        Button("Mark Paid") {
                            undoCenter.markPaid(invoice)
                            Haptics.success()
                        }
                    } footer: {
                        SectionNote("Nothing is left to pay on this invoice.")
                    }
                    .listRowBackground(PlowRColor.surface)
                }
                paymentsSection
                creditSection
                if invoice.balanceDue > 0 { recordSection }
            }
            .plowRGrouped()
            // A sheet: its Mark Paid's Undo shows here, not under it.
            .undoToast()
            .navigationTitle("Payments")
            .navigationBarTitleDisplayMode(.inline)
            .scrollDismissesKeyboard(.interactively)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .onAppear(perform: resetForm)
            .alert("Can't Remove This Payment", isPresented: Binding(get: { refusal != nil },
                                                                     set: { if !$0 { refusal = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(refusal ?? "")
            }
        }
    }

    @ViewBuilder
    private var paymentsSection: some View {
        let payments = invoice.sortedPayments
        if !payments.isEmpty {
            Section {
                ForEach(payments) { payment in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(payment.receivedAt, format: .dateTime.month(.abbreviated).day().year())
                            let detail = [payment.method, payment.note].filter { !$0.isEmpty }.joined(separator: " · ")
                            if let extra = Self.extraText(payment) {
                                Text(extra).font(.caption).foregroundStyle(PlowRColor.inkSecondary)
                            }
                            if !detail.isEmpty {
                                Text(detail).font(.caption).foregroundStyle(PlowRColor.inkSecondary)
                            }
                        }
                        Spacer()
                        money(payment.amount)
                    }
                }
                .onDelete { offsets in
                    for payment in offsets.map({ payments[$0] }) {
                        if let why = ClientCredits.whyNotDelete(payment, in: modelContext) {
                            refusal = why
                        } else {
                            Payments.delete(payment, in: modelContext)
                        }
                    }
                    resetForm()
                }
            } header: {
                Text("Received")
                    .foregroundStyle(PlowRColor.inkSecondary)
            } footer: {
                SectionNote("Swipe left to remove a payment recorded by mistake. What it paid is owed again.")
            }
            .listRowBackground(PlowRColor.surface)
        } else if let paidAt = invoice.invoicePaidAt {
            Section(title: "Received") {
                LabeledContent("Marked paid", value: paidAt.formatted(.dateTime.month(.abbreviated).day().year()))
            }
            .listRowBackground(PlowRColor.surface)
        }
    }

    /// "$100.00 · + $20.00 tip": what came above the balance, on its payment.
    static func extraText(_ payment: Payment) -> String? {
        if payment.tipAmount > 0 { return "\(Money.text(payment.amount)) · + \(Money.text(payment.tipAmount)) tip" }
        if payment.keptAsCredit > 0 {
            return "\(Money.text(payment.amount)) · + \(Money.text(payment.keptAsCredit)) kept as credit"
        }
        return nil
    }

    /// Client credit used on it (each with Remove), and Apply Credit while
    /// the client has some and the invoice owes.
    @ViewBuilder
    private var creditSection: some View {
        let used = invoice.creditApplied
        let most = mostToApply
        let available = clientCredit
        if used > 0 || most > 0 || (available < 0 && invoice.voidedAt == nil) {
            Section {
                if used > 0 {
                    HStack {
                        Text("Client credit")
                        Spacer()
                        Text(Money.deducted(used))
                        Button("Remove") {
                            undoCenter.removeCredit(from: invoice)
                            resetForm()
                        }
                        .buttonStyle(.plowRRowAction())
                    }
                }
                if most > 0 {
                    LabeledContent("Amount") {
                        TextField("0.00", text: $creditAmount)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                    }
                    Button("Apply Credit") {
                        guard let value = typedCredit else { return }
                        if undoCenter.applyCredit(value, to: invoice) { Haptics.success() }
                        resetForm()
                    }
                    .disabled(typedCredit == nil)
                }
            } header: {
                SectionTitle("Client Credit")
            } footer: {
                if let overUsed = ClientCredits.overUsedText(available) {
                    SectionNote(verbatim: "\(invoice.clientName.isEmpty ? "The client" : invoice.clientName)'s credit: \(overUsed). It was used on two devices before they synced; remove it from one invoice.")
                } else if most > 0 {
                    SectionNote(verbatim: "\(invoice.clientName.isEmpty ? "The client has" : "\(invoice.clientName) has") \(Money.text(available)) credit. Up to \(Money.text(most)) can come off this invoice, after tax, like a payment. It isn't money received.")
                } else {
                    SectionNote("Remove gives the credit back to the client, and what it paid is owed again.")
                }
            }
            .listRowBackground(PlowRColor.surface)
        }
    }

    private var recordSection: some View {
        Section {
            LabeledContent("Amount") {
                TextField("0.00", text: $amount)
                    .keyboardType(.decimalPad)
                    .multilineTextAlignment(.trailing)
            }
            if extra > 0 {
                // Asked each time, nothing preselected (Joe): Record waits for it.
                Picker("The extra \(Money.text(extra)) is", selection: $extraAs) {
                    Text("Choose").tag(Payments.Overpayment?.none)
                    Text("Tip").tag(Payments.Overpayment?.some(.tip))
                    if canKeepCredit {
                        Text("Credit for \(invoice.clientName.isEmpty ? "the client" : invoice.clientName)")
                            .tag(Payments.Overpayment?.some(.credit))
                    }
                }
            }
            Picker("Paid By", selection: $method) {
                Text("Not Recorded").tag("")
                ForEach(methods, id: \.self) { Text($0).tag($0) }
            }
            DatePicker("Received", selection: $receivedAt, in: ...Date.now, displayedComponents: .date)
            TextField("Note (check number, reference…)", text: $note)
            Button("Record Payment") { record() }
                .disabled(typedAmount == nil)
        } header: {
            Text("Record a Payment")
                .foregroundStyle(PlowRColor.inkSecondary)
        } footer: {
            SectionNote(verbatim: recordFooter)
        }
        .listRowBackground(PlowRColor.surface)
    }

    private var recordFooter: String {
        let owed = Money.text(invoice.balanceDue)
        if extra > 0 {
            let credit = canKeepCredit ? " or kept as the client's credit, for a later invoice" : ""
            return "\(owed) pays the invoice. Say whether the extra \(Money.text(extra)) is a tip\(credit)."
        }
        return "All that's owed (\(owed)), or part of it. Paid in full, the invoice is marked paid."
    }

    private func money(_ value: Double) -> Text {
        Text(Money.text(value))
    }

    private func record() {
        guard let value = typedAmount else { return }
        Payments.record(value, method: method, note: note, receivedAt: receivedAt, extra: extra > 0 ? extraAs : nil,
                        on: invoice, in: modelContext)
        Haptics.success()
        if invoice.balanceDue <= 0 { dismiss() } else { resetForm() }
    }

    /// Ready for the next payment: what's still owed, by the client's usual method.
    private func resetForm() {
        amount = invoice.balanceDue > 0 ? StopRecording.money(invoice.balanceDue) : ""
        method = Payments.preferredMethod(for: invoice, in: modelContext)
        receivedAt = Date()
        note = ""
        extraAs = nil
        let most = ClientCredits.mostToApply(to: invoice, in: modelContext)
        creditAmount = most > 0 ? StopRecording.money(most) : ""
    }
}
