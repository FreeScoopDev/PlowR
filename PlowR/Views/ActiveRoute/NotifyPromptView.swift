import SwiftData
import SwiftUI
import MessageUI
import CoreLocation

private struct MessagePreset: Identifiable {
    let id = UUID()
    let label: String
    let text: String
}

private let messagePresets: [MessagePreset] = [
    MessagePreset(label: "Move Vehicles",
                  text: "If possible, please move any vehicles from the driveway before I arrive."),
    MessagePreset(label: "Running Late",
                  text: "I'm running a bit behind schedule — thank you so much for your patience."),
    MessagePreset(label: "Weather Delay",
                  text: "Weather conditions are slowing things down. I'm working safely and will be there shortly."),
    MessagePreset(label: "Refueling",
                  text: "I'm stopping to refuel on the way — just a brief delay ahead."),
    MessagePreset(label: "Road Conditions",
                  text: "Roads are slow right now — I'll be there as soon as conditions allow."),
    MessagePreset(label: "Door to Door",
                  text: "I'll make sure everything is tidy before I move on."),
    MessagePreset(label: "Gate / Access",
                  text: "Could you make sure the gate is unlocked when I arrive? Appreciate it."),
]

struct NotifyPromptView: View {
    let stop: RouteStop
    let locationManager: LocationManager
    let onAdvance: () -> Void
    var promptTitle: String = "Notify Next Client?"
    /// The button beside Send Message: "Complete Without Text" when it
    /// completes the stop just left (NotifyAdvance.Completion.skipLabel),
    /// "No Text" when it completes nothing ("Skip" read as skipping the stop).
    var skipLabel: String = NotifyAdvance.Completion.nothing.skipLabel
    /// What Send Message or the other button does to the stop just left, shown above the buttons
    /// (the exit offer: NotifyAdvance.Completion.notice). Wraps onto as
    /// many lines as it needs, so no service's name is cut off.
    var completionNotice: String?
    /// After Done: the stop just completed, with Undo while its window is
    /// open (ActiveRouteStore.undoWindow). The route screen's Undo bar sits
    /// under this sheet; this is the same Undo. It closes the sheet without
    /// texting. Nil from every other way in.
    var completedUndo: CompletedUndo?

    /// "Completed <client> · Undo" on the text sheet.
    struct CompletedUndo {
        var clientName: String
        var expiresAt: Date
        var undo: () -> Void
    }

    /// Whether the completed line still offers Undo (its window is open).
    @State private var undoOpen = true

    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @State private var estimatedMinutes: Int?
    /// The estimate has been asked for and answered, whatever the answer:
    /// nil then means none can be given (no pin, no fix, location off, no
    /// network), not "still working". The spinner never stopped before.
    @State private var etaTried = false
    @State private var showingMessageComposer = false
    /// The text as Send Message took it: what Messages gets, and (without
    /// the location link) what the client's Timeline keeps. Taken once, so
    /// an ETA or a position arriving meanwhile can't make them differ.
    @State private var sending: (body: String, logged: String)?
    @State private var customNote: String = ""
    /// Messages said the text failed: shown once its sheet is gone.
    @State private var textFailed = false
    @State private var showingTextFailed = false
    @State private var selectedPresetIDs: Set<UUID> = []
    @AppStorage("notifyIncludeLocation") private var includeLocation: Bool = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    // MARK: - Computed

    var etaText: String {
        guard let minutes = estimatedMinutes else { return "a few minutes" }
        return "about \(minutes) minute\(minutes == 1 ? "" : "s")"
    }

    private var baseMessage: String {
        let firstName = stop.clientName.components(separatedBy: " ").first ?? stop.clientName
        return "Hi \(firstName), I'm on my way and \(etaText) out."
    }

    private var selectedPresets: [MessagePreset] {
        messagePresets.filter { selectedPresetIDs.contains($0.id) }
    }

    /// The text without the location link.
    private var messageText: String {
        var parts: [String] = [baseMessage]
        for preset in selectedPresets { parts.append(preset.text) }
        let note = customNote.trimmingCharacters(in: .whitespacesAndNewlines)
        if !note.isEmpty { parts.append(note) }
        return parts.joined(separator: " ")
    }

