import SwiftUI
import SwiftData

/// Deleting a client, asked the same way from the client list and the
/// client's page: what deleting touches (`ClientRemoval.deleteMessage`),
/// keep or delete their records, or mark them inactive instead. Everything
/// goes through `ClientRemoval`. Never gated (deleting by choice).
enum ClientDeletion {
    /// A delete being asked about: the client, and what deleting them
    /// touches, worked out when Delete was tapped.
    struct Request: Identifiable {
        let client: Client
        let footprint: ClientRemoval.Footprint
        var id: PersistentIdentifier { client.persistentModelID }

        init(_ client: Client, in context: ModelContext) {
            self.client = client
            footprint = ClientRemoval.footprint(of: client, in: context)
        }
    }

    /// The dialog's buttons.
    enum Choice: Equatable {
        case deleteKeepingRecords
        case deleteEverything
        /// Nothing was listed to keep; anything that turns up meanwhile stays.
        case delete
        case markInactiveInstead

        var title: String {
            switch self {
            case .deleteKeepingRecords: "Delete, Keep Records"
            case .deleteEverything: "Delete Everything"
            case .delete: "Delete"
            case .markInactiveInstead: "Mark Inactive Instead"
            }
        }

        var isDestructive: Bool { self == .deleteEverything || self == .delete }

        /// The client is gone after it.
        var deletes: Bool { self != .markInactiveInstead }
    }

    static func choices(for footprint: ClientRemoval.Footprint, isActive: Bool) -> [Choice] {
        var choices: [Choice] = footprint.hasRecords ? [.deleteKeepingRecords, .deleteEverything] : [.delete]
        if isActive { choices.append(.markInactiveInstead) }
        return choices
    }

    /// What a choice does, through `ClientRemoval`.
    static func perform(_ choice: Choice, on client: Client, in context: ModelContext) {
        switch choice {
        case .deleteKeepingRecords, .delete:
            ClientRemoval.delete(client, keepingRecords: true, in: context)
        case .deleteEverything:
            ClientRemoval.delete(client, keepingRecords: false, in: context)
        case .markInactiveInstead:
            ClientRemoval.setActive(false, for: client, in: context)
        }
    }
}

extension View {
    /// The Delete Client dialog for `request`. `willPerform` runs just before
    /// a choice is carried out (the client's page closes first, so nothing
    /// on screen reads a deleted client).
    func clientDeleteDialog(_ request: Binding<ClientDeletion.Request?>,
                            willPerform: @escaping (ClientDeletion.Choice) -> Void = { _ in }) -> some View {
        modifier(ClientDeleteDialog(request: request, willPerform: willPerform))
    }
}

private struct ClientDeleteDialog: ViewModifier {
    @Environment(\.modelContext) private var modelContext
    @Binding var request: ClientDeletion.Request?
    let willPerform: (ClientDeletion.Choice) -> Void

    func body(content: Content) -> some View {
        content.confirmationDialog(
            "Delete \(request?.client.name ?? "this client")?",
            isPresented: Binding(
                get: { request != nil },
                set: { if !$0 { request = nil } }
            ),
            titleVisibility: .visible,
            presenting: request
        ) { request in
            ForEach(ClientDeletion.choices(for: request.footprint, isActive: request.client.isActive),
                    id: \.title) { choice in
                Button(choice.title, role: choice.isDestructive ? .destructive : nil) {
                    willPerform(choice)
                    ClientDeletion.perform(choice, on: request.client, in: modelContext)
                    self.request = nil
                }
            }
            Button("Cancel", role: .cancel) { self.request = nil }
        } message: { request in
            Text(ClientRemoval.deleteMessage(for: request.footprint, isActive: request.client.isActive))
        }
    }
}
