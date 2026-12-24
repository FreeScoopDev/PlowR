import SwiftUI
import SwiftData
import UIKit

/// Settings → Delete Account & Data (App Review guideline 5.1.1(v)): three
/// choices, each a row saying what it does, where a long action sheet used to
/// say it all at once. Export My Data First opens Export Data and Back Up to
/// a File First opens the backup screen (the copy that loads back); Remove from
/// This Device and Delete Everything each ask once more before they run.
/// Delete Everything isn't offered while sync is off here (DeviceSync). The
/// erasing itself is AccountEraser's, by its two paths, as before.
struct DeleteDataView: View {
    @Environment(AuthManager.self) private var authManager
    @Environment(ActiveRouteStore.self) private var activeRoute
    @Environment(\.modelContext) private var modelContext

    /// The destructive choice waiting on its confirmation.
    @State private var confirming: Choice?
    /// What Remove from This Device couldn't remove, shown on this screen.
    /// Delete Everything says its own on the screen that covers the app
    /// while it runs (AccountErase, ErasingAccountView).
    @State private var deleteFailures: [AccountEraser.Failure] = []

    enum Choice: Identifiable {
        case removeFromThisDevice, deleteEverything
        var id: Self { self }
    }

    /// Whether this device knows a crew zone (never in a release build):
    /// Delete Everything then ends crew sharing too, and says so.
    private var crewZoneKnown: Bool { CrewSync.shared.mayUseICloud && CrewSync.shared.knowsZone }

    /// The crew this phone helps on, if any (never in a release build): both
    /// choices say what they do to it.
    private var helperCrew: String? {
        CrewFeature.isAvailable ? CrewHelperSync.shared.activeMembership?.companyName : nil
    }

    /// What a helper recorded here that both choices delete with the rest.
    private var crewWork: [String] { CrewFeature.isAvailable ? CrewHelperSync.shared.workAtRisk.deleteLines : [] }
    /// One last try at sending it, before Remove from This Device.
    @State private var isSending = false

    /// "iPhone" or "iPad", for the confirmations.
    private var device: String { UIDevice.current.model }

