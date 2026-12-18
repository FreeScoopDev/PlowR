import SwiftUI

/// A route's Shared with Crew switch. The one switch, used by the Crew
/// screen's Shared Routes and by the route's own page, so the rules can't
/// drift apart: switching off is always allowed (it shares less) and, with
/// anyone invited or joined, asks first; switching on is an edit, so a
/// read-only business gets the reason instead.
struct SharedWithCrewToggle<Label: View>: View {
    let route: PlowRoute
    @ViewBuilder var label: () -> Label

    @Environment(\.access) private var access
    @State private var gate: ProGate?
    @State private var confirmation: CrewConfirmation?
    private let model = CrewModel.shared

    var body: some View {
        Toggle(isOn: Binding(get: { route.sharedWithCrew }, set: { on in
            if on {
                $gate.unless(ProGate.edit(access)) { model.share(route) }
            } else {
                confirmation = model.unshare(route)
            }
        }), label: label)
        .proGateSheet($gate)
        .crewConfirmation($confirmation) { confirmed in
            await model.confirm(confirmed, route: route)
        }
    }
}

extension View {
    /// The question asked before crew data leaves someone else's phone: a
    /// destructive button and a way out, and `onConfirm` only on a yes.
    func crewConfirmation(_ confirmation: Binding<CrewConfirmation?>,
                          onConfirm: @escaping (CrewConfirmation) async -> Void) -> some View {
        confirmationDialog(confirmation.wrappedValue?.title ?? "", isPresented: Binding(
            get: { confirmation.wrappedValue != nil },
            set: { if !$0 { confirmation.wrappedValue = nil } }
        ), titleVisibility: .visible, presenting: confirmation.wrappedValue) { asked in
            Button(asked.button, role: .destructive) {
                Task { await onConfirm(asked) }
            }
            Button(asked.keepButton, role: .cancel) {}
        } message: { asked in
            Text(asked.message)
        }
    }
}
