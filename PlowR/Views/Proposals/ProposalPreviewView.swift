import PDFKit
import SwiftData
import SwiftUI

struct ProposalPreviewView: View {
    let pdfData: Data
    let client: Client
    var isInvoice: Bool = false
    /// The document being previewed: its number and ID name the shared file
    /// (DocumentFile).
    var documentNumber: String = ""
    var documentID = UUID()
    /// The PDF was sent to the client from the share sheet (Mark Sent
    /// on), before the document was saved.
    var onShared: (_ channel: DocumentSendChannel) -> Void = { _ in }
    let onSave: () -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Environment(\.access) private var access
    @State private var showingShare = false
    /// The PDF couldn't be written: said, and nothing offered to share.
    @State private var shareFailure: ShareFile.Failure?
    @State private var gate: ProGate?

    @State private var shareURL: URL?

    private var docTitle: String { isInvoice ? "Invoice Preview" : "Quote Preview" }

    var body: some View {
        NavigationStack {
            PDFKitView(data: pdfData)
                .ignoresSafeArea(edges: .bottom)
                .navigationTitle(docTitle)
                .navigationBarTitleDisplayMode(.inline)
                .proGateSheet($gate)
                .shareFileAlert($shareFailure)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Back") { dismiss() }
                    }
                    ToolbarItem(placement: .primaryAction) {
                        HStack(spacing: 8) {
                            if shareURL != nil {
                                Button {
                                    // Read only, a new document isn't shared (making one is step 3c's).
                                    $gate.unless(ProGate.makeDocument(access)) { showingShare = true }
                                } label: {
                                    Image(systemName: "square.and.arrow.up")
                                }
                                .accessibilityLabel(isInvoice ? "Share Invoice" : "Share Quote")
                            }
                            Button {
                                onSave()
                                dismiss()
                            } label: {
                                Text("Save")
                                    .fontWeight(.semibold)
                            }
                            .plowRProminent()
                        }
                    }
                }
        }
        .onAppear { prepareShareURL() }
        // Sent to the client from the share sheet (Mark Sent on): they're
        // awaiting a response, and the builder saves it as shared.
        .sheet(isPresented: $showingShare) {
            if let url = shareURL {
                DocumentShareView(url: url, status: isInvoice ? .draft : .proposal, clientName: client.name) { toClient, activity in
                    if DocumentSent.sharedBeforeSave(clientID: client.id.uuidString, toClient: toClient,
                                                     in: modelContext) {
                        onShared(DocumentSends.channel(for: activity))
                    }
                }
                .presentationDetents([.medium, .large])
            }
        }
    }

    private func prepareShareURL() {
        let url = DocumentFile.url(name: DocumentFile.name(isInvoice: isInvoice, number: documentNumber,
                                                           clientName: client.name),
                                   documentID: documentID)
        switch ShareFile.write(pdfData, to: url) {
        case .success(let url): shareURL = url
        case .failure(let failure):
            shareURL = nil
            shareFailure = failure
        }
    }
}

struct PDFKitView: UIViewRepresentable {
    let data: Data

    /// Remembers the PDF last asked for.
    final class Coordinator {
        var data: Data
        init(data: Data) { self.data = data }
    }

    func makeCoordinator() -> Coordinator { Coordinator(data: data) }

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.document = PDFDocument(data: data)
        return view
    }

    /// Shows a new PDF only when it changed, and after this update rather
    /// than during it. Replacing the document takes the keyboard focus from
    /// the old one if it has it (text in it was selected), which makes
    /// SwiftUI update again: from inside an update that never ends, and the
    /// app froze (hold on the invoice's text, then Mark Sent).
    func updateUIView(_ view: PDFView, context: Context) {
        let coordinator = context.coordinator
        guard data != coordinator.data else { return }
        coordinator.data = data
        Task { @MainActor in
            // Not if another PDF has been asked for since.
            guard coordinator.data == data else { return }
            view.document = PDFDocument(data: data)
        }
    }
}
