import SwiftUI
import SwiftData
import PhotosUI

struct ClientPhotoGalleryView: View {
    @Environment(\.access) private var access
    @State private var gate: ProGate?
    let client: Client
    @Environment(\.modelContext) private var modelContext
    @Environment(AuthManager.self) private var authManager
    @Environment(UndoCenter.self) private var undoCenter
    /// This client's photos only, asked of the store (not every photo, filtered here).
    @Query private var photos: [StopPhoto]

    @State private var selectedPhoto: StopPhoto?
    @State private var filter = PhotoFilter.all

    // Import state
    @State private var selectedPickerItem: PhotosPickerItem? = nil
    @State private var showingCamera = false
    @State private var showingLibraryPicker = false
    @State private var pendingImageData: Data? = nil
    /// When the pending photo was taken (PhotoCapture), if known.
    @State private var pendingCapture: CapturedPhoto?
    @State private var showingPhotoTypePrompt = false
    @State private var saveFailure: SaveOrAlert.Failure?

    init(client: Client) {
        self.client = client
        _photos = Query(Self.photos(of: client.id.uuidString))
    }

    /// A client's photos, by their ID.
    nonisolated static func photos(of clientID: String) -> FetchDescriptor<StopPhoto> {
        FetchDescriptor(predicate: #Predicate { $0.clientID == clientID })
    }

    /// Every photo of the client's, whatever the filter.
    private var allPhotos: [StopPhoto] {
        // A delete held back for its Undo (UndoCenter) is already gone here.
        ClientPageRules.shown(photos, undo: undoCenter)
    }

    private var activeFilter: PhotoFilter { filter.available(in: allPhotos) }

    private var clientPhotos: [StopPhoto] {
        let filter = activeFilter
        return allPhotos.filter { filter.includes($0) }.sorted { $0.displayTime > $1.displayTime }
    }

    private let columns = [GridItem(.adaptive(minimum: 110, maximum: 160), spacing: 3)]

    var body: some View {
        Group {
            if clientPhotos.isEmpty {
                emptyState
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 3) {
                        ForEach(clientPhotos, id: \.rowID) { photo in
                            photoCell(photo)
                                .onTapGesture { selectedPhoto = photo }
                        }
                    }
                }
            }
        }
        .navigationTitle("Photos (\(clientPhotos.count))")
        .proGateSheet($gate)
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                addPhotoMenu
            }
            ToolbarItem(placement: .topBarLeading) {
                filterMenu
            }
        }
        .photosPicker(isPresented: $showingLibraryPicker, selection: $selectedPickerItem, matching: .images)
        .saveFailureAlert($saveFailure)
        .sheet(item: $selectedPhoto) { photo in
            PhotoDetailView(photo: photo)
        }
        .sheet(isPresented: $showingCamera) {
            CameraPicker { image, metadata in
                if let photo = PhotoCapture.saving(camera: image, metadata: metadata) {
                    pendingImageData = photo.data
                    pendingCapture = photo.capture
                    showingPhotoTypePrompt = true
                }
            }
        }
        .confirmationDialog("Label this photo", isPresented: $showingPhotoTypePrompt, titleVisibility: .visible) {
            Button("Before Service") { savePhoto(isBefore: true) }
            Button("After Service")  { savePhoto(isBefore: false) }
            Button("Cancel", role: .cancel) { pendingImageData = nil }
        } message: {
            Text("Is this a before or after photo?")
        }
        .onChange(of: selectedPickerItem) { _, newItem in
            Task {
                guard let item = newItem else { return }
                // Without its location; the time is read from the original.
                if let data = try? await item.loadTransferable(type: Data.self),
                   let photo = await PhotoCapture.saving(library: data) {
                    pendingImageData = photo.data
                    pendingCapture = photo.capture
                    showingPhotoTypePrompt = true
                }
                selectedPickerItem = nil
            }
        }
    }

    // MARK: - Add Menu

    private var addPhotoMenu: some View {
        Menu {
            if CameraPicker.isAvailable {
                Button {
                    $gate.unless(ProGate.edit(access)) { showingCamera = true }
                } label: {
                    Label("Take Photo", systemImage: PlowRSymbol.takePhoto.name)
                }
            }
            Button {
                $gate.unless(ProGate.edit(access)) { showingLibraryPicker = true }
            } label: {
                Label("Choose from Library", systemImage: PlowRSymbol.choosePhoto.name)
            }
        } label: {
            Image(systemName: "plus")
        }
        .accessibilityLabel("Add Photo")
    }

    // MARK: - Photo Cell

    private func photoCell(_ photo: StopPhoto) -> some View {
        ZStack(alignment: .bottomLeading) {
            // A small copy, made off the main thread (PhotoThumbnails).
            PhotoThumbnail(photo: photo, side: 160)
                .frame(minWidth: 110, maxWidth: .infinity, minHeight: 110, maxHeight: 160)
                .clipped()
            PhotoTag(photo: photo)
        }
        .clipped()
        .contentShape(Rectangle())
        // One element: "Before photo, Damage".
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(photo.spokenName)
        .accessibilityAddTraits([.isImage, .isButton])
    }

    // MARK: - Filter Menu

    private var filterMenu: some View {
        Menu {
            filterButton(.all, systemImage: "photo.on.rectangle")
            filterButton(.before, systemImage: "clock")
            filterButton(.after, systemImage: "checkmark.circle")
            // Only the labels this client's photos have.
            let labels = PhotoFilter.labels(in: allPhotos)
            if !labels.isEmpty {
                Section("Labels") {
                    ForEach(labels, id: \.self) { label in
                        filterButton(.label(label), systemImage: PlowRSymbol.photoLabel.name)
                    }
                }
            }
        } label: {
            Image(systemName: "line.3.horizontal.decrease.circle")
        }
        .accessibilityLabel("Filter Photos")
        .accessibilityValue(activeFilter.title)
    }

    private func filterButton(_ choice: PhotoFilter, systemImage: String) -> some View {
        Button {
            filter = choice
        } label: {
            Label(choice.title, systemImage: activeFilter == choice ? "checkmark" : systemImage)
        }
    }

    // MARK: - Empty State

    // The system's empty state, as the other empty screens use.
    private var emptyState: some View {
        ContentUnavailableView {
            Label("No Photos Yet", systemImage: "photo.on.rectangle.angled")
        } description: {
            Text("Add photos from your library or camera, or take them during a route stop.")
        } actions: {
            HStack(spacing: 12) {
                if CameraPicker.isAvailable {
                    Button {
                        $gate.unless(ProGate.edit(access)) { showingCamera = true }
                    } label: {
                        Label("Take Photo", systemImage: PlowRSymbol.takePhoto.name)
                    }
                    .buttonStyle(.bordered)
                }
                Button {
                    $gate.unless(ProGate.edit(access)) { showingLibraryPicker = true }
                } label: {
                    Label("Library", systemImage: PlowRSymbol.choosePhoto.name)
                }
                .buttonStyle(.bordered)
            }
        }
    }

    // MARK: - Save

    private func savePhoto(isBefore: Bool) {
        guard let data = pendingImageData else { return }
        let photo = StopPhoto(
            operatorID: authManager.userID,
            clientID: client.id.uuidString,
            routeID: "",
            isBefore: isBefore,
            imageData: data
        )
        photo.capturedAt = pendingCapture?.capturedAt
        photo.captureSourceRaw = pendingCapture?.source?.rawValue ?? ""
        modelContext.insert(photo)
        pendingImageData = nil
        pendingCapture = nil
        // Saved now, and said if it can't be: a photo left for autosave
        // could be lost without a word.
        saveFailure = SaveOrAlert.save(modelContext, line: "The photo wasn't added.",
                                       undo: { modelContext.delete(photo) })
    }
}

