import PhotosUI
import SwiftUI
import UIKit

/// At a stop on a route: less snow fell here than the contract's trigger.
/// Saves a check (TriggerCheck) with a note and photos, then moves on to the
/// next stop without crediting a visit or billing one.
struct BelowTriggerSheet: View {
    let clientName: String
    let triggerLabel: String
    /// Saves the check with this note and these photos, and moves on.
    /// Returns how many of the photos couldn't be stored.
    let save: (String, [CapturedPhoto]) -> Int
    /// A check already kept at this stop on this run (saved while the
    /// long-run question was open): its note, shown to edit, and how many
    /// photos it has. Saving updates it and adds only the new photos.
    let keptNote: String
    let keptPhotoCount: Int

    @Environment(\.dismiss) private var dismiss
    @State private var note = ""
    @State private var photos: [CapturedPhoto] = []
    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var showingCamera = false
    /// Library photos that didn't load: counted, and said before it closes.
    @State private var photosNotLoaded = 0
    /// Saved, with photos not added: said, then it closes.
    @State private var photoNotice: String?

    init(clientName: String, triggerLabel: String, keptNote: String = "", keptPhotoCount: Int = 0,
         save: @escaping (String, [CapturedPhoto]) -> Int) {
        self.clientName = clientName
        self.triggerLabel = triggerLabel
        self.keptNote = keptNote
        self.keptPhotoCount = keptPhotoCount
        self.save = save
        _note = State(initialValue: keptNote)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Client", value: clientName)
                    LabeledContent("Contract trigger", value: triggerLabel)
                } footer: {
                    SectionNote("Less fell here than the trigger. PlowR keeps this check (the time, and the GPS arrival if it caught one) for the Service Report, and moves on to the next stop. No visit is credited or billed.")
                }
                .listRowBackground(PlowRColor.surface)
                Section(title: "Note") {
                    TextField("How much fell, say", text: $note, axis: .vertical)
                        .lineLimit(2...5)
                }
                .listRowBackground(PlowRColor.surface)
                Section {
                    if !photos.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(photos) { photo in
                                    Image(uiImage: photo.image)
                                        .resizable()
                                        .scaledToFill()
                                        .frame(width: 72, height: 72)
                                        .clipShape(RoundedRectangle(cornerRadius: PlowRLayout.cornerSmall,
                                                                    style: .continuous))
                                        .overlay(alignment: .topTrailing) {
                                            Button {
                                                photos.removeAll { $0.id == photo.id }
                                            } label: {
                                                Image(systemName: "xmark.circle.fill")
                                                    .symbolRenderingMode(.palette)
                                                    .foregroundStyle(.white, .black.opacity(0.6))
                                            }
                                            .accessibilityLabel("Remove photo")
                                            .padding(2)
                                        }
                                }
                            }
                            .padding(.vertical, 4)
                        }
                    }
                    // No camera (an iPad without one, a Mac): asking for it crashes.
                    if CameraPicker.isAvailable {
                        Button { showingCamera = true } label: { Label("Camera", systemImage: "camera") }
                    }
                    PhotosPicker(selection: $pickerItems, maxSelectionCount: 5, matching: .images) {
                        Label("Library", systemImage: "photo")
                    }
                } header: {
                    Text("Photos")
                        .foregroundStyle(PlowRColor.inkSecondary)
                } footer: {
                    if keptPhotoCount > 0 {
                        SectionNote(keptPhotoCount == 1
                                    ? "1 photo is already kept with this check. New ones are added to it."
                                    : "\(keptPhotoCount) photos are already kept with this check. New ones are added to it.")
                    } else {
                        SectionNote("A photo of what's on the ground shows the trigger wasn't reached.")
                    }
                }
                .listRowBackground(PlowRColor.surface)
            }
            .plowRGrouped()
            .navigationTitle("Below Trigger")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save & Move On") {
                        let notAdded = save(note, photos) + photosNotLoaded
                        if notAdded > 0 { photoNotice = PhotoNotice.message(notAdded: notAdded) } else { dismiss() }
                    }
                    .disabled(photoNotice != nil)
                    .fontWeight(.semibold)
                }
            }
            .sheet(isPresented: $showingCamera) {
                CameraPicker { image, metadata in
                    photos.append(PhotoCapture.fromCamera(image, metadata: metadata))
                }
            }
            .onChange(of: pickerItems) { _, items in
                for item in items {
                    item.loadTransferable(type: Data.self) { result in
                        if case .success(let data) = result, let data, let photo = PhotoCapture.fromLibrary(data) {
                            DispatchQueue.main.async { photos.append(photo) }
                        } else {
                            DispatchQueue.main.async { photosNotLoaded += 1 }
                        }
                    }
                }
                pickerItems = []
            }
            .interactiveDismissDisabled(note != keptNote || !photos.isEmpty || photoNotice != nil)
            .alert(photoNotice ?? "", isPresented: Binding(get: { photoNotice != nil },
                                                           set: { if !$0 { photoNotice = nil } })) {
                Button("OK") {
                    photoNotice = nil
                    dismiss()
                }
            } message: {
                Text("The check is saved with the rest.")
            }
        }
    }
}
