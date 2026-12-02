import SwiftUI
import SwiftData
import UIKit

/// Settings → Delete Account & Data (App Review guideline 5.1.1(v)): three
/// choices, each a row saying what it does, where a long action sheet used to
/// say it all at once. Export My Data First opens Export Data; Remove from
/// This Device and Delete Everything each ask once more before they run.
/// Delete Everything isn't offered while sync is off here (DeviceSync). The
/// erasing itself is AccountEraser's, by its two paths, as before.
struct DeleteDataView: View {
    @Environment(AuthManager.self) private var authManager
    @Environment(ActiveRouteStore.self) private var activeRoute
    @Environment(\.modelContext) private var modelContext

    /// The destructive choice waiting on its confirmation.
    @State private var confirming: Choice?
    /// What Delete Account & Data couldn't remove, shown on this screen.
    @State private var deleteFailures: [AccountEraser.Failure] = []
    /// Delete Everything is waiting for iCloud to take the deletions.
    @State private var removingFromICloud = false
    @State private var unconfirmedErase: PendingErase?
    @State private var iCloudDataNotArrived = false

    enum Choice: Identifiable {
        case removeFromThisDevice, deleteEverything
        var id: Self { self }
    }

    /// "iPhone" or "iPad", for the confirmations.
    private var device: String { UIDevice.current.model }

