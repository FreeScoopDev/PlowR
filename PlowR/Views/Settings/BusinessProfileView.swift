import SwiftUI
import SwiftData
import PhotosUI
import UIKit

extension Color {
    nonisolated init?(hex: String) {
        let h = hex.trimmingCharacters(in: .alphanumerics.inverted)
        guard h.count == 6, let value = UInt32(h, radix: 16) else { return nil }
        self.init(
            red:   Double((value >> 16) & 0xFF) / 255,
            green: Double((value >>  8) & 0xFF) / 255,
            blue:  Double( value        & 0xFF) / 255
        )
    }

    /// "1E3A8A". Rounded: truncating lost a step on some values, so the
    /// profile's colour could darken a little on every save. Clamped: a
    /// colour picked outside sRGB (Display P3) has components beyond 0...1,
    /// which made hex no colour could be read back from.
    var hexString: String {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(self).getRed(&r, green: &g, blue: &b, alpha: &a)
        func byte(_ c: CGFloat) -> Int { Int((min(max(c, 0), 1) * 255).rounded()) }
        return String(format: "%02X%02X%02X", byte(r), byte(g), byte(b))
    }
}

struct BusinessProfileView: View {
    /// The accent the form shows for a profile's stored hex: that colour, or
    /// the app's navy (BusinessProfile's default) for no profile yet or hex
    /// that can't be read. It was system blue, so a new profile's first save
    /// wrote blue over the navy default.
    static func accent(for hex: String?) -> Color {
        hex.flatMap { Color(hex: $0) } ?? PlowRColor.navy
    }

    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Environment(AuthManager.self) private var authManager
    @Query private var profiles: [BusinessProfile]

    @State private var companyName = ""
    @State private var phone = ""
    @State private var email = ""
    @State private var tagline = ""
    @State private var licenseNumber = ""
    @State private var taxNumber = ""
    @State private var address = ""
    /// The terms picked; nil while the profile never chose and the picker
    /// wasn't touched, so saving doesn't turn "never chosen" into a choice.
    @State private var paymentTerms: Int?
    /// 0: not set; 1–12: the month the season starts.
    @State private var seasonStartMonth = 0
    @State private var defaultDisclaimer = ""
    @State private var defaultTaxRate = ""
    @State private var accentColor: Color = Self.accent(for: nil)
    @State private var colorPDFs = true
    @State private var compactHeader = false
    @State private var logoItem: PhotosPickerItem?
    @State private var logoImage: Image?
    @State private var logoData: Data?
    /// Remove Logo was tapped: Save clears the profile's logo.
    @State private var logoRemoved = false
    /// What the form held once loaded: Back asks only if it differs.
    @State private var openedFields: BusinessProfileFields?

    private var fields: BusinessProfileFields {
        BusinessProfileFields(companyName: companyName, phone: phone, email: email, tagline: tagline,
                              licenseNumber: licenseNumber, taxNumber: taxNumber, address: address, paymentTerms: paymentTerms,
                              seasonStartMonth: seasonStartMonth, defaultDisclaimer: defaultDisclaimer,
                              defaultTaxRate: defaultTaxRate, colorPDFs: colorPDFs, accentHex: accentColor.hexString,
                              compactHeader: compactHeader, logoData: logoData)
    }

    private var hasChanges: Bool { openedFields.map { $0 != fields } ?? false }

    private var profile: BusinessProfile? {
        BusinessProfiles.current(profiles, operatorID: authManager.userID)
    }

    // PlowR Pro: read only, this editor shows why instead (EditsNeedPro).
    var body: some View { editor.editsNeedPro() }

