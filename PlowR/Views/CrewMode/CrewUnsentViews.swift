import SwiftUI
import UIKit

/// A moment with no alert between one and the next: iOS shows none that asks
/// to be shown while another closes.
@MainActor
@Observable
final class AlertGap {
    private(set) var isOn = false

    func begin() {
        guard !isOn else { return }
        isOn = true
        Task {
            try? await Task.sleep(for: .milliseconds(600))
            isOn = false
        }
    }
}

/// Asks about jobs that can't be sent from here, from the app's root: after
/// what ended the crew is said, and at each launch until they are settled.
struct CrewUnsentQuestion: ViewModifier {
    let sync: CrewHelperSync
    let gap: AlertGap
    /// Something else is being said, or covers the app.
    let isBusy: Bool
    @State private var deleting: CrewUnsentWork?
    @State private var summary: CrewWorkSummary?

    private var asked: CrewUnsentWork? { isBusy || gap.isOn || deleting != nil || summary != nil ? nil : sync.unsentToAsk }

    func body(content: Content) -> some View {
        content
            .alert(asked.map { CrewUnsentCopy.title($0) } ?? "", isPresented: Binding(get: { asked != nil }, set: { _ in }),
                   presenting: asked) { work in
                Button(CrewUnsentCopy.share) { summary = sync.summary(of: work) }
                Button(CrewUnsentCopy.deleteThem, role: .destructive) { deleting = work }
                Button(CrewUnsentCopy.later, role: .cancel) {
                    sync.putOff(work)
                    gap.begin()
                }
            } message: { work in
                Text(CrewUnsentCopy.text(work))
            }
            .alert(deleting.map { CrewUnsentCopy.deleteTitle($0.jobs) } ?? "",
                   isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { work in
                Button(CrewUnsentCopy.delete, role: .destructive) { sync.delete(work) }
                // Asked about again: nothing was decided.
                Button("Cancel", role: .cancel) {}
            } message: { work in
                Text(CrewUnsentCopy.deleteText(work.jobs))
            }
            .onChange(of: deleting) { if deleting == nil { gap.begin() } }
            .onChange(of: summary) { if summary == nil { gap.begin() } }
            // Shared or not, the jobs stay until they are deleted.
            .sheet(item: $summary) { CrewSummarySheet(summary: $0) }
    }
}

/// The row that opens the question again, wherever the helper lands.
struct CrewUnsentRows: View {
    let sync: CrewHelperSync

    var body: some View {
        ForEach(sync.unsent) { work in
            Button { sync.askAgain(work) } label: {
                Label(CrewUnsentCopy.title(work), systemImage: PlowRSymbol.warning.name)
            }
        }
    }
}

/// The system's share sheet, with the text and the pictures.
private struct CrewSummarySheet: UIViewControllerRepresentable {
    let summary: CrewWorkSummary

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [summary.text] + summary.pictures, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
