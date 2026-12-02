//
//  AccessTests.swift
//  PlowRTests
//

import Foundation
import StoreKit
import SwiftData
import Testing
@testable import PlowR

/// PlowR Pro's rules, in the one place they live, and the plan read from
/// StoreKit. Joe's decisions (2026-10-09): free is 10 clients and one route;
/// cancelling with 10 or fewer is the free tier; with more, read only; money
/// owed and exporting are never locked.
@MainActor
struct AccessTests {
    // MARK: Tiers

    @Test func proIsProWhateverTheCount() {
        #expect(Access(plan: .pro, clientCount: 0).tier == .pro)
        #expect(Access(plan: .pro, clientCount: 500).tier == .pro)
    }

    @Test func neverSubscribedIsFreeWhateverTheCount() {
        // Over the limit without ever paying (an import before step 2's
        // gates): free, so they're never worse off than read only.
        #expect(Access(plan: .free, clientCount: 0).tier == .free)
        #expect(Access(plan: .free, clientCount: 25).tier == .free)
    }

    @Test func cancelledAtTheLimitIsFreeAndToldSo() {
        let access = Access(plan: .lapsed, clientCount: 10)
        #expect(access.tier == .free)
        #expect(access.isFreeAfterCancelling)
    }

    @Test func cancelledOverTheLimitIsReadOnly() {
        let access = Access(plan: .lapsed, clientCount: 11)
        #expect(access.tier == .readOnly)
        #expect(!access.isFreeAfterCancelling)
    }

    @Test func onlyCancellingIsFreeAfterCancelling() {
        #expect(!Access(plan: .free, clientCount: 3).isFreeAfterCancelling)
        #expect(!Access(plan: .pro, clientCount: 3).isFreeAfterCancelling)
    }

    // MARK: Clients

    @Test func freeAddsUpToTenClients() {
        #expect(Access(plan: .free, clientCount: 9).canAddClient)
        #expect(!Access(plan: .free, clientCount: 10).canAddClient)
        #expect(Access(plan: .lapsed, clientCount: 9).canAddClient)
        #expect(!Access(plan: .lapsed, clientCount: 10).canAddClient)
    }

    @Test func proAddsAnyNumber() {
        #expect(Access(plan: .pro, clientCount: 10).canAddClient)
        #expect(Access(plan: .pro, clientCount: 1_000).canAddClient)
    }

    @Test func readOnlyAddsAndEditsNothing() {
        let access = Access(plan: .lapsed, clientCount: 40)
        #expect(!access.canAddClient)
        #expect(!access.canEdit)
        #expect(!access.canMakeDocuments)
        #expect(!access.canUseProFeatures)
        #expect(!access.canCreateRoute(routes: [], operatorID: "op"))
    }

    // MARK: Features

    @Test func proToolsAreProOnly() {
        #expect(Access(plan: .pro, clientCount: 0).canUseProFeatures)
        #expect(!Access(plan: .free, clientCount: 0).canUseProFeatures)
        #expect(!Access(plan: .lapsed, clientCount: 2).canUseProFeatures)
    }

    @Test func documentsCarryTheLineOnlyOnFree() {
        let pro = Access(plan: .pro, clientCount: 0)
        let free = Access(plan: .free, clientCount: 0)
        let cancelledSmall = Access(plan: .lapsed, clientCount: 4)
        #expect(pro.canMakeDocuments && !pro.showsMadeWithPlowR)
        #expect(free.canMakeDocuments && free.showsMadeWithPlowR)
        #expect(cancelledSmall.canMakeDocuments && cancelledSmall.showsMadeWithPlowR)
        // Read only, the invoices still shared carry the line too.
        #expect(Access(plan: .lapsed, clientCount: 40).showsMadeWithPlowR)
    }

    // MARK: Routes

    @Test func freeMakesOneRoute() {
        let mine = PlowRoute(name: "Monday", operatorID: "op")
        let theirs = PlowRoute(name: "Other", operatorID: "other")
        for plan in [Access.Plan.free, .lapsed] {
            let access = Access(plan: plan, clientCount: 3)
            #expect(access.canCreateRoute(routes: [], operatorID: "op"))
            // Another sign-in's route on this device doesn't use it up.
            #expect(access.canCreateRoute(routes: [theirs], operatorID: "op"))
            #expect(!access.canCreateRoute(routes: [mine, theirs], operatorID: "op"))
        }
        #expect(Access(plan: .pro, clientCount: 3).canCreateRoute(routes: [mine, mine], operatorID: "op"))
    }

