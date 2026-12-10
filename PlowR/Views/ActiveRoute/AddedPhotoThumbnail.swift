import SwiftUI

/// A photo just added in Record Services: tap it to give it a label
/// (PhotoLabel), which is never asked for, or its corner to remove it.
struct AddedPhotoThumbnail: View {
    let photo: CapturedPhoto
    let isBefore: Bool
    let setLabel: (PhotoLabel?) -> Void
    let remove: () -> Void

    private static let side: CGFloat = 80
    /// How far the remove button stands out of the photo's corner.
    private static let outset: CGFloat = 4

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Menu {
                Picker("Label", selection: Binding(get: { photo.label }, set: { setLabel($0) })) {
                    Text("None").tag(PhotoLabel?.none)
                    ForEach(PhotoLabel.allCases, id: \.self) { label in
                        Text(label.rawValue).tag(PhotoLabel?.some(label))
                    }
                }
                .pickerStyle(.inline)
            } label: {
                Image(uiImage: photo.image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: Self.side, height: Self.side)
                    .overlay(alignment: .bottomLeading) {
                        if let label = photo.label { PhotoLabelTag(label: label.rawValue) }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: PlowRLayout.cornerSmall, style: .continuous))
                    .contentShape(AroundRemove(corner: PlowRLayout.minTapTarget - Self.outset))
            }
            .buttonStyle(.plain)
            // The remove button's corner is its own: a tap that just misses
            // the cross still removes, and never opens the menu.
            .contentShape(AroundRemove(corner: PlowRLayout.minTapTarget - Self.outset))
            .accessibilityLabel(StopPhoto.spokenName(kind: StopPhoto.kindLabel(isBefore: isBefore), label: photo.label?.rawValue))
            .accessibilityHint("Opens a menu of labels")

            Button(action: remove) {
                Image(systemName: "xmark.circle.fill")
                    // At the largest text sizes it would cover the label;
                    // what takes the tap stays the same size.
                    // (A Form's own font is already scaled, so it's set here.)
                    .font(.body)
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    .foregroundStyle(.white)
                    .background(Color.black.opacity(0.4))
                    .clipShape(Circle())
                    // In the corner of a 44 pt square that takes the tap (gloves).
                    .frame(width: PlowRLayout.minTapTarget, height: PlowRLayout.minTapTarget,
                           alignment: .topTrailing)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .offset(x: Self.outset, y: -Self.outset)
            .accessibilityLabel(isBefore ? "Remove Before Photo" : "Remove After Photo")
        }
    }
}

/// A rectangle without its top trailing `corner` square.
private struct AroundRemove: Shape {
    let corner: CGFloat

    func path(in rect: CGRect) -> Path {
        Path { path in
            path.addRect(CGRect(x: rect.minX, y: rect.minY, width: rect.width - corner, height: corner))
            path.addRect(CGRect(x: rect.minX, y: rect.minY + corner, width: rect.width, height: rect.height - corner))
        }
    }
}
