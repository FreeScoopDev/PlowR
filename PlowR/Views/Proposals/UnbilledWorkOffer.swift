import SwiftUI
import SwiftData
import CoreData
import Combine

/// Work done and not billed yet, offered where it's easy to forget: Home's
/// Needs You row and the route recap. Both show Bill Unbilled Work's own
/// figure (WorkBilling.summary: All Unbilled, every client ticked) and open
/// that screen, whose confirmation makes the invoices. Nothing is billed
/// from here.

/// When the unbilled figure is worked out again. Pure, so it's tested.
struct UnbilledWorkRefresh: Equatable {
    /// Home follows every save (coalesced) and the app coming back to the
    /// front; the route recap works it out when it appears and after Bill
    /// Unbilled Work closes, never on a save (End Route saves a lot).
    var followsSaves: Bool
    /// The screen is on show: a hidden Home doesn't fetch every job.
    var visible = false
    /// Bill Unbilled Work is open: the figure under it stays as it was, so
    /// the offer it opened from doesn't vanish while it bills.
    var sheetOpen = false
    /// Counts the changes that call for working it out again.
    var version = 0

    /// Worth fetching now. Closing the sheet changes this state, so the
    /// figure is worked out again at once, not half a second later.
    var mayRecompute: Bool { visible && !sheetOpen }

    /// The store saved or iCloud brought changes (a burst counts once).
    mutating func storeChanged() { if followsSaves { version &+= 1 } }

    /// The app came back to the front.
    mutating func becameActive() { if followsSaves { version &+= 1 } }
}

/// Opens Bill Unbilled Work from the screen's presenter
/// (`.unbilledWorkSummary`); does nothing where there is none. Equal to any
/// other: its binding is the presenter's state, so nothing below it needs
/// redrawing when the presenter does.
struct OpenBillUnbilledWork: Equatable {
    var isPresented: Binding<Bool>?

    func callAsFunction() { isPresented?.wrappedValue = true }

    static func == (lhs: Self, rhs: Self) -> Bool { true }
}

extension EnvironmentValues {
    @Entry var openBillUnbilledWork = OpenBillUnbilledWork()
}

/// Keeps `summary` up to date with all of this business's unbilled work and
/// presents Bill Unbilled Work for the offers inside it. The sheet hangs off
/// the screen, not the offer: billing everything takes the offer away, and
/// the sheet must stay to show "Draft Invoices Created". Worked out in a
/// task, never in a body (it fetches every job, still on the main actor);
/// see UnbilledWorkRefresh for when. nil until known, so nothing shows
/// before then; always nil for a client.
private struct UnbilledWorkSummaryLoader: ViewModifier {
    @Binding var summary: WorkBilling.Summary?
    @State var refresh: UnbilledWorkRefresh

    @Environment(\.modelContext) private var modelContext
    @Environment(AuthManager.self) private var authManager
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(UserRole.key) private var userRole = ""

    private struct Key: Equatable {
        var refresh: UnbilledWorkRefresh
        var userID: String
        var role: String
    }

    func body(content: Content) -> some View {
        content
            .environment(\.openBillUnbilledWork, OpenBillUnbilledWork(isPresented: $refresh.sheetOpen))
            .sheet(isPresented: $refresh.sheetOpen) { BillWorkView() }
            .onAppear { refresh.visible = true }
            .onDisappear { refresh.visible = false }
            .task(id: Key(refresh: refresh, userID: authManager.userID, role: userRole)) {
                guard userRole == UserRole.business, !authManager.userID.isEmpty else {
                    summary = nil
                    return
                }
                guard refresh.mayRecompute else { return }
                // After the screen's first paint, not before it.
                await Task.yield()
                guard !Task.isCancelled else { return }
                summary = WorkBilling.summary(operatorID: authManager.userID, in: modelContext)
            }
            // Delivered on the main queue, as the route screen's: a poster
            // off the main thread never waits for this screen.
            .onReceive(NotificationCenter.default.publisher(for: ModelContext.didSave)
                .merge(with: NotificationCenter.default.publisher(for: .NSPersistentStoreRemoteChange))
                .debounce(for: .milliseconds(500), scheduler: DispatchQueue.main)) { _ in refresh.storeChanged() }
            .onChange(of: scenePhase) { _, phase in if phase == .active { refresh.becameActive() } }
    }
}

extension View {
    /// Keeps `summary` up to date with all unbilled work and presents Bill
    /// Unbilled Work for the offers inside (UnbilledWorkSummaryLoader).
    /// `followingSaves: false` works it out only when the screen appears
    /// and after the sheet closes.
    func unbilledWorkSummary(_ summary: Binding<WorkBilling.Summary?>, followingSaves: Bool = true) -> some View {
        modifier(UnbilledWorkSummaryLoader(summary: summary, refresh: UnbilledWorkRefresh(followsSaves: followingSaves)))
    }
}

/// Home's Needs You row for unbilled work: `label` is the row as the
/// Dashboard draws its others; a tap opens Bill Unbilled Work from Home's
/// presenter (`.unbilledWorkSummary`), so the sheet outlives the row.
/// Not gated: Bill Unbilled Work shows read only's notice itself.
struct UnbilledWorkRow<Label: View>: View {
    @ViewBuilder var label: Label
    @Environment(\.openBillUnbilledWork) private var openBillWork

    var body: some View {
        Button { openBillWork() } label: { label }
            .buttonStyle(.plain)
            .accessibilityHint("Opens Bill Unbilled Work")
    }
}

/// The route recap's offer, above End Route: "Bill Unbilled Work · $1,240.00
/// · 6 clients", all unbilled work (not only this route's), the same figure
/// as Home's. A secondary button: End Route stays the one main action. The
/// recap keeps `summary` with `.unbilledWorkSummary`, on its list (a view
/// with no rows yet never appears, so it can't load its own), which also
/// presents Bill Unbilled Work: the sheet outlives this section.
struct UnbilledWorkRecapSection: View {
    let summary: WorkBilling.Summary?
    @Environment(\.openBillUnbilledWork) private var openBillWork

    var body: some View {
        if let summary, summary.hasWork {
            Section {
                Button { openBillWork() } label: {
                    Label(summary.recapButtonTitle, systemImage: PlowRSymbol.billWork.name)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.plowRSecondary)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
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
