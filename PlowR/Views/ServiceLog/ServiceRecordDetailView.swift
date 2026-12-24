import SwiftUI
import SwiftData

/// One job in the Service Log: when, how long, what was done at what price,
/// notes and photos, and where it came from. It can be corrected here; its
/// services and whether it's billable are fixed while it's on an invoice.
struct ServiceRecordDetailView: View {
    let record: ServiceRecord
    let client: Client?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Environment(\.access) private var access
    @Environment(UndoCenter.self) private var undoCenter
    @Query private var allServices: [ServiceItem]

    @State private var performedAt: Date
    @State private var minutes: String
    @State private var isBillable: Bool
    @State private var notes: String
    @State private var selectedIDs: Set<String> = []
    @State private var typedPrices: [String: String] = [:]
    @State private var customItems: [StopRecording.CustomItem] = []
    @State private var keptLines: [ServiceRecord.Line] = []
    /// Ticked services as a helper recorded them (StopRecording.storedLines).
    @State private var storedLines: [String: ServiceRecord.Line] = [:]
    /// The form as loaded, to tell whether anything changed.
    @State private var loaded: Snapshot?
    /// The record then: a helper's job can change while the page is open.
    @State private var opened: ServiceRecord.Fields?
    @State private var showingDeleteConfirm = false
    /// Looked up once, on opening, not on every keystroke.
    @State private var invoice: Proposal?
    @State private var locked = false
    /// What of a helper's job needs a look, with the answers to it: it reads
    /// the client's other jobs.
    @State private var reasons: [CrewLookReason] = []
    @State private var asked: CrewAsk?
    /// The contract covering the job: what it covers needs no price.
    @State private var contract: Contract?
    @State private var photos: [StopPhoto] = []
    /// Of a helper's job: how many of its photos can't be read.
    @State private var unreadablePhotos = 0
    /// The minutes field as it opened: left alone, the exact recorded time is
    /// kept rather than the whole minutes shown.
    private let minutesAsLoaded: String

    init(record: ServiceRecord, client: Client?) {
        self.record = record
        self.client = client
        _performedAt = State(initialValue: record.performedAt)
        let shown = record.minutes >= 1 ? String(Int(record.minutes.rounded())) : ""
        _minutes = State(initialValue: shown)
        minutesAsLoaded = shown
        _isBillable = State(initialValue: record.isBillable)
        _notes = State(initialValue: record.notes)
    }

    private struct Snapshot: Equatable {
        var performedAt: Date
        var minutes: String
        var isBillable: Bool
        var notes: String
        var lines: [ServiceRecord.Line]
    }

    private var snapshot: Snapshot {
        Snapshot(performedAt: performedAt, minutes: minutes, isBillable: isBillable, notes: notes,
                 lines: recording.recordLines)
    }

    private var operatorID: String { client?.operatorID ?? record.operatorID }
    /// The measurements of the place the work was at (Place).
    private var zones: [InvoiceLines.Zone] {
        client.flatMap { Place.of($0, propertyID: record.propertyID)?.zones } ?? []
    }
    private var services: [StopRecording.Service] { ServiceLog.activeServices(allServices, operatorID: operatorID) }

    private var recording: StopRecording {
        StopRecording(services: services, zones: zones, selectedIDs: selectedIDs, typedPrices: typedPrices,
                      customItems: customItems, storedLines: storedLines, keptLines: keptLines)
    }

    private var hasChanges: Bool { loaded.map { $0 != snapshot } ?? false }

    var body: some View {
        // Deleted here: the page is on its way out and mustn't read the record.
        if record.isDeleted || record.modelContext == nil {
            Color.clear
        } else {
            form
        }
    }

