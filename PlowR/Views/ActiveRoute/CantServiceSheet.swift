import SwiftUI

/// Can't Service, at the current stop: picks the reason and takes a note.
/// It only collects them: `save` hands them to the route screen, which skips
/// the stop through ActiveRouteStore. Cancel changes nothing.
struct CantServiceSheet: View {
    /// What saving does, as a business is told it.
    static let businessNote = "PlowR moves on to the next stop. No visit, time or services are recorded, and nothing is billed. The reason stays on the route's page and in the recap until the route's next run."

    let clientName: String
    let footer: String
    /// Skips the stop with this reason and note (CantService.reason) and
    /// moves on.
    let save: (_ preset: String, _ note: String) -> Void
    /// Told of what is picked and typed as it changes, for a route screen
    /// that must say what is lost when its route goes.
    let changed: (_ preset: String, _ note: String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var preset: String
    @State private var note: String

    /// `draft`: what was picked and typed when the stop couldn't be skipped
    /// (the long-run question was open), shown again rather than lost.
    init(clientName: String, draft: CantService.Draft? = nil, footer: String = Self.businessNote,
         changed: @escaping (_ preset: String, _ note: String) -> Void = { _, _ in },
         save: @escaping (_ preset: String, _ note: String) -> Void) {
        self.clientName = clientName
        self.footer = footer
        self.changed = changed
        self.save = save
        _preset = State(initialValue: draft?.preset ?? CantService.presets[0])
        _note = State(initialValue: draft?.note ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Stop", value: clientName)
                } footer: {
                    SectionNote(verbatim: footer)
                }
                .listRowBackground(PlowRColor.surface)
                Section(title: "Reason") {
                    Picker("Reason", selection: $preset) {
                        ForEach(CantService.presets, id: \.self) { Text($0).tag($0) }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                }
                .listRowBackground(PlowRColor.surface)
                Section(title: "Note") {
                    TextField(preset == CantService.other ? "What happened" : "Optional", text: $note,
                              axis: .vertical)
                        .lineLimit(2...5)
                }
                .listRowBackground(PlowRColor.surface)
            }
            .plowRGrouped()
            // Full width at the bottom, as Record Services' Save: a glove
            // finds it there. Cancel stays in the nav bar.
            .safeAreaInset(edge: .bottom) {
                Button {
                    save(preset, note)
                    dismiss()
                } label: {
                    Text("Save & Move On")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.plowRAction)
                .padding(.horizontal)
                .padding(.vertical, PlowRLayout.space2)
                .background(.ultraThinMaterial)
            }
            .navigationTitle("Can't Service")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .interactiveDismissDisabled(!note.isEmpty)
            .onChange(of: preset) { changed(preset, note) }
            .onChange(of: note) { changed(preset, note) }
        }
    }
}
