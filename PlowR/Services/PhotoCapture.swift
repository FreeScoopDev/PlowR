import Foundation
import ImageIO
import SwiftData
import UIKit

/// Where a photo's time came from, which the Service Report says: PlowR's
/// camera took it then, or a library photo's file says so (a date anyone
/// can change), and whether that file gave its time zone.
enum CaptureSource: String {
    /// PlowR's camera, at the shutter (the camera's own metadata).
    case camera
    /// A library photo's file, with its offset from UTC.
    case file
    /// A library photo's file without an offset: read in the phone's zone.
    case fileAssumedZone
}

/// A photo with when it was taken, as Record Services and the client's
/// gallery hold it until it's saved.
struct CapturedPhoto: Identifiable {
    let id = UUID()
    let image: UIImage
    /// When it was taken; nil when that isn't known.
    let capturedAt: Date?
    let source: CaptureSource?
    /// Picked in Record Services after it was added; none unless the user does.
    var label: PhotoLabel?
}

/// When a job photo was taken. PlowR used to stamp every photo with the
/// time Record Services was saved, so a "before" photo read as taken after
/// the work, and a library photo from another day as taken that day. Now:
/// a camera photo carries the shutter time the camera wrote; a library
/// photo, the time in its file. A photo whose time isn't known keeps none:
/// the Service Report doesn't guess.
enum PhotoCapture {
    /// `data` without the location a photo file can carry, for a picked
    /// photo or logo: in its own format and quality where ImageIO can copy it
    /// without the GPS block (its time and orientation kept), otherwise
    /// re-encoded without it, and as a last resort as a JPEG, which keeps no
    /// metadata at all. Every result is checked: ImageIO's copy reports
    /// success for a PNG and keeps the location. Nil if `data` isn't an
    /// image, or no way of saving it came out without a location.
    nonisolated static func removingLocation(from data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let type = CGImageSourceGetType(source) else { return nil }
        guard hasLocation(data) else { return data }
        // 1. A copy, untouched but for the GPS block. The file's metadata has
        //    to be handed back, or the copy keeps none (its time included).
        var options: [CFString: Any] = [kCGImageMetadataShouldExcludeGPS: true]
        if let metadata = CGImageSourceCopyMetadataAtIndex(source, 0, nil) {
            options[kCGImageDestinationMetadata] = metadata
        }
        let copy = NSMutableData()
        if let destination = CGImageDestinationCreateWithData(copy, type, 1, nil),
           CGImageDestinationCopyImageSource(destination, source, options as CFDictionary, nil),
           !hasLocation(copy as Data) {
            return copy as Data
        }
        // 2. Encoded again in its own format, with the GPS block taken out.
        let encoded = NSMutableData()
        if let destination = CGImageDestinationCreateWithData(encoded, type, 1, nil) {
            CGImageDestinationAddImageFromSource(destination, source, 0,
                                                 [kCGImagePropertyGPSDictionary: kCFNull] as CFDictionary)
            if CGImageDestinationFinalize(destination), !hasLocation(encoded as Data) { return encoded as Data }
        }
        // 3. A JPEG, with no metadata at all.
        guard let jpeg = UIImage(data: data)?.jpegData(compressionQuality: 0.85), !hasLocation(jpeg) else { return nil }
        return jpeg
    }

