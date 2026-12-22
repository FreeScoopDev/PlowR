import SwiftUI

/// Record Job: what a helper did at a stop. Services by name, how many of
/// those that are counted, anything not on the list, and notes. No price.
struct CrewRecordJobView: View {
    let company: String?
    /// The business has this job: shown, and no longer changed here.
    let isReceived: Bool
    let save: (CrewJobForm) -> CrewJobSaving.Outcome

    @Environment(\.dismiss) private var dismiss
    /// Whoever opened it holds the form: it outlives this screen.
    @Binding private var form: CrewJobForm
    @State private var opened: CrewJobForm
    @State private var problem: Problem?

    private enum Problem { case notSaved, received }

    init(form: Binding<CrewJobForm>, company: String?, isReceived: Bool = false,
         save: @escaping (CrewJobForm) -> CrewJobSaving.Outcome) {
        self.company = company
        self.isReceived = isReceived
        self.save = save
        _form = form
        _opened = State(initialValue: form.wrappedValue)
    }

    var body: some View {
        NavigationStack {
            Form {
                if isReceived {
                    Section { Text(CrewRunCopy.received(company: company)).foregroundStyle(PlowRColor.ink) }
                        .listRowBackground(PlowRColor.surface)
                }
                Group {
                    servicesSection
                    somethingElse
                    Section(title: LocalizedStringKey(CrewRunCopy.notes)) {
                        TextField(CrewRunCopy.notesField(company: company), text: $form.notes, axis: .vertical)
                            .lineLimit(3...8)
                    }
                    .listRowBackground(PlowRColor.surface)
                }
                .disabled(isReceived)
            }
            .plowRGrouped()
            .safeAreaInset(edge: .bottom) {
                if !isReceived {
                    Button(action: saveJob) { Text("Save").frame(maxWidth: .infinity) }
                        .buttonStyle(.plowRAction)
                        .padding(.horizontal)
                        .padding(.vertical, PlowRLayout.space2)
                        .background(.ultraThinMaterial)
                }
            }
            .navigationTitle(CrewRunCopy.recordJob)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
            .interactiveDismissDisabled(form != opened)
            .alert(problem == .received ? CrewRunCopy.received(company: company) : StopNotSaved.title,
                   isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } }),
                   presenting: problem) { shown in
                Button("OK", role: .cancel) { if shown == .received { dismiss() } }
            } message: { shown in
                if shown == .notSaved { Text(StopNotSaved.text) }
            }
        }
    }

    @ViewBuilder
    private var servicesSection: some View {
        if !form.services.isEmpty {
            Section(title: LocalizedStringKey(CrewRunCopy.services)) {
                ForEach(form.services) { service in
                    let isTicked = form.isTicked(service)
                    Button { form.toggle(service) } label: {
                        HStack {
                            Text(service.name).foregroundStyle(PlowRColor.ink)
                            Spacer()
                            Image(systemName: isTicked ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(isTicked ? PlowRColor.brand : PlowRColor.inkSecondary)
                                .accessibilityHidden(true)
                        }
                        .frame(minHeight: PlowRLayout.minTapTarget)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isTicked ? .isSelected : [])
                    if isTicked, let unit = service.unitLabel {
                        TextField(CrewRunCopy.howMany(unit), text: Binding(
                            get: { form.quantities[service.id] ?? "" }, set: { form.quantities[service.id] = $0 }))
                            .keyboardType(.decimalPad)
                            .accessibilityLabel("\(service.name). \(CrewRunCopy.howMany(unit))")
                    }
                }
            }
            .listRowBackground(PlowRColor.surface)
        }
    }

    private var somethingElse: some View {
        Section(title: LocalizedStringKey(CrewRunCopy.somethingElse)) {
            ForEach(form.customItemNames, id: \.self) { name in
                HStack {
                    Text(name).foregroundStyle(PlowRColor.ink)
                    Spacer()
                    Button { form.removeItem(name) } label: {
                        Label("Remove \(name)", systemImage: "minus.circle.fill")
                            .labelStyle(.iconOnly)
                            .foregroundStyle(PlowRColor.Status.overdue.text)
                            .frame(minWidth: PlowRLayout.minTapTarget, minHeight: PlowRLayout.minTapTarget)
                    }
                    .buttonStyle(.borderless)
                }
            }
            HStack {
                TextField(CrewRunCopy.somethingElseField, text: $form.newItem)
                    .onSubmit { form.addNewItem() }
                Button("Add") { form.addNewItem() }
                    .buttonStyle(.borderless)
                    .frame(minHeight: PlowRLayout.minTapTarget)
                    .disabled(form.newItem.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .listRowBackground(PlowRColor.surface)
    }

    private func saveJob() {
        switch save(form) {
        case .saved, .stopChanged, .stopDone: dismiss()
        case .notSaved: problem = .notSaved
        case .received: problem = .received
        }
    }
}
