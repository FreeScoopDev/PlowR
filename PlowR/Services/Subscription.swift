import Foundation
import StoreKit

/// The business's PlowR Pro subscription, as StoreKit reports it: the plan
/// `Access` works from.
///
/// Apple keeps the purchase on the device and with the Apple ID, so it
/// follows the user to their other devices and works offline in the truck.
/// Nothing is stored in iCloud. The last plan read, when StoreKit last
/// confirmed Pro and whether payment needs fixing are kept in preferences,
/// so the app starts with them before StoreKit answers; Delete Account & Data
/// removes them with the rest of the preferences.
///
/// Pro is the trial, paid, Apple's billing grace period, billing retry (a
/// renewal charge failed and the App Store is still trying: Pro, with a
/// "fix your payment" banner), or the offline hold: when the App Store can't
/// be asked, a business that was Pro stays Pro for `offlineHold` after
/// StoreKit last confirmed it, so read only never starts in the truck for
/// want of a signal. The hold ends on its own and never follows a refund.
@MainActor
@Observable
final class Subscription {
    /// The monthly subscription, in App Store Connect's "PlowR Pro" group.
    nonisolated static let productID = "Scoops.PlowR.pro.monthly"
    static let planKey = "subscriptionPlan"
    /// When StoreKit itself last said Pro (active, grace, billing retry, or a
    /// purchase just made): where the offline hold counts from.
    static let proConfirmedAtKey = "subscriptionProConfirmedAt"
    /// The last read found a renewal charge failing (grace or billing retry).
    static let paymentIssueKey = "subscriptionPaymentIssue"
    /// When the App Store itself last answered a read (`Entitlements.appStoreAnswered`),
    /// whatever the plan: Check PlowR's "App Store last answered".
    static let lastCheckedKey = "subscriptionLastChecked"

    /// How long a business that was Pro stays Pro while the App Store can't
    /// be asked, counted from StoreKit's last word that it was Pro.
    /// (Built 3 days; Joe may change it.)
    nonisolated static let offlineHold: TimeInterval = 3 * 86_400

    /// The subscription's renewal state, from the App Store
    /// (`Product.SubscriptionInfo.Status`).
    nonisolated enum Renewal: String, Equatable, Sendable {
        /// Paid or in the free trial.
        case subscribed
        /// A renewal charge failed; Apple's billing grace period keeps it on.
        case inGracePeriod
        /// A renewal charge failed and the App Store is still retrying it.
        case inBillingRetry
        /// Ran out or was cancelled.
        case expired
        /// Refunded.
        case revoked
        /// Never subscribed.
        case none
        /// The App Store couldn't be asked (offline, an error, no answer).
        case unknown
    }

    /// What StoreKit says, reduced to what the plan needs.
    nonisolated struct Entitlements: Equatable, Sendable {
        /// Subscribed now: StoreKit's current entitlements include the free
        /// trial and Apple's billing grace period.
        var active: Bool
        /// Any purchase of it, ever, the trial included.
        var everSubscribed: Bool
        /// The App Store's renewal state.
        var renewal: Renewal
        /// The App Store answered the subscription's status during this read
        /// (`readStoreKit`). The device's own transactions don't count, and
        /// for someone who never subscribed it stays false: `probe` asks
        /// after the plan is set. Check PlowR only; the plan never reads it.
        var appStoreAnswered = false
    }

    /// The plan worked out from one read.
    nonisolated struct Reading: Equatable, Sendable {
        var plan: Access.Plan
        /// A renewal charge is failing: Pro still, but payment needs fixing.
        var paymentIssue: Bool
        /// StoreKit itself said Pro (not the offline hold), so the hold
        /// counts again from now.
        var confirmsPro: Bool
    }

    /// Never asks StoreKit under tests.
    static let shared = Subscription(read: {
        if PlowRApp.isRunningUnderTests { return Entitlements(active: false, everSubscribed: false, renewal: .none) }
        #if DEBUG
        // `-PlowRDemoPro YES`: screenshots of the Pro screens, with no purchase.
        if DemoLaunch.isPro { return Entitlements(active: true, everSubscribed: true, renewal: .subscribed) }
        #endif
        // An offline demo launch (the UI tests) never asks the App Store: free.
        if PlowRApp.isOfflineDemo { return Entitlements(active: false, everSubscribed: false, renewal: .none) }
        return await readStoreKit()
    }, probe: PlowRApp.isRunningUnderTests || PlowRApp.isOfflineDemo ? nil : { await appStoreAnswers() })

