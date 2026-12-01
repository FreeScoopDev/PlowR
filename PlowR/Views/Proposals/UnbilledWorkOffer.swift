import SwiftUI
import SwiftData
import CoreData
import Combine

/// Work done and not billed yet, offered where it's easy to forget: Home's
/// Needs You row and the route recap. Both show Bill Unbilled Work's own
/// figure (WorkBilling.summary: All Unbilled, every client ticked) and open
/// that screen, whose confirmation makes the invoices. Nothing is billed
/// from here.

/// Keeps `summary` up to date with all of this business's unbilled work.
/// Worked out in a task, never in a body (it fetches every job): when the
/// screen appears, after the store saves or iCloud brings changes (a burst
/// of them counts once), and when the app comes back to the front. nil
/// until known, so nothing shows before then; always nil for a client.
private struct UnbilledWorkSummaryLoader: ViewModifier {
    @Binding var summary: WorkBilling.Summary?

    @Environment(\.modelContext) private var modelContext
    @Environment(AuthManager.self) private var authManager
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(UserRole.key) private var userRole = ""
    /// Counts the changes that call for working it out again.
    @State private var version = 0

    private struct Key: Equatable {
        var version: Int
        var userID: String
        var role: String
    }

    func body(content: Content) -> some View {
        content
            .task(id: Key(version: version, userID: authManager.userID, role: userRole)) {
                guard userRole == UserRole.business, !authManager.userID.isEmpty else {
                    summary = nil
                    return
                }
                // After the screen's first paint, not before it.
                await Task.yield()
                guard !Task.isCancelled else { return }
                summary = WorkBilling.summary(operatorID: authManager.userID, in: modelContext)
            }
            // Delivered on the main queue, as the route screen's: a poster
            // off the main thread never waits for this screen.
            .onReceive(NotificationCenter.default.publisher(for: ModelContext.didSave)
                .merge(with: NotificationCenter.default.publisher(for: .NSPersistentStoreRemoteChange))
                .debounce(for: .milliseconds(500), scheduler: DispatchQueue.main)) { _ in version &+= 1 }
            .onChange(of: scenePhase) { _, phase in if phase == .active { version &+= 1 } }
    }
}

extension View {
    /// Keeps `summary` up to date with all unbilled work (UnbilledWorkSummaryLoader).
    func unbilledWorkSummary(_ summary: Binding<WorkBilling.Summary?>) -> some View {
        modifier(UnbilledWorkSummaryLoader(summary: summary))
    }
}

/// Home's Needs You row for unbilled work: `label` is the row as the
/// Dashboard draws its others; a tap opens Bill Unbilled Work as a sheet.
/// Not gated: Bill Unbilled Work shows read only's notice itself.
struct UnbilledWorkRow<Label: View>: View {
    @ViewBuilder var label: Label
    @State private var showingBillWork = false

    var body: some View {
        Button { showingBillWork = true } label: { label }
            .buttonStyle(.plain)
            .accessibilityHint("Opens Bill Unbilled Work")
            .sheet(isPresented: $showingBillWork) { BillWorkView() }
    }
}

/// The route recap's offer, above End Route: "Bill Unbilled Work · $1,240.00
/// · 6 clients", all unbilled work (not only this route's), the same figure
/// as Home's. A secondary button: End Route stays the one main action. The
/// recap keeps `summary` with `.unbilledWorkSummary`, on its list (a view
/// with no rows yet never appears, so it can't load its own), so it
/// refreshes when Record Expected Services saves the jobs it records.
struct UnbilledWorkRecapSection: View {
    let summary: WorkBilling.Summary?
    @State private var showingBillWork = false

    var body: some View {
        if let summary, summary.hasWork {
            Section {
                Button { showingBillWork = true } label: {
                    Label(summary.recapButtonTitle, systemImage: PlowRSymbol.billWork.name)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.plowRSecondary)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
                .sheet(isPresented: $showingBillWork) { BillWorkView() }
            } header: {
                SectionTitle("Not Billed Yet")
            } footer: {
                SectionNote(verbatim: Self.note(summary))
            }
            .listRowBackground(PlowRColor.surface)
        }
    }

    /// What the button's figure covers.
    static func note(_ summary: WorkBilling.Summary) -> String {
        var note = "All work not billed yet, not only this route's" + (summary.beforeTax ? ", before tax." : ".")
        if summary.jobsNeedingServices > 0 {
            note += summary.jobsNeedingServices == 1
                ? " 1 job needs services: nothing to bill until they're recorded."
                : " \(summary.jobsNeedingServices) jobs need services: nothing to bill until they're recorded."
        }
        return note
    }
}
