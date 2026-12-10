import Foundation
import SwiftData

/// What a job photo shows, on top of Before or After: a photo of damage or
/// of a blocked drive is neither. A fixed list (Joe, 2026-12-10), optional,
/// and never asked for while taking a photo.
///
/// Stored in `StopPhoto.caption` as the word itself, so there is no new field
/// to deploy and an older PlowR shows it as the photo's Caption. Never change
/// a word here: photos already labeled keep the old one.
nonisolated enum PhotoLabel: String, CaseIterable {
    case damage = "Damage"
    case existingDamage = "Existing Damage"
    case blocked = "Blocked"
    case ice = "Ice"
    case treated = "Treated"
    case other = "Other"

    /// What a Label picker offers after None: the list, then `current` if it
    /// isn't in it (a restored file's caption), so it shows as written and
    /// stays until another is picked.
    static func choices(keeping current: String?) -> [String] {
        let list = allCases.map(\.rawValue)
        guard let current, !list.contains(current) else { return list }
        return list + [current]
    }
}

extension StopPhoto {
    /// Its label as written, or nil without one. A below-trigger check's
    /// photo has none: it isn't of the work.
    var label: String? {
        guard !isCheckPhoto, !caption.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return caption
    }

    /// What VoiceOver says for its thumbnail: "Before photo, Damage".
    var spokenName: String { Self.spokenName(kind: kindLabel, label: label) }

    static func spokenName(kind: String, label: String?) -> String {
        ["\(kind) photo", label].compactMap { $0 }.joined(separator: ", ")
    }

    /// Changes its label (nil: None) and saves at once. If the save fails the
    /// old one is put back, and what to say is returned. `save` is the
    /// context's save; tests pass one that fails.
    @MainActor
    func setLabel(_ new: String?, in context: ModelContext,
                  save: (ModelContext) throws -> Void = { try $0.save() }) -> SaveOrAlert.Failure? {
        guard new != label else { return nil }
        let old = caption
        caption = new ?? ""
        return SaveOrAlert.attempt(line: "The label wasn't changed.", save: { try save(context) },
                                   undo: { caption = old })
    }
}

extension [CapturedPhoto] {
    /// Record Services: the label picked for the photo with `id`, which may
    /// have been removed while its menu was open.
    mutating func setLabel(_ label: PhotoLabel?, of id: CapturedPhoto.ID) {
        guard let index = firstIndex(where: { $0.id == id }) else { return }
        self[index].label = label
    }
}

/// The client's Photos filter: all, Before, After, or one label.
enum PhotoFilter: Hashable {
    case all, before, after
    case label(String)

    /// The filter's name in the menu, and what VoiceOver says is on.
    var title: String {
        switch self {
        case .all: "All Photos"
        case .before: "Before Only"
        case .after: "After Only"
        case .label(let label): label
        }
    }

    func includes(_ photo: StopPhoto) -> Bool {
        switch self {
        case .all: true
        // Before and After are work photos; a below-trigger check's is neither.
        case .before: !photo.isCheckPhoto && photo.isBefore
        case .after: !photo.isCheckPhoto && !photo.isBefore
        case .label(let label): photo.label == label
        }
    }

    /// The labels `photos` have: the list's in its order, then any others by name.
    static func labels(in photos: [StopPhoto]) -> [String] {
        let used = Set(photos.compactMap(\.label))
        let list = PhotoLabel.allCases.map(\.rawValue)
        return list.filter(used.contains) + used.subtracting(list).sorted()
    }

    /// This filter, or All once no photo has its label any more (the last one
    /// was changed or deleted): the menu no longer offers it, and the page
    /// would say there are no photos.
    func available(in photos: [StopPhoto]) -> PhotoFilter {
        guard case .label(let label) = self, !photos.contains(where: { $0.label == label }) else { return self }
        return .all
    }
}