    @Test(arguments: [(Access.Plan.pro, 0), (.pro, 300), (.free, 0), (.free, 30), (.lapsed, 0), (.lapsed, 10)])
    func everyoneButReadOnlyEdits(plan: Access.Plan, count: Int) {
        #expect(Access(plan: plan, clientCount: count).canEdit)
    }

    @Test func freeStartsOnlyTheOldestRoute() {
        let old = PlowRoute(name: "Monday", operatorID: "op")
        old.createdAt = Date(timeIntervalSinceReferenceDate: 100)
        let new = PlowRoute(name: "Tuesday", operatorID: "op")
        new.createdAt = Date(timeIntervalSinceReferenceDate: 200)
        // Another sign-in's route on this device, older still.
        let theirs = PlowRoute(name: "Other", operatorID: "other")
        theirs.createdAt = Date(timeIntervalSinceReferenceDate: 1)
        let routes = [new, theirs, old]

        for plan in [Access.Plan.free, .lapsed] {
            let free = Access(plan: plan, clientCount: 8)
            #expect(free.canStartRoute(old, among: routes, operatorID: "op"))
            #expect(!free.canStartRoute(new, among: routes, operatorID: "op"))
        }

        let pro = Access(plan: .pro, clientCount: 8)
        #expect(pro.canStartRoute(new, among: routes, operatorID: "op"))

        let readOnly = Access(plan: .lapsed, clientCount: 30)
        #expect(!readOnly.canStartRoute(old, among: routes, operatorID: "op"))
    }

    @Test func routesMadeTogetherPickTheSameOneEverywhere() {
        let when = Date(timeIntervalSinceReferenceDate: 100)
        let a = PlowRoute(name: "A", operatorID: "op")
        let b = PlowRoute(name: "B", operatorID: "op")
        a.createdAt = when
        b.createdAt = when
        let expected = a.id.uuidString < b.id.uuidString ? a.id : b.id
        #expect(Access.freeRoute(in: [a, b], operatorID: "op")?.id == expected)
        #expect(Access.freeRoute(in: [b, a], operatorID: "op")?.id == expected)
        #expect(Access.freeRoute(in: [], operatorID: "op") == nil)
        #expect(Access.freeRoute(in: [a, b], operatorID: "other") == nil)
    }

    // MARK: Counting clients

    @Test func countsThisBusinessesActiveClientsOnly() throws {
        let container = try ModelContainer(for: Schema(PlowRApp.models),
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true,
                                                                              cloudKitDatabase: .none))
        container.mainContext.autosaveEnabled = false   // see ActiveRouteStoreTests.Harness
        let context = container.mainContext
        let current = Client(name: "Current", phone: "", address: "", operatorID: "op")
        let inactive = Client(name: "Inactive", phone: "", address: "", operatorID: "op")
        inactive.isActive = false
        let lost = Client(name: "Lost", phone: "", address: "", operatorID: "op")
        lost.lostAt = .now
        let lead = Client(name: "Lead", phone: "", address: "", operatorID: "op")
        let someoneElse = Client(name: "Other", phone: "", address: "", operatorID: "other")
        for client in [current, inactive, lost, lead, someoneElse] { context.insert(client) }

