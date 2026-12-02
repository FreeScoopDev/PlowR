import Foundation
import SwiftData

/// A new business's first minutes (Joe, 2026-10-11: a short setup, then a
/// checklist). Setup is three skippable steps (the business, what it does,
/// its sales tax), a word on alerts and location, and what's free and what
/// Pro adds. The Dashboard's Get Started card follows until its steps are
/// done or it's hidden.
enum FirstRun {
    /// Setup is for a new business only: no profile, no clients, and it
    /// hasn't been through setup on this device. Anyone already using PlowR
    /// (a profile or a client, here or synced from another device) never
    /// sees it.
    static func needsSetup(hasProfile: Bool, clientCount: Int, completed: Bool) -> Bool {
        !completed && !hasProfile && clientCount == 0
    }

    /// `needsSetup` for `operatorID`: another business's records on the
    /// device don't count.
    static func needsSetup(profiles: [BusinessProfile], clients: [Client], operatorID: String,
                           completed: Bool) -> Bool {
        needsSetup(hasProfile: profiles.contains { $0.operatorID == operatorID },
                   clientCount: clients.filter { $0.operatorID == operatorID }.count,
                   completed: completed)
    }

    /// The Get Started card is for a business that went through setup on
    /// this device, until its steps are done or it's hidden: someone who
    /// has used PlowR for a year, without a business name or invoices sent
    /// from it, isn't told to "get started" after an update.
    static func showsChecklist(completedSetup: Bool, hidden: Bool, checklist: Checklist) -> Bool {
        completedSetup && !hidden && !checklist.isComplete
    }

    /// Settings' Show Get Started: offered while the card is hidden and would
    /// otherwise show (setup done here, steps left). Hide is one tap, so it
    /// needs a way back.
    static func offersShowAgain(completedSetup: Bool, hidden: Bool, checklist: Checklist) -> Bool {
        hidden && showsChecklist(completedSetup: completedSetup, hidden: false, checklist: checklist)
    }

