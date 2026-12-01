import SwiftUI

/// Every time a document went to its client, newest first: how (emailed,
/// texted, shared), when, and to whom. Opened from the line above the
/// document page's buttons ("Emailed Nov 30").
struct DocumentSendsView: View {
    let document: Proposal
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                let sends = DocumentSends.history(of: document)
                Section {
                    ForEach(sends) { send in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(DocumentSends.title(of: send))
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(PlowRColor.ink)
                            Text(send.sentAt.formatted(date: .abbreviated, time: .shortened))
                                .font(.footnote)
                                .foregroundStyle(PlowRColor.inkSecondary)
                            if !send.recipient.isEmpty {
                                Text(send.recipient)
                                    .font(.footnote)
                                    .foregroundStyle(PlowRColor.inkSecondary)
                            }
                        }
                        .accessibilityElement(children: .combine)
                    }
                } footer: {
                    SectionNote("Kept when Mail or Messages says it was sent, or when it's shared with Mark Sent on. The address is the one it was addressed to.")
                }
                .listRowBackground(PlowRColor.surface)
            }
            .plowRGrouped()
            .navigationTitle(document.isInvoice ? "Sent \(document.invoiceNumber)" : "Sent Proposal")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
