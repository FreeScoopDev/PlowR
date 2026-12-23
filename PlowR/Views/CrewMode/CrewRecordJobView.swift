import SwiftUI

/// Record Job: what a helper did at a stop. Services by name, how many of
/// those that are counted, anything not on the list, notes, and photos. No price.
struct CrewRecordJobView: View {
    let company: String?
    let clientName: String
    /// The business has this job: shown, and no longer changed here.
    let isReceived: Bool
    let outbox: CrewOutbox
    let save: (CrewJobForm) -> CrewJobSaving.Outcome

    @Environment(\.dismiss) private var dismiss
    /// Whoever opened it holds the form: it outlives this screen.
    @Binding private var form: CrewJobForm
    /// What it said when it opened, or was last kept from outside.
    private let opened: CrewJobForm
    @State private var problem: Problem?

    @State private var camera: Camera?
    @State private var askingToDiscard = false

    private enum Problem {
        case notSaved, received
        /// The rest is saved.
        case photoStays

        func title(company: String?) -> String {
            switch self {
            case .notSaved: StopNotSaved.title
            case .received: CrewRunCopy.received(company: company)
            case .photoStays: CrewRunCopy.photoStaysTitle
            }
        }

        /// `lost`: what the form says that isn't saved, as its stop.
        func text(company: String?, lost: String?) -> String? {
            switch self {
            case .notSaved: StopNotSaved.text
            case .received: lost.flatMap { CrewRunCopy.lateText([$0]) }
            case .photoStays: CrewRunCopy.photoStays(company: company)
            }
        }
    }

    private struct Camera: Identifiable {
        let isBefore: Bool
        var id: Bool { isBefore }
    }

    init(form: Binding<CrewJobForm>, opened: CrewJobForm, company: String?, clientName: String, isReceived: Bool = false,
         outbox: CrewOutbox, save: @escaping (CrewJobForm) -> CrewJobSaving.Outcome) {
        self.company = company
        self.clientName = clientName
        self.isReceived = isReceived
        self.outbox = outbox
        self.save = save
        _form = form
        self.opened = opened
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
                CrewPhotoSection(form: $form, company: company, outbox: outbox, isReceived: isReceived) {
                    camera = Camera(isBefore: $0)
                }
            }
            .plowRGrouped()
            .safeAreaInset(edge: .bottom) {
                if !isReceived {
                    Button(action: saveJob) { Text("Save").frame(maxWidth: .infinity) }
                        .buttonStyle(.plowRAction)
                        // A photo still being read would be left out.
                        .disabled(form.arriving > 0)
                        .padding(.horizontal)
                        .padding(.vertical, PlowRLayout.space2)
                        .background(.ultraThinMaterial)
                }
            }
            .navigationTitle(CrewRunCopy.recordJob)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: cancel) }
            }
            .interactiveDismissDisabled(form != opened)
            .sheet(item: $camera) { camera in
                CameraPicker { image, metadata in
                    form.expectPhotos(1)
                    form.arrived(CrewJobPhoto.taken(image, metadata: metadata, isBefore: camera.isBefore))
                }
            }
            .confirmationDialog(CrewRunCopy.discardTitle, isPresented: $askingToDiscard, titleVisibility: .visible) {
                Button("Discard", role: .destructive) { dismiss() }
                Button("Keep Editing", role: .cancel) { }
            } message: {
                Text(CrewRunCopy.discardText)
            }
            .alert(problem?.title(company: company) ?? "",
                   isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } }),
                   presenting: problem) { shown in
                Button("OK", role: .cancel) { if shown != .notSaved { dismiss() } }
            } message: { shown in
                if let text = shown.text(company: company, lost: lost) { Text(text) }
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

    private var lost: String? {
        form.saysTheSame(as: opened) ? nil : CrewRunCopy.job(at: clientName, photos: form.newPhotos(since: opened))
    }

    private func cancel() {
        if form.asksToDiscard(since: opened) { askingToDiscard = true } else { dismiss() }
    }

    private func saveJob() {
        switch save(form) {
        case .saved, .stopChanged, .stopDone: dismiss()
        case .notSaved: problem = .notSaved
        case .received: problem = .received
        case .photoStays: problem = .photoStays
        }
    }
}
