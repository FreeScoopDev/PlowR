import Foundation

/// What the Dashboard puts first (Joe, 2026-10-11: today first). Which route
/// leads the day, and what needs the business's attention, in the order it
/// matters. Kept out of the view so the choices are tested.
enum DashboardToday {
    /// The route that leads Today: of the routes the plan lets the business
    /// start (`canStart`, Access.canStartRoute), the one run most recently
    /// (crews repeat their routes), or the newest when none has been run.
    /// When the plan allows none (read only), the same choice among all, so
    /// the card still shows the day's route. Nil with no routes.
    static func leadRoute(_ routes: [PlowRoute], lastRuns: [String: Date],
                          canStart: (PlowRoute) -> Bool = { _ in true }) -> PlowRoute? {
        let startable = routes.filter(canStart)
        return mostRecent(startable.isEmpty ? routes : startable, lastRuns: lastRuns)
    }

    private static func mostRecent(_ routes: [PlowRoute], lastRuns: [String: Date]) -> PlowRoute? {
        routes.max { a, b in
            let ra = lastRuns[a.id.uuidString], rb = lastRuns[b.id.uuidString]
            switch (ra, rb) {
            case let (x?, y?): return x < y
            case (nil, _?): return true
            case (_?, nil): return false
            case (nil, nil): return a.createdAt < b.createdAt
            }
        }
    }

    /// Where the lead route stands today, which decides its button.
    enum LeadState: Equatable {
        /// Not run today: Start Route.
        case ready
        /// Run today and stopped part-way: so many of how many done.
        case partlyDone(done: Int, total: Int)
        /// Run today, every stop done.
        case doneToday
        /// The plan doesn't let this route start (free tier, read only).
        case locked
    }

    static func leadState(done: Int, total: Int, isDone: Bool, lastRun: Date?, canStart: Bool,
                          now: Date = .now, calendar: Calendar = .current) -> LeadState {
        if let lastRun, calendar.isDate(lastRun, inSameDayAs: now), done > 0 {
            return isDone ? .doneToday : .partlyDone(done: done, total: total)
        }
        return canStart ? .ready : .locked
    }

    /// The things waiting, in order, leaving out any with nothing in it.
    static func attention(overdue: (count: Int, amount: Double),
                          paymentsDue: (count: Int, amount: Double),
                          unbilled: WorkBilling.Summary? = nil,
                          readyToSend: (count: Int, amount: Double),
                          crewJobs: Int = 0, followUps: Int, billedTwice: Int, revisedTwice: Int, overpaid: Int) -> [DashboardAttention] {
        let all = [
            DashboardAttention(kind: .overdue, count: overdue.count, amount: overdue.amount),
            DashboardAttention(kind: .paymentsDue, count: paymentsDue.count, amount: paymentsDue.amount),
            // Shown only with money in it: work worth $0 has nothing to bill.
            DashboardAttention(kind: .unbilledWork, count: unbilled?.hasWork == true ? unbilled?.clients ?? 0 : 0,
                               amount: unbilled?.amount, unbilled: unbilled),
            DashboardAttention(kind: .readyToSend, count: readyToSend.count, amount: readyToSend.amount),
            DashboardAttention(kind: .crewWork, count: crewJobs, amount: nil),
            DashboardAttention(kind: .followUps, count: followUps, amount: nil),
            DashboardAttention(kind: .billedTwice, count: billedTwice, amount: nil),
            DashboardAttention(kind: .revisedTwice, count: revisedTwice, amount: nil),
            DashboardAttention(kind: .overpaid, count: overpaid, amount: nil)
        ]
        return all.filter { $0.count > 0 }
    }
}

/// One thing waiting on the business, with how many and how much.
struct DashboardAttention: Identifiable, Equatable {
    enum Kind: Int, CaseIterable {
        // In the order shown: money late first, then money to bill, then
        // helpers' jobs to look at, which may be too, then
        // money to chase, then records to check. Work not billed yet is
        // money to bill too, after the contract payments due.
        case overdue, paymentsDue, unbilledWork, readyToSend, crewWork, followUps, billedTwice, revisedTwice, overpaid
    }
    let kind: Kind
    let count: Int
    let amount: Double?
    /// For `.unbilledWork`: all the work not billed yet (WorkBilling.summary).
    var unbilled: WorkBilling.Summary?
    var id: Kind { kind }

    var title: String {
        switch kind {
        case .overdue: count == 1 ? "1 invoice overdue" : "\(count) invoices overdue"
        case .paymentsDue: count == 1 ? "1 contract payment due" : "\(count) contract payments due"
        case .unbilledWork:
            // "$1,240.00 not billed · 6 clients", "· before tax" when any invoice will charge tax.
            Money.text(amount ?? 0) + " not billed · " + (count == 1 ? "1 client" : "\(count) clients")
                + (unbilled?.beforeTax == true ? " · before tax" : "")
        case .readyToSend: count == 1 ? "1 invoice ready to send" : "\(count) invoices ready to send"
        case .crewWork: count == 1 ? "1 crew job needs a look" : "\(count) crew jobs need a look"
        case .followUps: count == 1 ? "1 quote to follow up" : "\(count) quotes to follow up"
        case .billedTwice: count == 1 ? "1 contract payment billed twice" : "\(count) contract payments billed twice"
        case .revisedTwice: count == 1 ? "1 invoice revised twice" : "\(count) invoices revised twice"
        case .overpaid: count == 1 ? "1 invoice paid more than its total" : "\(count) invoices paid more than their total"
        }
    }

    /// The line under the title, when the kind has its own: unbilled work's
    /// jobs that need services ("2 jobs need services").
    var detail: String? {
        kind == .unbilledWork ? unbilled?.needsServicesText : nil
    }
}
