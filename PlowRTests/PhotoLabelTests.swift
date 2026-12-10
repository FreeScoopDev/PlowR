//
//  PhotoLabelTests.swift
//  PlowRTests
//

import Foundation
import SwiftData
import Testing
import UIKit
@testable import PlowR

/// A job photo's optional label, on top of Before or After.
@MainActor
struct PhotoLabelTests {
    typealias Harness = ActiveRouteStoreTests.Harness
    private struct SaveFailed: Error {}

    private func photo(_ h: Harness, before: Bool = true, caption: String = "", check: Bool = false) -> StopPhoto {
        let photo = StopPhoto(operatorID: "op", clientID: "c", routeID: "", isBefore: before, imageData: Data())
        photo.caption = caption
        if check { photo.checkID = "check" }
        h.context.insert(photo)
        return photo
    }

    private func captured(_ label: PhotoLabel?) -> CapturedPhoto {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 2, height: 2)).image { _ in }
        return CapturedPhoto(image: image, capturedAt: Date(timeIntervalSince1970: 1_000), source: .camera, label: label)
    }

    // The words are what's stored: changing one orphans photos already labeled.
    @Test func theListsWordsAndOrderAreStable() {
        #expect(PhotoLabel.allCases.map(\.rawValue)
            == ["Damage", "Existing Damage", "Blocked", "Ice", "Treated", "Other"])
    }

    @Test func aLabelPickedInRecordServicesIsSavedWithItsPhoto() throws {
        let h = try Harness(stopCount: 1)
        let stop = try #require(h.route.sortedStops.first)
        var added = [captured(nil), captured(nil)]
        #expect(added.allSatisfy { $0.label == nil })                    // never asked for
        added.setLabel(.damage, of: added[1].id)
        added.setLabel(.ice, of: UUID())                                 // removed meanwhile: nothing
        let outcome = StopRecordingSave.save(
            StopRecording(services: [], zones: []), notes: "",
            photos: [.init(captured: added[0], isBefore: true), .init(captured: added[1], isBefore: false)],
            invoice: .none, contract: nil, for: stop, of: h.client, run: UUID(), operatorID: "op",
            startedAt: h.clock, runStartedAt: nil, in: h.context)
        #expect(outcome.failure == nil)
        let saved = ServiceLog.photos(of: outcome.record, in: h.context)
        #expect(saved.map(\.caption) == ["", "Damage"])
        #expect(saved.map(\.isBefore) == [true, false])
        #expect(saved.map(\.label) == [nil, "Damage"])
    }

    @Test func aCaptionNotInTheListIsKeptAsWrittenUntilAnotherIsPicked() throws {
        let h = try Harness(stopCount: 0)
        let own = photo(h, caption: "Broken fence ")
        #expect(own.label == "Broken fence ")
        #expect(PhotoLabel.choices(keeping: own.label) == PhotoLabel.allCases.map(\.rawValue) + ["Broken fence "])
        #expect(PhotoLabel.choices(keeping: "Ice") == PhotoLabel.allCases.map(\.rawValue))
        #expect(PhotoLabel.choices(keeping: nil) == PhotoLabel.allCases.map(\.rawValue))
        // Picking what it already is saves nothing.
        #expect(own.setLabel("Broken fence ", in: h.context, save: { _ in throw SaveFailed() }) == nil)
        #expect(own.caption == "Broken fence ")
        #expect(own.setLabel("Ice", in: h.context) == nil)
        #expect(own.caption == "Ice" && !h.context.hasChanges)
        #expect(own.setLabel(nil, in: h.context) == nil)
        #expect(own.caption.isEmpty && own.label == nil)
    }

    @Test func aFailedSavePutsTheOldLabelBack() throws {
        let h = try Harness(stopCount: 0)
        let labeled = photo(h, caption: "Blocked")
        var reachedSave = false
        let failure = labeled.setLabel("Damage", in: h.context, save: { _ in
            #expect(labeled.caption == "Damage")
            reachedSave = true
            throw SaveFailed()
        })
        #expect(reachedSave)
        #expect(try #require(failure).message.hasPrefix("The label wasn't changed."))
        #expect(labeled.caption == "Blocked")
    }

    @Test func voiceOverReadsTheKindAndTheLabel() throws {
        let h = try Harness(stopCount: 0)
        #expect(photo(h, caption: "Damage").spokenName == "Before photo, Damage")
        #expect(photo(h, before: false).spokenName == "After photo")
        #expect(photo(h, caption: "Damage", check: true).spokenName == "Below Trigger photo")
    }

    @Test func theServiceReportSaysTheLabelAfterTheKind() throws {
        let h = try Harness(stopCount: 0)
        let zone = try #require(TimeZone(identifier: "America/New_York"))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let taken = try #require(calendar.date(from: DateComponents(year: 2027, month: 1, day: 14, hour: 3, minute: 10)))
        func caption(of photo: StopPhoto) -> String {
            ProofOfService.caption(of: photo, visitDay: taken, timeZone: zone, locale: Locale(identifier: "en_US"),
                                   calendar: calendar).replacingOccurrences(of: "\u{202F}", with: " ")
        }
        let labeled = photo(h, caption: "Damage")
        #expect(caption(of: labeled) == "Before, Damage")                // time unknown: none shown
        labeled.capturedAt = taken
        labeled.captureSourceRaw = CaptureSource.camera.rawValue
        #expect(caption(of: labeled) == "Before, Damage, taken 3:10 AM")
        labeled.captureSourceRaw = CaptureSource.file.rawValue
        #expect(caption(of: labeled) == "Before, Damage, file dated 3:10 AM")
        labeled.captureSourceRaw = CaptureSource.fileAssumedZone.rawValue
        #expect(caption(of: labeled) == "Before, Damage, file dated 3:10 AM (zone assumed)")
        labeled.captureSourceRaw = CaptureSource.camera.rawValue
        labeled.caption = ""
        #expect(caption(of: labeled) == "Before, taken 3:10 AM")
        labeled.caption = "  "
        #expect(caption(of: labeled) == "Before, taken 3:10 AM")
    }

    // Two lines' room as ever; a labeled photo from another day gets the third
    // it needs, or its time would be cut off.
    @Test func aLongCaptionOnTheReportGetsTheRoomItNeeds() {
        let slot: CGFloat = 122
        #expect(PDFPageWriter.captionHeight(["Before, taken 3:10 AM", "After"], width: slot) == 22)
        let long = "Before, Existing Damage, file dated Jan 14, 2026 4:55 AM (zone assumed)"
        let height = PDFPageWriter.captionHeight(["After", long], width: slot)
        #expect(height > 22 && height < 60)
        // However long, it's capped (at whole lines), not a page of its own.
        let endless = PDFPageWriter.captionHeight([String(repeating: "word ", count: 400)], width: slot)
        #expect(endless > height && endless <= 60)
    }

    @Test func theFilterAddsTheLabelsInUseAndCountsTheRestAsBefore() throws {
        let h = try Harness(stopCount: 0)
        let photos = [photo(h), photo(h, caption: "Treated"), photo(h, before: false, caption: "Damage"),
                      photo(h, before: false, caption: "Damage"), photo(h, before: false, caption: "Broken fence"),
                      photo(h, caption: "Arch"), photo(h, caption: "Ice", check: true),
                      photo(h, before: false, check: true)]
        func count(_ filter: PhotoFilter) -> Int { photos.filter { filter.includes($0) }.count }
        #expect(count(.all) == 8 && count(.before) == 3 && count(.after) == 3)   // the checks are neither
        // The list's order, then others; a check photo's caption isn't a label.
        #expect(PhotoFilter.labels(in: photos) == ["Damage", "Treated", "Arch", "Broken fence"])
        #expect(count(.label("Damage")) == 2 && count(.label("Broken fence")) == 1 && count(.label("Ice")) == 0)
        // A label nothing has any more falls back to All; Before stays Before.
        #expect(PhotoFilter.label("Ice").available(in: photos) == .all)
        #expect(PhotoFilter.label("Damage").available(in: photos) == .label("Damage"))
        #expect(PhotoFilter.before.available(in: []) == .before)
    }
}
