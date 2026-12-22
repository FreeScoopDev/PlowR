import Foundation
import ImageIO
import UIKit
import UniformTypeIdentifiers

/// How big a stored picture may be. A phone photo is 3-12 MB at the
/// camera's full size, synced through iCloud and drawn in a 110 pt cell;
/// stored at most 2000 px on its long edge (600 px for a logo) it's a
/// fraction of that and still sharper than any screen or PDF shows it.
///
/// The one rule for every path that stores a picture (PhotoCapture,
/// `StopPhoto.make`, a picked logo) and for the pass over photos stored
/// before it (PhotoShrinkPass). Built on ImageIO's thumbnail, which reads
/// only what it needs of a large file and turns the picture upright.
nonisolated enum PhotoSize {
    /// A job photo's or receipt's long edge, in pixels, at most.
    static let photoLongEdge = 2000
    /// A photo's long edge and quality once iCloud has refused it (`smaller`).
    static let smallerLongEdge = 1200
    static let smallerQuality: CGFloat = 0.6
    /// A logo's long edge, in pixels, at most (drawn at most 96 pt wide).
    static let logoLongEdge = 600
    /// JPEG quality of a shrunk photo.
    static let photoQuality: CGFloat = 0.8
    /// JPEG quality of a shrunk logo without transparency: lettering shows
    /// compression sooner than a photo does.
    static let logoQuality: CGFloat = 0.9

    enum Kind: Sendable {
        case photo, logo

        var longEdge: Int { self == .photo ? PhotoSize.photoLongEdge : PhotoSize.logoLongEdge }
    }

    /// The picture's size as shown (its orientation applied), read from the
    /// file's header without decoding the picture. Nil if it isn't an image.
    static func pixelSize(of data: Data) -> CGSize? {
        let noCache = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, noCache),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, noCache) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
              width > 0, height > 0 else { return nil }
        // EXIF orientations 5-8 turn the picture a quarter: width and height swap.
        let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        return orientation >= 5 ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
    }

    /// Whether `data` is an image larger than `kind` allows. Not an image: no.
    static func isOversized(_ data: Data, _ kind: Kind) -> Bool {
        guard let size = pixelSize(of: data) else { return false }
        return Int(max(size.width, size.height)) > kind.longEdge
    }

    /// `data` as it's stored: an image within the limit comes back as it is
    /// (the same bytes; only a location in its file is taken out), so this
    /// can run any number of times and changes a picture once at most. A
    /// larger one comes back as an upright copy with its long edge at the
    /// limit, the same shape: a JPEG for a photo; for a logo, a PNG keeping
    /// its transparency, or a JPEG when it has none. A copy carries no
    /// metadata, so no location. Every copy is checked before it's
    /// returned: it decodes, it's within the limit, it has the original's
    /// shape and no location. Nil when `data` isn't an image or no checked
    /// copy could be made: the caller keeps what it had.
    static func shrunk(_ data: Data, _ kind: Kind) -> Data? {
        guard let size = pixelSize(of: data) else { return nil }
        guard Int(max(size.width, size.height)) > kind.longEdge else { return PhotoCapture.removingLocation(from: data) }
        guard let picture = thumbnail(of: data, longEdge: kind.longEdge) else { return nil }
        let keepsAlpha = kind == .logo && hasAlpha(picture)
        let type = keepsAlpha ? UTType.png : UTType.jpeg
        let encoded = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(encoded, type.identifier as CFString, 1, nil) else { return nil }
        var options: [CFString: Any] = [:]
        if !keepsAlpha { options[kCGImageDestinationLossyCompressionQuality] = kind == .photo ? photoQuality : logoQuality }
        CGImageDestinationAddImage(destination, picture, options as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        let copy = encoded as Data
        return isGoodCopy(copy, of: data, kind) ? copy : nil
    }

    /// A job photo iCloud refused as too large, made smaller again: an
    /// upright JPEG with no metadata. Nil when it can't be, or when that
    /// saves nothing.
    static func smaller(_ data: Data) -> Data? {
        guard let picture = thumbnail(of: data, longEdge: smallerLongEdge) else { return nil }
        let encoded = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(encoded, UTType.jpeg.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(destination, picture,
                                   [kCGImageDestinationLossyCompressionQuality: smallerQuality] as CFDictionary)
        guard CGImageDestinationFinalize(destination), encoded.length < data.count else { return nil }
        return encoded as Data
    }

    /// Whether `copy` can stand in for `original`: it decodes in full, it's
    /// within `kind`'s limit, it carries no location, and it has the
    /// original's shape as shown (the same width to height, within a pixel's
    /// rounding: a picture turned or squashed fails), and it isn't smaller
    /// than it should be (its long edge at the limit, or the original's if
    /// that was smaller, within a pixel). The background pass asks this
    /// again of every copy before it replaces anything.
    static func isGoodCopy(_ copy: Data, of original: Data, _ kind: Kind) -> Bool {
        guard let before = pixelSize(of: original), let after = pixelSize(of: copy) else { return false }
        let beforeLong = max(before.width, before.height), beforeShort = min(before.width, before.height)
        let afterLong = max(after.width, after.height), afterShort = min(after.width, after.height)
        let isLandscape = before.width >= before.height, staysLandscape = after.width >= after.height
        guard afterLong <= CGFloat(kind.longEdge),
              afterLong >= min(CGFloat(kind.longEdge), beforeLong) - 1,
              // Turned a quarter: the long edge went the other way (a square stays a square).
              isLandscape == staysLandscape || abs(after.width - after.height) <= 1,
              !PhotoCapture.hasLocation(copy),
              let source = CGImageSourceCreateWithData(copy as CFData, nil),
              let decoded = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
              decoded.width > 0, decoded.height > 0 else { return false }
        // The short edge the copy should have, from its long edge and the
        // original's shape. Worked out from the long edge, which is exact
        // (the limit), never from the rounded short edge: for a tall, narrow
        // picture a pixel's rounding there is many pixels on the long edge.
        let expectedShort = afterLong * beforeShort / beforeLong
        return abs(expectedShort - afterShort) <= 1
    }

    /// An upright copy of the picture with its long edge at most `longEdge`
    /// pixels, decoded at that size only. Nil if `data` isn't an image.
    static func thumbnail(of data: Data, longEdge: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary)
        else { return nil }
        let options: [CFString: Any] = [
            // From the picture itself, never a small preview the file may hold.
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, longEdge),
            kCGImageSourceShouldCacheImmediately: true
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    static func hasAlpha(_ image: CGImage) -> Bool {
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: false
        default: true
        }
    }

    // MARK: - Drawing

    /// A logo for a PDF header that fits `box` (points): a copy about three
    /// times the drawn size, so a large logo saved before logos were shrunk
    /// doesn't put megabytes into every document. Its `size` is the
    /// original's, so the header works out the same place and drawn size
    /// from it as before. Made once per document (the header is drawn once).
    static func pdfLogo(_ data: Data, fitting box: CGSize) -> UIImage? {
        guard let size = pixelSize(of: data) else { return nil }
        let drawnScale = min(box.width / size.width, box.height / size.height)
        let longEdge = max(size.width, size.height)
        let pixels = Int((longEdge * drawnScale * 3).rounded(.up))
        guard Int(longEdge) > pixels, let small = thumbnail(of: data, longEdge: pixels) else { return UIImage(data: data) }
        // Points per pixel chosen so the copy measures as the original did.
        let scale = CGFloat(max(small.width, small.height)) / longEdge
        return UIImage(cgImage: small, scale: scale, orientation: .up)
    }

    /// A small copy for a grid cell or strip `side` points square, filled
    /// (cropped to the square): its short edge about twice `side` in
    /// pixels. Decoded at that size only, so hundreds of photos don't each
    /// decode at full size. Nil if `data` isn't an image.
    static func cellThumbnail(of data: Data, filling side: CGFloat) -> UIImage? {
        guard let size = pixelSize(of: data) else { return nil }
        let shortEdge = min(size.width, size.height), longEdge = max(size.width, size.height)
        let pixels = Int((side * 2 * longEdge / shortEdge).rounded(.up))
        guard let small = thumbnail(of: data, longEdge: min(pixels, Int(longEdge))) else { return nil }
        return UIImage(cgImage: small)
    }
}
