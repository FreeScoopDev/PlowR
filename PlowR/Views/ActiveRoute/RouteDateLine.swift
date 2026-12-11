import SwiftData
import SwiftUI

/// "Route date: Fri, Dec 11" under the route screen's progress header, with
/// Change until something is recorded on the run (ActiveRouteStore.setRunDay).
/// Only for a run started between midnight and noon (RouteDate); otherwise
/// nothing.
struct RouteDateLine: View {
    let store: ActiveRouteStore
    @Binding var isChoosing: Bool

    /// What the run has recorded, live: Change goes as soon as there's any
    /// (a stop completed, Record Services, Siri) and is back after Undo.
    /// `ActiveRouteStore.setRunDay` asks the same again before it changes.
    @Query private var records: [ServiceRecord]
    @Query private var checks: [TriggerCheck]
    @Environment(\.dynamicTypeSize) private var typeSize

    init(store: ActiveRouteStore, isChoosing: Binding<Bool>) {
        self.store = store
        _isChoosing = isChoosing
        // No run, nothing recorded: an ID nothing has.
        let id = store.runID?.uuidString ?? "none"
        _records = Query(filter: #Predicate<ServiceRecord> { $0.runID == id })
        _checks = Query(filter: #Predicate<TriggerCheck> { $0.runID == id })
    }

    private var canChange: Bool { records.isEmpty && checks.isEmpty }

    var body: some View {
        if store.showsRunDay, let start = store.runStartedAt, let day = store.runDay {
            Group {
                if canChange {
                    // The whole line is the button, so it's one element for
                    // VoiceOver and an easy target in gloves.
                    Button { isChoosing = true } label: { line(day) }
                        .buttonStyle(.plain)
                        .accessibilityHint("Changes the route's date.")
                        .accessibilityInputLabels(["Change", "Route date"])
                } else {
                    line(day)
                        .accessibilityElement(children: .ignore)
                        .accessibilityAddTraits(.isStaticText)
                }
            }
            .accessibilityLabel("Route date: \(RouteDate.spoken(day))")
            .confirmationDialog("Route Date", isPresented: $isChoosing, titleVisibility: .visible) {
                ForEach([RouteDate.Choice.dayBefore, .startDay], id: \.self) { choice in
                    Button(RouteDate.short(RouteDate.day(choice, runStartedAt: start))) {
                        // Refused, changing nothing, if a stop was recorded while
                        // the question was open (Siri, Control Center).
                        store.setRunDay(choice)
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("The route completes visits scheduled on this date. Recorded times don't change.")
            }
        }
    }

    private func line(_ day: Date) -> some View {
        // Large text: Change goes under the date, not beside it.
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: PlowRLayout.space1))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: PlowRLayout.space2))
        return layout {
            Text("Route date: \(RouteDate.short(day))")
                .foregroundStyle(PlowRColor.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
            if !typeSize.isAccessibilitySize { Spacer(minLength: 0) }
            if canChange {
                Text("Change")
                    .fontWeight(.semibold)
                    .foregroundStyle(PlowRColor.brand)
            }
        }
        .font(.subheadline)
        .frame(maxWidth: .infinity, minHeight: canChange ? PlowRLayout.minTapTarget : nil, alignment: .leading)
        .contentShape(Rectangle())
        .padding(.horizontal, PlowRLayout.space4)
        .padding(.bottom, PlowRLayout.space2)
    }
}
