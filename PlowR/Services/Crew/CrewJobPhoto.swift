import Foundation
import UIKit

/// A photo of a helper's job, on Record Job's form and in what it kept
/// (`CrewJobDraft`): what `CrewPhoto` will say of it, and its picture until
/// that is a file on the phone.
nonisolated struct CrewJobPhoto: Identifiable, Sendable {
    /// Photos of one job: they are stored in the business's iCloud.
    static let atMost = 6

    /// `CrewPhoto.photoID`, from the start, so it is only ever one photo.
    let id: String
    let isBefore: Bool
    /// A `PhotoLabel`'s word, or empty.
    var label = ""
    let takenAt: Date
    var capturedAt: Date?
    /// `CaptureSource`'s value, or empty.
    var captureSource = ""
    /// A JPEG, until its file is written. Never in the drafts' own file.
    var picture: Data?
    /// It is in the outbox with its report already.
    var isReported = false

    init(id: String = UUID().uuidString, isBefore: Bool, takenAt: Date, picture: Data? = nil) {
        self.id = id
        self.isBefore = isBefore
        self.takenAt = takenAt
        self.picture = picture
    }

    /// One in the outbox.
    init(_ photo: CrewPhoto) {
        self.init(id: photo.photoID, isBefore: photo.isBefore, takenAt: photo.takenAt)
        label = photo.caption
        capturedAt = photo.capturedAt
        captureSource = photo.captureSource
        isReported = true
    }

    func record(for report: String) -> CrewPhoto {
        CrewPhoto(photoID: id, reportID: report, isBefore: isBefore, takenAt: takenAt, capturedAt: capturedAt,
                  captureSource: captureSource, caption: label)
    }
}

/// By what it is and says, not by the picture's bytes: its ID stands for them.
nonisolated extension CrewJobPhoto: Equatable {
    static func == (one: CrewJobPhoto, other: CrewJobPhoto) -> Bool {
        one.id == other.id && one.isBefore == other.isBefore && one.label == other.label
    }
}

nonisolated extension CrewJobPhoto: Codable {
    private enum CodingKeys: String, CodingKey { case id, isBefore, label, takenAt, capturedAt, captureSource }

    /// Field by field, as `CrewJobDraft` is.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try container.decode(String.self, forKey: .id),
                  isBefore: try container.decodeIfPresent(Bool.self, forKey: .isBefore) ?? false,
                  takenAt: try container.decodeIfPresent(Date.self, forKey: .takenAt) ?? .distantPast)
        label = try container.decodeIfPresent(String.self, forKey: .label) ?? ""
        capturedAt = try container.decodeIfPresent(Date.self, forKey: .capturedAt)
        captureSource = try container.decodeIfPresent(String.self, forKey: .captureSource) ?? ""
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(isBefore, forKey: .isBefore)
        try container.encode(label, forKey: .label)
        try container.encode(takenAt, forKey: .takenAt)
        try container.encodeIfPresent(capturedAt, forKey: .capturedAt)
        try container.encode(captureSource, forKey: .captureSource)
    }
}

extension CrewJobPhoto {
    /// Taken with PlowR's camera (`PhotoCapture`). Nil if it can't be encoded.
    static func taken(_ image: UIImage, metadata: [String: Any]?, isBefore: Bool, now: Date = .now) -> CrewJobPhoto? {
        PhotoCapture.saving(camera: image, metadata: metadata, now: now)
            .map { CrewJobPhoto($0.data, $0.capture, isBefore: isBefore, now: now) }
    }

    /// Picked from the library: its time is read from its file, and what is
    /// kept is a new JPEG, which has no location. Nil when it isn't a
    /// picture, or none without a location could be made.
    static func picked(_ data: Data, isBefore: Bool, now: Date = .now) async -> CrewJobPhoto? {
        guard let picture = await Task.detached(operation: { jpeg(from: data) }).value,
              let capture = PhotoCapture.fromLibrary(data) else { return nil }
        return CrewJobPhoto(picture, capture, isBefore: isBefore, now: now)
    }

    private init(_ picture: Data, _ capture: CapturedPhoto, isBefore: Bool, now: Date) {
        self.init(isBefore: isBefore, takenAt: now, picture: picture)
        capturedAt = capture.capturedAt
        captureSource = capture.source?.rawValue ?? ""
    }

    /// At most PhotoSize's photo size, as the business's job photos are; at
    /// full size rather than lost if that fails.
    nonisolated private static func jpeg(from data: Data) -> Data? {
        let smaller = PhotoSize.isOversized(data, .photo) ? PhotoSize.shrunk(data, .photo) : nil
        guard let made = smaller ?? UIImage(data: data)?.jpegData(compressionQuality: PhotoSize.photoQuality),
              !PhotoCapture.hasLocation(made) else { return nil }
        return made
    }
}