    private(set) var plan: Access.Plan
    /// Pro, but a renewal charge is failing: `Access.needsPaymentFix`.
    private(set) var paymentIssue: Bool
    @ObservationIgnored private(set) var proConfirmedAt: Date?
    /// When the App Store last answered a read (`lastCheckedKey`).
    private(set) var lastChecked: Date?

    @ObservationIgnored private let read: () async -> Entitlements
    /// Where the plan, its times and `lastChecked` are kept: standard
    /// preferences for the app (`shared`), so Delete Account & Data's
    /// removal of the domain takes them.
    @ObservationIgnored let defaults: UserDefaults
    @ObservationIgnored private let now: () -> Date
    /// A purchase just made in the app counts until then, or until StoreKit's
    /// own lists show it: they can take a moment to (StoreKit's test store,
    /// 2026-10-10), and someone who has just paid mustn't be told they
    /// haven't.
    @ObservationIgnored private var heldUntil: Date?
    @ObservationIgnored private var updates: Task<Void, Never>?
    /// Bumped by every read, so one that answers late can't overwrite a newer one.
    @ObservationIgnored private var generation = 0

    /// How long a just-made purchase counts without StoreKit's lists.
    static let purchaseHold: TimeInterval = 5 * 60

    /// For someone who never subscribed, whether the App Store answers
    /// (`appStoreAnswers`): asked after the plan is set, never before it,
    /// and only for Check PlowR's `lastChecked`. Nil under tests unless a
    /// test passes one.
    @ObservationIgnored private let probe: (() async -> Bool)?
    /// The latest probe, so a test can wait for it.
    @ObservationIgnored private(set) var probing: Task<Void, Never>?

    init(read: @escaping () async -> Entitlements, defaults: UserDefaults = .standard,
         now: @escaping () -> Date = { .now }, probe: (() async -> Bool)? = nil) {
        self.read = read
        self.probe = probe
        self.defaults = defaults
        self.now = now
        plan = defaults.string(forKey: Self.planKey).flatMap(Access.Plan.init) ?? .free
        paymentIssue = defaults.bool(forKey: Self.paymentIssueKey)
        proConfirmedAt = defaults.object(forKey: Self.proConfirmedAtKey) as? Date
        lastChecked = defaults.object(forKey: Self.lastCheckedKey) as? Date
    }

    /// The one rule for the plan, from what StoreKit says now, the plan last
    /// worked out (`last`), and when StoreKit last confirmed Pro:
    /// - subscribed now (current entitlements): Pro; payment needs fixing in
    ///   the grace period or billing retry;
    /// - not, but in the grace period or billing retry: Pro, payment needs
    ///   fixing (Joe, 2026-11-30);
    /// - not, the App Store couldn't be asked (or says subscribed while the
    ///   device's own entitlements don't show it yet, as a cached answer
    ///   offline might), the last plan was Pro, and StoreKit confirmed Pro
    ///   less than `offlineHold` ago: Pro (the hold). While the App Store
    ///   couldn't be asked the last payment issue (`lastPaymentIssue`) is
    ///   kept, so a failing charge keeps its banner offline; once it says
    ///   subscribed the issue is over;
    /// - otherwise subscribed before: lapsed; never: free.
    /// A purchase that was only ever refunded is never held (it isn't a
    /// subscription, `everSubscribed`). A stale "subscribed" answer can be,
    /// but never past `offlineHold` from the last real confirmation.
    nonisolated static func plan(for entitlements: Entitlements, last: Access.Plan,
                                 lastPaymentIssue: Bool = false,
                                 confirmedAt: Date?, now: Date) -> Reading {
        let failingCharge = entitlements.renewal == .inGracePeriod || entitlements.renewal == .inBillingRetry
        // A failing charge is on a real subscription; `everSubscribed` makes
        // sure, so a status alone never grants Pro.
        if entitlements.active || (failingCharge && entitlements.everSubscribed) {
            return Reading(plan: .pro, paymentIssue: failingCharge, confirmsPro: true)
        }
        let holdable = entitlements.renewal == .unknown || entitlements.renewal == .subscribed
        if holdable, entitlements.everSubscribed, last == .pro,
           let confirmedAt, isHeld(since: confirmedAt, now: now) {
            // Only an unanswered App Store keeps the last payment issue. One that
            // says "subscribed" has taken the payment, so the banner goes.
            let issue = entitlements.renewal == .unknown && lastPaymentIssue
            return Reading(plan: .pro, paymentIssue: issue, confirmsPro: false)
        }
        return Reading(plan: entitlements.everSubscribed ? .lapsed : .free, paymentIssue: false, confirmsPro: false)
    }

