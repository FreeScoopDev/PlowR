import SwiftUI

struct ClientHomeView: View {
    @AppStorage(UserRole.key) private var userRole = ""
    @State private var showingFindService = false
    @State private var workOrderStore = ClientWorkOrderStore()
    /// The request being sent again. The share sheet is handed it
    /// (`.sheet(item:)`): read from state only the sheet used, the first
    /// Resend opened without it, blank.
    @State private var resendingOrder: ClientWorkOrder?
    @State private var showingDeleteConfirm = false
    @State private var deleteFailed = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 28) {
                    // Hero
                    VStack(spacing: 10) {
                        Image(systemName: "location.magnifyingglass")
                            .font(.system(size: 48))
                            .foregroundStyle(PlowRColor.brand)
                        Text("Find Local Services")
                            .font(.title.bold())
                        Text("Find nearby operators for snow removal, lawn care, landscaping, and more. Send a property-specific request in minutes.")
                            .font(.subheadline)
                            .foregroundStyle(PlowRColor.inkSecondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal)
                    }
                    .padding(.top, 48)

                    Button {
                        showingFindService = true
                    } label: {
                        Label("Find Services Near Me", systemImage: "location.magnifyingglass")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding()
                    }
                    .plowRProminent()
                    .padding(.horizontal, 32)

                    // Past Requests
                    if !workOrderStore.orders.isEmpty {
                        pastRequestsSection
                    }

                    Spacer(minLength: 40)
                }
            }
            .navigationTitle("PlowR")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Menu {
                        // Not destructive: the business's data stays, and its
                        // sign-in, so switching back is one tap.
                        Button {
                            userRole = UserRole.business
                        } label: {
                            Label("Switch to Business Mode", systemImage: "arrow.left.arrow.right")
                        }
                        Button(role: .destructive) {
                            showingDeleteConfirm = true
                        } label: {
                            Label("Delete My Data", systemImage: "trash")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel("More Options")
                }
            }
        }
        .confirmationDialog("Delete your data?", isPresented: $showingDeleteConfirm, titleVisibility: .visible) {
            Button("Delete My Data", role: .destructive) {
                do { try workOrderStore.eraseAll() } catch { deleteFailed = true }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes your saved requests and the name, phone and email kept for your next request, from this device. Requests you've already sent stay with the businesses you sent them to.")
        }
        .alert("Couldn't Delete Everything", isPresented: $deleteFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Your contact details were removed, but your saved requests couldn't be. Try again, or delete PlowR to remove them.")
        }
        .sheet(isPresented: $showingFindService) {
            FindServiceFlow()
                .environment(workOrderStore)
        }
        .sheet(item: $resendingOrder) { order in
            WorkOrderShareSheet(message: order.messageText)
        }
    }

    private var pastRequestsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Past Requests")
                    .font(.headline)
                Spacer()
                if workOrderStore.orders.count > 3 {
                    NavigationLink("See All") {
                        allRequestsView
                    }
                    .font(.subheadline)
                }
            }
            .padding(.horizontal, 20)

            VStack(spacing: 10) {
                ForEach(workOrderStore.orders.prefix(3)) { order in
                    workOrderRow(order)
                }
            }
            .padding(.horizontal, 16)
        }
    }

    private var allRequestsView: some View {
        List {
            ForEach(workOrderStore.orders) { order in
                workOrderRow(order)
                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                        Button(role: .destructive) {
                            workOrderStore.delete(order)
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    }
            }
            .listRowBackground(PlowRColor.surface)
        }
        .plowRGrouped()
        .navigationTitle("All Requests")
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder
    private func workOrderRow(_ order: ClientWorkOrder) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(order.businessName)
                    .font(.subheadline)
                    .fontWeight(.semibold)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    StatusChip(order.category, status: .scheduled)
                    Text(order.submittedAt.formatted(date: .abbreviated, time: .omitted))
                        .font(.caption)
                        .foregroundStyle(PlowRColor.inkSecondary)
                }
                if !order.propertyAddress.isEmpty {
                    Text(order.propertyAddress)
                        .font(.caption)
                        .foregroundStyle(PlowRColor.inkSecondary)
                        .lineLimit(1)
                }
            }
            Spacer()
            Button {
                resendingOrder = order
            } label: {
                Label("Resend", systemImage: "arrow.uturn.right")
                    .font(.caption)
            }
            .buttonStyle(.bordered)
            .controlSize(.mini)
        }
        .padding(12)
        .background(Color(.systemBackground))
        .clipShape(RoundedRectangle(cornerRadius: PlowRLayout.cornerMedium, style: .continuous))
        .shadow(color: .black.opacity(0.06), radius: 4, y: 1)
    }
}
