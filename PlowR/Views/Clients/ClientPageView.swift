import SwiftUI
import SwiftData
import TipKit
import MapKit
import CoreLocation
import MessageUI

/// A client's page: read first, nothing on it is a text field. Who they are
/// and how to reach them, then actions as tiles and records as sections.
/// Edit opens Edit details (ClientDetailsSheet), where the fields are.
struct ClientPageView: View {
    @Environment(\.dismiss) private var dismiss
    let client: Client

    var body: some View {
        // Deleted here (Delete Client) or on another device: nothing reads it.
        if client.isDeleted || client.modelContext == nil {
            Color.clear.onAppear { dismiss() }
        } else {
            ClientPage(client: client)
        }
    }
}

private struct ClientPage: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Environment(\.openURL) private var openURL
    @Environment(\.access) private var access
    @Environment(\.dynamicTypeSize) private var typeSize
    /// A visit a delete is holding back for its Undo isn't shown (UndoCenter).
    @Environment(UndoCenter.self) private var undoCenter
    @State private var gate: ProGate?

    let client: Client

    @Query private var clientDocuments: [Proposal]
    @Query private var clientVisits: [ScheduledVisit]
    /// The gallery's own query (ClientPhotoGalleryView.photos(of:)), so the
    /// two agree; image data is stored apart and isn't loaded to count.
    @Query private var clientPhotos: [StopPhoto]

    // Sheets
    @State private var editingDetails: ClientDetailsSheet.Start?
    @State private var showingPropertyScanner = false
    @State private var showingProposalBuilder = false
    @State private var showingInvoiceBuilder = false
    /// A draft invoice was found for the Invoice tile: open it, or start new.
    @State private var draftOffer: Proposal?
    @State private var showingAddVisit = false
    /// Log Work, as Service History's + opens it.
    @State private var showingLogWork = false
    @State private var showingServiceReport = false
    @State private var propertySheet: PropertySheet?
    @State private var showingNewContract = false
    @State private var showingMessageComposer = false
    @State private var visitToOpen: ScheduledVisit?
    @State private var documentActions = ClientDocumentActions()
    @State private var notesExpanded = false

    // Look Around
    @State private var lookAroundScene: MKLookAroundScene?
    @State private var showingLookAround = false
    @State private var isLoadingLookAround = false
    @State private var showingLookAroundUnavailable = false

    // Mark Inactive and Delete
    /// Mark Inactive takes the client off these routes: asked first.
    @State private var deactivatingFootprint: ClientRemoval.Footprint?
    @State private var deleteRequest: ClientDeletion.Request?

    init(client: Client) {
        self.client = client
        let clientID = client.id.uuidString
        _clientDocuments = Query(filter: #Predicate<Proposal> { $0.clientID == clientID },
                                 sort: \Proposal.createdAt, order: .reverse)
        _clientVisits = Query(filter: #Predicate<ScheduledVisit> { $0.clientID == clientID },
                              sort: \ScheduledVisit.scheduledDate)
        _clientPhotos = Query(ClientPhotoGalleryView.photos(of: clientID))
    }

    /// The Service Report's tip, above Service History.
    @State private var tips = TipGroup(.ordered) { ServiceReportTip() }

    // MARK: - Body

    var body: some View {
        List {
            headerSection
            actionTilesSection
            upcomingSection
            moneySection
            if let tip = tips.currentTip {
                Section {
                    TipView(tip)
                }
                .listRowBackground(PlowRColor.surface)
            }
            historySection
            contractsSection
            photosSection
            propertySection
            otherPropertiesSection
            statusSection
        }
        .plowRGrouped()
        .navigationTitle("Client")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                // Read only, the sheet shows why it can't be used (.editsNeedPro()).
                Button("Edit") { editingDetails = .top }
            }
            ToolbarItem(placement: .primaryAction) {
                HelpToolbarButton(screen: .clients)
            }
        }
        .proGateSheet($gate)
        .clientDocumentActions(documentActions, client: client)
        .clientDeleteDialog($deleteRequest) { choice in
            // The page closes first: nothing on it reads a deleted client.
            if choice.deletes { dismiss() }
        }
        .sheet(item: $editingDetails) { start in
            ClientDetailsSheet(client: client, start: start)
        }
        .sheet(isPresented: $showingPropertyScanner) {
            PropertyScannerView(client: client)
        }
        .sheet(isPresented: $showingProposalBuilder) {
            NavigationStack { ProposalBuilderView(client: client, isInvoiceMode: false, taxExempt: client.taxExempt,
                                                   discountPercent: client.defaultDiscountPercent, comped: client.isComped) }
        }
        .sheet(isPresented: $showingInvoiceBuilder) {
            NavigationStack { ProposalBuilderView(client: client, isInvoiceMode: true, taxExempt: client.taxExempt,
                                                   discountPercent: client.defaultDiscountPercent, comped: client.isComped) }
        }
        .sheet(isPresented: $showingNewContract) {
            ContractEditView(client: client, contract: nil)
        }
        .sheet(item: $propertySheet) { sheet in
            PropertyEditView(client: client, property: sheet.property)
        }
        .sheet(isPresented: $showingAddVisit) {
            AddVisitView(client: client)
        }
        // Read only, it shows why instead (LogWorkView's .editsNeedPro()).
        .sheet(isPresented: $showingLogWork) {
            LogWorkView(client: client)
        }
        .sheet(isPresented: $showingServiceReport) {
            ProofOfServiceView(client: client)
        }
        .sheet(item: $visitToOpen) { VisitSheet(visit: $0) }
        // The Service Report's tip waits for a visit GPS saw arrive.
        .task(id: client.id) {
            let has = PlowRTips.hasArrivals(clientID: client.id.uuidString, in: modelContext)
            PlowRTips.update { PlowRTips.clientHasArrivals = has }
        }
        .onDisappear { PlowRTips.update { PlowRTips.clientHasArrivals = false } }
        .sheet(isPresented: $showingMessageComposer) {
            if !client.phone.isEmpty {
                // A plain text doesn't make the client "Awaiting Response":
                // that's for invoices and proposals (DocumentSent).
                MessageComposer(recipients: [client.phone], body: "") { outcome in
                    // Kept for their Timeline (TextLog).
                    if outcome == .sent { TextLog.record(.text, body: "", to: [client.id], in: modelContext) }
                }
            }
        }
        .lookAroundViewer(isPresented: $showingLookAround, initialScene: lookAroundScene)
        .alert("Street View Unavailable", isPresented: $showingLookAroundUnavailable) {
            Button("OK", role: .cancel) { }
        } message: {
            Text("Apple Maps doesn't have Street View coverage for this location.")
        }
        // The Invoice tile and New Invoice found a draft invoice: open it, or
        // start a new one. (A proposal records no sending, so the Proposal
        // tile never asks: ClientPageRules.newDocument.)
        .confirmationDialog(
            "An invoice isn't sent yet",
            isPresented: Binding(
                get: { draftOffer != nil },
                set: { if !$0 { draftOffer = nil } }
            ),
            titleVisibility: .visible,
            presenting: draftOffer
        ) { draft in
            Button(ClientPageRules.openDraftTitle(draft)) {
                documentActions.editing = draft
                draftOffer = nil
            }
            Button("New Invoice") {
                showingInvoiceBuilder = true
                draftOffer = nil
            }
            Button("Cancel", role: .cancel) { draftOffer = nil }
        } message: { _ in
            Text("Open the draft to finish it, or start a new invoice.")
        }
        .confirmationDialog(
            "Mark \(client.name) Inactive?",
            isPresented: Binding(
                get: { deactivatingFootprint != nil },
                set: { if !$0 { deactivatingFootprint = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Mark Inactive", role: .destructive) {
                deactivatingFootprint = nil
                ClientRemoval.setActive(false, for: client, in: modelContext)
            }
            Button("Cancel", role: .cancel) { deactivatingFootprint = nil }
        } message: {
            if let footprint = deactivatingFootprint {
                Text(ClientRemoval.deactivateMessage(for: footprint))
            }
        }
    }

    // MARK: - Header

    /// Where Directions goes: the place as saved, read from the client.
    private var place: MapLinks.Destination {
        MapLinks.Destination(latitude: client.latitude, longitude: client.longitude, address: client.address)
    }

    private var hasPin: Bool { AddressPin.exists(latitude: client.latitude, longitude: client.longitude) }

    private var headerSection: some View {
        Section {
            pipelineStageRow
            if !client.isActive || !client.tags.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: PlowRLayout.space2) {
                        if !client.isActive { StatusChip("Inactive", status: .neutral) }
                        ForEach(client.tags, id: \.self) { tag in
                            Text(tag)
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(Color.accentColor.opacity(0.12))
                                .foregroundStyle(Color.accentColor)
                                .clipShape(Capsule())
                        }
                    }
                }
            }
            if !client.address.isEmpty {
                addressRow
            }
            if let url = MapLinks.callLink(client.phone) {
                Button {
                    openURL(url)
                } label: {
                    Label(client.phone, systemImage: "phone.fill").wholeValue()
                }
                .accessibilityLabel("Call \(client.name)")
            }
            if let url = RequestLink.mailLink(client.email) {
                Button {
                    openURL(url)
                } label: {
                    Label(client.email, systemImage: "envelope.fill")
                }
                .accessibilityLabel("Email \(client.name)")
            }
            if hasPin {
                pinMap
                    .listRowInsets(EdgeInsets())
            } else {
                if client.needsAddressFix {
                    AddressNotFoundLabel(detail: "The map couldn't find this address, so this client has no pin and isn't on route maps. Correct the address, or set the pin.")
                }
                Button {
                    editingDetails = .address
                } label: {
                    Label("Set Pin", systemImage: "mappin.and.ellipse")
                }
            }
            if !client.notes.isEmpty {
                notesRow
            }
        } header: {
            // The name as the page's heading, in the content (a Barlow
            // heading in the large-title slot crashes iOS 26).
            Text(client.name.isEmpty ? "Client" : client.name)
                .font(PlowRFont.title)
                .foregroundStyle(PlowRColor.ink)
                .textCase(nil)
                .accessibilityAddTraits(.isHeader)
        }
        .listRowBackground(PlowRColor.surface)
    }

    /// The address: tap for Directions (a choice of apps when there are several).
    @ViewBuilder
    private var addressRow: some View {
        let apps = MapLinks.installedApps(for: place)
        let label = Label(client.address, systemImage: PlowRSymbol.navigate.name)
        if apps.count == 1, let app = apps.first {
            Button { MapLinks.open(app, to: place) } label: { label }
                .accessibilityHint("Directions")
        } else if apps.count > 1 {
            Menu {
                ForEach(apps, id: \.self) { app in
                    Button(app.title) { MapLinks.open(app, to: place) }
                }
            } label: { label }
            .accessibilityHint("Directions")
        } else {
            label
        }
    }

    /// A short map with the client's pin; looking only, it doesn't move.
    private var pinMap: some View {
        let coordinate = CLLocationCoordinate2D(latitude: client.latitude, longitude: client.longitude)
        return Map(initialPosition: .region(MKCoordinateRegion(
            center: coordinate, span: MKCoordinateSpan(latitudeDelta: 0.004, longitudeDelta: 0.004))),
                   interactionModes: []) {
            Marker(client.name, coordinate: coordinate)
                .tint(PlowRColor.brand)
        }
        .frame(height: 140)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// Notes, three lines until More.
    private var notesRow: some View {
        VStack(alignment: .leading, spacing: PlowRLayout.space1) {
            Text(client.notes)
                .font(.subheadline)
                .foregroundStyle(PlowRColor.inkSecondary)
                .lineLimit(notesExpanded ? nil : 3)
            if client.notes.count > 120 || client.notes.filter(\.isNewline).count >= 3 {
                Button(notesExpanded ? "Less" : "More") { notesExpanded.toggle() }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.borderless)
            }
        }
    }

    /// Where they stand before they're a customer (Pipeline): Lead or
    /// Quoted, with Mark as Customer and Mark Lost; or Lost, with Reopen; or
    /// Customer, with Mark as Lead, when only `customerSince` makes them one.
    /// Nothing for a customer by what happened. Buttons stack when they
    /// don't fit.
    @ViewBuilder
    private var pipelineStageRow: some View {
        let facts = Pipeline.Facts(of: client, hiding: undoCenter.pendingDeletions, in: modelContext)
        let stage = Pipeline.stage(of: client, facts: facts)
        let canMarkCustomer = Pipeline.canMarkAsCustomer(client, facts: facts)
        let canMarkLead = Pipeline.canMarkAsLead(client, facts: facts)
        if client.isActive, canMarkCustomer || canMarkLead || stage == .lost {
            let chip = StatusChip(stage.title, status: stage.chipStatus)
            let buttons = stageButtons(stage, canMarkCustomer: canMarkCustomer, canMarkLead: canMarkLead,
                                       shrinking: false)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: PlowRLayout.space2) { chip; Spacer(); buttons }
                VStack(alignment: .leading, spacing: PlowRLayout.space2) {
                    chip
                    HStack(spacing: PlowRLayout.space2) { buttons }
                }
                // The form used when nothing fits (the largest text on a
                // narrow phone): its labels shrink to the row rather than run
                // past its edge, as the route screen's main button does.
                VStack(alignment: .leading, spacing: PlowRLayout.space2) {
                    chip
                    stageButtons(stage, canMarkCustomer: canMarkCustomer, canMarkLead: canMarkLead, shrinking: true)
                }
            }
        }
    }

    @ViewBuilder
    private func stageButtons(_ stage: Pipeline.Stage, canMarkCustomer: Bool, canMarkLead: Bool,
                              shrinking: Bool) -> some View {
        if canMarkCustomer {
            stageButton("Mark as Customer", shrinking: shrinking) { Pipeline.markAsCustomer(client, in: modelContext) }
        }
        if canMarkLead {
            stageButton("Mark as Lead", shrinking: shrinking) { Pipeline.markAsLead(client, in: modelContext) }
        }
        if stage != .lost, !canMarkLead {
            stageButton("Mark Lost", shrinking: shrinking) { Pipeline.setLost(true, for: client, in: modelContext) }
        }
        if stage == .lost {
            stageButton("Reopen", shrinking: shrinking) { Pipeline.setLost(false, for: client, in: modelContext) }
        }
    }

    /// One line, never split mid-word: at its own width, so the row can tell
    /// whether it fits; or `shrinking` to the row's width.
    @ViewBuilder
    private func stageButton(_ title: String, shrinking: Bool, _ action: @escaping () -> Void) -> some View {
        let button = Button(title) { $gate.unless(ProGate.edit(access)) { action() } }
            .font(.caption)
            .buttonStyle(.bordered)
            .controlSize(.small)
            .lineLimit(1)
        if shrinking {
            button.minimumScaleFactor(0.5)
        } else {
            button.fixedSize(horizontal: true, vertical: false)
        }
    }

    // MARK: - Action Tiles

    private var actionTilesSection: some View {
        Section {
            // Five tiles sharing the row's width (ClientActionTile). The
            // scroll view doesn't scroll: it keeps the list from treating the
            // row as one tappable cell with a disclosure arrow.
            ScrollView(.horizontal) {
                // One row at the default text size and smaller; 3 + 2 above
                // it, where five in a row on a 375-pt phone shrank the names;
                // two columns at accessibility sizes.
                let layout = typeSize.isAccessibilitySize
                    ? AnyLayout(EqualColumnsLayout(columns: 2, spacing: 8))
                    : typeSize > .large
                        ? AnyLayout(EqualColumnsLayout(columns: 3, spacing: 8))
                        : AnyLayout(HStackLayout(spacing: 8))
                layout {
                    contactTile
                    actionTile(title: "Schedule", icon: "calendar.badge.plus", color: PlowRColor.brand) {
                        showingAddVisit = true
                    }
                    actionTile(title: "Log Work", icon: PlowRSymbol.logWork.name, color: PlowRColor.brand) {
                        showingLogWork = true
                    }
                    actionTile(title: "Invoice", icon: "doc.badge.arrow.up", color: PlowRColor.brand) {
                        startDocument(invoice: true)
                    }
                    actionTile(title: "Proposal", icon: "doc.text", color: PlowRColor.brand) {
                        startDocument(invoice: false)
                    }
                }
                .padding(.vertical, 10)
                .containerRelativeFrame(.horizontal)
            }
            .scrollDisabled(true)
            .listRowInsets(EdgeInsets(top: 0, leading: 12, bottom: 0, trailing: 12))
        }
        .listRowBackground(PlowRColor.surface)
    }

    private var contactTile: some View {
        Menu {
            // Getting there: read only, like Call, for any plan. The place as
            // saved, read from the client.
            let driveApps = MapLinks.installedApps(for: place)
            // Presenting the composer where texting isn't set up
            // (an iPad without Messages) fails; every other
            // screen checks this first.
            let options = ClientContact.options(
                phone: client.phone, canText: MFMessageComposeViewController.canSendText(),
                hasEmail: RequestLink.mailLink(client.email) != nil, canDrive: !driveApps.isEmpty)
            if options.contains(.call) {
                Button {
                    if let url = MapLinks.callLink(client.phone) { openURL(url) }
                } label: { Label("Call", systemImage: "phone.fill") }
            }
            if options.contains(.message) {
                Button { showingMessageComposer = true } label: {
                    Label("Message", systemImage: "message.fill")
                }
            }
            if options.contains(.email) {
                Button {
                    if let url = RequestLink.mailLink(client.email) { openURL(url) }
                } label: { Label("Email", systemImage: "envelope.fill") }
            }
            // Nothing to reach them by: say so, rather than a
            // tile that opens an empty menu.
            if options.isEmpty {
                Button(ClientContact.nothingToUse) {}.disabled(true)
            }
            if driveApps.count == 1, let app = driveApps.first {
                Button { MapLinks.open(app, to: place) } label: {
                    Label("Directions", systemImage: PlowRSymbol.navigate.name)
                }
            } else if driveApps.count > 1 {
                Menu {
                    ForEach(driveApps, id: \.self) { app in
                        Button(app.title) { MapLinks.open(app, to: place) }
                    }
                } label: { Label("Directions", systemImage: PlowRSymbol.navigate.name) }
            }
        } label: {
            ClientActionTile(title: "Contact", icon: "phone.badge.waveform.fill", color: PlowRColor.brand)
        }
        // Styled as the other tiles are: a menu otherwise tints
        // and pads its label its own way.
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
    }

    private func actionTile(title: String, icon: String, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            ClientActionTile(title: title, icon: icon, color: color)
        }
        .buttonStyle(.plain)
    }

    /// The Invoice tile and New Invoice, the Proposal tile and New Proposal:
    /// a draft invoice still open is offered first (ClientPageRules.newDocument).
    private func startDocument(invoice: Bool) {
        switch ClientPageRules.newDocument(invoice: invoice, among: liveDocuments) {
        case .askAbout(let draft):
            draftOffer = draft
        case .builder:
            if invoice { showingInvoiceBuilder = true } else { showingProposalBuilder = true }
        }
    }

    // MARK: - Upcoming

    private var upcomingVisits: [ScheduledVisit] {
        ClientPageRules.upcomingVisits(clientVisits, now: .now, undo: undoCenter)
    }

    private var upcomingSection: some View {
        Section(title: "Upcoming Visits") {
            let visits = upcomingVisits
            if visits.isEmpty {
                Text("No upcoming visits scheduled")
                    .font(.subheadline)
                    .foregroundStyle(PlowRColor.inkSecondary)
            } else {
                ForEach(visits.prefix(3)) { visit in
                    Button { visitToOpen = visit } label: { UpcomingVisitRow(visit: visit) }
                        .visitRowAccessibility(visit, status: visit.status.rawValue)
                }
                if visits.count > 3 {
                    NavigationLink {
                        ClientUpcomingVisitsView(client: client, visits: visits)
                    } label: {
                        Text("See All \(visits.count)")
                            .font(.subheadline)
                    }
                }
            }
            Button {
                showingAddVisit = true
            } label: {
                Label("Schedule Visit", systemImage: "calendar.badge.plus")
                    .font(.subheadline)
            }
        }
        .listRowBackground(PlowRColor.surface)
    }

    // MARK: - Money and Documents

    /// The client's documents, newest first, but any a delete is holding for Undo.
    private var liveDocuments: [Proposal] {
        clientDocuments.filter { !undoCenter.isPendingDeletion($0) }
    }

    /// This business's invoices only: the list's and Stats' rule (ClientMoney).
    private var clientInvoices: [Proposal] {
        liveDocuments.filter { $0.isInvoice && ClientMoney.counts($0, operatorID: client.operatorID) }
    }

    private var outstandingBalance: Double { Payments.owed(clientInvoices) }

    private var overdueBalance: Double {
        Payments.owed(clientInvoices.filter { $0.invoiceStatus == .overdue })
    }

    private var totalRevenuePaid: Double { Payments.received(clientInvoices) }

    private var moneySection: some View {
        Section(title: "Money and Documents") {
            let documents = liveDocuments
            if outstandingBalance > 0 {
                LabeledContent("Owed") {
                    VStack(alignment: typeSize.trailingColumnAlignment, spacing: 2) {
                        Text(Money.text(outstandingBalance))
                            .foregroundStyle(PlowRColor.Status.owed.text)        // outstanding, as everywhere
                            .fontWeight(.semibold)
                        if overdueBalance > 0 {
                            Text("\(Money.text(overdueBalance)) overdue")
                                .font(.caption)
                                .foregroundStyle(PlowRColor.Status.overdue.text)
                        }
                    }
                }
            } else if !clientInvoices.isEmpty {
                LabeledContent("Balance") {
                    Text("Paid in full").foregroundStyle(PlowRColor.Status.done.text)
                }
            }
            // Client credit (ClientCredits): the figure when there's any, or
            // when more was used than given (two devices, before syncing).
            // Always a row, as it's where credit is first given.
            let credit = ClientCredits.available(clientID: client.id.uuidString, in: modelContext)
            NavigationLink { ClientCreditView(client: client) } label: {
                LabeledContent("Credit") {
                    Text(ClientCredits.overUsedText(credit) ?? (abs(credit) > Payments.tolerance ? Money.text(credit) : "None"))
                        .foregroundStyle(credit < 0 ? PlowRColor.Status.overdue.text
                                         : (abs(credit) > Payments.tolerance ? PlowRColor.ink : PlowRColor.inkSecondary))
                }
            }
            if totalRevenuePaid > 0 {
                LabeledContent("Revenue Collected") {
                    Text(Money.text(totalRevenuePaid))
                        .foregroundStyle(PlowRColor.Status.done.text)
                }
            }

            if let sent = client.lastMessageSentAt {
                let awaitingResponse = Pipeline.isAwaitingResponse(client)
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(awaitingResponse ? "Awaiting Response" : "Client Responded")
                            .font(.subheadline)
                            .foregroundStyle(awaitingResponse ? PlowRColor.Status.owed.text : PlowRColor.Status.done.text)
                        Text("Invoice or proposal sent \(sent, format: .relative(presentation: .named))")
                            .font(.caption)
                            .foregroundStyle(PlowRColor.inkSecondary)
                    }
                    Spacer()
                    if awaitingResponse {
                        Button("Mark Responded") {
                            $gate.unless(ProGate.edit(access)) { client.clientRespondedAt = Date() }
                        }
                        .font(.caption)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
            }

            if documents.isEmpty {
                Text("No documents yet")
                    .foregroundStyle(PlowRColor.inkSecondary)
                    .font(.subheadline)
            } else {
                ForEach(documents.prefix(3)) { doc in
                    ClientDocumentRow(document: doc, actions: documentActions)
                }
                if documents.count > 3 {
                    NavigationLink {
                        ClientDocumentsListView(client: client)
                    } label: {
                        Text("See All \(documents.count)")
                            .font(.subheadline)
                    }
                }
            }
            HStack(spacing: 0) {
                Button {
                    startDocument(invoice: false)
                } label: {
                    Label("New Proposal", systemImage: "doc.text")
                        .font(.subheadline)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderless)
                Divider().frame(height: 20)
                Button {
                    startDocument(invoice: true)
                } label: {
                    Label("New Invoice", systemImage: "doc.badge.arrow.up")
                        .font(.subheadline)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderless)
            }
        }
        .listRowBackground(PlowRColor.surface)
    }

    // MARK: - Service History

    private var historySection: some View {
        Section(title: "Service History") {
            if client.totalVisits == 0 {
                Text("No route visits recorded yet")
                    .foregroundStyle(PlowRColor.inkSecondary)
                    .font(.subheadline)
            } else {
                LabeledContent("Total Visits", value: "\(client.totalVisits) visit\(client.totalVisits == 1 ? "" : "s")")
                if let last = client.lastServiceDate {
                    LabeledContent("Last Service") {
                        Text(last, format: .dateTime.month(.abbreviated).day().year())
                    }
                }
                if client.averageServiceMinutes > 0 {
                    LabeledContent(ServiceLog.averageTimeLabel) {
                        Text(String(format: "~%.0f min", client.averageServiceMinutes))
                    }
                }
                if client.goalMinutes > 0 && client.averageServiceMinutes > 0 {
                    let diff = client.averageServiceMinutes - Double(client.goalMinutes)
                    LabeledContent("vs. Goal (\(client.goalMinutes)m)") {
                        let label = abs(diff) < 1
                            ? "On target"
                            : (diff > 0 ? "\(Int(diff))m over" : "\(Int(-diff))m under")
                        Text(label)
                            .foregroundStyle(abs(diff) < 2 ? PlowRColor.Status.done.text : (diff > 0 ? PlowRColor.Status.owed.text : PlowRColor.Status.done.text))
                    }
                }
            }
            // Every job, from routes, visits or logged by hand (the Service Log).
            NavigationLink {
                ClientServiceHistoryView(client: client)
            } label: {
                Label("All Work", systemImage: "list.bullet.clipboard")
            }
            // Jobs, visits, invoices and photos together, newest first.
            NavigationLink {
                ClientTimelineView(client: client)
            } label: {
                Label("Timeline", systemImage: "clock")
            }
            // The Service Report (PlowR Pro), here as well as in All Work.
            Button {
                $gate.unless(ProGate.serviceReport(access)) { showingServiceReport = true }
            } label: {
                Label("Service Report", systemImage: PlowRSymbol.serviceReport.name)
            }
        }
        .listRowBackground(PlowRColor.surface)
    }

    // MARK: - Contracts

    private var contractsSection: some View {
        Section {
            ForEach(Contracts.sorted(client.contracts ?? [])) { contract in
                NavigationLink { ContractDetailView(contract: contract) } label: { ContractRow(contract: contract) }
            }
            Button {
                showingNewContract = true
            } label: {
                Label("New Contract", systemImage: "plus")
            }
        } header: {
            Text("Contracts")
                .foregroundStyle(PlowRColor.inkSecondary)
        } footer: {
            SectionNote("An agreement for a period: a season price, a price per visit, or a monthly amount.")
                .font(.caption)
        }
        .listRowBackground(PlowRColor.surface)
    }

    // MARK: - Photos

    /// The photos the gallery shows: any a delete is holding for its Undo
    /// left out, as the gallery leaves them out.
    private var photoCount: Int {
        ClientPageRules.shown(clientPhotos, undo: undoCenter).count
    }

    private var photosSection: some View {
        Section(title: "Photos") {
            NavigationLink {
                ClientPhotoGalleryView(client: client)
            } label: {
                Label("Photos · \(photoCount)", systemImage: "photo.on.rectangle.angled")
            }
        }
        .listRowBackground(PlowRColor.surface)
    }

    // MARK: - Main Property

    private var propertySection: some View {
        Section(title: "Main Property") {
            let zones = client.sortedZones
            if !zones.isEmpty {
                zoneMapPreview(zones: zones)
                    .listRowInsets(EdgeInsets())
            }

            // Adjust Pin is in Edit details, with the address.
            if hasPin {
                Button {
                    loadLookAround()
                } label: {
                    if isLoadingLookAround {
                        ProgressView().scaleEffect(0.8)
                    } else {
                        Label("Street View", systemImage: "binoculars")
                    }
                }
                .disabled(isLoadingLookAround)
            }

            if zones.isEmpty {
                Button {
                    showingPropertyScanner = true
                } label: {
                    Label("Map Service Area", systemImage: "map")
                }
                .disabled(!hasPin)
            } else {
                ForEach(zones) { zone in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(zone.label).font(.subheadline)
                            Text("\(Int(zone.areaSquareFeet)) sq ft · \(zone.terrainLabel)")
                                .font(.caption).foregroundStyle(PlowRColor.inkSecondary)
                        }
                        Spacer()
                    }
                }
                // The scanner's slope lookup, after its Save, couldn't finish.
                if let note = SlopeLookup.note(notChecked: SlopeLookup.shared.notChecked[client.id.uuidString] ?? 0) {
                    Label(note, systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(PlowRColor.inkSecondary)
                }
                Button("Edit Zones") { showingPropertyScanner = true }
            }
        }
        .listRowBackground(PlowRColor.surface)
    }

    @ViewBuilder
    private func zoneMapPreview(zones: [PropertyZone]) -> some View {
        let region = regionForZones(zones)
        Map(initialPosition: .region(region), interactionModes: []) {
            ForEach(zones) { zone in
                MapPolygon(coordinates: zone.coordinates)
                    .foregroundStyle(Color.accentColor.opacity(0.3))
            }
        }
        .frame(height: 160)
        .clipShape(RoundedRectangle(cornerRadius: PlowRLayout.cornerMedium, style: .continuous))
        .overlay(alignment: .bottomTrailing) {
            Label("Edit Zones", systemImage: "pencil")
                .font(.caption2)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(.ultraThinMaterial)
                .clipShape(Capsule())
                .padding(8)
        }
        .contentShape(Rectangle())
        .onTapGesture { showingPropertyScanner = true }
    }

    private func regionForZones(_ zones: [PropertyZone]) -> MKCoordinateRegion {
        // Zones sit on one property, so this frames much tighter than the route
        // maps: 3.5× the zones' box, never narrower than 0.0005°.
        guard let bounds = CoordinateBounds(zones.flatMap { $0.coordinates }) else {
            return MKCoordinateRegion(
                center: CLLocationCoordinate2D(latitude: client.latitude, longitude: client.longitude),
                span: MKCoordinateSpan(latitudeDelta: 0.002, longitudeDelta: 0.002)
            )
        }
        return bounds.region(padding: 3.5, minimumDelta: 0.0005)
    }

    private func loadLookAround() {
        isLoadingLookAround = true
        Task {
            let coord = CLLocationCoordinate2D(latitude: client.latitude, longitude: client.longitude)
            let request = MKLookAroundSceneRequest(coordinate: coord)
            lookAroundScene = try? await request.scene
            isLoadingLookAround = false
            if lookAroundScene != nil {
                showingLookAround = true
            } else {
                showingLookAroundUnavailable = true
            }
        }
    }

    // MARK: - Other Properties

    /// The property page, for a property or a new one.
    private struct PropertySheet: Identifiable {
        let property: Property?
        var id: String { property?.id.uuidString ?? "new" }
    }

    private var otherPropertiesSection: some View {
        Section {
            ForEach(Place.ordered(client.properties ?? [])) { property in
                Button {
                    propertySheet = PropertySheet(property: property)
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(Place.of(property).label).foregroundStyle(.primary)
                            if !property.label.isEmpty {
                                Text(property.address).font(.caption).foregroundStyle(PlowRColor.inkSecondary)
                            }
                        }
                        Spacer()
                        if property.needsAddressFix {
                            StatusChip("Address not found", systemImage: AddressNotFoundLabel.symbol, status: AddressNotFoundLabel.status)
                        }
                        if !property.isActive { StatusChip("Inactive", status: .neutral) }
                    }
                }
            }
            Button {
                propertySheet = PropertySheet(property: nil)
            } label: {
                Label("Add Property", systemImage: "plus")
            }
        } header: {
            Text("Other Properties")
                .foregroundStyle(PlowRColor.inkSecondary)
        } footer: {
            SectionNote("Other places you work for this client, like a rental or a second lot. Each can go on routes and the schedule by itself.")
                .font(.caption)
        }
        .listRowBackground(PlowRColor.surface)
    }

    // MARK: - Mark Inactive, Delete

    private var statusSection: some View {
        Section {
            if client.isActive {
                // Never gated: an inactive client doesn't count, the way back
                // to the free tier when read only.
                Button("Mark Inactive") { markInactive() }
            } else {
                // Marking them active again: one more client.
                Button("Mark Active") {
                    $gate.unless(ProGate.bringBack(client, access)) {
                        ClientRemoval.setActive(true, for: client, in: modelContext)
                    }
                }
            }
            // Never gated (deleting by choice); the client list's dialog.
            Button("Delete Client", role: .destructive) {
                deleteRequest = ClientDeletion.Request(client, in: modelContext)
            }
        } header: {
            Text("Client Status")
                .foregroundStyle(PlowRColor.inkSecondary)
        } footer: {
            SectionNote(client.isActive
                        ? "Inactive clients don't count toward the free tier's \(Access.freeClientLimit). They come off their routes."
                        : "Marking them active again doesn't put them back on routes.")
        }
        .listRowBackground(PlowRColor.surface)
    }

    /// Asks first when they're on a route: marking inactive takes them off.
    private func markInactive() {
        let footprint = ClientRemoval.footprint(of: client, in: modelContext)
        if footprint.routeNames.isEmpty {
            ClientRemoval.setActive(false, for: client, in: modelContext)
        } else {
            deactivatingFootprint = footprint
        }
    }
}

