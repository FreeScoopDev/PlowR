import SwiftUI
import SwiftData

struct PaymentMethodsView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(AuthManager.self) private var authManager
    @Query private var allMethods: [PaymentMethod]
    @State private var showingAdd = false

    private var myMethods: [PaymentMethod] {
        allMethods
            .filter { $0.operatorID == authManager.userID }
            .sorted { $0.sortOrder < $1.sortOrder }
    }

    // PlowR Pro: read only, this editor shows why instead (EditsNeedPro).
    var body: some View { editor.editsNeedPro() }

    @ViewBuilder private var editor: some View {
        List {
            if myMethods.isEmpty {
                ContentUnavailableView(
                    "No Payment Methods",
                    systemImage: "creditcard",
                    description: Text("Add the ways clients can pay you. These appear on invoices.")
                )
                .listRowBackground(Color.clear)
            } else {
                ForEach(myMethods) { method in
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(method.label)
                                .font(.subheadline.weight(.medium))
                            Text(method.displayValue)
                                .font(.caption)
                                .foregroundStyle(PlowRColor.inkSecondary)
                                .lineLimit(1)
                        }
                        Spacer()
                        Toggle("", isOn: Binding(
                            get: { method.isActive },
                            set: { method.isActive = $0 }
                        ))
                        .labelsHidden()
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                        Button(role: .destructive) {
                            modelContext.delete(method)
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    }
                }
                .onMove { indices, destination in
                    var reordered = myMethods
                    reordered.move(fromOffsets: indices, toOffset: destination)
                    for (i, m) in reordered.enumerated() { m.sortOrder = i }
                }
                .listRowBackground(PlowRColor.surface)
            }
        }
        .plowRGrouped()
        .navigationTitle("Payment Methods")
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { showingAdd = true } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("Add Payment Method")
            }
            ToolbarItem(placement: .topBarLeading) {
                EditButton()
            }
        }
        .sheet(isPresented: $showingAdd) {
            AddPaymentMethodSheet(nextSortOrder: myMethods.count) { method in
                method.operatorID = authManager.userID
                modelContext.insert(method)
                PlowRTips.done(PaymentMethodsTip(), PaymentMethodsTip.methodAdded)
            }
        }
    }
}

// MARK: - Add Sheet

private enum MethodPreset: String, CaseIterable {
    case venmo    = "Venmo"
    case paypal   = "PayPal"
    case square   = "Square"
    case cashapp  = "Cash App"
    case zelle    = "Zelle"
    case check    = "Check"
    case cash     = "Cash"
    case custom   = "Custom"

    var methodType: String {
        switch self {
        case .check:  return "check"
        case .cash:   return "cash"
        case .zelle:  return "text"
        default:      return "link"
        }
    }

    /// Pre-filled base URL — user only needs to append their handle
    var urlPrefix: String {
        switch self {
        case .venmo:   return "venmo.com/u/"
        case .paypal:  return "paypal.me/"
        case .square:  return "square.link/"
        case .cashapp: return "cash.app/$"
        default:       return ""
        }
    }

    /// Placeholder shown in the text field for the variable portion
    var valuePlaceholder: String {
        switch self {
        case .venmo:   return "yourhandle"
        case .paypal:  return "yourname"
        case .square:  return "your-link-id"
        case .cashapp: return "yourhandle"
        case .zelle:   return "email or phone number"
        case .check:   return "Your Business Name LLC"
        case .cash, .custom: return ""
        }
    }

    var requiresValue: Bool {
        switch self { case .cash: return false; default: return true }
    }

    var keyboardType: UIKeyboardType {
        switch self {
        case .venmo, .paypal, .square, .cashapp, .custom: return .URL
        case .zelle: return .emailAddress
        default: return .default
        }
    }

    var systemImage: String {
        switch self {
        case .venmo:   return "v.circle.fill"
        case .paypal:  return "p.circle.fill"
        case .square:  return "squareshape.fill"
        case .cashapp: return "dollarsign.circle.fill"
        case .zelle:   return "z.circle.fill"
        case .check:   return "checkmark.rectangle.fill"
        case .cash:    return "banknote.fill"
        case .custom:  return "creditcard.fill"
        }
    }
}

private struct AddPaymentMethodSheet: View {
    let nextSortOrder: Int
    let onSave: (PaymentMethod) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var preset: MethodPreset = .venmo
    @State private var label = "Venmo"
    @State private var value = ""

    /// What Save keeps, and what decides whether there's anything to save.
    private var tidiedValue: String {
        PayLink.tidied(value, prefix: preset.urlPrefix)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section(title: "Type") {
                    Picker("Payment Type", selection: $preset) {
                        ForEach(MethodPreset.allCases, id: \.self) { p in
                            Label(p.rawValue, systemImage: p.systemImage).tag(p)
                        }
                    }
                    .pickerStyle(.menu)
                    .onChange(of: preset) { _, p in
                        label = p.rawValue
                        value = p.urlPrefix
                    }
                }
                .listRowBackground(PlowRColor.surface)

                Section(title: "Details") {
                    TextField("Label", text: $label)
                    if preset.requiresValue {
                        TextField(preset.valuePlaceholder, text: $value)
                            .keyboardType(preset.keyboardType)
                            .autocapitalization(.none)
                            .autocorrectionDisabled()
                            .onAppear { if value.isEmpty { value = preset.urlPrefix } }
                    }
                }
                .listRowBackground(PlowRColor.surface)

                if preset == .check {
                    Section {
                        EmptyView()
                    } footer: {
                        SectionNote("The name clients should write on the check.")
                    }
                    .listRowBackground(PlowRColor.surface)
                } else if preset.methodType == "link" {
                    Section {
                        EmptyView()
                    } footer: {
                        SectionNote("Paste the payment link from your provider. It's printed on invoices with a QR code, and put in invoices you email or text.")
                    }
                    .listRowBackground(PlowRColor.surface)
                }
            }
            .plowRGrouped()
            .navigationTitle("Add Payment Method")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        let method = PaymentMethod(
                            operatorID: "",
                            label: label.isEmpty ? preset.rawValue : label,
                            value: tidiedValue,
                            methodType: preset.methodType,
                            sortOrder: nextSortOrder
                        )
                        onSave(method)
                        dismiss()
                    }
                    .disabled(label.isEmpty || (preset.requiresValue && tidiedValue.isEmpty))
                }
            }
        }
    }
}

// MARK: - Display helper

extension PaymentMethod {
    var displayValue: String {
        if isCash { return "Cash accepted" }
        if isCheck { return "Check payable to: \(value)" }
        return value.isEmpty ? label : value
    }
}
