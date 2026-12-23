import Foundation

/// Words the business's Record Services and a helper's Record Job share.
nonisolated enum RecordedWorkCopy {
    static let discardTitle = "Discard what you recorded?"
    static let discardText = "Photos, services and notes you haven't saved will be lost."

    static func removePhoto(isBefore: Bool) -> String { isBefore ? "Remove Before Photo" : "Remove After Photo" }
}