    var body: some View {
        List {
            Section {
                NavigationLink { ExportDataView() } label: {
                    choiceRow("Export My Data First", systemImage: "square.and.arrow.up.on.square",
                              lines: DeleteDataCopy.exportLines)
                }
                // The copy PlowR can load back, one tap from where it's deleted.
                NavigationLink { BackupView() } label: {
                    choiceRow("Back Up to a File First", systemImage: "externaldrive.badge.plus",
                              lines: DeleteDataCopy.backupLines)
                }
            }
            .listRowBackground(PlowRColor.surface)

            Section {
                Button { confirming = .removeFromThisDevice } label: {
                    choiceRow("Remove from This Device", systemImage: "iphone.slash", destructive: true,
                              lines: DeleteDataCopy.removeLines(syncOff: PlowRApp.isSyncTurnedOff,
                                                                       helperCrew: helperCrew, crewWork: crewWork))
                }
                .disabled(isSending)
                if isSending {
                    HStack(spacing: PlowRLayout.space2) {
                        ProgressView()
                        Text(CrewRunCopy.sending).foregroundStyle(PlowRColor.inkSecondary)
                    }
                }
            }
            .listRowBackground(PlowRColor.surface)

            // With sync off it couldn't reach iCloud (DeviceSync).
            if !PlowRApp.isSyncTurnedOff {
                Section {
                    Button { confirming = .deleteEverything } label: {
                        choiceRow("Delete Everything", systemImage: PlowRSymbol.delete.name, destructive: true,
                                  lines: DeleteDataCopy.deleteEverythingLines(crewZoneKnown: crewZoneKnown,
                                                                                     helperCrew: helperCrew, crewWork: crewWork))
                    }
                    .disabled(isSending)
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
                    // Remove from This Device never runs the calendar step,
                    // so its reason (ErasingAccountView's) can't show here.
                    Text(DeleteDataCopy.left(deleteFailures))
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
                 ? DeleteDataCopy.removeConfirmation(syncOff: PlowRApp.isSyncTurnedOff, helperCrew: helperCrew, crewWork: crewWork)
                 : DeleteDataCopy.deleteEverythingConfirmation(crewZoneKnown: crewZoneKnown, helperCrew: helperCrew,
                                                               crewWork: crewWork))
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
        guard CrewFeature.isAvailable else { return removeNow() }
        isSending = true
        Task {
            // Returns at once with nothing to send.
            await CrewHelperSync.shared.trySendingFirst()
            isSending = false
            removeNow()
        }
    }

    private func removeNow() {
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
        // Run from the app's root, with the tabs (and this screen) covered
        // until it has signed out: while it waits for iCloud, a screen left
        // up could read a deleted record and stop the app (AccountErase).
        let auth = authManager
        AccountErase.shared.start(AccountErase.Job(eraser: eraser, wait: { AccountErase.appWait() },
                                                   signOut: { auth.signOut() }))
    }
}

/// What Delete Account & Data says, kept apart from the screen so a test
/// can check every fact the old action sheet gave is still said.
enum DeleteDataCopy {
    /// The backup row: what BackupView says a backup holds, shorter.
    static let backupLines = [
        "Saves your clients, routes, schedule, documents, payments, contracts, jobs, expenses, mileage, services and business profile in one file you keep.",
        "PlowR can load it back with Restore from a File in Settings → Tools. Settings, your sign-in and your subscription aren't in it."
    ]

    static let exportLines = [
        "Saves your clients, quotes, invoices, payments, contracts, schedule, jobs, expenses and mileage as spreadsheets, a copy to keep.",
        "They can't be loaded back into PlowR: for that, use Back Up to a File First, below.",
        "Routes, photos and settings aren't in them: share photos from each client's Photos page."
    ]

    /// On a crew (`helperCrew`, its name), it says the crew's routes come
    /// off too and the phone stays on the crew.
    /// `crewWork`: what a helper recorded that goes for good.
    static func removeLines(syncOff: Bool, helperCrew: String? = nil, crewWork: [String] = []) -> [String] {
        let lines = syncOff ? [
            "iCloud sync is off on this device, so this is the only way to delete here: it permanently removes what's on this device, which isn't in iCloud.",
            "To delete your iCloud data, turn sync back on in Settings → Data & Backup, reopen PlowR, then choose Delete Everything, or do it from another device.",
            backupFilesLine
        ] : [
            "Takes PlowR's data off this device only and turns iCloud sync off here. Your iCloud and your other devices keep it.",
            "Anything this device hasn't sent to iCloud yet is lost, so be online and give it a minute first."
        ]
        return lines + [helperCrew.map { CrewSettingsCopy.removeFromDeviceLine(company: $0) }].compactMap { $0 } + crewWork
    }

    /// With a crew zone known on this device, it also says what happens to
    /// helpers: deleting everything takes the routes off their phones too.
    /// On a crew (`helperCrew`, its name), it says the phone leaves it too.
    static func deleteEverythingLines(crewZoneKnown: Bool, helperCrew: String? = nil, crewWork: [String] = []) -> [String] {
        [
            "Permanently removes all your PlowR data: clients, routes, jobs, documents, contracts, photos and settings, from this device and from your iCloud, so also from your other devices.",
            crewZoneKnown ? CrewCopy.deleteEverythingLine : nil,
            helperCrew.map { CrewSettingsCopy.deleteEverythingLine(company: $0) },
            crewWork.isEmpty ? nil : crewWork.joined(separator: " "),
            "Stay online with PlowR open for a minute afterwards so iCloud gets the deletion.",
            backupFilesLine
        ].compactMap { $0 }
    }

    /// Backup files saved outside PlowR are the user's, and PlowR can't reach them.
    static let backupFilesLine = "Backup files you saved outside PlowR (in Files, iCloud Drive or elsewhere) are yours: PlowR can't reach them, so delete those yourself."

    /// Deleting data leaves an App Store subscription running (App Review
    /// checks this is said). The second while only Remove is offered.
    static let subscriptionNote = "Neither cancels a PlowR Pro subscription: Apple keeps billing it until you cancel it in Settings → PlowR Pro → Manage Subscription."
    static let subscriptionNoteOne = "Removing your data doesn't cancel a PlowR Pro subscription: Apple keeps billing it until you cancel it in Settings → PlowR Pro → Manage Subscription."

    static func removeTitle(device: String) -> String {
        "Remove PlowR's data from this \(device)?"
    }

    static func removeConfirmation(syncOff: Bool, helperCrew: String? = nil, crewWork: [String] = []) -> String {
        let base = syncOff ? "What's here isn't in iCloud, so it's gone for good."
                           : "Your iCloud and other devices keep it. Anything not yet sent to iCloud is lost."
        return ([base] + [helperCrew.map { CrewSettingsCopy.removeFromDeviceLine(company: $0) }].compactMap { $0 } + crewWork)
            .joined(separator: " ")
    }

    static func deleteEverythingTitle(device: String) -> String {
        "Delete everything from this \(device), iCloud and your other devices?"
    }

    static func deleteEverythingConfirmation(crewZoneKnown: Bool, helperCrew: String? = nil, crewWork: [String] = []) -> String {
        let base = "This can't be undone. A backup file is the only way to get your data back."
        return ([base, crewZoneKnown ? CrewCopy.deleteEverythingLine : nil,
                 helperCrew.map { CrewSettingsCopy.deleteEverythingLine(company: $0) }] + crewWork)
            .compactMap { $0 }.joined(separator: " ")
    }

    /// What's left after either path, here and on ErasingAccountView.
    static func left(_ failures: [AccountEraser.Failure]) -> String {
        "Not everything was deleted. Left: \(failures.map(\.step).joined(separator: ", ")). You're still signed in, so you can try again."
    }
}
