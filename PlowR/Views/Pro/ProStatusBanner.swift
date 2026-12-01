import StoreKit
import SwiftUI

/// The Dashboard's line when a renewal charge is failing (it stays until the
/// payment is fixed), or after a subscription ends: read only (it stays), or
/// the free tier (until closed). Nothing for anyone else. At most one shows:
/// a failing charge is Pro, the other two aren't.
struct ProStatusBanner: View {
    @Environment(\.access) private var access
    /// The free-tier note was closed. Shown again after a later lapse: the
    /// Dashboard clears it on subscribing (`reopenOnSubscribe`), since this
    /// view isn't there to see it while it shows nothing.
    static let closedKey = "freeAfterCancellingClosed"
    @AppStorage(closedKey) private var closed = false
    @State private var showingPaywall = false
    @State private var showingManage = false

    /// Settings' plan line says the same (`ProSettingsSection`).
    static let paymentTitle = "Payment problem"
    static let paymentMessage = "The App Store couldn't charge your PlowR Pro subscription. Update your payment method to keep Pro."

    var body: some View {
        Group {
            if access.needsPaymentFix {
                banner(icon: "creditcard.trianglebadge.exclamationmark",
                       title: Self.paymentTitle,
                       message: Self.paymentMessage,
                       button: "Update Payment",
                       closable: false) { showingManage = true }
            } else if access.tier == .readOnly {
                banner(icon: "lock.shield.fill",
                       title: "Your subscription ended",
                       message: ProGate.readOnly.message,
                       button: "Subscribe Again",
                       closable: false) { showingPaywall = true }
            } else if access.isFreeAfterCancelling && !closed {
                banner(icon: "star.circle",
                       title: "You're on the free tier",
                       message: "Your subscription ended, and with \(Access.freeClientLimit) clients or fewer PlowR stays free: up to \(Access.freeClientLimit) clients and one route.",
                       button: "See PlowR Pro",
                       closable: true) { showingPaywall = true }
            }
        }
        .sheet(isPresented: $showingPaywall) { ProPaywallView() }
        // Apple's own sheet, where the payment method is updated. A fixed
        // payment reaches the plan through StoreKit's updates or the next
        // read when the app comes back, and the banner goes.
        .manageSubscriptionsSheet(isPresented: $showingManage)
    }

    /// For an always-present view to run when the plan changes.
    static func reopenOnSubscribe(_ plan: Access.Plan, defaults: UserDefaults = .standard) {
        if plan == .pro { defaults.set(false, forKey: closedKey) }
    }

    private func banner(icon: String, title: String, message: String, button: String, closable: Bool,
                        action: @escaping () -> Void) -> some View {
        // The Dashboard's card (surface, hairline) and type, like the iCloud
        // note above it: this was the system's grouped grey with larger text.
        PlowRCard {
            IconCardRow {
                IconBadge(systemImage: icon, size: 36)
            } content: {
                VStack(alignment: .leading, spacing: PlowRLayout.space1) {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(PlowRColor.ink)
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(PlowRColor.inkSecondary)
                    Button(button, action: action)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(PlowRColor.brand)
                        .padding(.top, PlowRLayout.space1)
                }
            } trailing: {
                if closable {
                    Button {
                        closed = true
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(PlowRColor.inkSecondary)
                            // A small mark, a full-size target.
                            .frame(minWidth: PlowRLayout.minTapTarget, minHeight: PlowRLayout.minTapTarget)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("Close")
                }
            }
            .padding(PlowRLayout.space3)
        }
    }
}
