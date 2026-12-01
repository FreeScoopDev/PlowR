import SwiftUI
import SwiftData

struct ServiceCatalogView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(AuthManager.self) private var authManager
    @Query private var allServices: [ServiceItem]

    @State private var showingAddService = false
    @State private var serviceToEdit: ServiceItem?
    @State private var standardServicesFirst = false
    /// Swiped to delete: the question is up while this isn't empty.
    @State private var servicesToDelete: [ServiceItem] = []
    @State private var deleteUsage = ServiceUsage.Counts()

    private var myServices: [ServiceItem] {
        allServices
            .filter { $0.operatorID == authManager.userID }
            .sorted { ServiceLog.catalogOrder($0, $1) }
    }

    private var grouped: [(category: String, label: String, items: [ServiceItem])] {
        (ServiceCatalog.standardCategories + [ServiceCatalog.custom]).compactMap { category in
            let items = myServices.filter { $0.category == category.key }
            return items.isEmpty ? nil : (category.key, category.label, items)
        }
    }

    private var offered: [ServiceCatalog.Category] {
        ServiceCatalog.offered(from: allServices, operatorID: authManager.userID)
    }

    /// Offered, not added by themselves: see ServiceCatalog.
    @ViewBuilder
    private var standardServicesSection: some View {
        if !offered.isEmpty {
            Section {
                ForEach(offered) { category in
                    StandardCategoryButton(category: category, operatorID: authManager.userID)
                }
            } header: {
                Text("Add Standard Services")
                    .foregroundStyle(PlowRColor.inkSecondary)
            } footer: {
                SectionNote("Common services with typical prices, to edit or delete as you like.")
            }
            .listRowBackground(PlowRColor.surface)
        }
    }

    // PlowR Pro: read only, this editor shows why instead (EditsNeedPro).
    var body: some View { editor.editsNeedPro() }

    @ViewBuilder private var editor: some View {
        List {
            ForEach(grouped, id: \.category) { group in
                Section(title: group.label) {
                    ForEach(group.items) { item in
                        ServiceRowView(item: item) {
                            serviceToEdit = item
                        }
                    }
                    .onDelete { offsets in
                        askToDelete(offsets.map { group.items[$0] })
                    }
                }
                .listRowBackground(PlowRColor.surface)
            }
            .listRowBackground(PlowRColor.surface)

            // An empty catalog starts with the standard services on top. Where
            // is decided on appear, so the rows don't move under the finger
            // when the first category is added.
            if standardServicesFirst { standardServicesSection }

            Section {
                Button {
                    showingAddService = true
                } label: {
                    Label("Add Custom Service", systemImage: "plus")
                }
            }
            .listRowBackground(PlowRColor.surface)

            if !standardServicesFirst { standardServicesSection }
        }
        .plowRGrouped()
        .navigationTitle("Service Catalog")
        .onAppear { standardServicesFirst = myServices.isEmpty }
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showingAddService) {
            ServiceItemEditView(operatorID: authManager.userID)
        }
        .sheet(item: $serviceToEdit) { item in
            ServiceItemEditView(item: item, operatorID: authManager.userID)
        }
        // Every delete asks (Joe: warn, don't block). Contracts and the
        // rest hold services by ID, so what still uses it is said first,
        // with Turn Off Instead, which keeps it.
        .confirmationDialog(deleteTitle, isPresented: Binding(get: { !servicesToDelete.isEmpty },
                                                              set: { if !$0 { servicesToDelete = [] } }),
                            titleVisibility: .visible) {
            if !deleteUsage.isUnused {
                Button("Turn Off Instead") {
                    servicesToDelete.forEach { $0.isActive = false }
                    servicesToDelete = []
                }
            }
            Button(deleteUsage.isUnused ? "Delete" : "Delete Anyway", role: .destructive) {
                servicesToDelete.forEach { modelContext.delete($0) }
                servicesToDelete = []
            }
            Button("Cancel", role: .cancel) { servicesToDelete = [] }
        } message: {
            if !deleteUsage.isUnused { Text(ServiceUsage.warning(deleteUsage)) }
        }
    }

    private func askToDelete(_ items: [ServiceItem]) {
        deleteUsage = ServiceUsage.counts(of: Set(items.map(\.id.uuidString)), operatorID: authManager.userID,
                                          in: modelContext)
        servicesToDelete = items
    }

    private var deleteTitle: String {
        servicesToDelete.count == 1 ? "Delete \(servicesToDelete[0].name)?" : "Delete \(servicesToDelete.count) Services?"
    }
}

