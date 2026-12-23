import PhotosUI
import SwiftUI

/// Record Job's photos: before and after, taken or picked, each with a label
/// if its helper wants one. One iCloud has, or may have, is shown and can't
/// be taken off.
struct CrewPhotoSection: View {
    @Binding var form: CrewJobForm
    let company: String?
    let outbox: CrewOutbox
    /// The business has this job: its photos are shown, and none is added.
    let isReceived: Bool
    /// Opens the camera, for a before photo or an after one.
    let openCamera: (Bool) -> Void

    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var pickedBefore: [PhotosPickerItem] = []
    @State private var pickedAfter: [PhotosPickerItem] = []
    @State private var loads = CrewPhotoLoads()

    var body: some View {
        if !isReceived || !form.photos.isEmpty {
            Section {
                group(isBefore: true)
                group(isBefore: false)
                // Save waits for these, so each can be given up on.
                ForEach(form.arrivals, id: \.self) { id in
                    HStack(spacing: PlowRLayout.space2) {
                        ProgressView()
                        Text(CrewRunCopy.addingPhoto).foregroundStyle(PlowRColor.inkSecondary)
                        Spacer(minLength: 0)
                        removeButton(CrewRunCopy.stopAdding) {
                            form.stopWaiting(for: id)
                            loads.stop(id)
                        }
                    }
                }
                if form.notAdded > 0 {
                    Label(PhotoNotice.message(notAdded: form.notAdded), systemImage: PlowRSymbol.warning.name)
                        .foregroundStyle(PlowRColor.ink)
                }
            } header: {
                SectionTitle(LocalizedStringKey(CrewRunCopy.photosTitle))
            } footer: {
                if !isReceived, form.photosLeft == 0, form.arriving == 0 { SectionNote(verbatim: CrewRunCopy.photoLimit) }
            }
            .listRowBackground(PlowRColor.surface)
            .onChange(of: pickedBefore) { _, items in add(items, isBefore: true) }
            .onChange(of: pickedAfter) { _, items in add(items, isBefore: false) }
        }
    }

    @ViewBuilder
    private func group(isBefore: Bool) -> some View {
        let all = form.photos.filter { $0.isBefore == isBefore }.map { ($0, outbox.standing(of: $0)) }
        let own = all.filter { $0.1 == .onPhone }.map(\.0)
        let gone = all.filter { $0.1 != .onPhone }
        let canAdd = !isReceived && form.photosLeft > 0
        if canAdd || !all.isEmpty {
            VStack(alignment: .leading, spacing: PlowRLayout.space2) {
                Text(StopPhoto.kindLabel(isBefore: isBefore)).font(.headline).foregroundStyle(PlowRColor.ink)
                    .accessibilityAddTraits(.isHeader)
                if !own.isEmpty { strip(own) }
                ForEach(gone, id: \.0.id) { photo, standing in row(photo, standing) }
                if canAdd { buttons(isBefore: isBefore) }
            }
            .padding(.vertical, PlowRLayout.space1)
            // From the edge, not from a button's words.
            .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
        }
    }