    /// The link to where the user is, when they include it.
    private var locationLink: String? {
        guard includeLocation, let coord = locationManager.currentLocation?.coordinate else { return nil }
        return "https://maps.apple.com/?ll=\(coord.latitude),\(coord.longitude)"
    }

    var fullMessage: String {
        guard let link = locationLink else { return messageText }
        return messageText + "\n\nLocation: " + link
    }

    /// What the Timeline keeps: never the user's position (the privacy
    /// policy says location isn't stored), only that a link went with it.
    private var loggedMessage: String {
        locationLink == nil ? messageText : messageText + " (with a location link)"
    }

    private var previewMessage: String {
        var parts: [String] = [baseMessage]
        for preset in selectedPresets { parts.append(preset.text) }
        let note = customNote.trimmingCharacters(in: .whitespacesAndNewlines)
        if !note.isEmpty { parts.append(note) }
        var message = parts.joined(separator: " ")
        if includeLocation && locationManager.currentLocation != nil {
            message += "\n\n📍 [Your location link will appear here]"
        }
        return message
    }

    // MARK: - Body

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 24) {
                    // At the largest sizes the sentence goes first, where it's
                    // on screen as the sheet opens and scrolls: pinned over the
                    // buttons it could fill the screen.
                    if dynamicTypeSize.isAccessibilitySize, let completionNotice {
                        noticeText(completionNotice)
                    }
                    clientHeader
                    etaRow
                    presetsSection
                    customNoteField
                    if locationManager.currentLocation != nil { locationToggle }
                    messagePreview
                }
                .padding(.horizontal)
                .padding(.top, 24)
                .padding(.bottom, 40)
            }
            .safeAreaInset(edge: .top) {
                if let completedUndo, undoOpen {
                    UndoBar(title: "Completed \(completedUndo.clientName)", systemImage: PlowRSymbol.complete.name,
                            accessibilityLabel: "Undo completing \(completedUndo.clientName)") {
                        undoOpen = false
                        completedUndo.undo()
                        dismiss()
                    }
                }
            }
            .safeAreaInset(edge: .bottom) { actionButtons }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
        // The completed line's Undo goes when its window ends.
        .task {
            guard let completedUndo else { return }
            let wait = completedUndo.expiresAt.timeIntervalSinceNow
            if wait > 0 {
                do { try await Task.sleep(for: .seconds(wait)) } catch { return }
            }
            undoOpen = false
        }
        .animation(.easeInOut(duration: 0.2), value: undoOpen)
        // Again when a fresh fix arrives: opened as the app comes back, the
        // phone's position comes a moment later (LocationManager.stopTracking).
        .task(id: locationManager.currentLocation != nil) {
            etaTried = false
            estimatedMinutes = await locationManager.calculateETA(to: stop)
            etaTried = true
        }
        .sheet(isPresented: $showingMessageComposer, onDismiss: {
            if textFailed {
                textFailed = false
                showingTextFailed = true
            }
        }) {
            MessageComposer(recipients: [stop.clientPhone], body: sending?.body ?? fullMessage) { outcome in
                // Cancelled or failed: back to this prompt, where the other button moves on
                // without a text. It used to move on as if the text had gone. A failure
                // is said (it read as a Cancel).
                guard outcome == .sent else {
                    textFailed = outcome == .failed
                    showingMessageComposer = false
                    return
                }
                TextLog.record(.heading, body: sending?.logged ?? loggedMessage, to: [stop.clientID], in: modelContext)
                onAdvance()
                dismiss()
            }
        }
        .alert("Text Didn't Send", isPresented: $showingTextFailed) {
            Button("Try Again") { showingMessageComposer = true }
            Button("OK", role: .cancel) { }
        } message: {
            Text("Messages couldn't send it to \(stop.clientName). Try again, or carry on here without a text.")
        }
    }

    // MARK: - Sub-views

    private var clientHeader: some View {
        VStack(spacing: 6) {
            Text(promptTitle)
                .font(.subheadline)
                .foregroundStyle(PlowRColor.inkSecondary)
            Text(stop.clientName)
                .font(.largeTitle)
                .fontWeight(.bold)
            if !stop.clientAddress.isEmpty {
                Text(stop.clientAddress)
                    .font(.subheadline)
                    .foregroundStyle(PlowRColor.inkSecondary)
                    .multilineTextAlignment(.center)
            }
        }
        .multilineTextAlignment(.center)
    }

    private var etaRow: some View {
        HStack(spacing: 8) {
            Image(systemName: "clock.fill").foregroundStyle(PlowRColor.brand)
            if estimatedMinutes == nil && !etaTried {
                ProgressView().scaleEffect(0.8)
                Text("Calculating ETA…").foregroundStyle(PlowRColor.inkSecondary)
            } else if estimatedMinutes == nil {
                // The text's own fallback (etaText), said here so it's no surprise.
                VStack(alignment: .leading, spacing: 2) {
                    Text("ETA unavailable").font(.headline)
                    Text("The text will say \u{201C}\(etaText) out\u{201D}.")
                        .font(.caption)
                        .foregroundStyle(PlowRColor.inkSecondary)
                }
            } else {
                Text(etaText + " away").font(.headline)
            }
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 20)
        .background(PlowRColor.raised)
        .clipShape(RoundedRectangle(cornerRadius: PlowRLayout.cornerLarge, style: .continuous))
    }

    private var presetsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Quick Add-Ons")
                .font(.caption.weight(.semibold))
                .foregroundStyle(PlowRColor.inkSecondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(messagePresets) { preset in
                        let isOn = selectedPresetIDs.contains(preset.id)
                        Button {
                            if isOn { selectedPresetIDs.remove(preset.id) }
                            else    { selectedPresetIDs.insert(preset.id) }
                        } label: {
                            Text(preset.label)
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                .plowRChip(selected: isOn)
                                .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var customNoteField: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Custom Note")
                .font(.caption.weight(.semibold))
                .foregroundStyle(PlowRColor.inkSecondary)
            TextField("Add a personal note (optional)…", text: $customNote, axis: .vertical)
                .font(.subheadline)
                .lineLimit(1...4)
                .padding(14)
                .background(PlowRColor.raised)
                .clipShape(RoundedRectangle(cornerRadius: PlowRLayout.cornerLarge, style: .continuous))
        }
    }

    private var locationToggle: some View {
        Toggle(isOn: $includeLocation) {
            Label("Include my location link", systemImage: "location.fill")
                .font(.subheadline)
        }
        .tint(PlowRColor.brand)
        .padding(.vertical, 12)
        .padding(.horizontal, 16)
        .background(PlowRColor.raised)
        .clipShape(RoundedRectangle(cornerRadius: PlowRLayout.cornerLarge, style: .continuous))
    }

    private var messagePreview: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Message Preview")
                .font(.caption.weight(.semibold))
                .foregroundStyle(PlowRColor.inkSecondary)
            Text(previewMessage)
                .font(.subheadline)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                .background(PlowRColor.raised)
                .clipShape(RoundedRectangle(cornerRadius: PlowRLayout.cornerLarge, style: .continuous))
        }
    }

    private func noticeText(_ notice: String) -> some View {
        Text(notice)
            .font(.subheadline)
            .foregroundStyle(PlowRColor.ink)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity)
    }

    private var actionButtons: some View {
        VStack(spacing: 10) {
            if !dynamicTypeSize.isAccessibilitySize, let completionNotice {
                noticeText(completionNotice)
                    .padding(.top, 10)
            }
            // Without Messages (an iPad without texting, a Mac) it used to
            // look as if it sent and send nothing: say so, and offer the other button.
            if MFMessageComposeViewController.canSendText() {
                Button {
                    sending = (fullMessage, loggedMessage)
                    showingMessageComposer = true
                } label: {
                    Label("Send Message", systemImage: "message.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.plowRAction)
            } else {
                Text("Texting isn't available on this device.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            Button {
                onAdvance()
                dismiss()
            } label: {
                Text(skipLabel)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.plowRSecondary)
        }
        .padding(.horizontal)
        .padding(.bottom, 16)
        .background(.ultraThinMaterial)
    }
}