    /// Whether the business hid the card. Home reads it when drawing, on
    /// appearing and when Settings closes (where Show Get Started clears it).
    static func isChecklistHidden(operatorID: String, defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: checklistHiddenKey(operatorID))
    }

    /// Home's Hide: the card goes until Settings' Show Get Started.
    static func hideChecklist(operatorID: String, defaults: UserDefaults = .standard) {
        defaults.set(true, forKey: checklistHiddenKey(operatorID))
    }

    /// Show Get Started: the card comes back on Home.
    static func showChecklistAgain(operatorID: String, defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: checklistHiddenKey(operatorID))
    }

    /// How setup ends.
    enum Exit {
        /// Finish (or Not Now): what was answered is saved.
        case finished(Answers)
        /// Restore from a Backup File, once a restore worked: whatever was
        /// typed on screen is dropped, and nothing of setup's is saved (no
        /// standard services, payment methods, profile or tax rate): the
        /// backup brought the business's own.
        case restoredFromBackup(discarding: Answers)
    }

    /// The one way out of setup, for both of its ends.
    @MainActor
    static func leave(_ exit: Exit, operatorID: String, in context: ModelContext, defaults: UserDefaults = .standard) {
        switch exit {
        case .finished(let answers):
            save(answers, operatorID: operatorID, in: context, defaults: defaults)
            defaults.set(true, forKey: completedKey(operatorID))
        case .restoredFromBackup:
            finishByRestore(operatorID: operatorID, defaults: defaults)
        }
    }

    /// Setup's Restore from a Backup File, once a restore worked: setup is
    /// done (so it doesn't come back, even for a backup with no clients or
    /// profile), and the Get Started card, which is for a new business,
    /// stays hidden (Settings' Show Get Started brings it back). Nothing of
    /// setup's own is saved: no standard services, no payment methods.
    static func finishByRestore(operatorID: String, defaults: UserDefaults = .standard) {
        defaults.set(true, forKey: completedKey(operatorID))
        hideChecklist(operatorID: operatorID, defaults: defaults)
    }

    /// What setup made on this install, by id: its standard services, and
    /// the profile if setup made it (not one it found). Device-only, in
    /// standard preferences (Delete Account & Data's wipe clears it).
    /// Businesses set up before it was kept have none, and get no Start Fresh.
    nonisolated struct SetupMade: Equatable, Sendable {
        var services: Set<UUID> = []
        var profile: UUID?
        /// When setup finished here. None (a record from before it was
        /// kept) counts as long ago.
        var finishedAt: Date?

        /// How long after setup Start Fresh is offered: past that, what
        /// setup made may be in use on another device.
        static let freshFor: TimeInterval = 24 * 60 * 60

        /// Setup finished here under `freshFor` ago, and, with iCloud in use
        /// (an account and sync on here), the last successful import ended
        /// after it: what iCloud had is here, so the app's emptiness is real.
        func isFresh(now: Date, iCloudInUse: Bool, lastImport: Date?) -> Bool {
            guard let finishedAt, now.timeIntervalSince(finishedAt) < Self.freshFor else { return false }
            return !iCloudInUse || (lastImport.map { $0 > finishedAt } ?? false)
        }

        var isEmpty: Bool { services.isEmpty && profile == nil }

        static func key(_ operatorID: String) -> String { "setupMade.\(operatorID)" }

        static func read(operatorID: String, defaults: UserDefaults) -> SetupMade {
            let stored = defaults.dictionary(forKey: key(operatorID)) ?? [:]
            return SetupMade(services: Set(((stored["services"] as? [String]) ?? []).compactMap { UUID(uuidString: $0) }),
                             profile: (stored["profile"] as? String).flatMap { UUID(uuidString: $0) },
                             finishedAt: stored["finishedAt"] as? Date)
        }

        func write(operatorID: String, defaults: UserDefaults) {
            guard !isEmpty else { return defaults.removeObject(forKey: Self.key(operatorID)) }
            var stored: [String: Any] = ["services": services.map(\.uuidString).sorted()]
            if let profile { stored["profile"] = profile.uuidString }
            if let finishedAt { stored["finishedAt"] = finishedAt }
            defaults.set(stored, forKey: Self.key(operatorID))
        }

        static func clear(operatorID: String, defaults: UserDefaults) {
            defaults.removeObject(forKey: key(operatorID))
        }
    }

    /// Per business, in standard preferences (Delete Account & Data clears them).
    static func completedKey(_ operatorID: String) -> String { "setupCompleted.\(operatorID)" }
    static func checklistHiddenKey(_ operatorID: String) -> String { "getStartedHidden.\(operatorID)" }

    /// What setup collected. Nothing is required: a step skipped leaves its
    /// part as it was.
    struct Answers: Equatable {
        var companyName = ""
        /// The business's mailing address, for its documents (optional).
        var address = ""
        var logoData: Data?
        /// Standard service categories to add (ServiceCatalog.standardCategories' keys).
        var categories: Set<String> = []
        /// As typed; read with Proposal.readTaxRate.
        var taxRate = ""
    }

    /// The setup steps that take answers.
    enum Part: Hashable, CaseIterable { case business, services, tax }

    /// What Finish saves: the answers, less every part skipped. Skip keeps
    /// what was typed on screen (Back shows it, and Continue on that step
    /// takes the skip back), but a step left skipped saves nothing.
    static func toSave(_ answers: Answers, skipped: Set<Part>) -> Answers {
        var saved = answers
        if skipped.contains(.business) {
            saved.companyName = ""
            saved.address = ""
            saved.logoData = nil
        }
        if skipped.contains(.services) { saved.categories = [] }
        if skipped.contains(.tax) { saved.taxRate = "" }
        return saved
    }

    /// Saves the answers: the business profile (made if there's none),
    /// the chosen standard services, the default tax rate. What it made on
    /// this install (the services, the profile if it made it) is recorded
    /// (`SetupMade`), so Start Fresh can replace exactly that.
    @MainActor
    static func save(_ answers: Answers, operatorID: String, in context: ModelContext,
                     defaults: UserDefaults = .standard, now: Date = .now) {
        var made = SetupMade.read(operatorID: operatorID, defaults: defaults)
        made.finishedAt = now
        let profiles = (try? context.fetch(FetchDescriptor<BusinessProfile>())) ?? []
        let name = answers.companyName.trimmingCharacters(in: .whitespacesAndNewlines)
        let address = answers.address.trimmingCharacters(in: .whitespacesAndNewlines)
        let rate = Proposal.readTaxRate(answers.taxRate) ?? 0
        // Nothing given, nothing made: an empty profile could stand in for
        // a real one still on its way from iCloud (BusinessProfiles).
        if !name.isEmpty || !address.isEmpty || answers.logoData != nil || rate > 0 {
            let profile = BusinessProfiles.current(profiles, operatorID: operatorID) ?? {
                let new = BusinessProfile(operatorID: operatorID)
                context.insert(new)
                made.profile = new.id
                return new
            }()
            // Only what's empty: a profile that arrived from iCloud while
            // setup was open keeps what it had.
            if !name.isEmpty && profile.companyName.isEmpty { profile.companyName = name }
            if !address.isEmpty && profile.address.isEmpty { profile.address = address }
            if let logo = answers.logoData, profile.logoData == nil { profile.logoData = logo }
            if rate > 0 && profile.defaultTaxRate == 0 { profile.defaultTaxRate = rate }
        }
        let existing = (try? context.fetch(FetchDescriptor<ServiceItem>())) ?? []
        for category in ServiceCatalog.standardCategories where answers.categories.contains(category.key) {
            let current = (try? context.fetch(FetchDescriptor<ServiceItem>())) ?? existing
            let added = ServiceCatalog.addStandard(category, operatorID: operatorID, existing: current, to: context)
            made.services.formUnion(added.map(\.id))
        }
        try? context.save()
        made.write(operatorID: operatorID, defaults: defaults)
    }

    /// The Get Started card's steps, each done or not.
    struct Checklist: Equatable {
        var profileDone: Bool
        var clientAdded: Bool
        var routeMade: Bool
        var invoiceSent: Bool
        /// Notifications not yet asked about: offered as a step.
        var alertsUndecided: Bool

        var isComplete: Bool { profileDone && clientAdded && routeMade && invoiceSent && !alertsUndecided }
        var doneCount: Int { [profileDone, clientAdded, routeMade, invoiceSent].filter { $0 }.count }
    }

    /// `operatorID`'s steps, read from the store: for a screen with no
    /// queries of its own (Settings), the same as Home's card works out.
    @MainActor
    static func checklist(operatorID: String, in context: ModelContext, alertsUndecided: Bool) -> Checklist {
        let profiles = (try? context.fetch(FetchDescriptor<BusinessProfile>())) ?? []
        let clients = (try? context.fetch(FetchDescriptor<Client>(predicate: #Predicate { $0.operatorID == operatorID })))
            ?? []
        let routes = (try? context.fetch(FetchDescriptor<PlowRoute>(predicate: #Predicate { $0.operatorID == operatorID })))
            ?? []
        let documents = (try? context.fetch(FetchDescriptor<Proposal>(predicate: #Predicate { $0.operatorID == operatorID })))
            ?? []
        return checklist(profile: BusinessProfiles.current(profiles, operatorID: operatorID), clients: clients,
                         routes: routes, documents: documents, alertsUndecided: alertsUndecided)
    }

    /// The steps from the business's records, sample data left out
    /// (SampleData.realRecords): it never ticks a step off.
    static func checklist(profile: BusinessProfile?, clients: [Client], routes: [PlowRoute], documents: [Proposal],
                          alertsUndecided: Bool) -> Checklist {
        let real = SampleData.realRecords(clients: clients, routes: routes, documents: documents)
        return checklist(profile: profile, clients: real.clients.count, routes: real.routes.count,
                         documents: real.documents, alertsUndecided: alertsUndecided)
    }

    static func checklist(profile: BusinessProfile?, clients: Int, routes: Int, documents: [Proposal],
                          alertsUndecided: Bool) -> Checklist {
        Checklist(profileDone: !(profile?.companyName ?? "").isEmpty,
                  clientAdded: clients > 0,
                  routeMade: routes > 0,
                  invoiceSent: documents.contains { $0.isInvoice && $0.invoiceSentAt != nil },
                  alertsUndecided: alertsUndecided)
    }
}