        let clients = try context.fetch(FetchDescriptor<Client>())
        // Current, lost and lead: every active one of theirs.
        #expect(Access.countedClients(clients, operatorID: "op") == 3)
    }

    // MARK: The plan from StoreKit

    typealias Entitlements = Subscription.Entitlements
    static let subscribed = Entitlements(active: true, everSubscribed: true, renewal: .subscribed)
    static let expired = Entitlements(active: false, everSubscribed: true, renewal: .expired)
    static let never = Entitlements(active: false, everSubscribed: false, renewal: .none)
    static let start = Date(timeIntervalSinceReferenceDate: 813_000_000)

    /// The plan from one read, with no hold in play.
    private func plan(_ entitlements: Entitlements, last: Access.Plan = .free) -> Access.Plan {
        Subscription.plan(for: entitlements, last: last, confirmedAt: nil, now: Self.start).plan
    }

    @Test func planFromWhatStoreKitSays() {
        #expect(plan(.init(active: true, everSubscribed: true, renewal: .subscribed)) == .pro)
        #expect(plan(.init(active: true, everSubscribed: false, renewal: .subscribed)) == .pro)
        #expect(plan(.init(active: false, everSubscribed: true, renewal: .expired)) == .lapsed)
        #expect(plan(.init(active: false, everSubscribed: false, renewal: .none)) == .free)
    }

    typealias Purchase = Subscription.Purchase
    let pro = Subscription.productID

    @Test func aVerifiedPurchaseIsPro() {
        let bought = Purchase(verified: true, productID: pro, revoked: false)
        #expect(Subscription.entitlements(current: [bought], history: [bought], renewal: .subscribed)
                == Self.subscribed)
    }

    @Test func anUnverifiedPurchaseCountsForNothing() {
        let forged = Purchase(verified: false, productID: pro, revoked: false)
        #expect(Subscription.entitlements(current: [forged], history: [forged], renewal: .none)
                == Self.never)
    }

    @Test func aRefundedPurchaseCountsForNothing() {
        // As if never bought: the free tier, never read only.
        let refunded = Purchase(verified: true, productID: pro, revoked: true)
        #expect(Subscription.entitlements(current: [refunded], history: [refunded], renewal: .none)
                == Self.never)
    }

    @Test func anotherProductIsNotPro() {
        let other = Purchase(verified: true, productID: "Scoops.PlowR.other", revoked: false)
        #expect(Subscription.entitlements(current: [other], history: [other], renewal: .none)
                == Self.never)
    }

    @Test func aPurchaseOnlyInTheHistoryIsCancelled() {
        let past = Purchase(verified: true, productID: pro, revoked: false)
        #expect(plan(Subscription.entitlements(current: [], history: [past], renewal: .expired)) == .lapsed)
    }

    // MARK: A purchase just made, before StoreKit's lists show it

    private func bought(expiresIn seconds: TimeInterval, from now: Date, verified: Bool = true,
                        product: String? = nil, revoked: Bool = false) -> Purchase {
        Purchase(verified: verified, productID: product ?? pro, revoked: revoked,
                 expires: now.addingTimeInterval(seconds))
    }

    @Test func aPurchaseIsProWhileStoreKitCatchesUp() async throws {
        let store = try Store()
        let subscription = store.make()
        await subscription.purchased(bought(expiresIn: 30 * 86_400, from: store.now))
        #expect(subscription.plan == .pro)
        // StoreKit's lists still say nothing a minute later.
        store.now += 60
        await subscription.refresh()
        #expect(subscription.plan == .pro)
        #expect(store.defaults.string(forKey: Subscription.planKey) == "pro")
    }

    @Test func theHoldEndsAfterFiveMinutes() async throws {
        let store = try Store()
        let subscription = store.make()
        await subscription.purchased(bought(expiresIn: 30 * 86_400, from: store.now))
        store.now += Subscription.purchaseHold + 1
        await subscription.refresh()
        #expect(subscription.plan == .free)
    }

    @Test func theHoldEndsWithThePeriodIfThatsSooner() async throws {
        let store = try Store()
        let subscription = store.make()
        await subscription.purchased(bought(expiresIn: 60, from: store.now))
        #expect(subscription.plan == .pro)
        store.now += 61
        await subscription.refresh()
        #expect(subscription.plan == .free)
    }

    @Test func theHoldEndsWhenStoreKitShowsThePurchase() async throws {
        let store = try Store()
        let subscription = store.make()
        await subscription.purchased(bought(expiresIn: 30 * 86_400, from: store.now))
        store.answer = Self.subscribed
        await subscription.refresh()
        // Then refunded within the five minutes: StoreKit's word stands.
        store.answer = .init(active: false, everSubscribed: false, renewal: .revoked)
        await subscription.refresh()
        #expect(subscription.plan == .free)
    }

    @Test func onlyARealPurchaseIsHeld() async throws {
        let store = try Store()
        let now = store.now
        for purchase in [bought(expiresIn: 86_400, from: now, verified: false),
                         bought(expiresIn: 86_400, from: now, revoked: true),
                         bought(expiresIn: 86_400, from: now, product: "Scoops.PlowR.other"),
                         bought(expiresIn: -1, from: now),
                         Purchase(verified: true, productID: pro, revoked: false)] {
            let subscription = store.make()
            await subscription.purchased(purchase)
            #expect(subscription.plan == .free)
        }
    }

    // MARK: The plan in words (Settings)

    @Test func settingsSaysThePlan() {
        let pro = Access(plan: .pro, clientCount: 40)
        #expect(ProSettingsSection.title(for: pro) == "PlowR Pro is on")

        let free = Access(plan: .free, clientCount: 3)
        #expect(ProSettingsSection.title(for: free) == "Free")
        #expect(ProSettingsSection.message(for: free).hasPrefix("3 of 10 clients"))

        let overFree = Access(plan: .free, clientCount: 14)
        #expect(ProSettingsSection.message(for: overFree).hasPrefix("14 clients: the free tier adds clients up to 10"))

        let cancelledSmall = Access(plan: .lapsed, clientCount: 10)
        #expect(ProSettingsSection.title(for: cancelledSmall) == "Free since your subscription ended")
        #expect(ProSettingsSection.message(for: cancelledSmall).contains("10 of 10 clients"))

        let cancelledBig = Access(plan: .lapsed, clientCount: 11)
        #expect(ProSettingsSection.title(for: cancelledBig) == "Your subscription ended")
        #expect(ProSettingsSection.message(for: cancelledBig).contains("see and export"))
        #expect(ProSettingsSection.message(for: cancelledBig).contains("record payments"))
    }

    @MainActor
    final class Store {
        let suite = "AccessTests-\(UUID().uuidString)"
        let defaults: UserDefaults
        var answer = AccessTests.never
        var now = AccessTests.start
        var holds = false
        var held: [CheckedContinuation<Subscription.Entitlements, Never>] = []
        /// The App Store probe for someone who never subscribed: none
        /// unless set; held until answered when `probeHolds`.
        var probe: Bool?
        var probeHolds = false
        var probesHeld: [CheckedContinuation<Bool, Never>] = []

        init() throws {
            defaults = try #require(UserDefaults(suiteName: suite))
        }

        func make() -> Subscription {
            Subscription(read: { [unowned self] in
                if holds { return await withCheckedContinuation { held.append($0) } }
                return answer
            }, defaults: defaults, now: { [unowned self] in now },
            probe: probe == nil && !probeHolds ? nil : { [unowned self] in
                if probeHolds { return await withCheckedContinuation { probesHeld.append($0) } }
                return probe ?? false
            })
        }

        deinit { UserDefaults.standard.removePersistentDomain(forName: suite) }
    }

    @Test func startsFreeWithNothingKept() throws {
        let store = try Store()
        #expect(store.make().plan == .free)
    }

    @Test func keepsThePlanForTheNextLaunch() async throws {
        let store = try Store()
        store.answer = Self.subscribed
        let first = store.make()
        await first.refresh()
        #expect(first.plan == .pro)

        // Next launch, before StoreKit answers.
        store.holds = true
        #expect(store.make().plan == .pro)
    }

    /// Check PlowR's "App Store last answered": a subscriber's read that
    /// reached the App Store sets it; the device's own transactions never
    /// do; it's kept for the next launch.
    @Test func theLastAppStoreAnswerIsKept() async throws {
        let store = try Store()
        store.answer = Self.never                      // the device's transactions, no probe
        let subscription = store.make()
        await subscription.refresh()
        #expect(subscription.lastChecked == nil)
        #expect(subscription.probing == nil)
        var subscribed = Self.subscribed
        subscribed.appStoreAnswered = true
        store.answer = subscribed
        await subscription.refresh()
        #expect(subscription.lastChecked == Self.start)
        #expect(store.defaults.object(forKey: Subscription.lastCheckedKey) as? Date == Self.start)
        store.answer = Self.offline
        store.now = Self.start.addingTimeInterval(3_600)
        await subscription.refresh()
        #expect(subscription.lastChecked == Self.start)
        #expect(store.make().lastChecked == Self.start)
        #expect(subscription.plan == .pro)
    }

    /// Never subscribed: the plan is set without waiting on the App Store;
    /// the probe asked afterwards sets "last answered" only if it answered.
    @Test func thePlanDoesNotWaitOnTheProbe() async throws {
        let store = try Store()
        store.defaults.set("pro", forKey: Subscription.planKey)     // a refunded purchase, saved as Pro
        store.answer = Self.never
        store.probeHolds = true
        let subscription = store.make()
        #expect(subscription.plan == .pro)
        await subscription.refresh()
        // Back already, with the plan set, while the probe is still out.
        #expect(subscription.plan == .free)
        #expect(subscription.lastChecked == nil)
        while store.probesHeld.count < 1 { await Task.yield() }     // the probe starts after
        store.now = Self.start.addingTimeInterval(60)
        store.probesHeld[0].resume(returning: true)
        await subscription.probing?.value
        #expect(subscription.lastChecked == Self.start.addingTimeInterval(60))
        #expect(subscription.plan == .free)
    }

    @Test func aProbeThatGetsNoAnswerSetsNothing() async throws {
        let store = try Store()
        store.answer = Self.never
        store.probe = false
        let subscription = store.make()
        await subscription.refresh()
        await subscription.probing?.value
        #expect(subscription.lastChecked == nil)
        #expect(store.defaults.object(forKey: Subscription.lastCheckedKey) == nil)
    }

    @Test func anOlderProbesAnswerIsIgnored() async throws {
        let store = try Store()
        store.answer = Self.never
        store.probeHolds = true
        let subscription = store.make()
        await subscription.refresh()
        let older = try #require(subscription.probing)
        while store.probesHeld.count < 1 { await Task.yield() }
        await subscription.refresh()
        let newer = try #require(subscription.probing)
        while store.probesHeld.count < 2 { await Task.yield() }
        store.probesHeld[0].resume(returning: true)
        await older.value
        #expect(subscription.lastChecked == nil)
        store.probesHeld[1].resume(returning: false)
        await newer.value
        #expect(subscription.lastChecked == nil)
    }

    /// A subscriber is never probed: the status call answers for them.
    @Test func aSubscriberIsNotProbed() async throws {
        let store = try Store()
        store.answer = Self.offline
        store.probeHolds = true
        let subscription = store.make()
        await subscription.refresh()
        #expect(subscription.probing == nil)
        await Task.yield()
        #expect(store.probesHeld.isEmpty)
    }

    /// Whether the App Store answered never changes the plan.
    @Test func theAppStoreAnswerDoesNotChangeThePlan() {
        for base in [Self.never, Self.subscribed, Self.expired, Self.offline] {
            var answered = base
            answered.appStoreAnswered = true
            for last in [Access.Plan.pro, .free, .lapsed] {
                for confirmed in [nil, Self.start.addingTimeInterval(-3_600), Self.start.addingTimeInterval(-5 * 86_400)] {
                    #expect(Subscription.plan(for: base, last: last, confirmedAt: confirmed, now: Self.start)
                            == Subscription.plan(for: answered, last: last, confirmedAt: confirmed, now: Self.start))
                }
            }
        }
    }

    @Test func runningOutIsReadOnTheNextRefresh() async throws {
        let store = try Store()
        store.answer = Self.subscribed
        let subscription = store.make()
        await subscription.refresh()
        store.answer = Self.expired
        await subscription.refresh()
        #expect(subscription.plan == .lapsed)
        #expect(store.defaults.string(forKey: Subscription.planKey) == "lapsed")
    }

    @Test func aLateAnswerDoesNotOverwriteANewerOne() async throws {
        let store = try Store()
        store.holds = true
        let subscription = store.make()
        let older = Task { await subscription.refresh() }
        while store.held.count < 1 { await Task.yield() }
        let newer = Task { await subscription.refresh() }
        while store.held.count < 2 { await Task.yield() }
        // The newer read answers first: subscribed. Then the older: not.
        store.held[1].resume(returning: Self.subscribed)
        await newer.value
        store.held[0].resume(returning: Self.never)
        await older.value
        #expect(subscription.plan == .pro)
    }

    // MARK: Billing retry, grace and the offline hold (Joe, 2026-11-30)

    private static func reading(_ plan: Access.Plan, issue: Bool, confirms: Bool) -> Subscription.Reading {
        Subscription.Reading(plan: plan, paymentIssue: issue, confirmsPro: confirms)
    }

    @Test func activeIsProAndGraceAsksForPayment() {
        let now = Self.start
        let paid = Subscription.plan(for: Self.subscribed, last: .free, confirmedAt: nil, now: now)
        #expect(paid == Self.reading(.pro, issue: false, confirms: true))
        let grace = Entitlements(active: true, everSubscribed: true, renewal: .inGracePeriod)
        let inGrace = Subscription.plan(for: grace, last: .pro, confirmedAt: nil, now: now)
        #expect(inGrace == Self.reading(.pro, issue: true, confirms: true))
    }

    @Test func billingRetryAndGraceWithoutEntitlementAreProWithAPaymentIssue() {
        for renewal in [Subscription.Renewal.inBillingRetry, .inGracePeriod] {
            let failing = Entitlements(active: false, everSubscribed: true, renewal: renewal)
            for last in [Access.Plan.pro, .lapsed, .free] {
                let reading = Subscription.plan(for: failing, last: last, confirmedAt: nil, now: Self.start)
                #expect(reading == Self.reading(.pro, issue: true, confirms: true))
            }
        }
    }

    @Test func aFailingChargeWithNoSubscriptionIsNotPro() {
        // A refund leaves no subscription: a status alone never grants Pro.
        let stray = Entitlements(active: false, everSubscribed: false, renewal: .inBillingRetry)
        let reading = Subscription.plan(for: stray, last: .pro, confirmedAt: Self.start, now: Self.start)
        #expect(reading == Self.reading(.free, issue: false, confirms: false))
    }

    static let offline = Entitlements(active: false, everSubscribed: true, renewal: .unknown)

    @Test func offlineHoldJustInsideThreeDays() {
        let confirmed = Self.start
        let now = confirmed.addingTimeInterval(Subscription.offlineHold - 1)
        let reading = Subscription.plan(for: Self.offline, last: .pro, confirmedAt: confirmed, now: now)
        #expect(reading == Self.reading(.pro, issue: false, confirms: false))
        #expect(Subscription.offlineHold == 3 * 86_400)
    }

    @Test func offlineHoldEndsAtThreeDays() {
        let confirmed = Self.start
        let atEnd = Subscription.plan(for: Self.offline, last: .pro, confirmedAt: confirmed,
                                      now: confirmed.addingTimeInterval(Subscription.offlineHold))
        #expect(atEnd.plan == .lapsed)
        let past = Subscription.plan(for: Self.offline, last: .pro, confirmedAt: confirmed,
                                     now: confirmed.addingTimeInterval(Subscription.offlineHold + 1))
        #expect(past == Self.reading(.lapsed, issue: false, confirms: false))
    }

    @Test func noHoldWithoutAConfirmedDate() {
        let reading = Subscription.plan(for: Self.offline, last: .pro, confirmedAt: nil, now: Self.start)
        #expect(reading.plan == .lapsed)
    }

    @Test func noHoldWithTheClockSetBack() {
        let confirmed = Self.start
        let reading = Subscription.plan(for: Self.offline, last: .pro, confirmedAt: confirmed,
                                        now: confirmed.addingTimeInterval(-60))
        #expect(reading.plan == .lapsed)
    }

    @Test func aRefundIsNeverHeld() {
        let confirmed = Self.start
        let now = confirmed.addingTimeInterval(60)
        let revoked = Entitlements(active: false, everSubscribed: false, renewal: .revoked)
        #expect(Subscription.plan(for: revoked, last: .pro, confirmedAt: confirmed, now: now).plan == .free)
        // Offline, but the device already knows of the refund.
        let refundedOffline = Entitlements(active: false, everSubscribed: false, renewal: .unknown)
        #expect(Subscription.plan(for: refundedOffline, last: .pro, confirmedAt: confirmed, now: now).plan == .free)
    }

    @Test func expiredRevokedAndNoneAreNotHeld() {
        let confirmed = Self.start
        let now = confirmed.addingTimeInterval(60)
        for renewal in [Subscription.Renewal.expired, .revoked, .none] {
            let answer = Entitlements(active: false, everSubscribed: true, renewal: renewal)
            #expect(Subscription.plan(for: answer, last: .pro, confirmedAt: confirmed, now: now).plan == .lapsed)
        }
    }

    @Test func subscribedStatusWithoutTheEntitlementIsHeld() {
        // The App Store's status (maybe cached offline) says subscribed, but
        // the device's entitlements don't show it yet: the same 3-day hold.
        let confirmed = Self.start
        let lagging = Entitlements(active: false, everSubscribed: true, renewal: .subscribed)
        let inside = Subscription.plan(for: lagging, last: .pro, confirmedAt: confirmed,
                                       now: confirmed.addingTimeInterval(Subscription.offlineHold - 1))
        #expect(inside == Self.reading(.pro, issue: false, confirms: false))
        let past = Subscription.plan(for: lagging, last: .pro, confirmedAt: confirmed,
                                     now: confirmed.addingTimeInterval(Subscription.offlineHold + 1))
        #expect(past.plan == .lapsed)
        let noDate = Subscription.plan(for: lagging, last: .pro, confirmedAt: nil, now: confirmed)
        #expect(noDate.plan == .lapsed)
        let fromLapsed = Subscription.plan(for: lagging, last: .lapsed, confirmedAt: confirmed,
                                           now: confirmed.addingTimeInterval(60))
        #expect(fromLapsed.plan == .lapsed)
    }

    @Test func theHoldKeepsThePaymentIssue() {
        let confirmed = Self.start
        let now = confirmed.addingTimeInterval(60)
        let kept = Subscription.plan(for: Self.offline, last: .pro, lastPaymentIssue: true,
                                     confirmedAt: confirmed, now: now)
        #expect(kept == Self.reading(.pro, issue: true, confirms: false))
        let none = Subscription.plan(for: Self.offline, last: .pro, lastPaymentIssue: false,
                                     confirmedAt: confirmed, now: now)
        #expect(none == Self.reading(.pro, issue: false, confirms: false))
        // Past the hold the issue goes with Pro.
        let past = Subscription.plan(for: Self.offline, last: .pro, lastPaymentIssue: true,
                                     confirmedAt: confirmed, now: confirmed.addingTimeInterval(Subscription.offlineHold))
        #expect(past == Self.reading(.lapsed, issue: false, confirms: false))
    }

    // The payment was fixed and the App Store says subscribed before this
    // device's own list catches up: Pro is held, the banner is not.
    @Test func aFixedPaymentDropsTheBannerDuringTheHold() {
        let confirmed = Self.start
        let now = confirmed.addingTimeInterval(60)
        let lagging = Entitlements(active: false, everSubscribed: true, renewal: .subscribed)
        let reading = Subscription.plan(for: lagging, last: .pro, lastPaymentIssue: true,
                                        confirmedAt: confirmed, now: now)
        #expect(reading == Self.reading(.pro, issue: false, confirms: false))
    }

    @Test func billingRetryThenOfflineKeepsTheBanner() async throws {
        let store = try Store()
        store.answer = Entitlements(active: false, everSubscribed: true, renewal: .inBillingRetry)
        let subscription = store.make()
        await subscription.refresh()
        store.now += 3_600
        store.answer = Self.offline
        await subscription.refresh()
        #expect(subscription.plan == .pro)
        #expect(subscription.paymentIssue)
        #expect(store.defaults.bool(forKey: Subscription.paymentIssueKey))
    }

    @Test func aLastPlanNotProIsNotHeld() {
        let confirmed = Self.start
        let now = confirmed.addingTimeInterval(60)
        let fromLapsed = Subscription.plan(for: Self.offline, last: .lapsed, confirmedAt: confirmed, now: now)
        #expect(fromLapsed.plan == .lapsed)
        let neverOffline = Entitlements(active: false, everSubscribed: false, renewal: .unknown)
        let fromFree = Subscription.plan(for: neverOffline, last: .free, confirmedAt: confirmed, now: now)
        #expect(fromFree.plan == .free)
    }

    @Test func storeKitReadsConfirmProAndTheHoldDoesNot() async throws {
        let store = try Store()
        store.answer = Self.subscribed
        let subscription = store.make()
        await subscription.refresh()
        let first = store.defaults.object(forKey: Subscription.proConfirmedAtKey) as? Date
        #expect(first == store.now)

        // Offline a day later: held, and the date stays where StoreKit left it.
        store.now += 86_400
        store.answer = Self.offline
        await subscription.refresh()
        #expect(subscription.plan == .pro)
        let held = store.defaults.object(forKey: Subscription.proConfirmedAtKey) as? Date
        #expect(held == first)

        // Still offline past three days from StoreKit's word: the hold ends.
        store.now += Subscription.offlineHold
        await subscription.refresh()
        #expect(subscription.plan == .lapsed)
    }

    @Test func billingRetryConfirmsPro() async throws {
        let store = try Store()
        store.answer = Entitlements(active: false, everSubscribed: true, renewal: .inBillingRetry)
        let subscription = store.make()
        await subscription.refresh()
        let confirmed = store.defaults.object(forKey: Subscription.proConfirmedAtKey) as? Date
        #expect(confirmed == store.now)
    }

    @Test func aPurchaseJustMadeConfirmsPro() async throws {
        let store = try Store()
        let subscription = store.make()
        await subscription.purchased(bought(expiresIn: 30 * 86_400, from: store.now))
        let confirmed = store.defaults.object(forKey: Subscription.proConfirmedAtKey) as? Date
        #expect(confirmed == store.now)
    }

    @Test func theHoldSurvivesARelaunch() async throws {
        let store = try Store()
        store.answer = Self.subscribed
        await store.make().refresh()
        // Next launch, a day later, with no signal.
        store.now += 86_400
        store.answer = Self.offline
        let relaunched = store.make()
        await relaunched.refresh()
        #expect(relaunched.plan == .pro)
    }

    @Test func thePaymentIssueIsKeptAndCleared() async throws {
        let store = try Store()
        store.answer = Entitlements(active: false, everSubscribed: true, renewal: .inBillingRetry)
        let subscription = store.make()
        await subscription.refresh()
        #expect(subscription.plan == .pro)
        #expect(subscription.paymentIssue)
        #expect(store.defaults.bool(forKey: Subscription.paymentIssueKey))

        // Next launch, before StoreKit answers: the banner shows at once.
        store.holds = true
        let relaunched = store.make()
        #expect(relaunched.paymentIssue)
        #expect(relaunched.plan == .pro)
        store.holds = false

        // The payment is fixed in the App Store: the next read clears it.
        store.answer = Self.subscribed
        await subscription.refresh()
        #expect(!subscription.paymentIssue)
        #expect(!store.defaults.bool(forKey: Subscription.paymentIssueKey))
    }

    @Test func billingRetryEndingLapses() async throws {
        let store = try Store()
        store.answer = Entitlements(active: false, everSubscribed: true, renewal: .inBillingRetry)
        let subscription = store.make()
        await subscription.refresh()
        store.answer = Self.expired
        await subscription.refresh()
        #expect(subscription.plan == .lapsed)
        #expect(!subscription.paymentIssue)
    }

    @Test func aLateAnswerDoesNotOverwriteANewerPaymentIssue() async throws {
        let store = try Store()
        store.holds = true
        let subscription = store.make()
        let older = Task { await subscription.refresh() }
        while store.held.count < 1 { await Task.yield() }
        let newer = Task { await subscription.refresh() }
        while store.held.count < 2 { await Task.yield() }
        let retrying = Entitlements(active: false, everSubscribed: true, renewal: .inBillingRetry)
        store.held[1].resume(returning: retrying)
        await newer.value
        store.held[0].resume(returning: Self.subscribed)
        await older.value
        #expect(subscription.paymentIssue)
    }

    @Test func needsPaymentFixIsProWithAPaymentIssue() {
        #expect(Access(plan: .pro, clientCount: 40, paymentIssue: true).needsPaymentFix)
        #expect(!Access(plan: .pro, clientCount: 40).needsPaymentFix)
        #expect(!Access(plan: .lapsed, clientCount: 40, paymentIssue: true).needsPaymentFix)
        #expect(!Access(plan: .free, clientCount: 3, paymentIssue: true).needsPaymentFix)
        // Pro is Pro: nothing else changes.
        let fixing = Access(plan: .pro, clientCount: 40, paymentIssue: true)
        #expect(fixing.tier == .pro)
        #expect(fixing.canUseProFeatures)
    }

    @Test func settingsSaysThePaymentProblem() {
        let fixing = Access(plan: .pro, clientCount: 40, paymentIssue: true)
        #expect(ProSettingsSection.title(for: fixing) == "Payment problem")
        #expect(ProSettingsSection.message(for: fixing) == ProStatusBanner.paymentMessage)
        #expect(ProStatusBanner.paymentMessage.contains("Update your payment method"))
    }

    @Test func renewalFromTheAppStoresStatuses() {
        typealias Status = Subscription.Status
        let pro = Subscription.productID
        #expect(Subscription.renewal(from: nil) == .unknown)
        #expect(Subscription.renewal(from: []) == .unknown)
        let forged = [Status(verified: false, productID: pro, state: .subscribed)]
        #expect(Subscription.renewal(from: forged) == .unknown)
        let other = [Status(verified: true, productID: "Scoops.PlowR.other", state: .subscribed)]
        #expect(Subscription.renewal(from: other) == .unknown)
        let retry = [Status(verified: true, productID: pro, state: .inBillingRetry)]
        #expect(Subscription.renewal(from: retry) == .inBillingRetry)
        let shared = [Status(verified: true, productID: pro, state: .expired),
                      Status(verified: true, productID: pro, state: .subscribed)]
        #expect(Subscription.renewal(from: shared) == .subscribed)
        #expect(Subscription.renewal(.inBillingRetryPeriod) == .inBillingRetry)
        #expect(Subscription.renewal(.inGracePeriod) == .inGracePeriod)
        #expect(Subscription.renewal(.revoked) == .revoked)
    }
}