// MARK: - Photo Detail View

private struct PhotoDetailView: View {
    let photo: StopPhoto
    @Environment(\.access) private var access
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.modelContext) private var modelContext
    @Environment(UndoCenter.self) private var undoCenter
    @Environment(\.dismiss) private var dismiss
    @State private var showingShareSheet = false
    @State private var gate: ProGate?
    @State private var saveFailure: SaveOrAlert.Failure?
    /// Decoded once, off the main thread: not on every render.
    @State private var image: UIImage?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    if let img = image {
                        ZoomableImage(image: img, label: "Photo")
                            .padding()
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        LabeledContent("Type", value: photo.isCheckPhoto ? "Below Trigger"
                                       : photo.isBefore ? "Before Service" : "After Service")
                        // When it was taken, or the file's date, or when it was added: said which.
                        LabeledContent(photo.displayTimeLabel) {
                            Text(photo.displayTime, format: .dateTime.month(.abbreviated).day().year().hour().minute())
                        }
                        if !photo.isCheckPhoto {
                            labelRow
                        } else if !photo.caption.isEmpty {
                            LabeledContent("Caption", value: photo.caption)
                        }
                    }
                    .padding(.horizontal)
                }
            }
            .task(id: photo.id) {
                let data = photo.imageData
                // UIImage(data:) only reads the file; preparing it decodes it
                // here, off the main thread, not when it's first drawn.
                image = await Task.detached(priority: .userInitiated) { () async -> UIImage? in
                    guard let file = UIImage(data: data) else { return nil }
                    return await file.byPreparingForDisplay() ?? file
                }.value
            }
            .navigationTitle("\(photo.kindLabel) Photo")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button { showingShareSheet = true } label: {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .accessibilityLabel("Share Photo")
                    .disabled(image == nil)
                }
                ToolbarItem(placement: .destructiveAction) {
                    Button(role: .destructive) {
                        // Held back for the window, with Undo (UndoCenter).
                        undoCenter.delete(photo)
                        dismiss()
                    } label: {
                        Image(systemName: "trash")
                    }
                    .accessibilityLabel("Delete Photo")
                }
            }
            .sheet(isPresented: $showingShareSheet) {
                if let img = image { PhotoShareSheet(image: img) }
            }
            .proGateSheet($gate)
            .saveFailureAlert($saveFailure)
        }
    }

    /// What the photo shows, on top of Before or After (PhotoLabel). Saved as
    /// it's picked.
    private var labelRow: some View {
        // Large text: the label under its name, at the full width. Beside it,
        // its words broke in the middle.
        let row = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: PlowRLayout.space1))
            : AnyLayout(HStackLayout())
        return row {
            Text("Label")
                .accessibilityHidden(true)
            if !typeSize.isAccessibilitySize { Spacer() }
            // A Menu, not a menu-style Picker: that one's value is cut off
            // when it needs a second line.
            Menu {
                Picker("Label", selection: Binding(get: { photo.label }, set: { setLabel($0) })) {
                    Text("None").tag(String?.none)
                    ForEach(PhotoLabel.choices(keeping: photo.label), id: \.self) { label in
                        Text(label).tag(String?.some(label))
                    }
                }
                .pickerStyle(.inline)
            } label: {
                HStack(spacing: PlowRLayout.space1) {
                    Text(photo.label ?? "None")
                        .multilineTextAlignment(typeSize.isAccessibilitySize ? .leading : .trailing)
                    Image(systemName: PlowRSymbol.menuChoice.name)
                        .imageScale(.small)
                        .accessibilityHidden(true)
                }
                .frame(minHeight: PlowRLayout.minTapTarget)
                .contentShape(Rectangle())
            }
            .accessibilityLabel("Label")
            .accessibilityValue(photo.label ?? "None")
        }
    }

    private func setLabel(_ label: String?) {
        $gate.unless(ProGate.edit(access)) {
            saveFailure = photo.setLabel(label, in: modelContext)
        }
    }
}

private struct PhotoShareSheet: UIViewControllerRepresentable {
    let image: UIImage
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [image], applicationActivities: nil)
    }
    func updateUIViewController(_ uvc: UIActivityViewController, context: Context) {}
}