    @ViewBuilder private var editor: some View {
        Form {
            Section {
                HStack {
                    Spacer()
                    VStack(spacing: 12) {
                        if let logoImage {
                            logoImage
                                .resizable()
                                .scaledToFill()
                                .frame(width: 90, height: 90)
                                .clipShape(RoundedRectangle(cornerRadius: PlowRLayout.cornerLarge, style: .continuous))
                        } else {
                            RoundedRectangle(cornerRadius: PlowRLayout.cornerLarge, style: .continuous)
                                .fill(PlowRColor.raised)
                                .frame(width: 90, height: 90)
                                .overlay {
                                    Image(systemName: "building.2")
                                        .font(.title)
                                        .foregroundStyle(PlowRColor.inkSecondary)
                                }
                        }
                        HStack(spacing: PlowRLayout.space4) {
                            PhotosPicker(selection: $logoItem, matching: .images) {
                                Text(logoImage == nil ? "Add Logo" : "Change Logo")
                                    .font(.caption)
                            }
                            .buttonStyle(.borderless)
                            if logoData != nil {
                                Button("Remove Logo", role: .destructive) {
                                    logoData = nil
                                    logoImage = nil
                                    logoRemoved = true
                                }
                                .font(.caption)
                                .buttonStyle(.borderless)
                            }
                        }
                    }
                    Spacer()
                }
                .listRowBackground(Color.clear)
            }
            .listRowBackground(PlowRColor.surface)

            Section {
                GrowingTextField("Company Name", text: $companyName)
                GrowingTextField("Phone", text: $phone)
                    .keyboardType(.phonePad)
                    .textContentType(.telephoneNumber)
                GrowingTextField("Email", text: $email)
                    .keyboardType(.emailAddress)
                    .textContentType(.emailAddress)
                    .autocapitalization(.none)
                GrowingTextField("Tagline (optional)", text: $tagline)
            } header: {
                SectionTitle("Business Info")
            } footer: {
                // Save is off without a name: say so once there's something to save.
                if let opened = openedFields, fields.needsNameNote(comparedWith: opened) {
                    SectionNote("Add a company name to save. It's on every proposal and invoice.")
                }
            }
            .listRowBackground(PlowRColor.surface)

            Section {
                TextField("Mailing Address", text: $address, axis: .vertical)
                    .lineLimit(2...3)
                    .textContentType(.fullStreetAddress)
            } header: {
                SectionTitle("Mailing Address")
            } footer: {
                SectionNote("Printed on your proposals and invoices, and under Make check payable to, so clients know where to mail a check. Up to three lines are printed.")
            }
            .listRowBackground(PlowRColor.surface)

            Section {
                Picker("Payment Terms", selection: Binding(
                    get: { InvoiceTerms.days(stored: paymentTerms) },
                    set: { paymentTerms = $0 })) {
                    ForEach(InvoiceTerms.choices, id: \.self) { days in
                        Text(InvoiceTerms.name(days: days)).tag(days)
                    }
                }
            } header: {
                SectionTitle("Invoices")
            } footer: {
                SectionNote("New invoices are due this many days after they're made, and their PDFs say so. You can still change the due date on any invoice. Invoices already made keep theirs.")
            }
            .listRowBackground(PlowRColor.surface)

            Section {
                Picker("Season Starts", selection: $seasonStartMonth) {
                    Text("None").tag(0)
                    ForEach(Array(BusinessProfiles.seasonMonthNames().enumerated()), id: \.offset) { index, name in
                        Text(name).tag(index + 1)
                    }
                }
            } header: {
                SectionTitle("Season")
            } footer: {
                SectionNote("The month your work year begins, for season totals of your expenses.")
            }
            .listRowBackground(PlowRColor.surface)

            Section {
                GrowingTextField("License / Certification Number", text: $licenseNumber)
                TextField("Tax ID", text: $taxNumber)
                    .autocorrectionDisabled()
            } header: {
                SectionTitle("Optional")
            } footer: {
                SectionNote("Tax ID is printed on your invoices. Leave it empty if you don't want it shown.")
            }
            .listRowBackground(PlowRColor.surface)

            Section {
                Toggle("Color proposals & invoices", isOn: $colorPDFs)
                if colorPDFs {
                    ColorPicker("Accent color", selection: $accentColor, supportsOpacity: false)
                }
                Toggle("Compact header", isOn: $compactHeader)
            } header: {
                Text("PDF Appearance")
                    .foregroundStyle(PlowRColor.inkSecondary)
            } footer: {
                SectionNote("Compact header uses a smaller document title — useful when a wide logo fills the header.")
            }
            .listRowBackground(PlowRColor.surface)

            Section {
                LabeledContent("Sales Tax Rate") {
                    HStack(spacing: 2) {
                        TextField("0", text: $defaultTaxRate)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                        Text("%").foregroundStyle(PlowRColor.inkSecondary)
                    }
                }
                if Proposal.readTaxRate(defaultTaxRate) == nil {
                    Text("Enter a rate from 0 to 100, such as 6.625.")
                        .font(.footnote)
                        .foregroundStyle(PlowRColor.Status.overdue.text)
                }
            } header: {
                Text("Tax")
                    .foregroundStyle(PlowRColor.inkSecondary)
            } footer: {
                SectionNote("Put on every new invoice and proposal, and you can change it on any one. Leave it at 0 if you don't charge sales tax. Whether your services are taxed, and at what rate, depends on your state: check with your state or an accountant.")
            }
            .listRowBackground(PlowRColor.surface)

            Section(title: "Default Proposal Disclaimer") {
                TextEditor(text: $defaultDisclaimer)
                    .frame(minHeight: 80)
            }
            .listRowBackground(PlowRColor.surface)
        }
        .plowRGrouped()
        .navigationTitle("Business Profile")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") { save() }
                    .disabled(!fields.canSave)
            }
        }
        .asksBeforeLeaving(hasChanges: hasChanges, isBusy: false, canSave: fields.canSave,
                           message: "Your changes to the business profile haven't been saved.",
                           cantSaveMessage: fields.cantSaveMessage ?? "",
                           save: save, discard: { dismiss() })
        .onAppear {
            // Once: a second appear would type the saved profile over edits.
            guard openedFields == nil else { return }
            loadProfile()
            openedFields = fields
        }
        .onChange(of: logoItem) { _, newItem in
            Task {
                if let original = try? await newItem?.loadTransferable(type: Data.self),
                   // Without its location, at most PhotoSize's logo size.
                   let data = await Task.detached(operation: { PhotoSize.shrunk(original, .logo) }).value {
                    logoData = data
                    logoRemoved = false
                    if let uiImage = UIImage(data: data) {
                        logoImage = Image(uiImage: uiImage)
                    }
                }
            }
        }
    }

    private func loadProfile() {
        guard let p = profile else { return }
        companyName = p.companyName
        phone = p.phone
        email = p.email
        tagline = p.tagline
        licenseNumber = p.licenseNumber
        taxNumber = p.taxNumber
        address = p.address
        paymentTerms = p.paymentTermsDays
        seasonStartMonth = BusinessProfiles.seasonStartMonth(p)
        defaultDisclaimer = p.defaultDisclaimer
        defaultTaxRate = p.defaultTaxRate > 0 ? Proposal.percentText(p.defaultTaxRate) : ""
        colorPDFs = p.colorPDFs
        compactHeader = p.compactHeader
        accentColor = Self.accent(for: p.accentColorHex)
        if let data = p.logoData, let uiImage = UIImage(data: data) {
            logoImage = Image(uiImage: uiImage)
            logoData = data
        }
    }

    private func save() {
        let p = profile ?? {
            let new = BusinessProfile(operatorID: authManager.userID)
            modelContext.insert(new)
            return new
        }()
        p.companyName = companyName
        p.phone = phone
        p.email = email
        p.tagline = tagline
        p.licenseNumber = licenseNumber
        p.taxNumber = taxNumber.trimmingCharacters(in: .whitespacesAndNewlines)
        p.address = address.trimmingCharacters(in: .whitespacesAndNewlines)
        if let paymentTerms { p.paymentTermsDays = paymentTerms }
        if p.seasonStartMonth != seasonStartMonth { p.seasonStartMonth = seasonStartMonth }
        p.defaultDisclaimer = defaultDisclaimer
        p.defaultTaxRate = Proposal.taxRate(typed: defaultTaxRate)
        p.colorPDFs = colorPDFs
        p.compactHeader = compactHeader
        p.accentColorHex = accentColor.hexString
        BusinessProfiles.setLogo(logoData, removed: logoRemoved, on: p)
        dismiss()
    }
}
