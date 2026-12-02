import OSLog
import SwiftData
import SwiftUI

/// A save a screen waits on before it says done: Record Services at a route
/// stop used to play its success buzz and close without saving, so work
/// that never reached the store looked kept. On a failure nothing says
/// done: the error is logged, `undo` takes back what this attempt alone
/// added (so trying again doesn't double it), and the screen shows the
/// returned failure (`saveFailureAlert`) and stays open.
nonisolated enum SaveOrAlert {
    /// What the alert says: one plain line, then the system's message.
    struct Failure: Identifiable, Equatable {
        let id = UUID()
        let message: String
    }

    private static let log = Logger(subsystem: "Scoops.PlowR", category: "SaveOrAlert")

    /// Saves `context`; nil when it saved.
    @MainActor
    static func save(_ context: ModelContext, line: String, undo: () -> Void = {}) -> Failure? {
        attempt(line: line, save: { try context.save() }, undo: undo)
    }

    /// Runs `save`; nil when it didn't throw, else the failure to show.
    /// The failure is also kept for Check PlowR (`problems`): fixed words
    /// and the error's domain and code, never `line` or the system's words.
    static func attempt(line: String, save: () throws -> Void, undo: () -> Void = {},
                        problems: RecentProblems = .shared) -> Failure? {
        do {
            try save()
            return nil
        } catch {
            log.error("Save failed: \(error.localizedDescription, privacy: .public)")
            problems.record(.save, "A save failed", error: error)
            undo()
            return Failure(message: "\(line) \(error.localizedDescription)")
        }
    }
}

extension View {
    /// Shows a failed save (SaveOrAlert) until OK.
    func saveFailureAlert(_ failure: Binding<SaveOrAlert.Failure?>) -> some View {
        alert("Not Saved", isPresented: Binding(get: { failure.wrappedValue != nil },
                                                set: { if !$0 { failure.wrappedValue = nil } })) {
            Button("OK", role: .cancel) { failure.wrappedValue = nil }
        } message: {
            Text(failure.wrappedValue?.message ?? "")
        }
    }
}

/// Photos picked or taken that didn't make it onto a record (a library
/// photo that didn't load, one that couldn't be stored), said before the
/// sheet closes. They used to be dropped without a word.
nonisolated enum PhotoNotice {
    static func message(notAdded count: Int) -> String {
        count == 1 ? "1 photo couldn't be added" : "\(count) photos couldn't be added"
    }
}
