import SwiftData
import SwiftUI
import UIKit

/// Where a visit link (or a notification's or link's "no longer exists")
/// opens: a window of its own above the app, as `LeadRequestWindow` does. A
/// sheet presented from the app's own views can't show while another sheet
/// is open (a half-written proposal, Settings), and the link was lost
/// without a word. Closing it (Done, a swipe, OK) takes the window away;
/// a destination that came in meanwhile then opens (ContentView).
@MainActor
@Observable
final class DestinationWindow {
    static let shared = DestinationWindow()

    enum Shown {
        case visit(ScheduledVisit)
        case missing(IncomingDestinations.Missing)
    }

    @ObservationIgnored private var window: UIWindow?
    /// Observed: while it's up, the next destination waits.
    private(set) var isShowing = false

    /// Shows the visit or the message. Nothing if already showing.
    func show(_ shown: Shown, container: ModelContainer, authManager: AuthManager) {
        guard window == nil,
              let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
                .first(where: { $0.activationState == .foregroundActive })
                ?? UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first
        else { return }
        // Hosted outside MainTabView: what the visit sheet reads is given here.
        let host = UIHostingController(rootView: DestinationWindowRoot(shown: shown) { [weak self] in self?.close() }
            .providesAccess()
            .environment(authManager)
            .environment(ActiveRouteStore.shared)
            .environment(UndoCenter.shared)
            .environment(CalendarSync.shared)
            .modelContainer(container)
            .tint(PlowRColor.accent))
        host.view.backgroundColor = .clear
        let window = UIWindow(windowScene: scene)
        window.windowLevel = .normal + 1
        window.backgroundColor = .clear
        window.rootViewController = host
        window.makeKeyAndVisible()
        self.window = window
        isShowing = true
    }

    /// The window goes (once, however it was closed).
    private func close() {
        guard let window else { return }
        window.isHidden = true
        // The app's own window takes the keyboard and taps back.
        window.windowScene?.windows.first { $0 !== window && $0.windowLevel == .normal }?.makeKey()
        self.window = nil
        isShowing = false
    }
}

/// Clear, under the visit sheet or the alert it presents once on screen.
private struct DestinationWindowRoot: View {
    let shown: DestinationWindow.Shown
    let onClose: () -> Void
    @State private var visit: ScheduledVisit?
    @State private var missing: IncomingDestinations.Missing?

    var body: some View {
        Color.clear
            .task {
                switch shown {
                case .visit(let shownVisit): visit = shownVisit
                case .missing(let shownMissing): missing = shownMissing
                }
            }
            .sheet(item: $visit, onDismiss: onClose) { VisitSheet(visit: $0) }
            .alert(missing?.title ?? "", isPresented: Binding(get: { missing != nil },
                                                               set: { if !$0 { missing = nil } })) {
                Button("OK", action: onClose)
            } message: {
                Text(missing?.message ?? "")
            }
    }
}