    /// Within the offline hold. A clock set back before the confirmation
    /// isn't, so the hold can't be stretched.
    nonisolated static func isHeld(since confirmedAt: Date, now: Date) -> Bool {
        let elapsed = now.timeIntervalSince(confirmedAt)
        return elapsed >= 0 && elapsed < offlineHold
    }

    /// Reads the plan now: at launch, when the app comes back (a subscription
    /// that ran out sends no update), and after every purchase.
    func refresh() async {
        generation += 1
        let mine = generation
        let entitlements = await read()
        guard mine == generation else { return }
        if entitlements.active { heldUntil = nil }
        let now = now()
        if let heldUntil, now < heldUntil {
            set(Reading(plan: .pro, paymentIssue: false, confirmsPro: false), now: now)
        } else {
            set(Self.plan(for: entitlements, last: plan, lastPaymentIssue: paymentIssue,
                          confirmedAt: proConfirmedAt, now: now), now: now)
        }
        // Check PlowR's "App Store last answered", after the plan is set:
        // a subscriber's read says itself; someone who never subscribed is
        // asked separately, so the plan never waits on the App Store.
        if entitlements.appStoreAnswered {
            markAnswered(at: now)
        } else if !entitlements.everSubscribed, let probe {
            probing = Task { [weak self] in
                let answered = await probe()
                guard answered, let self, self.generation == mine else { return }
                self.markAnswered(at: self.now())
            }
        }
    }

    private func markAnswered(at date: Date) {
        lastChecked = date
        defaults.set(date, forKey: Self.lastCheckedKey)
    }

    /// A purchase the App Store has just confirmed in the app: Pro now,
    /// whatever StoreKit's lists say yet, then read them.
    func purchased(_ purchase: Purchase) async {
        let now = now()
        if Self.counts(purchase), let expires = purchase.expires, expires > now {
            heldUntil = min(expires, now.addingTimeInterval(Self.purchaseHold))
            set(Reading(plan: .pro, paymentIssue: false, confirmsPro: true), now: now)
        }
        await refresh()
    }

    private func set(_ reading: Reading, now: Date) {
        plan = reading.plan
        paymentIssue = reading.paymentIssue
        defaults.set(reading.plan.rawValue, forKey: Self.planKey)
        defaults.set(reading.paymentIssue, forKey: Self.paymentIssueKey)
        if reading.confirmsPro {
            proConfirmedAt = now
            defaults.set(now, forKey: Self.proConfirmedAtKey)
        }
    }

    /// Reads the plan and follows StoreKit's updates (renewals, refunds, a
    /// purchase on another device). Never under tests.
    func start() {
        guard updates == nil, !PlowRApp.isRunningUnderTests else { return }
        Task { await refresh() }
        // An offline demo launch reads its fixed plan once and follows nothing.
        guard !PlowRApp.isOfflineDemo else { return }
        updates = Task { [weak self] in
            for await result in Transaction.updates {
                if case .verified(let transaction) = result {
                    // A refund ends a purchase still being held.
                    if transaction.revocationDate != nil { self?.heldUntil = nil }
                    await transaction.finish()
                }
                await self?.refresh()
            }
        }
    }

    /// One transaction, as far as the plan cares.
    nonisolated struct Purchase: Equatable, Sendable {
        var verified: Bool
        var productID: String
        var revoked: Bool
        /// When the period it paid for (or the trial) ends.
        var expires: Date?
    }

    /// Only a verified, unrefunded purchase of PlowR Pro counts. A refunded
    /// purchase is as if never made, so it leaves the free tier, never read
    /// only.
    nonisolated static func counts(_ purchase: Purchase) -> Bool {
        purchase.verified && purchase.productID == productID && !purchase.revoked
    }

    /// What the plan needs from StoreKit's transactions: subscribed now (its
    /// current entitlements, which carry the trial and the grace period),
    /// and ever.
    nonisolated static func entitlements(current: [Purchase], history: [Purchase],
                                         renewal: Renewal) -> Entitlements {
        let active = current.contains(where: counts)
        return Entitlements(active: active, everSubscribed: active || history.contains(where: counts),
                            renewal: renewal)
    }

    /// One `Product.SubscriptionInfo.Status`, as far as the plan cares.
    nonisolated struct Status: Equatable, Sendable {
        var verified: Bool
        var productID: String
        var state: Renewal
    }

