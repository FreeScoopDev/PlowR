import SwiftUI

extension View {
    /// While `hasChanges`, Back asks first: Save (when `canSave`) or Discard
    /// Changes, and tapping outside keeps editing; `message` says what isn't
    /// saved, and `cantSaveMessage` why it can't be when it can't. The system Back button, and its swipe, give way to one that
    /// asks; while `isBusy` (a save underway) neither shows. Edit Client used
    /// to drop every edit on Back without a word.
    func asksBeforeLeaving(hasChanges: Bool, isBusy: Bool, canSave: Bool, message: String,
                           cantSaveMessage: String,
                           save: @escaping () -> Void, discard: @escaping () -> Void) -> some View {
        modifier(UnsavedChangesGuard(hasChanges: hasChanges, isBusy: isBusy, canSave: canSave,
                                     message: message, cantSaveMessage: cantSaveMessage,
                                     save: save, discard: discard))
    }
}

private struct UnsavedChangesGuard: ViewModifier {
    let hasChanges: Bool
    let isBusy: Bool
    let canSave: Bool
    let message: String
    let cantSaveMessage: String
    let save: () -> Void
    let discard: () -> Void
    @State private var asking = false

    func body(content: Content) -> some View {
        content
            .navigationBarBackButtonHidden(isBusy || hasChanges)
            .toolbar {
                if hasChanges && !isBusy {
                    ToolbarItem(placement: .topBarLeading) {
                        Button { asking = true } label: {
                            Image(systemName: "chevron.backward")
                        }
                        .tint(.primary)                    // as the system's Back is
                        .accessibilityLabel("Back")
                    }
                }
            }
            .confirmationDialog(canSave ? "Save your changes?" : "Discard your changes?",
                                isPresented: $asking, titleVisibility: .visible) {
                if canSave {
                    Button("Save") { save() }
                }
                Button("Discard Changes", role: .destructive) { discard() }
                Button("Keep Editing", role: .cancel) {}
            } message: {
                Text(canSave ? message : cantSaveMessage)
            }
    }
}

extension View {
    /// A sheet's Cancel, and its swipe down. While `hasChanges` (the form
    /// differs from what it opened with) the swipe is off and Cancel asks
    /// "Discard Changes?"; untouched, both close at once. While `isBusy` (a
    /// save underway) neither closes it. `close` closes the sheet; it runs
    /// for Cancel untouched and for Discard Changes. Five editors used to
    /// drop everything typed on a stray swipe or Cancel.
    func asksBeforeDiscarding(hasChanges: Bool, isBusy: Bool = false,
                              close: @escaping () -> Void) -> some View {
        modifier(SheetDiscardGuard(hasChanges: hasChanges, isBusy: isBusy, close: close))
    }
}

private struct SheetDiscardGuard: ViewModifier {
    let hasChanges: Bool
    let isBusy: Bool
    let close: () -> Void
    @State private var asking = false

    func body(content: Content) -> some View {
        content
            .interactiveDismissDisabled(hasChanges || isBusy)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        if hasChanges { asking = true } else { close() }
                    }
                    .disabled(isBusy)
                }
            }
            .confirmationDialog("Discard Changes?", isPresented: $asking, titleVisibility: .visible) {
                Button("Discard Changes", role: .destructive) { close() }
                Button("Keep Editing", role: .cancel) {}
            } message: {
                Text("What you changed here hasn't been saved.")
            }
    }
}
