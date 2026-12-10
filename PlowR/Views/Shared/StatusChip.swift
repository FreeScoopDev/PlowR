import SwiftUI

/// A short status in a capsule: an invoice's or a visit's status, a count,
/// "Revision", "After Hours". Every status chip is drawn this way, in its
/// status's soft and text colours (`PlowRColor.Status`, 1.7), and always says
/// its word, so colour is never the only signal. Selectable chips and map
/// buttons are controls, not statuses, and are drawn their own way.
struct StatusChip: View {
    let text: String
    var systemImage: String?
    let status: PlowRColor.Status

    init(_ text: String, systemImage: String? = nil, status: PlowRColor.Status) {
        self.text = text
        self.systemImage = systemImage
        self.status = status
    }

    /// A document's status, in its words (`InvoiceStatus.title`, never the
    /// raw value), colour and, unless `showsIcon` is false, its symbol.
    init(_ invoiceStatus: InvoiceStatus, showsIcon: Bool = true) {
        self.init(invoiceStatus.title, systemImage: showsIcon ? invoiceStatus.systemImage : nil,
                  status: invoiceStatus.chipStatus)
    }

    var body: some View {
        HStack(spacing: 3) {
            if let systemImage {
                Image(systemName: systemImage)
                    .accessibilityHidden(true)
            }
            Text(text)
                .lineLimit(1)
        }
        .font(.caption2.weight(.semibold))
        .foregroundStyle(status.text)
        .padding(.horizontal, PlowRLayout.space2)
        .padding(.vertical, 3)
        .background(status.soft, in: Capsule())
        // A status cut off ("After Ho…") says nothing: the row's other
        // content gives way instead.
        .fixedSize()
    }
}

/// The tag on a visit photo's thumbnail: Before, After or Below Trigger, as a
/// status chip (its text on its soft fill, 4.5:1 in light and dark,
/// `DesignTokensTests`), in a text style that grows with the user's text
/// size. It was 9 pt white on orange or green (about 2.2:1), and those
/// colours mean owed and done on invoices: Before is neutral now, After is
/// done (the work is). It grows only to xLarge: past that, "Before" is wider
/// than an 88 pt thumbnail and the next photo would cover it. A labeled
/// photo's tag is its label alone (PhotoLabelTag).
struct PhotoTag: View {
    let photo: StopPhoto

    var body: some View {
        if let label = photo.label {
            PhotoLabelTag(label: label)
        } else {
            StatusChip(photo.kindLabel, systemImage: symbol, status: photo.tagStatus)
                .dynamicTypeSize(...DynamicTypeSize.xLarge)
                .padding(PlowRLayout.space1)
        }
    }

    private var symbol: String {
        photo.isCheckPhoto ? "arrow.down.circle" : photo.isBefore ? "clock" : "checkmark"
    }
}

/// A photo's label on its thumbnail (PhotoLabel). Neutral whatever the label:
/// it says what the photo shows, not how the work stands. Unlike a
/// StatusChip it wraps: "Existing Damage" on one line is wider than the
/// thumbnail.
struct PhotoLabelTag: View {
    let label: String

    var body: some View {
        Text(label)
            .font(.caption2.weight(.semibold))
            .lineLimit(2)
            .multilineTextAlignment(.leading)
            .foregroundStyle(PlowRColor.Status.neutral.text)
            .padding(.horizontal, PlowRLayout.space2)
            .padding(.vertical, 3)
            .background(PlowRColor.Status.neutral.soft,
                        in: RoundedRectangle(cornerRadius: PlowRLayout.cornerSmall, style: .continuous))
            .dynamicTypeSize(...DynamicTypeSize.xLarge)
            .padding(PlowRLayout.space1)
    }
}

extension StopPhoto {
    /// A photo's status colour: After is done; Before and Below Trigger say
    /// nothing about money or state, so they're neutral.
    var tagStatus: PlowRColor.Status {
        !isCheckPhoto && !isBefore ? .done : .neutral
    }
}
