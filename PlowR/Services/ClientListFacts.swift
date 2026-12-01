import Foundation

/// How the Clients list sorts. Its raw value is the menu's label and what's
/// kept in preferences (`ClientListPrefs`).
enum ClientSortOption: String, CaseIterable {
    case name        = "Name"
    case lastService = "Last Service"
    case mostVisits  = "Most Visits"
}

/// Which clients the Clients list shows. Its raw value is the menu's label
/// and what's kept in preferences (`ClientListPrefs`).
enum ClientFilterOption: String, CaseIterable {
    case all       = "All"
    case hasVisits = "Has Visits"
    case noHistory = "No History"
    /// A balance above zero (`ClientMoney`).
    case owesMoney = "Owes Money"
}

/// What each client owes and whether any of it is late, worked out in one
/// pass over the business's documents instead of a scan of every document
/// for every row. The same rules as a client's own figures: `Payments.owed`
/// over the client's documents, overdue as `invoiceStatus == .overdue`.
enum ClientMoney {
    struct Figures: Equatable {
        var owed: Double
        var isOverdue: Bool
    }

    /// A client with no documents.
    static let none = Figures(owed: 0, isOverdue: false)

    /// Client ID to figures, for the business's documents (another
    /// business's are left out). A client with no documents isn't listed:
    /// read it as `none`.
    static func byClient(_ documents: [Proposal], operatorID: String, now: Date = .now) -> [String: Figures] {
        var grouped: [String: [Proposal]] = [:]
        var overdue: Set<String> = []
        for document in documents where counts(document, operatorID: operatorID) {
            grouped[document.clientID, default: []].append(document)
            if document.invoiceStatus(now: now) == .overdue { overdue.insert(document.clientID) }
        }
        var figures: [String: Figures] = [:]
        for (clientID, theirs) in grouped {
            figures[clientID] = Figures(owed: Payments.owed(theirs), isOverdue: overdue.contains(clientID))
        }
        return figures
    }

    /// Whether `document` counts toward a client's figures for the business
    /// `operatorID`: only that business's documents do. The one rule for a
    /// client's balance, so the Clients list, the client page and Client
    /// Stats show the same number.
    static func counts(_ document: Proposal, operatorID: String) -> Bool {
        document.operatorID == operatorID
    }

    /// `clientID`'s documents among `documents` that count (`counts`).
    static func documents(of clientID: String, operatorID: String, in documents: [Proposal]) -> [Proposal] {
        documents.filter { $0.clientID == clientID && counts($0, operatorID: operatorID) }
    }

    /// `clientID`'s invoices that count: the client page's invoices.
    static func invoices(of clientID: String, operatorID: String, in documents: [Proposal]) -> [Proposal] {
        self.documents(of: clientID, operatorID: operatorID, in: documents).filter { $0.isInvoice }
    }

    /// What `clientID` owes the business `operatorID`: the same figure as
    /// `byClient`'s, for one client.
    static func owed(by clientID: String, operatorID: String, in documents: [Proposal]) -> Double {
        Payments.owed(self.documents(of: clientID, operatorID: operatorID, in: documents))
    }

    /// The figures for `clientID` in `figures`.
    static func figures(for clientID: String, in figures: [String: Figures]) -> Figures {
        figures[clientID] ?? none
    }
}

/// The Clients list's last figures and what they were worked out from, so a
/// redraw (a keystroke, a scroll) with no document changed doesn't go over
/// the documents again. Not observed: it only saves work. `dataVersion`
/// counts the database's saves and synced changes, as the route screen's
/// `MainButtonMemo` does.
@MainActor
final class ClientMoneyMemo {
    struct Key: Hashable {
        var operatorID: String
        var documentCount: Int
        /// An invoice turns overdue with the day, with nothing saved.
        var day: Date
        var dataVersion: Int
    }

    private var last: (key: Key, figures: [String: ClientMoney.Figures])?
    /// How many times the figures were worked out (for tests).
    private(set) var computed = 0

    func figures(for key: Key, compute: () -> [String: ClientMoney.Figures]) -> [String: ClientMoney.Figures] {
        if let last, last.key == key { return last.figures }
        let figures = compute()
        computed += 1
        last = (key, figures)
        return figures
    }
}

/// The Clients list's search waits for typing to stop before filtering, so
/// a long list isn't filtered on every keystroke. Clearing it applies at
/// once. What matches is `ClientSearch.filter`'s rule, unchanged.
enum ClientListSearch {
    /// How long after the last keystroke the list filters.
    static let delay: Duration = .milliseconds(250)

    /// The search to apply for `typed`, after `sleep(delay)`; nil when the
    /// wait was cancelled (more was typed). No search applies at once.
    static func settled(_ typed: String, sleep: (Duration) async throws -> Void) async -> String? {
        if ClientSearch.words(typed).isEmpty { return typed }
        do { try await sleep(delay) } catch { return nil }
        return typed
    }
}

/// The Clients list's sort, filter and tag, kept between launches in
/// standard preferences (Delete Account & Data clears them with the rest).
enum ClientListPrefs {
    static let sortKey = "clientListSort"
    static let filterKey = "clientListFilter"
    static let tagKey = "clientListTag"

    struct Choice: Equatable {
        var sort: ClientSortOption
        var filter: ClientFilterOption
        var tag: String?
    }

    /// The tag filter in force: the kept one while some client still has
    /// it, otherwise none.
    static func tag(_ stored: String, among available: [String]) -> String? {
        stored.isEmpty || !available.contains(stored) ? nil : stored
    }

    /// What `defaults` holds, read as the list reads it: an unknown value
    /// is the default.
    static func load(from defaults: UserDefaults, availableTags: [String]) -> Choice {
        Choice(sort: defaults.string(forKey: sortKey).flatMap { ClientSortOption(rawValue: $0) } ?? .name,
               filter: defaults.string(forKey: filterKey).flatMap { ClientFilterOption(rawValue: $0) } ?? .all,
               tag: tag(defaults.string(forKey: tagKey) ?? "", among: availableTags))
    }
}
