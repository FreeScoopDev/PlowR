import SwiftData
import SwiftUI

/// Clear Sample Data, wherever it's offered (Home's sample card, Settings →
/// Help): asks once, then `SampleData.clear`. Shows nothing while the
/// business has no client tagged Sample. Never gated by the plan: it only
/// deletes.
struct ClearSampleDataButton: View {
    @Environment(AuthManager.self) private var authManager
    @Environment(\.modelContext) private var modelContext
    @Query private var clients: [Client]
    /// Home's card draws it as its main button; Settings as a plain row.
    var prominent = false
    @State private var confirming = false
    @State private var failed = false

    private var hasSampleData: Bool {
        clients.contains { $0.operatorID == authManager.userID && SampleData.isSample($0) }
    }

    var body: some View {
        if hasSampleData {
            Group {
                if prominent {
                    Button("Clear Sample Data") { confirming = true }
                        .buttonStyle(.plowRSecondary)
                } else {
                    Button(role: .destructive) { confirming = true } label: {
                        Label("Clear Sample Data", systemImage: "trash")
                    }
                }
            }
            .confirmationDialog("Clear Sample Data?", isPresented: $confirming, titleVisibility: .visible) {
                Button("Clear Sample Data", role: .destructive) {
                    failed = !SampleData.clear(operatorID: authManager.userID, in: modelContext)
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(SampleData.clearMessage)
            }
            .alert("Couldn't Clear Sample Data", isPresented: $failed) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("Nothing was removed. Try again in a moment.")
            }
        }
    }
}

/// Home's note while any sample client exists: what you see is made up, and
/// how to remove it.
struct SampleDataCard: View {
    @Environment(AuthManager.self) private var authManager
    @Query private var clients: [Client]

    var body: some View {
        if clients.contains(where: { $0.operatorID == authManager.userID && SampleData.isSample($0) }) {
            PlowRCard {
                VStack(alignment: .leading, spacing: PlowRLayout.space3) {
                    IconRow {
                        IconBadge(systemImage: "sparkles", status: .scheduled, size: 36)
                    } content: {
                        VStack(alignment: .leading, spacing: PlowRLayout.space1) {
                            Text("You're looking at sample data")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(PlowRColor.ink)
                            Text("Clients tagged Sample, their route, visits, quotes, invoices and jobs are made up. Look around, then clear them when you're ready to add your own.")
                                .font(.caption)
                                .foregroundStyle(PlowRColor.inkSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    ClearSampleDataButton(prominent: true)
                }
                .padding(PlowRLayout.space4)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}
