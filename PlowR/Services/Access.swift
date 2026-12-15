import Foundation

/// What a business may do on its plan (PlowR Pro). The only place the rules
/// live: every screen, Siri action, link and import that adds, reports or runs
/// a route asks this, so they can't drift apart.
///
/// - Pro (the free trial, paid, Apple's billing grace period, billing retry,
///   or `Subscription`'s offline hold while the App Store can't be asked):
///   everything. In grace or billing retry a renewal charge is failing, and
///   PlowR asks for the payment to be fixed (`needsPaymentFix`); Pro is Pro.
/// - Free (never subscribed, or cancelled with 10 clients or fewer): up to
///   10 clients and one route; documents carry "Made with PlowR"; none of the
///   Pro tools.
/// - Read only (cancelled with more than 10 clients): everything stays there
///   to see and export, and payments can still be recorded on invoices
///   already made. Nothing new, no reports, no routes. Subscribing again
///   picks up exactly where they left off.
///
/// Nothing is ever deleted or hidden because of the plan.
struct Access: Equatable {
    enum Plan: String {
        /// Subscribed now: the trial, paid, Apple's billing grace period or
        /// billing retry; or held while the App Store can't be asked.
        case pro
        /// Never subscribed.
        case free
        /// Subscribed before, not now.
        case lapsed
    }

    enum Tier: Equatable {
        case pro, free, readOnly
    }

    static let freeClientLimit = 10
    /// Crew members a business on Pro can share its routes with.
    static let crewLimit = 5

    let plan: Plan
    /// Clients counted against the free limit (`countedClients`).
    let clientCount: Int
    /// A renewal charge is failing (`Subscription.paymentIssue`).
    let paymentIssue: Bool
    /// A crew member's device, running a business's shared routes. It never
    /// shows money (`seesMoney`). Every business's device: false.
    let isCrewDevice: Bool

    init(plan: Plan, clientCount: Int, paymentIssue: Bool = false, isCrewDevice: Bool = false) {
        self.plan = plan
        self.clientCount = clientCount
        self.paymentIssue = paymentIssue
        self.isCrewDevice = isCrewDevice
    }

    /// From the business's clients (all on the device; only theirs count).
    init(plan: Plan, clients: [Client], operatorID: String, paymentIssue: Bool = false) {
        self.init(plan: plan, clientCount: Self.countedClients(clients, operatorID: operatorID),
                  paymentIssue: paymentIssue)
    }

    var tier: Tier {
        switch plan {
        case .pro: .pro
        case .free: .free
        case .lapsed: clientCount <= Self.freeClientLimit ? .free : .readOnly
        }
    }

    /// Pro, but the App Store couldn't charge the renewal: PlowR asks for the
    /// payment method to be updated. Nothing else changes.
    var needsPaymentFix: Bool { plan == .pro && paymentIssue }

    /// Cancelled, and small enough for the free tier: PlowR tells them so.
    var isFreeAfterCancelling: Bool { plan == .lapsed && tier == .free }

    var canAddClient: Bool {
        switch tier {
        case .pro: true
        case .free: clientCount < Self.freeClientLimit
        case .readOnly: false
        }
    }

    /// Changing what's there: clients, visits, work, documents, routes.
    var canEdit: Bool { tier != .readOnly }

    /// A new route for this business, given the routes on the device (any
    /// business's: only this one's count).
    func canCreateRoute(routes: [PlowRoute], operatorID: String) -> Bool {
        switch tier {
        case .pro: true
        case .free: !routes.contains { $0.operatorID == operatorID }
        case .readOnly: false
        }
    }

    /// Starting a route. On the free tier only one runs: the oldest, so a
    /// business that cancelled with several keeps the first it made, and
    /// none is deleted to get there.
    func canStartRoute(_ route: PlowRoute, among routes: [PlowRoute], operatorID: String) -> Bool {
        switch tier {
        case .pro: true
        case .free: Self.freeRoute(in: routes, operatorID: operatorID)?.id == route.id
        case .readOnly: false
        }
    }

    /// Invoices, proposals and contracts as PDFs, to share or print.
    var canMakeDocuments: Bool { tier != .readOnly }

    /// Making or sharing one existing document's PDF. Read only, only an
    /// invoice with money still owed: it's how the business gets paid, and
    /// that's never locked (Joe, 2026-10-09). Proposals, contracts, paid
    /// invoices and reports wait for a subscription.
    func canShareDocument(isInvoice: Bool, owed: Double) -> Bool {
        canMakeDocuments || (isInvoice && owed > Payments.tolerance)
    }

    /// The Service Report, storm tools, Import Clients and the Request Link.
    var canUseProFeatures: Bool { tier == .pro }

    /// PlowR's line on documents: on every one PlowR Pro didn't make. Read
    /// only, the invoices still shared carry it too.
    var showsMadeWithPlowR: Bool { tier != .pro }

    /// Sharing routes with crew (inviting, and crew starting a route): Pro
    /// only. A business whose plan ends keeps its crew, paused.
    var canShareWithCrew: Bool { tier == .pro }

    /// One more crew member, with `memberCount` already sharing: Pro, and
    /// under `crewLimit`.
    func canAddCrewMember(memberCount: Int) -> Bool {
        canShareWithCrew && memberCount < Self.crewLimit
    }

    /// Prices, invoices, payments and every other amount: a business sees
    /// them, a crew device never does.
    var seesMoney: Bool { !isCrewDevice }

    /// The route the free tier runs: this business's oldest, ties broken by
    /// ID so every device picks the same one.
    static func freeRoute(in routes: [PlowRoute], operatorID: String) -> PlowRoute? {
        routes.filter { $0.operatorID == operatorID }.min { a, b in
            a.createdAt != b.createdAt ? a.createdAt < b.createdAt : a.id.uuidString < b.id.uuidString
        }
    }

    /// Whether a client counts against the free limit: every active one,
    /// leads (lost ones too) included. Marking a client inactive is the one
    /// way to free a place, and marking them active again is gated
    /// (`ProGate.bringBack`). A lost lead used to be left out, but booking
    /// work for one doesn't clear "lost", so it was a way past the limit
    /// (critic, 2026-10-10).
    static func counts(_ client: Client) -> Bool { client.isActive }

    /// The clients counted against the free limit.
    static func countedClients(_ clients: [Client], operatorID: String) -> Int {
        clients.count { $0.operatorID == operatorID && counts($0) }
    }
}