    var body: some View {
        List {
            Section {
                NavigationLink { ExportDataView() } label: {
                    choiceRow("Export My Data First", systemImage: "square.and.arrow.up.on.square",
                              lines: DeleteDataCopy.exportLines)
                }
            }
            .listRowBackground(PlowRColor.surface)

            Section {
                Button { confirming = .removeFromThisDevice } label: {
                    choiceRow("Remove from This Device", systemImage: "iphone.slash", destructive: true,
                              lines: DeleteDataCopy.removeLines(syncOff: PlowRApp.isSyncTurnedOff))
                }
            }
            .listRowBackground(PlowRColor.surface)

            // With sync off it couldn't reach iCloud (DeviceSync).
            if !PlowRApp.isSyncTurnedOff {
                Section {
                    Button { confirming = .deleteEverything } label: {
                        choiceRow("Delete Everything", systemImage: PlowRSymbol.delete.name, destructive: true,
                                  lines: DeleteDataCopy.deleteEverythingLines)
                    }
                }
                .listRowBackground(PlowRColor.surface)
            }

            // App Review checks this is said.
            Section {
                Label {
                    Text(PlowRApp.isSyncTurnedOff ? DeleteDataCopy.subscriptionNoteOne : DeleteDataCopy.subscriptionNote)
                        .font(.subheadline)
                        .foregroundStyle(PlowRColor.ink)
                } icon: {
                    Image(systemName: "creditcard")
                        .foregroundStyle(PlowRColor.inkSecondary)
                }
            } footer: {
                if !deleteFailures.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Not everything was deleted. Left: \(deleteFailures.map(\.step).joined(separator: ", ")). You're still signed in, so you can try again.")
                        // Only the user can fix this one, so say how.
                        if let calendar = deleteFailures.first(where: { $0.step == AccountEraser.calendarStep }) {
                            Text(calendar.reason)
                        }
                    }
                    .foregroundStyle(PlowRColor.Status.overdue.text)
                }
            }
            .listRowBackground(PlowRColor.surface)
        }
        .plowRGrouped()
        .navigationTitle("Delete Account & Data")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog(confirmationTitle, isPresented: Binding(
            get: { confirming != nil }, set: { if !$0 { confirming = nil } }
        ), titleVisibility: .visible, presenting: confirming) { choice in
            switch choice {
            case .removeFromThisDevice:
                Button("Remove from This Device", role: .destructive, action: removeFromThisDevice)
            case .deleteEverything:
                Button("Delete Everything", role: .destructive, action: deleteAccount)
            }
            Button("Cancel", role: .cancel) {}
        } message: { choice in
            Text(choice == .removeFromThisDevice
                 ? DeleteDataCopy.removeConfirmation(syncOff: PlowRApp.isSyncTurnedOff)
                 : DeleteDataCopy.deleteEverythingConfirmation)
        }
        .fullScreenCover(isPresented: $removingFromICloud) { RemovingFromICloudView() }
        .alert("iCloud Hasn't Confirmed Yet", isPresented: Binding(
            get: { unconfirmedErase != nil }, set: { if !$0 { finishUnconfirmedErase() } }
        )) {
            Button("OK") { finishUnconfirmedErase() }
        } message: {
            Text(ICloudDeleteWait.unconfirmedMessage)
        }
        .alert("Your iCloud Data Isn't Here Yet", isPresented: $iCloudDataNotArrived) {
            Button("OK") {}
        } message: {
            Text(ICloudDeleteWait.notArrivedMessage)
        }
    }

    private var confirmationTitle: String {
        switch confirming {
        case .removeFromThisDevice: return DeleteDataCopy.removeTitle(device: device)
        case .deleteEverything: return DeleteDataCopy.deleteEverythingTitle(device: device)
        case nil: return ""
        }
    }

    /// A choice: its title and two or three plain lines saying what it does.
    private func choiceRow(_ title: String, systemImage: String, destructive: Bool = false,
                           lines: [String]) -> some View {
        Label {
            VStack(alignment: .leading, spacing: PlowRLayout.space1) {
                Text(title)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(destructive ? PlowRColor.Status.overdue.text : PlowRColor.ink)
                ForEach(lines, id: \.self) { line in
                    Text(line)
                        .font(.subheadline)
                        .foregroundStyle(PlowRColor.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.vertical, PlowRLayout.space1)
        } icon: {
            Image(systemName: systemImage)
                .foregroundStyle(destructive ? PlowRColor.Status.overdue.text : PlowRColor.brand)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    /// Remove from This Device: nothing in iCloud is touched (AccountEraser,
    /// DeviceSync). Finished at the next launch.
    private func removeFromThisDevice() {
        let eraser = AccountEraser(context: modelContext,
                                   archiveFolders: AccountEraser.archiveFolders(for: modelContext.container),
                                   routeStore: activeRoute)
        deleteFailures = eraser.removeFromThisDevice(thenSignOut: authManager.signOut)
    }

    private func deleteAccount() {
        // Everything on this device: records, preferences, files, notifications,
        // geofences, the route in progress, the widget and the PlowR calendar
        // (see AccountEraser).
        let eraser = AccountEraser(context: modelContext,
                                   archiveFolders: AccountEraser.archiveFolders(for: modelContext.container),
                                   routeStore: activeRoute)
        // With iCloud on, it waits for iCloud to take the deletions before
        // the preferences go and it signs out (ICloudDeleteWait); signed
        // out only once everything is gone, so what's left can be retried.
        Task {
            let (erased, iCloud) = await eraser.eraseAllWaitingForICloud(ICloudDeleteWait.forApp()) {
                removingFromICloud = true
            }
            removingFromICloud = false
            if iCloud == .notArrived {
                // Nothing was deleted: no preferences step, no sign-out.
                iCloudDataNotArrived = true
            } else if iCloud.unconfirmed {
                // Said first, then the preferences step and the sign-out.
                unconfirmedErase = PendingErase(eraser: eraser, failures: erased.failures)
            } else {
                deleteFailures = eraser.finishErase(erased.failures, thenSignOut: authManager.signOut)
            }
        }
    }

    /// Delete Everything, waiting on the user to read that iCloud hasn't
    /// confirmed, before its preferences step and the sign-out.
    struct PendingErase {
        var eraser: AccountEraser
        var failures: [AccountEraser.Failure]
    }

    private func finishUnconfirmedErase() {
        guard let pending = unconfirmedErase else { return }
        unconfirmedErase = nil
        deleteFailures = pending.eraser.finishErase(pending.failures, thenSignOut: authManager.signOut)
    }
}

/// What Delete Account & Data says, kept apart from the screen so a test
/// can check every fact the old action sheet gave is still said.
enum DeleteDataCopy {
    static let exportLines = [
        "Saves your clients, proposals, invoices, payments, contracts, schedule, Service History, expenses and mileage as spreadsheets, a copy to keep.",
        "They can't be loaded back into PlowR: for that, use Back Up to a File in Settings → Tools.",
        "Routes, photos and settings aren't in them: share photos from each client's Photos page."
    ]

    static func removeLines(syncOff: Bool) -> [String] {
        syncOff ? [
            "iCloud sync is off on this device, so this is the only way to delete here: it permanently removes what's on this device, which isn't in iCloud.",
            "To delete your iCloud data, turn sync back on in Settings → Data & Backup, reopen PlowR, then choose Delete Everything, or do it from another device.",
            backupFilesLine
        ] : [
            "Takes PlowR's data off this device only and turns iCloud sync off here. Your iCloud and your other devices keep it.",
            "Anything this device hasn't sent to iCloud yet is lost, so be online and give it a minute first."
        ]
    }

    static let deleteEverythingLines = [
        "Permanently removes all your PlowR data: clients, routes, jobs, documents, contracts, photos and settings, from this device and from your iCloud, so also from your other devices.",
        "Stay online with PlowR open for a minute afterwards so iCloud gets the deletion.",
        backupFilesLine
    ]

    /// Backup files saved outside PlowR are the user's, and PlowR can't reach them.
    static let backupFilesLine = "Backup files you saved outside PlowR (in Files, iCloud Drive or elsewhere) are yours: PlowR can't reach them, so delete those yourself."

    /// Deleting data leaves an App Store subscription running (App Review
    /// checks this is said). The second while only Remove is offered.
    static let subscriptionNote = "Neither cancels a PlowR Pro subscription: Apple keeps billing it until you cancel it in Settings → PlowR Pro → Manage Subscription."
    static let subscriptionNoteOne = "Removing your data doesn't cancel a PlowR Pro subscription: Apple keeps billing it until you cancel it in Settings → PlowR Pro → Manage Subscription."

    static func removeTitle(device: String) -> String {
        "Remove PlowR's data from this \(device)?"
    }

    static func removeConfirmation(syncOff: Bool) -> String {
        syncOff ? "What's here isn't in iCloud, so it's gone for good."
                : "Your iCloud and other devices keep it. Anything not yet sent to iCloud is lost."
    }

    static func deleteEverythingTitle(device: String) -> String {
        "Delete everything from this \(device), iCloud and your other devices?"
    }

    static let deleteEverythingConfirmation = "This can't be undone."
}
