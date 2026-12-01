import SwiftUI
import UIKit

/// Small copies of job photos for the client's gallery and a record's
/// strip, made off the main thread and kept in memory only (by photo and
/// size; iOS empties the cache when memory runs low). Decoding hundreds of
/// photos at full size for 110 pt cells made the gallery slow.
final class PhotoThumbnails {
    static let shared = PhotoThumbnails()
    private let cache = NSCache<NSString, UIImage>()

    private func key(_ id: UUID, _ side: CGFloat) -> NSString { "\(id.uuidString)-\(Int(side))" as NSString }

    func cached(_ id: UUID, side: CGFloat) -> UIImage? { cache.object(forKey: key(id, side)) }

    /// The photo's small copy for a cell `side` points square; nil if its
    /// bytes aren't an image.
    func thumbnail(_ id: UUID, data: Data, side: CGFloat) async -> UIImage? {
        if let image = cached(id, side: side) { return image }
        let image = await Task.detached(priority: .userInitiated) {
            PhotoSize.cellThumbnail(of: data, filling: side)
        }.value
        if let image { cache.setObject(image, forKey: key(id, side)) }
        return image
    }
}

/// A job photo as a cell `side` points square, from PhotoThumbnails: the
/// raised surface while it loads, or if it can't be read.
struct PhotoThumbnail: View {
    let photo: StopPhoto
    let side: CGFloat
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image = image ?? PhotoThumbnails.shared.cached(photo.id, side: side) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Rectangle().fill(PlowRColor.raised)
            }
        }
        .task(id: photo.id) {
            image = await PhotoThumbnails.shared.thumbnail(photo.id, data: photo.imageData, side: side)
        }
    }
}
