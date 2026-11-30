import SwiftUI
import SwiftData

struct EditRouteView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Environment(AuthManager.self) private var authManager
    @Query private var allClients: [Client]

    let route: PlowRoute
    /// What the sheet opened with, kept in `@State` so it is taken once:
    /// the parent re-creates this view when iCloud changes the route, and a
    /// fresh copy then wouldn't match `stops` (RouteEdit.Opened).
    @State private var opened: RouteEdit.Opened

    @State private var routeName: String
    @State private var stops: [RouteStop]
    @State private var showingClientPicker = false

    init(route: PlowRoute) {
        self.route = route
        _routeName = State(initialValue: route.name)
        _stops = State(initialValue: route.sortedStops)
        _opened = State(initialValue: RouteEdit.Opened(route))
    }

    private var hasChanges: Bool {
        RouteEdit.hasChanges(name: routeName, stops: stops, opened: opened)
    }

    var availableClients: [Client] {
        Client.routable(from: allClients, operatorID: authManager.userID)
    }

    // PlowR Pro: read only, this editor shows why instead (EditsNeedPro).
    var body: some View { editor.editsNeedPro() }

    @ViewBuilder private var editor: some View {
        NavigationStack {
            Form {
                Section(title: "Route Name") {
                    TextField("Route name", text: $routeName)
                }
                .listRowBackground(PlowRColor.surface)

                Section {
                    ForEach(Array(stops.enumerated()), id: \.element.id) { index, stop in
                        HStack(spacing: 12) {
                            StopNumberBadge(number: index + 1, growsWithText: false)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(stop.clientName)
                                    .font(.subheadline.weight(.semibold))
                                if !stop.clientAddress.isEmpty {
                                    Text(stop.clientAddress)
                                        .font(.caption)
                                        .foregroundStyle(PlowRColor.inkSecondary)
                                }
                            }
                        }
                    }
                    // The order is the sheet's until Save (RouteEdit).
                    .onMove { from, to in RouteEdit.move(&stops, from: from, to: to) }
                    .onDelete { offsets in
                        stops.remove(atOffsets: offsets)
                    }

                    Button {
                        showingClientPicker = true
                    } label: {
                        Label("Add Stop", systemImage: "plus")
                    }
                } header: {
                    Text("Stops")
                        .foregroundStyle(PlowRColor.inkSecondary)
                } footer: {
                    if stops.count > 1 { SectionNote("Drag to reorder stops.") }
                }
                .listRowBackground(PlowRColor.surface)
            }
            .plowRGrouped()
            .navigationTitle("Edit Route")
            .navigationBarTitleDisplayMode(.inline)
            .environment(\.editMode, .constant(.active))
            .asksBeforeDiscarding(hasChanges: hasChanges) { dismiss() }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { saveChanges() }
                        .disabled(routeName.isEmpty || stops.isEmpty)
                }
            }
            .sheet(isPresented: $showingClientPicker) {
                ClientPickerView(
                    clients: availableClients,
                    alreadyAdded: stops.filter { !$0.isCustomStop }.map(\.placeKey),
                    onSelect: { client, place in
                        let stop = RouteStop(order: stops.count, client: client, place: place)
                        stops.append(stop)
                    },
                    onCustomStop: { name, address, phone in
                        let stop = RouteStop(order: stops.count, customName: name, customAddress: address, customPhone: phone)
                        stops.append(stop)
                    }
                )
            }
        }
    }

    private func saveChanges() {
        RouteEdit.save(route, name: routeName, stops: stops, opened: opened, in: modelContext)
        dismiss()
    }
}