/// An upcoming visit: day, time and status.
private struct UpcomingVisitRow: View {
    let visit: ScheduledVisit

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "calendar")
                .foregroundStyle(PlowRColor.brand)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(visit.scheduledDate, format: .dateTime.weekday(.abbreviated).month(.abbreviated).day())
                    .font(.subheadline)
                    .foregroundStyle(PlowRColor.ink)
                Text(visit.scheduledDate, style: .time)
                    .font(.caption)
                    .foregroundStyle(PlowRColor.inkSecondary)
            }
            Spacer()
            Label(visit.status.rawValue, systemImage: visit.status.systemImage)
                .font(.caption2)
                .foregroundStyle(visit.status.chipStatus.text)
        }
    }
}

/// See All under Upcoming Visits: every visit ahead, each opening its sheet.
private struct ClientUpcomingVisitsView: View {
    let client: Client
    let visits: [ScheduledVisit]
    @State private var visitToOpen: ScheduledVisit?

    var body: some View {
        List {
            Section(title: "Upcoming Visits") {
                ForEach(visits) { visit in
                    Button { visitToOpen = visit } label: { UpcomingVisitRow(visit: visit) }
                        .visitRowAccessibility(visit, status: visit.status.rawValue)
                }
            }
            .listRowBackground(PlowRColor.surface)
        }
        .plowRGrouped()
        .navigationTitle(client.name)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $visitToOpen) { VisitSheet(visit: $0) }
    }
}