struct ServiceRowView: View {
    let item: ServiceItem
    let onEdit: () -> Void

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name)
                    .font(.headline)
                Text(priceLabel)
                    .font(.caption)
                    .foregroundStyle(PlowRColor.inkSecondary)
            }
            Spacer()
            Toggle("", isOn: Binding(
                get: { item.isActive },
                set: { v in
                    Haptics.impact(.light)
                    item.isActive = v
                }
            ))
            .labelsHidden()
        }
        .contentShape(Rectangle())
        .onTapGesture { onEdit() }
    }

    private var priceLabel: String {
        switch item.unitType {
        case "flat":    return Money.text(item.pricePerUnit) + " flat"
        case "perSqFt": return Money.rate(item.pricePerUnit) + " / sq ft"
        default:
            let label = item.unitLabel.isEmpty ? "unit" : item.unitLabel
            return "\(Money.text(item.pricePerUnit)) / \(label)"
        }
    }
}

struct ServiceItemEditView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    var item: ServiceItem?
    let operatorID: String

    @State private var name = ""
    @State private var unitType = "flat"
    @State private var unitLabel = ""
    @State private var price = ""

    private var pricePlaceholder: String {
        switch unitType {
        case "perSqFt": return "0.000"
        default:        return "0.00"
        }
    }

    private var priceSuffix: String {
        switch unitType {
        case "perSqFt": return "/ sq ft"
        case "perUnit":
            let lbl = unitLabel.trimmingCharacters(in: .whitespaces)
            return lbl.isEmpty ? "/ unit" : "/ \(lbl)"
        default: return ""
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section(title: "Service Name") {
                    TextField("e.g. Patio Clearing", text: $name)
                }
                .listRowBackground(PlowRColor.surface)
                Section(title: "Pricing") {
                    Picker("Unit Type", selection: $unitType) {
                        Text("Flat Rate").tag("flat")
                        Text("Per Sq Ft").tag("perSqFt")
                        Text("Per Unit").tag("perUnit")
                    }
                    if unitType == "perUnit" {
                        TextField("Unit label (e.g. bag, hr, ton)", text: $unitLabel)
                    }
                    HStack {
                        Text("$")
                        TextField(pricePlaceholder, text: $price)
                            .keyboardType(.decimalPad)
                        if !priceSuffix.isEmpty {
                            Text(priceSuffix).foregroundStyle(PlowRColor.inkSecondary)
                        }
                    }
                    if !price.isEmpty, ServiceCatalog.price(typed: price) == nil {
                        Text("Enter a price, such as 45.00.")
                            .font(.footnote)
                            .foregroundStyle(PlowRColor.Status.overdue.text)
                    }
                }
                .listRowBackground(PlowRColor.surface)
            }
            .plowRGrouped()
            .navigationTitle(item == nil ? "New Service" : "Edit Service")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .disabled(name.isEmpty || ServiceCatalog.price(typed: price) == nil)
                }
            }
            .onAppear {
                if let item {
                    name      = item.name
                    unitType  = item.unitType
                    unitLabel = item.unitLabel
                    price     = String(item.pricePerUnit)
                }
            }
        }
    }

    private func save() {
        guard let priceValue = ServiceCatalog.price(typed: price) else { return }
        if let item {
            item.name      = name
            item.unitType  = unitType
            item.unitLabel = unitType == "perUnit" ? unitLabel.trimmingCharacters(in: .whitespaces) : ""
            item.pricePerUnit = priceValue
        } else {
            let new = ServiceItem(
                name: name,
                category: ServiceCatalog.custom.key,
                unitType: unitType,
                pricePerUnit: priceValue,
                operatorID: operatorID,
                sortOrder: 999
            )
            new.unitLabel = unitType == "perUnit" ? unitLabel.trimmingCharacters(in: .whitespaces) : ""
            modelContext.insert(new)
        }
        dismiss()
    }
}