    private var form: some View {
        Form {
            reasonsSection
            // Read only (PlowR Pro ended with more than 10 clients): the job
            // shows but can't change; Delete This Job stays.
            Group {
            Section {
                DatePicker("Done", selection: $performedAt, in: ...Date.now)
                LabeledContent(ServiceLog.minutesLabel) {
                    TextField("None", text: $minutes)
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.trailing)
                }
                if !minutesReadable {
                    Label(ServiceLog.unreadableMinutesMessage, systemImage: PlowRSymbol.warning.name)
                        .foregroundStyle(PlowRColor.Status.overdue.text)
                }
                // Work from before the log: whether it was billed isn't known.
                if record.source != .beforeLog {
                    Toggle("Bill for This Work", isOn: $isBillable)
                        .disabled(invoice != nil)
                }
            } footer: {
                VStack(alignment: .leading, spacing: PlowRLayout.space1) {
                    if let invoice {
                        SectionNote("On invoice \(invoice.invoiceNumber).")
                    } else if record.source == .beforeLog {
                        SectionNote("Completed before PlowR kept jobs, or on an older version of PlowR, so whether it was billed wasn't tracked. It's never counted as owed.")
                    } else if !isBillable {
                        SectionNote(verbatim: record.isOnHold ? "On hold until you choose whether to bill it."
                            : "No charge: this work won't be billed.")
                    } else if case let unpriced = recording.unpricedCount(under: contract), unpriced > 0 {
                        SectionNote(verbatim: ServiceLog.needsPriceText(unpriced))
                    }
                    // A route stop's: what its minutes were counted from.
                    if let basis = ServiceLog.minutesBasisNote(of: record) {
                        SectionNote(verbatim: basis)
                    }
                }
            }
            .listRowBackground(PlowRColor.surface)

            ServiceLinesSections(
                services: services, zones: zones, operatorID: operatorID,
                selectedIDs: $selectedIDs, typedPrices: $typedPrices,
                customItems: $customItems, keptLines: $keptLines, storedLines: storedLines, locked: locked,
                footer: locked ? "On an invoice, so these are fixed. To change them, edit the invoice." : nil)

            Section(title: "Notes") {
                TextField("Optional notes", text: $notes, axis: .vertical)
                    .lineLimit(3...)
            }
            .listRowBackground(PlowRColor.surface)
            }
            .disabled(!access.canEdit)

            photosSection

            siteSection

            Section(title: "Details") {
                if let doneBy = record.doneByText { Text(doneBy) }
                LabeledContent("Recorded From", value: sourceText)
                if !record.crewReportID.isEmpty, !record.routeName.isEmpty {
                    LabeledContent("Route", value: record.routeName)
                }
                if !record.propertyAddress.isEmpty {
                    LabeledContent("Address", value: record.propertyAddress)
                }
                if let started = record.startedAt {
                    LabeledContent("Started") {
                        Text(started, format: .dateTime.hour().minute())
                    }
                }
            }
            .listRowBackground(PlowRColor.surface)

            if invoice == nil {
                Section {
                    Button("Delete This Job", role: .destructive) { showingDeleteConfirm = true }
                }
                .listRowBackground(PlowRColor.surface)
            }
        }
        .plowRGrouped()
        .navigationTitle(record.performedAt.formatted(.dateTime.month(.abbreviated).day().year()))
        .navigationBarTitleDisplayMode(.inline)
        .scrollDismissesKeyboard(.interactively)
        .toolbar {
            if hasChanges {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save)
                        .disabled(!canSave)
                }
            }
        }
        .asksBeforeLeaving(hasChanges: hasChanges, isBusy: false, canSave: canSave,
                           message: "Your changes to this job aren't saved.",
                           cantSaveMessage: cantSaveMessage,
                           save: save, discard: { dismiss() })
        .confirmationDialog("Delete this job?", isPresented: $showingDeleteConfirm, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                if ServiceLog.deleteRecord(record, in: modelContext) { dismiss() }
            }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text(Self.deleteMessage(for: record))
        }
        .onAppear(perform: load)
        // Put on hold, or answered elsewhere, while the page is open.
        .onChange(of: record.crewReviewRaw) { loadReasons() }
        .onChange(of: record.isOnHold) { loadReasons() }
        .crewAnswers($asked) { _ in answered() }
        // A photo deleted (held back for its Undo) leaves; undone, it's back.
        .onChange(of: undoCenter.pendingDeletions) { loadPhotos() }
    }

    /// What Delete This Job, here and in Crew Work, takes with it.
    static func deleteMessage(for record: ServiceRecord) -> String {
        let line = CrewRemovals.deleteLine(for: record, hasReceipt: CrewSync.shared.hasReceipt(for: record))
        return "It's taken off the client's jobs. Its photos stay in the client's gallery." + (line.map { " " + $0 } ?? "")
    }

    /// As in Crew Work, without what this page is itself the answer to. An
    /// answer changes the record under the form, so edits are saved first.
    @ViewBuilder private var reasonsSection: some View {
        if !reasons.isEmpty {
            Section {
                let look = CrewLook(id: "page", subject: .job(record), title: record.clientName, detail: "",
                                    performer: record.performedByName, reasons: reasons)
                ForEach(reasons) { reason in
                    CrewReasonView(reason: reason, look: look) { asked = $0 }
                }
                .disabled(hasChanges)
            } header: {
                SectionTitle("Needs a Look")
            } footer: {
                if hasChanges { SectionNote("Save or undo your changes first.") }
            }
            .listRowBackground(PlowRColor.surface)
        }
    }

    @ViewBuilder
    private var photosSection: some View {
        if !photos.isEmpty || unreadablePhotos > 0 {
            Section(title: "Photos") {
                if !photos.isEmpty { photoStrip }
                if unreadablePhotos > 0 { SectionNote(verbatim: CrewPhotos.unreadableText(unreadablePhotos)) }
            }
            .listRowBackground(PlowRColor.surface)
        }
    }

    private var photoStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(photos, id: \.rowID) { photo in
                    // A small copy, made off the main thread (PhotoThumbnails).
                    PhotoThumbnail(photo: photo, side: 88)
                        .frame(width: 88, height: 88)
                        .clipShape(RoundedRectangle(cornerRadius: PlowRLayout.cornerSmall, style: .continuous))
                        .overlay(alignment: .bottomLeading) { PhotoTag(photo: photo) }
                        // One element: "Before photo, Damage".
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(photo.spokenName)
                        .accessibilityAddTraits(.isImage)
                }
            }
        }
    }

    /// What GPS saw at the job site (job-site areas, SiteTimes): shown as
    /// recorded, never edited, as they matter in a dispute.
    @ViewBuilder
    private var siteSection: some View {
        let rows = ProofOfService.siteRows(of: record)
        if !rows.isEmpty {
            Section {
                ForEach(rows, id: \.self) { row in
                    LabeledContent(row.label, value: row.value)
                }
            } header: {
                Text("Job Site (GPS)")
                    .foregroundStyle(PlowRColor.inkSecondary)
            } footer: {
                SectionNote(Text(ProofOfService.siteFooter))
            }
            .listRowBackground(PlowRColor.surface)
        }
    }

    private var sourceText: String {
        if !record.crewReportID.isEmpty, !record.performedByName.isEmpty { return "\(record.performedByName)'s phone, on a route" }
        return switch record.source {
        case .route: record.routeName.isEmpty ? "A route" : "Route: \(record.routeName)"
        case .visit: "A scheduled visit"
        case .manual: "Logged by hand"
        case .beforeLog: "A visit completed without a record"
        }
    }

    /// The record's photos, less any whose delete is held back for its Undo.
    private func loadPhotos() {
        photos = ServiceLog.photos(of: record, in: modelContext).filter { !undoCenter.isPendingDeletion($0) }
        unreadablePhotos = record.crewReportID.isEmpty ? 0 : CrewSync.shared.unreadablePhotoCount(ofReport: record.crewReportID)
    }

    private func loadReasons() {
        reasons = CrewWork.reasons(for: record, in: modelContext).filter { $0.kind != .needsPrice }.map { reason in
            CrewLookReason(kind: reason.kind, text: reason.text, actions: reason.actions.filter { $0 != .openJob })
        }
    }

    /// An answer changed the record: the form shows it as it is now. One that
    /// is gone, or is another client's by now, isn't this page's any more.
    private func answered() {
        guard !record.isDeleted, record.modelContext != nil, record.clientID == opened?.clientID else { return dismiss() }
        (performedAt, isBillable, notes) = (record.performedAt, record.isBillable, record.notes)
        loaded = nil
        load()
    }

    /// The services as the record has them (StopRecording.loading), once.
    private func load() {
        guard loaded == nil else { return }
        invoice = ServiceLog.invoice(of: record, in: modelContext)
        locked = ServiceLog.servicesLocked(record, in: modelContext)
        contract = Contracts.contract(covering: record, among: Contracts.all(in: modelContext))
        loadReasons()
        loadPhotos()
        let form = StopRecording.loading(record.lines, services: services, zones: zones)
        selectedIDs = form.selectedIDs
        typedPrices = form.typedPrices
        customItems = form.customItems
        keptLines = form.keptLines
        storedLines = form.storedLines
        opened = ServiceRecord.Fields(of: record)
        loaded = snapshot
    }

    /// What the minutes field saves (ServiceLog.minutesToSave); nil when it can't be read.
    private var minutesToSave: Double? {
        ServiceLog.minutesToSave(typed: minutes, asLoaded: minutesAsLoaded, recorded: record.minutes)
    }
    private var minutesReadable: Bool { minutesToSave != nil }

    /// No price here that can't be read (ServiceLinesSections says which),
    /// and minutes that can be.
    private var canSave: Bool { recording.unreadableFields(locked: locked).isEmpty && minutesReadable }

    private var cantSaveMessage: String {
        ServiceLog.cantSaveMessage(unreadableFields: recording.unreadableFields(locked: locked),
                                   minutesReadable: minutesReadable)
    }

    private func save() {
        guard canSave, let minutes = minutesToSave else { return }
        ServiceLog.update(record, lines: recording.recordLines, notes: notes, performedAt: performedAt,
                          minutes: minutes, isBillable: isBillable, opened: opened, in: modelContext)
        loaded = snapshot
        dismiss()
    }
}