    private func strip(_ photos: [CrewJobPhoto]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: PlowRLayout.space2) {
                ForEach(photos) { photo in
                    CrewPhotoPicture(photo: photo, file: outbox.pictureFile(of: photo)) { image in
                        AddedPhotoThumbnail(photo: CapturedPhoto(image: image, capturedAt: photo.capturedAt, source: nil,
                                                                 label: PhotoLabel(rawValue: photo.label)),
                                            isBefore: photo.isBefore) {
                            form.setLabel($0?.rawValue ?? "", ofPhoto: photo.id)
                        } remove: {
                            form.removePhoto(photo.id)
                        }
                    }
                }
            }
            .padding(.vertical, PlowRLayout.space1)
        }
        .disabled(isReceived)
    }

    /// One that isn't the helper's to change, and why.
    private func row(_ photo: CrewJobPhoto, _ standing: CrewOutbox.PhotoStanding) -> some View {
        HStack(spacing: PlowRLayout.space3) {
            CrewPhotoPicture(photo: photo, file: outbox.pictureFile(of: photo)) { image in
                Image(uiImage: image).resizable().scaledToFill()
                    .frame(width: PlowRLayout.minTapTarget, height: PlowRLayout.minTapTarget)
                    .background(PlowRColor.raised)
                    .clipShape(RoundedRectangle(cornerRadius: PlowRLayout.cornerSmall, style: .continuous))
            }
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                if !photo.label.isEmpty { Text(photo.label).foregroundStyle(PlowRColor.ink) }
                Text(CrewRunCopy.photo(standing, company: company)).font(.subheadline)
                    .foregroundStyle(standing == .cantBeSent ? PlowRColor.ink : PlowRColor.inkSecondary)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(StopPhoto.spokenName(kind: StopPhoto.kindLabel(isBefore: photo.isBefore),
                                                     label: photo.label.isEmpty ? nil : photo.label))
            .accessibilityValue(CrewRunCopy.photo(standing, company: company))
            Spacer(minLength: 0)
            if standing == .cantBeSent, !isReceived {
                removeButton(RecordedWorkCopy.removePhoto(isBefore: photo.isBefore)) { form.removePhoto(photo.id) }
            }
        }
    }

    private func removeButton(_ title: String, _ remove: @escaping () -> Void) -> some View {
        Button(action: remove) {
            Label(title, systemImage: "minus.circle.fill")
                .labelStyle(.iconOnly)
                .foregroundStyle(PlowRColor.Status.overdue.text)
                .frame(minWidth: PlowRLayout.minTapTarget, minHeight: PlowRLayout.minTapTarget)
        }
        .buttonStyle(.borderless)
    }

    private func buttons(isBefore: Bool) -> some View {
        // Large text: one over the other, each at the full width.
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: PlowRLayout.space3)) : AnyLayout(HStackLayout(spacing: PlowRLayout.space3))
        let kind = StopPhoto.kindLabel(isBefore: isBefore)
        return layout {
            if CameraPicker.isAvailable {
                Button { openCamera(isBefore) } label: { buttonLabel(CrewRunCopy.takePhoto, .takePhoto, isBefore) }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(CrewRunCopy.takePhoto), \(kind)")
            }
            PhotosPicker(selection: isBefore ? $pickedBefore : $pickedAfter, maxSelectionCount: form.photosLeft,
                         matching: .images) { buttonLabel(CrewRunCopy.choosePhoto, .choosePhoto, isBefore) }
                .buttonStyle(.plain)
                .accessibilityLabel("\(CrewRunCopy.choosePhoto), \(kind)")
        }
    }

    private func buttonLabel(_ title: String, _ symbol: PlowRSymbol, _ isBefore: Bool) -> some View {
        // The photo tags' colours, as in Record Services.
        let status: PlowRColor.Status = isBefore ? .neutral : .done
        return Label(title, systemImage: symbol.name)
            .font(.subheadline)
            .frame(maxWidth: .infinity, minHeight: PlowRLayout.minTapTarget)
            .background(status.soft)
            .foregroundStyle(isBefore ? PlowRColor.ink : status.text)
            .clipShape(RoundedRectangle(cornerRadius: PlowRLayout.cornerSmall, style: .continuous))
            .contentShape(Rectangle())
    }

    private func add(_ items: [PhotosPickerItem], isBefore: Bool) {
        guard !items.isEmpty else { return }
        if isBefore { pickedBefore = [] } else { pickedAfter = [] }
        let expected = form.expectPhotos(items.count)
        Task {
            // One after another: six full pictures at once is a lot of memory.
            for (id, item) in zip(expected, items) {
                let photo = await loads.load(id) {
                    guard let data = try? await item.loadTransferable(type: Data.self) else { return nil }
                    return await CrewJobPhoto.picked(data, isBefore: isBefore)
                }
                form.arrived(photo, as: id)
            }
        }
    }
}

/// A photo's small picture, made off the main thread (`PhotoThumbnails`):
/// nothing on the raised surface until then, or with its file gone.
private struct CrewPhotoPicture<Content: View>: View {
    let photo: CrewJobPhoto
    let file: URL
    @ViewBuilder let content: (UIImage) -> Content
    @State private var image: UIImage?

    private static var side: CGFloat { 80 }

    var body: some View {
        content(image ?? UIImage())
            .background {
                if image == nil {
                    RoundedRectangle(cornerRadius: PlowRLayout.cornerSmall, style: .continuous).fill(PlowRColor.raised)
                }
            }
            .task(id: photo.id) {
                guard let id = UUID(uuidString: photo.id) else { return }
                if let cached = PhotoThumbnails.shared.cached(id, side: Self.side) {
                    image = cached
                    return
                }
                let (picture, file) = (photo.picture, file)
                guard let data = await Task.detached(operation: { picture ?? (try? Data(contentsOf: file)) }).value else { return }
                image = await PhotoThumbnails.shared.thumbnail(id, data: data, side: Self.side)
            }
    }
}