    /// Whether any image in `data` carries a location: a GPS block, or GPS
    /// tags in its metadata (IPTC's nested location among them). Every image
    /// in the file: a multi-page one can have it on a later page.
    nonisolated static func hasLocation(_ data: Data) -> Bool {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return false }
        for index in 0..<CGImageSourceGetCount(source) {
            let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
            if properties?[kCGImagePropertyGPSDictionary] != nil { return true }
            guard let metadata = CGImageSourceCopyMetadataAtIndex(source, index, nil) else { continue }
            var found = false
            CGImageMetadataEnumerateTagsUsingBlock(metadata, nil,
                                                   [kCGImageMetadataEnumerateRecursively: true] as CFDictionary) { path, _ in
                if (path as String).range(of: "gps", options: .caseInsensitive) != nil { found = true }
                return !found
            }
            if found { return true }
        }
        return false
    }

    /// The time in a photo's EXIF properties ("{Exif}": DateTimeOriginal,
    /// and OffsetTimeOriginal when the camera wrote it), and whether it had
    /// its zone. Without one, read in `timeZone` (the phone's).
    static func captureTime(exif: [String: Any]?, timeZone: TimeZone = .current) -> (date: Date, hasZone: Bool)? {
        guard let original = exif?[kCGImagePropertyExifDateTimeOriginal as String] as? String else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        if let offset = exif?[kCGImagePropertyExifOffsetTimeOriginal as String] as? String, !offset.isEmpty {
            formatter.dateFormat = "yyyy:MM:dd HH:mm:ssxxx"
            if let date = formatter.date(from: original + offset) { return (date, true) }
        }
        formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
        formatter.timeZone = timeZone
        return formatter.date(from: original).map { ($0, false) }
    }

    /// The time stored in an image file.
    static func captureTime(from data: Data, timeZone: TimeZone = .current) -> (date: Date, hasZone: Bool)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any] else { return nil }
        return captureTime(exif: properties[kCGImagePropertyExifDictionary as String] as? [String: Any], timeZone: timeZone)
    }

    /// A photo picked from the library, with the time in its file.
    static func fromLibrary(_ data: Data, timeZone: TimeZone = .current) -> CapturedPhoto? {
        guard let image = UIImage(data: data) else { return nil }
        let time = captureTime(from: data, timeZone: timeZone)
        return CapturedPhoto(image: image, capturedAt: time?.date,
                             source: time.map { $0.hasZone ? .file : .fileAssumedZone })
    }

    /// A photo taken with PlowR's camera: the shutter time the camera wrote
    /// in its metadata (`UIImagePickerController`'s `.mediaMetadata`), or
    /// now if it wrote none. "Use Photo" can be tapped a while after the
    /// shutter.
    static func fromCamera(_ image: UIImage, metadata: [String: Any]?, now: Date = .now,
                           timeZone: TimeZone = .current) -> CapturedPhoto {
        let exif = metadata?[kCGImagePropertyExifDictionary as String] as? [String: Any]
        return CapturedPhoto(image: image, capturedAt: captureTime(exif: exif, timeZone: timeZone)?.date ?? now,
                             source: .camera)
    }

    // MARK: - Ready to save

    /// A camera photo as it's stored (the client's gallery, an expense's
    /// receipt): a JPEG at most PhotoSize's photo size, upright, with the
    /// shutter time. Nil if it can't be encoded.
    static func saving(camera image: UIImage, metadata: [String: Any]?, now: Date = .now,
                       timeZone: TimeZone = .current) -> PhotoToSave? {
        guard let full = image.jpegData(compressionQuality: 0.85) else { return nil }
        // Should the smaller copy fail, the photo is kept at full size rather than lost.
        let data = PhotoSize.shrunk(full, .photo) ?? full
        return PhotoToSave(data: data, capture: fromCamera(image, metadata: metadata, now: now, timeZone: timeZone))
    }

    /// A library photo as it's stored: at most PhotoSize's photo size
    /// (a smaller one keeps its file), without the location, made off the
    /// main thread, with the time read from the original before it's
    /// shrunk. Should the smaller copy fail, the photo is kept at full size
    /// without its location rather than lost, as a camera photo is. Nil
    /// when it isn't an image or the location couldn't be taken out: such a
    /// photo isn't kept.
    static func saving(library data: Data, timeZone: TimeZone = .current,
                       shrink: @escaping @Sendable (Data) -> Data? = { PhotoSize.shrunk($0, .photo) }) async -> PhotoToSave? {
        guard let kept = await Task.detached(operation: { shrink(data) ?? removingLocation(from: data) }).value,
              let capture = fromLibrary(data, timeZone: timeZone) else { return nil }
        return PhotoToSave(data: kept, capture: capture)
    }
}

/// A photo's file as it will be saved, and when it was taken.
struct PhotoToSave {
    /// A JPEG from the camera, or a library photo's file without its
    /// location, at most PhotoSize's photo size.
    let data: Data
    let capture: CapturedPhoto
}

extension StopPhoto {
    var captureSource: CaptureSource? { CaptureSource(rawValue: captureSourceRaw) }

    /// Its time as the app shows it: when it was taken if known, else when
    /// it was saved.
    var displayTime: Date { capturedAt ?? takenAt }

    /// Which row it is in a list. Not `id`, which two devices' copies of a
    /// helper's photo share while both are here (`CrewPhotos.settle`).
    var rowID: PersistentIdentifier { persistentModelID }

    /// What that time is: "Taken", "File Dated", or "Added" (saved).
    var displayTimeLabel: String {
        switch captureSource {
        case .camera: "Taken"
        case .file, .fileAssumedZone: "File Dated"
        case nil: "Added"
        }
    }

    /// A below-trigger check's photo (TriggerCheck): of the ground, not
    /// before or after work.
    var isCheckPhoto: Bool { !checkID.isEmpty }

    /// What it shows: before or after the work, or the ground at a stop found
    /// below its contract's trigger. The one source, for the app and the report.
    var kindLabel: String { isCheckPhoto ? "Below Trigger" : Self.kindLabel(isBefore: isBefore) }

    /// A work photo's word, also before it's saved (Record Services).
    static func kindLabel(isBefore: Bool) -> String { isBefore ? "Before" : "After" }

    /// A visit's photos in one order, in the app and the report: before,
    /// then after, each by its time.
    static func ordered(_ photos: [StopPhoto]) -> [StopPhoto] {
        photos.sorted { ($0.isBefore ? 0 : 1, $0.displayTime) < ($1.isBefore ? 0 : 1, $1.displayTime) }
    }

    /// The photo to save from `captured` (Record Services, Below Trigger):
    /// a JPEG at most PhotoSize's photo size; its capture time and where
    /// that came from, and its label, go with it.
    static func make(from captured: CapturedPhoto, isBefore: Bool, operatorID: String, clientID: String,
                     routeID: String, recordID: String) -> StopPhoto? {
        guard let full = captured.image.jpegData(compressionQuality: 0.8) else { return nil }
        // At most PhotoSize's photo size; at full size rather than lost if that fails.
        let data = PhotoSize.shrunk(full, .photo) ?? full
        let photo = StopPhoto(operatorID: operatorID, clientID: clientID, routeID: routeID, isBefore: isBefore, imageData: data)
        photo.recordID = recordID
        photo.capturedAt = captured.capturedAt
        photo.captureSourceRaw = captured.source?.rawValue ?? ""
        photo.caption = captured.label?.rawValue ?? ""
        return photo
    }
}
