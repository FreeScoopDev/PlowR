import Foundation
import SwiftData

/// A business has one profile. Two devices can each make one before iCloud
/// brings the other's (a new phone set up before its first sync, Business
/// Profile saved on both): every screen then picked whichever came first in
/// an unsorted list, so devices could disagree, and invoices could take an
/// empty name and a 0% tax rate. `current` picks the same one everywhere;
/// `mergeDuplicates` folds the others into it.
enum BusinessProfiles {
    /// The business's profile: the same record on every device (lowest ID).
    nonisolated static func current(_ profiles: [BusinessProfile], operatorID: String) -> BusinessProfile? {
        profiles.filter { $0.operatorID == operatorID }.min { $0.id.uuidString < $1.id.uuidString }
    }

    /// Folds a business's extra profiles into `current`: whatever the
    /// survivor lacks (a name, a logo, a tax rate, details) is taken from
    /// the others, then they're deleted. Returns how many were removed.
    @discardableResult
    static func mergeDuplicates(in context: ModelContext) -> Int {
        guard let all = try? context.fetch(FetchDescriptor<BusinessProfile>()) else { return 0 }
        var removed = 0
        for operatorID in Set(all.map(\.operatorID)) {
            guard let keep = current(all, operatorID: operatorID) else { continue }
            for extra in all where extra.operatorID == operatorID && extra !== keep {
                fill(keep, from: extra)
                context.delete(extra)
                removed += 1
            }
        }
        if removed > 0 { try? context.save() }
        return removed
    }

    /// Business Profile's Save: a logo picked (already shrunk) replaces the
    /// profile's; Remove Logo clears it. Otherwise it's left as it is: a
    /// logo the form couldn't show (`data` nil without a removal) isn't erased.
    static func setLogo(_ data: Data?, removed: Bool, on profile: BusinessProfile) {
        if removed {
            profile.logoData = nil
        } else if let data {
            profile.logoData = data
        }
    }

    /// Fills `keep`'s empty fields from `other`; nothing `keep` has is lost.
    nonisolated static func fill(_ keep: BusinessProfile, from other: BusinessProfile) {
        func text(_ path: ReferenceWritableKeyPath<BusinessProfile, String>) {
            if keep[keyPath: path].isEmpty { keep[keyPath: path] = other[keyPath: path] }
        }
        text(\.companyName); text(\.phone); text(\.email); text(\.tagline)
        text(\.licenseNumber); text(\.taxNumber); text(\.defaultDisclaimer); text(\.requestWelcome)
        text(\.address)
        // nil is "never chosen": a choice made on the other device counts.
        if keep.paymentTermsDays == nil { keep.paymentTermsDays = other.paymentTermsDays }
        if keep.seasonStartMonth == 0 { keep.seasonStartMonth = other.seasonStartMonth }
        if keep.logoData == nil { keep.logoData = other.logoData }
        if keep.defaultTaxRate == 0 { keep.defaultTaxRate = other.defaultTaxRate }
        if keep.accentColorHex == PlowRColor.navyHex { keep.accentColorHex = other.accentColorHex }
        for reason in other.customVisitReasons where !keep.customVisitReasons.contains(reason) {
            keep.customVisitReasons.append(reason)
        }
        if !keep.requestServicesChosen && other.requestServicesChosen {
            keep.requestServices = other.requestServices
            keep.requestServicesChosen = true
        }
    }

    /// The month a season starts, 1–12, or 0 (not set) for anything else a
    /// sync or an older build could leave.
    static func seasonStartMonth(_ profile: BusinessProfile) -> Int {
        (1...12).contains(profile.seasonStartMonth) ? profile.seasonStartMonth : 0
    }

    /// The Season Starts picker's twelve months, January first, named in
    /// `locale`'s language. Always the Gregorian calendar: a region using
    /// another (a 13-month one, say) would otherwise get months that don't
    /// match the 1–12 stored.
    static func seasonMonthNames(locale: Locale = .current) -> [String] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = locale
        return calendar.standaloneMonthSymbols
    }
}
