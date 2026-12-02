import StoreKit
import SwiftUI

extension EnvironmentValues {
    /// What this business may do on its plan, worked out once at the root
    /// (`MainTabView`) from the subscription and its clients.
    @Entry var access = Access(plan: .free, clientCount: 0)
}

/// Settings → PlowR Pro: the plan in words, and the ways to subscribe,
/// manage it or restore it.
struct ProSettingsSection: View {
    @Environment(\.access) private var access
    /// Owned by Settings and presented from its Form: a modifier on a Form
    /// section goes to each of its rows, and See PlowR Pro then closed
    /// Settings instead of opening the paywall (simulator, 2026-10-10).
    @Binding var showingPaywall: Bool
    @Binding var showingManage: Bool
    @Binding var restoreFailed: Bool
    @State private var restoring = false

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 4) {
                Text(Self.title(for: access))
                    .font(.headline)
                Text(Self.message(for: access))
                    .font(.subheadline)
                    .foregroundStyle(PlowRColor.inkSecondary)
            }
            .padding(.vertical, 2)
            if access.tier != .pro {
                Button {
                    showingPaywall = true
                } label: {
                    Label(access.plan == .lapsed ? "Subscribe Again" : "See PlowR Pro", systemImage: "star.fill")
                }
            }
            // Always: a plan read before a purchase synced here can be wrong,
            // and the delete dialog points here.
            Button {
                showingManage = true
            } label: {
                Label("Manage Subscription", systemImage: "creditcard.and.123")
            }
            Button {
                Task { await restore() }
            } label: {
                Label(restoring ? "Restoring…" : "Restore Purchases", systemImage: "arrow.clockwise")
            }
            .disabled(restoring)
        } header: {
            Text("PlowR Pro")
                .foregroundStyle(PlowRColor.inkSecondary)
        }
        .listRowBackground(PlowRColor.surface)
    }

    /// What Settings presents for this section, on its Form.
    struct Presentations: ViewModifier {
        @Binding var showingPaywall: Bool
        @Binding var showingManage: Bool
        @Binding var restoreFailed: Bool

        func body(content: Content) -> some View {
            content
                .sheet(isPresented: $showingPaywall) { ProPaywallView() }
                .manageSubscriptionsSheet(isPresented: $showingManage)
                .alert("Couldn't Restore", isPresented: $restoreFailed) {
                    Button("OK", role: .cancel) {}
                } message: {
                    Text(ProSettingsSection.restoreFailedMessage)
                }
        }
    }

    private func restore() async {
        restoring = true
        defer { restoring = false }
        if await !Self.restorePurchases() { restoreFailed = true }
    }

    static let restoreFailedMessage = "The App Store didn't answer. Check you're online and signed in to the App Store, then try again."

    /// Restore Purchases: asks the App Store for this Apple Account's
    /// purchases, then reads the plan again. False when the App Store
    /// didn't answer ("Couldn't Restore"); a cancel isn't a failure.
    /// Check PlowR's Plan line uses it too.
    static func restorePurchases() async -> Bool {
        do {
            try await AppStore.sync()
        } catch StoreKitError.userCancelled {
            return true
        } catch {
            await Subscription.shared.refresh()
            return false
        }
        await Subscription.shared.refresh()
        return true
    }

    static func title(for access: Access) -> String {
        if access.needsPaymentFix { return ProStatusBanner.paymentTitle }
        return switch (access.plan, access.tier) {
        case (.pro, _): "PlowR Pro is on"
        case (.free, _): "Free"
        case (.lapsed, .readOnly): "Your subscription ended"
        case (.lapsed, _): "Free since your subscription ended"
        }
    }

    static func message(for access: Access) -> String {
        if access.needsPaymentFix { return ProStatusBanner.paymentMessage }
        let limit = Access.freeClientLimit
        switch (access.plan, access.tier) {
        case (.pro, _):
            return "Unlimited clients and routes, and every business tool."
        case (.lapsed, .readOnly):
            return "Your records are all here to see and export, and you can still record payments. Subscribe again to add, report and run routes, right where you left off."
        case (.lapsed, _):
            return "With \(limit) clients or fewer you keep the free tier: \(access.clientCount) of \(limit) clients and one route. Subscribe again for everything, right where you left off."
        case (.free, _) where access.clientCount > limit:
            return "\(access.clientCount) clients: the free tier adds clients up to \(limit), and runs one route. PlowR Pro has unlimited clients and routes and every business tool."
        case (.free, _):
            return "\(access.clientCount) of \(limit) clients and one route. PlowR Pro has unlimited clients and routes and every business tool."
        }
    }
}
