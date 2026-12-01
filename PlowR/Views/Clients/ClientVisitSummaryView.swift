import SwiftUI
import SwiftData

struct ClientVisitSummaryView: View {
    let client: Client
    @Environment(\.dismiss) private var dismiss
    @Query private var allProposals: [Proposal]

    // MARK: - Computed Properties

    private var clientInvoices: [Proposal] {
        ClientMoney.invoices(of: client.id.uuidString, operatorID: client.operatorID, in: allProposals)
    }

    private var outstanding: Double {
        Payments.owed(clientInvoices)
    }

    private var paid: Double {
        Payments.received(clientInvoices)
    }

    private var goalDiff: Double? {
        guard client.goalMinutes > 0, client.averageServiceMinutes > 0 else { return nil }
        return client.averageServiceMinutes - Double(client.goalMinutes)
    }

    // MARK: - Body

    var body: some View {
        NavigationStack {
            List {
                visitSection
                if !clientInvoices.isEmpty {
                    invoiceSection
                }
            }
            .plowRGrouped()
            .navigationTitle(client.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    // MARK: - Sections

    private var visitSection: some View {
        Section(title: "Service History") {
            LabeledContent("Total Visits", value: "\(client.totalVisits) visit\(client.totalVisits == 1 ? "" : "s")")
            if let last = client.lastServiceDate {
                LabeledContent("Last Service") {
                    Text(last, format: .dateTime.month(.abbreviated).day().year())
                }
            }
            if client.averageServiceMinutes > 0 {
                LabeledContent(ServiceLog.averageTimeLabel) {
                    Text(String(format: "~%.0f min", client.averageServiceMinutes))
                }
            }
            if client.goalMinutes > 0 {
                LabeledContent("Goal Time") {
                    Text("\(client.goalMinutes) min")
                }
            }
            if let diff = goalDiff {
                LabeledContent("vs. Goal") {
                    let label = abs(diff) < 1
                        ? "On target"
                        : (diff > 0 ? "\(Int(diff))m over" : "\(Int(-diff))m under")
                    Text(label)
                        .foregroundStyle(abs(diff) < 2 ? PlowRColor.Status.done.text : (diff > 0 ? PlowRColor.Status.owed.text : PlowRColor.Status.done.text))
                }
            }
        }
        .listRowBackground(PlowRColor.surface)
    }

    private var invoiceSection: some View {
        Section(title: "Invoices") {
            if outstanding > 0 {
                LabeledContent("Outstanding") {
                    Text(Money.text(outstanding))
                        .foregroundStyle(PlowRColor.Status.owed.text)        // outstanding, as everywhere
                        .fontWeight(.semibold)
                }
            }
            if paid > 0 {
                LabeledContent("Total Paid") {
                    Text(Money.text(paid))
                        .foregroundStyle(PlowRColor.Status.done.text)
                }
            }
            LabeledContent("Invoice Count", value: "\(clientInvoices.count)")
        }
        .listRowBackground(PlowRColor.surface)
    }
}
