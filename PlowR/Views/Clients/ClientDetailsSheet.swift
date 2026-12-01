import SwiftUI
import SwiftData
import CoreLocation
import MapKit

/// Edit details: the client's fields, opened from Edit on the client's page
/// (ClientPageView). Cancel and the swipe close it at once when nothing
/// changed and ask first when something did (`asksBeforeDiscarding`); Save
/// writes the client through the one save path (ClientDraft, the address
/// lookup, ClientStops, ClientRemoval). Read only, it shows `ReadOnlyNotice`
/// instead (`.editsNeedPro()`).
struct ClientDetailsSheet: View {
    /// Where the sheet opens: at the top, or scrolled to the address (Set
    /// Pin on the page, for a client with no pin).
    enum Start { case top, address }

    let client: Client
    var start: Start = .top

    var body: some View {
        NavigationStack {
            ClientDetailsForm(client: client, start: start)
        }
        .editsNeedPro()
    }
}

private struct ClientDetailsForm: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Environment(AuthManager.self) private var authManager
    @Environment(\.access) private var access
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var gate: ProGate?

    let client: Client
    let start: ClientDetailsSheet.Start
    /// The client's address and pin as this sheet knows them: when it
    /// opened, or after Adjust Pin or Move Pin changed them.
    @State private var originalAddress: String
    @State private var originalPin: PinPlacement.Pin

    @Query private var allPaymentMethods: [PaymentMethod]
    @Query private var allServiceItems: [ServiceItem]

    /// What the sheet edits (ClientDraft): compared with the client as saved
    /// for Cancel, written back by Save.
    @State private var draft: ClientDraft
    /// Default Discount as typed; read into the draft when it's a percent
    /// from 0 to 100 (ClientPageRules.discount).
    @State private var discountText: String
    @State private var newTag = ""
    @State private var geocodedCoordinate: CLLocationCoordinate2D?
    /// A pin from the pin screen that Save pairs with the typed address
    /// (PinPlacement.Field.handPin).
    @State private var handPin: PinPlacement.Pin?
    /// The address taken from the map on the pin screen, until the sheet
    /// closes (PinPlacement.field).
    @State private var addressChosenOnPinScreen: String?
    @State private var isSaving = false
    @State private var addressCompleter = AddressCompleter()
    @State private var showingLocationAdjust = false
    /// The new address couldn't be put on the map: save it without a pin,
    /// try again, or check it.
    @State private var lookupProblem: AddressPin.Problem?
    /// The address being looked up, as it was when Save was tapped.
    @State private var lookedUpAddress = ""
    /// Save marks the client inactive, which takes them off these routes.
    @State private var deactivatingFootprint: ClientRemoval.Footprint?

    private enum Field: Hashable { case name, phone, email, address, discount }
    @FocusState private var focus: Field?

    init(client: Client, start: ClientDetailsSheet.Start) {
        self.client = client
        self.start = start
        _originalAddress = State(initialValue: client.address)
        _originalPin = State(initialValue: .init(latitude: client.latitude, longitude: client.longitude))
        _draft = State(initialValue: ClientDraft(client))
        _discountText = State(initialValue: ClientPageRules.discountText(client.defaultDiscountPercent))
    }

    private var hasUnsavedChanges: Bool {
        ClientPageRules.hasChanges(draft, saved: ClientDraft(client), discountText: discountText)
    }

    /// Comped ignores the discount text (ClientPageRules.canSave).
    private var canSave: Bool { ClientPageRules.canSave(draft, discountText: discountText) }

    // MARK: - Body

    var body: some View {
        ScrollViewReader { proxy in
            Form {
                contactSection
                serviceAddressSection
                    .id(Field.address)
                billingSection
                routeSettingsSection
                tagsSection
                notesSection
            }
            .plowRGrouped()
            .onAppear {
                if start == .address { proxy.scrollTo(Field.address, anchor: .top) }
            }
        }
        // Nothing changes while the new address is looked up, and the sheet
        // can't be closed mid-lookup.
        .disabled(isSaving)
        .navigationTitle("Edit Details")
        .navigationBarTitleDisplayMode(.inline)
        .asksBeforeDiscarding(hasChanges: hasUnsavedChanges, isBusy: isSaving) { dismiss() }
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                if isSaving {
                    ProgressView().scaleEffect(0.8)
                } else {
                    Button("Save") { $gate.unless(ProGate.edit(access)) { save() } }
                        .disabled(!canSave)
                }
            }
            // Number pads have no Return key.
            ToolbarItemGroup(placement: .keyboard) {
                if focus == .phone {
                    Spacer()
                    Button("Next") { focus = .email }
                } else if focus == .discount {
                    Spacer()
                    Button("Done") { focus = nil }
                }
            }
        }
        // The client changed underneath (Schedule making them active again, an
        // edit synced from another device): fields not edited here follow.
        .onChange(of: ClientDraft(client)) { old, new in
            if originalAddress == old.address { originalAddress = new.address }
            if ClientPageRules.discount(typed: discountText) == old.defaultDiscountPercent {
                discountText = ClientPageRules.discountText(new.defaultDiscountPercent)
            }
            draft = draft.rebased(from: old, to: new)
        }
        .onChange(of: discountText) { _, text in
            if let percent = ClientPageRules.discount(typed: text) { draft.defaultDiscountPercent = percent }
        }
        .addressLookupAlert($lookupProblem, saveWithoutPin: {
            // A client with no pin yet: saved without one.
            client.changeAddress(to: lookedUpAddress)
            client.latitude = 0
            client.longitude = 0
            ClientStops.update(for: client)
            dismiss()
        }, tryAgain: {
            saveChanges()
        }, keepCurrentPin: AddressPin.exists(latitude: client.latitude, longitude: client.longitude) ? {
            // The new address with the pin the client has (a corrected spelling
            // of the same house, say); Adjust Pin moves it if it's a new place.
            client.changeAddress(to: lookedUpAddress)
            ClientStops.update(for: client)
            dismiss()
        } : nil)
        .proGateSheet($gate)
        .sheet(isPresented: $showingLocationAdjust, onDismiss: takePinFromClient) {
            NavigationStack {
                LocationAdjustView(client: client, pendingAddress: pendingAddress, startingPin: pendingPin,
                                   onAddressChosen: { addressChosenOnPinScreen = $0 })
            }
        }
        .confirmationDialog(
            "Mark \(draft.name) Inactive?",
            isPresented: Binding(
                get: { deactivatingFootprint != nil },
                set: { if !$0 { deactivatingFootprint = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Save and Mark Inactive", role: .destructive) {
                deactivatingFootprint = nil
                saveChanges()
            }
            Button("Cancel", role: .cancel) { deactivatingFootprint = nil }
        } message: {
            if let footprint = deactivatingFootprint {
                Text(ClientRemoval.deactivateMessage(for: footprint))
            }
        }
    }

    // MARK: - Contact

    private var contactSection: some View {
        Section(title: "Contact") {
            GrowingTextField("Full Name", text: $draft.name)
                .textContentType(.name)
                .textInputAutocapitalization(.words)
                .submitLabel(.next)
                .focused($focus, equals: .name)
                .onSubmit { focus = .phone }
            GrowingTextField("Phone Number", text: $draft.phone)
                .textContentType(.telephoneNumber)
                .keyboardType(.phonePad)
                .focused($focus, equals: .phone)
            GrowingTextField("Email (optional)", text: $draft.email)
                .textContentType(.emailAddress)
                .keyboardType(.emailAddress)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.next)
                .focused($focus, equals: .email)
                .onSubmit { focus = .address }
            Toggle(isOn: $draft.isActive) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Active client")
                    Text("Inactive clients are listed separately and taken off their routes")
                        .font(.caption)
                        .foregroundStyle(PlowRColor.inkSecondary)
                }
            }
        }
        .listRowBackground(PlowRColor.surface)
    }

    // MARK: - Service Address and pin

    private var serviceAddressSection: some View {
        Section {
            GrowingTextField("Street Address", text: $draft.address)
                .textContentType(.fullStreetAddress)
                .submitLabel(.done)
                .focused($focus, equals: .address)
                .onChange(of: draft.address) { _, v in
                    // Not typed: the address a new pin brought.
                    guard v != originalAddress else {
                        geocodedCoordinate = nil
                        addressCompleter.clear()
                        return
                    }
                    if addressCompleter.fieldChanged(to: v) { geocodedCoordinate = nil }
                }

            if !addressCompleter.completions.isEmpty {
                ForEach(addressCompleter.completions, id: \.self) { completion in
                    Button {
                        Task {
                            let result = await addressCompleter.resolve(completion)
                            draft.address = result.address
                            geocodedCoordinate = result.coordinate
                            addressCompleter.clear()
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(completion.title)
                                .foregroundStyle(.primary)
                            if !completion.subtitle.isEmpty {
                                Text(completion.subtitle)
                                    .font(.caption)
                                    .foregroundStyle(PlowRColor.inkSecondary)
                            }
                        }
                    }
                }
            }

            // No pin (the address couldn't be found): set it by hand, or the
            // client stays off route maps.
            Button {
                showingLocationAdjust = true
            } label: {
                if AddressPin.exists(latitude: client.latitude, longitude: client.longitude) {
                    Label("Adjust Pin", systemImage: "mappin.and.ellipse")
                } else {
                    Label("Set Pin on the Map", systemImage: "mappin.and.ellipse")
                }
            }
        } header: {
            Text("Service Address")
                .foregroundStyle(PlowRColor.inkSecondary)
        } footer: {
            if client.needsAddressFix {
                AddressNotFoundLabel(detail: "The map couldn't find this address, so this client has no pin and isn't on route maps. Correct the address, or set the pin with Set Pin on the Map.")
            }
        }
        .listRowBackground(PlowRColor.surface)
    }

    // MARK: - Billing

    private var paymentLabels: [String] {
        ClientPageRules.paymentLabels(allPaymentMethods, operatorID: client.operatorID)
    }

    private var billingSection: some View {
        Section {
            let labels = paymentLabels
            if labels.isEmpty {
                // Nothing to choose from: the methods are set up in Settings.
                LabeledContent("Preferred Payment") {
                    Text(draft.preferredPayment.isEmpty ? "Not set" : ClientPageRules.paymentTitle(draft.preferredPayment))
                        .foregroundStyle(PlowRColor.inkSecondary)
                }
                Text("Add payment methods in Settings")
                    .font(.caption)
                    .foregroundStyle(PlowRColor.inkSecondary)
            } else {
                Picker("Preferred Payment", selection: $draft.preferredPayment) {
                    ForEach(ClientPageRules.paymentChoices(labels: labels, stored: draft.preferredPayment),
                            id: \.self) { choice in
                        Text(choice.title).tag(choice.tag)
                    }
                }
            }

            Toggle("Comped / No Charge", isOn: $draft.isComped)

            Toggle(isOn: $draft.taxExempt) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Tax Exempt")
                    Text("New invoices and proposals start at 0% tax instead of your rate in Business Profile")
                        .font(.caption)
                        .foregroundStyle(PlowRColor.inkSecondary)
                }
            }

            if !draft.isComped {
                HStack {
                    Text("Default Discount")
                    Spacer()
                    TextField("None", text: $discountText)
                        .keyboardType(.decimalPad)
                        .multilineTextAlignment(.trailing)
                        .focused($focus, equals: .discount)
                        .frame(maxWidth: 100)
                        .accessibilityLabel("Default Discount, percent")
                    Text("%")
                        .foregroundStyle(PlowRColor.inkSecondary)
                }
                if ClientPageRules.discount(typed: discountText) == nil {
                    Text("Enter a discount from 0 to 100%.")
                        .font(.caption)
                        .foregroundStyle(PlowRColor.Status.overdue.text)
                }
            }
        } header: {
            Text("Billing & Preferences")
                .foregroundStyle(PlowRColor.inkSecondary)
        }
        .listRowBackground(PlowRColor.surface)
    }

    // MARK: - Route settings

    private var clientServices: [ServiceItem] {
        allServiceItems
            .filter { $0.operatorID == authManager.userID && $0.isActive }
            .sorted { ServiceLog.catalogOrder($0, $1) }
    }

    private var routeSettingsSection: some View {
        Section {
            if clientServices.isEmpty {
                StandardServicesOffer(operatorID: authManager.userID)
            } else {
                NavigationLink {
                    expectedServicePickerView
                } label: {
                    HStack {
                        Text("Expected Services")
                        Spacer()
                        Text(draft.expectedServiceIDs.isEmpty ? "None" : "\(draft.expectedServiceIDs.count) selected")
                            .foregroundStyle(PlowRColor.inkSecondary)
                    }
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("Route Notes")
                    .font(.caption)
                    .foregroundStyle(PlowRColor.inkSecondary)
                TextField("Notes shown during active route (gate codes, special instructions…)", text: $draft.defaultStopNotes, axis: .vertical)
                    .lineLimit(typeSize.isAccessibilitySize ? 8 : 3)
            }
            Toggle(isOn: $draft.skipNotificationPrompt) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Skip arrival message prompt")
                    Text("Won't ask to notify when you arrive")
                        .font(.caption)
                        .foregroundStyle(PlowRColor.inkSecondary)
                }
            }
            Stepper(value: $draft.goalMinutes, in: 0...180, step: 5) {
                HStack {
                    Text("Stop goal time")
                    Spacer()
                    Text(draft.goalMinutes == 0 ? "Not set" : "\(draft.goalMinutes) min")
                        .foregroundStyle(draft.goalMinutes == 0 ? PlowRColor.inkSecondary : Color.primary)
                }
            }
        } header: {
            Text("Route Settings")
                .foregroundStyle(PlowRColor.inkSecondary)
        } footer: {
            SectionNote("Expected Services are what this client's route stops expect, except a stop given its own on its route. Route Notes show at every stop for this client, on every route; changes here reach those stops too.")
                .font(.caption)
        }
        .listRowBackground(PlowRColor.surface)
    }

    private var expectedServicePickerView: some View {
        List {
            ForEach(clientServices) { service in
                let isSelected = draft.expectedServiceIDs.contains(service.id.uuidString)
                Button {
                    if isSelected { draft.expectedServiceIDs.remove(service.id.uuidString) }
                    else          { draft.expectedServiceIDs.insert(service.id.uuidString) }
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(isSelected ? PlowRColor.brand : PlowRColor.inkSecondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(service.name).foregroundStyle(.primary)
                            Text(service.category.capitalized)
                                .font(.caption).foregroundStyle(PlowRColor.inkSecondary)
                        }
                    }
                }
            }
            .listRowBackground(PlowRColor.surface)
        }
        .plowRGrouped()
        .navigationTitle("Expected Services")
        .navigationBarTitleDisplayMode(.inline)
    }

    // MARK: - Tags

    private static let tagSuggestions = [
        "Residential", "Commercial", "Priority", "Seasonal",
        "Driveway Only", "Walkways", "Back Lot", "Comped"
    ]

    private var tagsSection: some View {
        Section {
            if !draft.tags.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(draft.tags, id: \.self) { tag in
                            HStack(spacing: 4) {
                                Text(tag)
                                    .font(.caption.weight(.semibold))
                                Button {
                                    draft.tags.removeAll { $0 == tag }
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.caption)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Remove \(tag)")
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color.accentColor.opacity(0.12))
                            .foregroundStyle(Color.accentColor)
                            .clipShape(Capsule())
                        }
                    }
                    .padding(.vertical, 4)
                }
                .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
            }
            HStack {
                TextField("Add tag…", text: $newTag)
                    .submitLabel(.done)
                    .onSubmit { addTag() }
                Button("Add") { addTag() }
                    .disabled(newTag.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            let suggestions = Self.tagSuggestions.filter { !draft.tags.contains($0) }
            if !suggestions.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(suggestions, id: \.self) { suggestion in
                            Button {
                                draft.tags.append(suggestion)
                            } label: {
                                Text("+ \(suggestion)")
                                    .font(.caption.weight(.medium))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 4)
                                    .background(PlowRColor.raised)
                                    .foregroundStyle(PlowRColor.inkSecondary)
                                    .clipShape(Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 2)
                }
                .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 4, trailing: 16))
            }
        } header: {
            Text("Tags")
                .foregroundStyle(PlowRColor.inkSecondary)
        } footer: {
            SectionNote("Group clients for bulk messaging — e.g. Residential, Priority, Seasonal.")
                .font(.caption)
        }
        .listRowBackground(PlowRColor.surface)
    }

    private func addTag() {
        let trimmed = newTag.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, !draft.tags.contains(trimmed) else { return }
        draft.tags.append(trimmed)
        newTag = ""
    }

    // MARK: - Notes

    private var notesSection: some View {
        Section {
            TextField("Internal notes…", text: $draft.notes, axis: .vertical)
                .lineLimit(3...8)
        } header: {
            Text("Notes")
                .foregroundStyle(PlowRColor.inkSecondary)
        } footer: {
            SectionNote("Private notes about this client — not shown on route or documents.")
                .font(.caption)
        }
        .listRowBackground(PlowRColor.surface)
    }

    // MARK: - Save

    /// A new address typed here and not saved yet, and its pin (picked, or
    /// set by hand): the pin screen shows that address and opens at that pin.
    private var pendingAddress: String? { draft.address != originalAddress ? draft.address : nil }
    private var pendingPin: PinPlacement.Pin? {
        geocodedCoordinate.map { .init(latitude: $0.latitude, longitude: $0.longitude) } ?? handPin
    }

    /// Adjust Pin saves the client's pin, and the address there, itself;
    /// this sheet takes them. Save used to write back the address it opened
    /// with, and could look an address typed before up again over the pin
    /// just set by hand. Which pins keep what was typed: PinPlacement.field.
    private func takePinFromClient() {
        let before = PinPlacement.Field(
            text: draft.address, original: originalAddress, originalPin: originalPin,
            pickedPin: geocodedCoordinate.map { .init(latitude: $0.latitude, longitude: $0.longitude) },
            handPin: handPin)
        let after = PinPlacement.field(before, afterPinSheetWith: client.address,
                                       .init(latitude: client.latitude, longitude: client.longitude),
                                       chosen: addressChosenOnPinScreen)
        addressChosenOnPinScreen = nil
        originalPin = after.originalPin
        originalAddress = after.original
        draft.address = after.text
        geocodedCoordinate = after.pickedPin.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }
        handPin = after.handPin
    }

    private func save() {
        // Marking them active again: one more client.
        if draft.isActive, let blocked = ProGate.bringBack(client, access) {
            gate = blocked
            return
        }
        if client.isActive, !draft.isActive {
            let footprint = ClientRemoval.footprint(of: client, in: modelContext)
            if !footprint.routeNames.isEmpty {
                deactivatingFootprint = footprint
                return
            }
        }
        saveChanges()
    }

    private func saveChanges() {
        isSaving = true
        draft.applyExceptAddressAndActive(to: client)
        // Now, not only once the address is settled: a failed lookup ends on
        // the address with these already saved, and the Route Notes, name
        // and phone must reach the stops either way.
        ClientStops.update(for: client)
        ClientRemoval.setActive(draft.isActive, for: client, in: modelContext)

        // Every path ends with the client's stops following (ClientStops): a
        // new name, phone, address or pin reaches their routes.
        // A picked suggestion's pin, or one set by hand (typing keeps it).
        let pinForSave = geocodedCoordinate ?? handPin.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }
        if let coord = pinForSave, draft.address != originalAddress {
            client.changeAddress(to: draft.address)
            client.latitude = coord.latitude
            client.longitude = coord.longitude
            ClientStops.update(for: client)
            isSaving = false
            dismiss()
            return
        }

        if draft.address != originalAddress, !draft.address.isEmpty {
            // Taken now: the lookup waits on the network.
            let typed = draft.address
            lookedUpAddress = typed
            lookupProblem = nil
            Task {
                let lookup = await AddressPin.lookUp(typed)
                isSaving = false
                switch lookup {
                case let .found(latitude, longitude):
                    client.changeAddress(to: typed)
                    client.latitude = latitude
                    client.longitude = longitude
                    ClientStops.update(for: client)
                    dismiss()
                case .failed(let problem):
                    // It used to keep the old address's pin, and say nothing.
                    lookupProblem = problem
                }
            }
        } else {
            client.changeAddress(to: draft.address)
            ClientStops.update(for: client)
            isSaving = false
            dismiss()
        }
    }
}

extension ClientDetailsSheet.Start: Identifiable {
    var id: Self { self }
}