    /// The renewal state from the App Store's statuses for PlowR Pro's group:
    /// the one whose transaction is for PlowR Pro and verified (the best, if
    /// Family Sharing gives several). Nil (it couldn't be asked) or none that
    /// counts is `unknown`.
    nonisolated static func renewal(from statuses: [Status]?) -> Renewal {
        let order: [Renewal] = [.subscribed, .inGracePeriod, .inBillingRetry, .expired, .revoked]
        let states = (statuses ?? []).filter { $0.verified && $0.productID == productID }.map(\.state)
        return order.first { states.contains($0) } ?? .unknown
    }

    nonisolated static func renewal(_ state: Product.SubscriptionInfo.RenewalState) -> Renewal {
        switch state {
        case .subscribed: .subscribed
        case .inGracePeriod: .inGracePeriod
        case .inBillingRetryPeriod: .inBillingRetry
        case .expired: .expired
        case .revoked: .revoked
        default: .unknown
        }
    }

    /// Asks the App Store for PlowR Pro's renewal state. The group comes from
    /// the product, or, when the App Store can't list it, from the latest
    /// transaction. Anything that fails is `unknown`.
    nonisolated static func readRenewal() async -> Renewal {
        await readRenewalAnswer().renewal
    }

    /// `readRenewal`, and whether the App Store answered the status call.
    nonisolated static func readRenewalAnswer() async -> (renewal: Renewal, answered: Bool) {
        var groupID = try? await Product.products(for: [productID]).first?.subscription?.subscriptionGroupID
        if groupID == nil, let latest = await Transaction.latest(for: productID) {
            groupID = latest.unsafePayloadValue.subscriptionGroupID
        }
        guard let groupID, let statuses = try? await Product.SubscriptionInfo.status(for: groupID) else {
            return (.unknown, false)
        }
        return (renewal(from: statuses.map { status in
            let verified = if case .verified = status.transaction { true } else { false }
            return Status(verified: verified, productID: status.transaction.unsafePayloadValue.productID,
                          state: renewal(status.state))
        }), true)
    }

    /// StoreKit's answer: its current entitlements, and every purchase ever.
    nonisolated static func purchase(_ result: VerificationResult<Transaction>) -> Purchase {
        let transaction = result.unsafePayloadValue
        let verified = if case .verified = result { true } else { false }
        return Purchase(verified: verified, productID: transaction.productID,
                        revoked: transaction.revocationDate != nil, expires: transaction.expirationDate)
    }

    /// How long this Apple Account's free trial of Pro would be ("a
    /// month", "2 weeks"), or nil when it can't have one: the product has no
    /// free trial, the account has used it, or the App Store can't say
    /// (offline, under tests). Nothing promises a free month that may not come.
    nonisolated static func freeTrialLength() async -> String? {
        if PlowRApp.isRunningUnderTests || PlowRApp.isOfflineDemo { return nil }
        guard let product = try? await Product.products(for: [productID]).first,
              let subscription = product.subscription,
              let offer = subscription.introductoryOffer, offer.paymentMode == .freeTrial,
              await subscription.isEligibleForIntroOffer else { return nil }
        return trialLength(value: offer.period.value, unit: offer.period.unit)
    }

    /// "a month", "2 weeks", "a year".
    nonisolated static func trialLength(value: Int, unit: Product.SubscriptionPeriod.Unit) -> String {
        let name = switch unit {
        case .day: "day"
        case .week: "week"
        case .month: "month"
        case .year: "year"
        @unknown default: "period"
        }
        return value == 1 ? "a \(name)" : "\(value) \(name)s"
    }

    nonisolated static func readStoreKit() async -> Entitlements {
        var current: [Purchase] = []
        for await result in Transaction.currentEntitlements { current.append(purchase(result)) }
        var history: [Purchase] = []
        for await result in Transaction.all { history.append(purchase(result)) }
        let found = entitlements(current: current, history: history, renewal: .none)
        // Never subscribed (or only refunded): nothing to ask or to hold.
        // Whether the App Store answers is asked after the plan is set
        // (`probe`), never here.
        guard found.everSubscribed else { return found }
        let answer = await readRenewalAnswer()
        var read = entitlements(current: current, history: history, renewal: answer.renewal)
        read.appStoreAnswered = answer.answered
        return read
    }

    /// Whether the App Store lists PlowR Pro now (`probe`, for someone who
    /// never subscribed). StoreKit may answer
    /// `Product.products(for:)` (and a subscription's status) from a cache
    /// it keeps for a while, so this is "StoreKit answered from the App
    /// Store or its recent copy", not proof of a live connection.
    nonisolated static func appStoreAnswers() async -> Bool {
        guard let products = try? await Product.products(for: [productID]) else { return false }
        return !products.isEmpty
    }
}
