import CloudKit
import Foundation
import ImageIO
import SwiftData
import Testing
import UIKit
import UniformTypeIdentifiers
@testable import PlowR

/// Pictures made in code for the shrink tests: the left half red and the
/// right half blue, as stored (before any EXIF orientation).
enum TestPicture {
    static func cgImage(width: Int, height: Int, alpha: Bool = false) throws -> CGImage {
        let info = alpha ? CGImageAlphaInfo.premultipliedLast.rawValue : CGImageAlphaInfo.noneSkipLast.rawValue
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: info))
        if alpha { context.clear(CGRect(x: 0, y: 0, width: width, height: height)) }
        context.setFillColor(UIColor.red.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
        context.setFillColor(alpha ? UIColor.blue.withAlphaComponent(0.5).cgColor : UIColor.blue.cgColor)
        context.fill(CGRect(x: width / 2, y: 0, width: width - width / 2, height: height))
        return try #require(context.makeImage())
    }

    static func data(width: Int, height: Int, type: UTType = .jpeg, alpha: Bool = false,
                     properties: [CFString: Any] = [:]) throws -> Data {
        let image = try cgImage(width: width, height: height, alpha: alpha)
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
        return data as Data
    }

    static let gps: [CFString: Any] = [
        kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 43.6, kCGImagePropertyGPSLatitudeRef: "N",
                                        kCGImagePropertyGPSLongitude: 79.4, kCGImagePropertyGPSLongitudeRef: "W"]
    ]

    static func type(of data: Data) -> String? {
        CGImageSourceCreateWithData(data as CFData, nil).flatMap { CGImageSourceGetType($0) as String? }
    }

    static func size(of data: Data) -> CGSize? { PhotoSize.pixelSize(of: data) }

    /// The colour at a point of the picture as shown: (red, blue), 0-255.
    static func colour(of data: Data, atX x: Int, y: Int) throws -> (red: Int, blue: Int) {
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                       kCGImageSourceCreateThumbnailWithTransform: true,
                       kCGImageSourceThumbnailMaxPixelSize: 100_000] as CFDictionary
        let image = try #require(CGImageSourceCreateThumbnailAtIndex(source, 0, options))
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = try #require(CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                             space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        // CGContext's origin is bottom left: draw so (x, y from the top) lands on the one pixel.
        context.draw(image, in: CGRect(x: -x, y: -(image.height - 1 - y), width: image.width, height: image.height))
        return (Int(pixel[0]), Int(pixel[2]))
    }
}

struct PhotoSizeTests {
    @Test func aLargePhotoIsShrunkToTheLimitKeepingItsShape() throws {
        let original = try TestPicture.data(width: 3000, height: 1500)
        let shrunk = try #require(PhotoSize.shrunk(original, .photo))
        let size = try #require(TestPicture.size(of: shrunk))
        #expect(size.width == 2000)
        #expect(size.height == 1000)
        #expect(TestPicture.type(of: shrunk) == UTType.jpeg.identifier)
        #expect(shrunk.count < original.count)
    }

    @Test func aSmallPhotoIsReturnedAsItIsAndShrinkingTwiceChangesNothing() throws {
        let small = try TestPicture.data(width: 1200, height: 800)
        let same: Data? = PhotoSize.shrunk(small, .photo)
        #expect(same == small)
        let large = try TestPicture.data(width: 2600, height: 1300)
        let once = try #require(PhotoSize.shrunk(large, .photo))
        let twice: Data? = PhotoSize.shrunk(once, .photo)
        #expect(twice == once)
        #expect(!PhotoSize.isOversized(once, .photo))
    }

    @Test func aShrunkPhotoCarriesNoLocation() throws {
        var properties = TestPicture.gps
        properties[kCGImagePropertyExifDictionary] = [kCGImagePropertyExifDateTimeOriginal: "2027:01:14 04:55:00"]
        let large = try TestPicture.data(width: 2400, height: 1800, properties: properties)
        #expect(PhotoCapture.hasLocation(large))   // the fixture carries it
        let shrunk = try #require(PhotoSize.shrunk(large, .photo))
        #expect(!PhotoCapture.hasLocation(shrunk))
        // A small one with a location loses it too, and is otherwise kept.
        let small = try TestPicture.data(width: 300, height: 200, properties: TestPicture.gps)
        let kept = try #require(PhotoSize.shrunk(small, .photo))
        #expect(!PhotoCapture.hasLocation(kept))
    }

    // Stored sideways with EXIF orientation 6 (turn 90° clockwise to show):
    // the copy is upright, so it reads right without the tag.
    @Test func aSidewaysPhotoComesOutUpright() throws {
        let sideways = try TestPicture.data(width: 3000, height: 1000,
                                            properties: [kCGImagePropertyOrientation: 6])
        let shown = try #require(TestPicture.size(of: sideways))
        #expect(shown.width == 1000 && shown.height == 3000)
        let shrunk = try #require(PhotoSize.shrunk(sideways, .photo))
        let source = try #require(CGImageSourceCreateWithData(shrunk as CFData, nil))
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let width = (properties?[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue
        let height = (properties?[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue
        let orientation = (properties?[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        #expect(width == 667 || width == 666)
        #expect(height == 2000)
        #expect(orientation == 1)
        // The stored left half (red) shows at the top once turned clockwise.
        let top = try TestPicture.colour(of: shrunk, atX: 300, y: 100)
        let bottom = try TestPicture.colour(of: shrunk, atX: 300, y: 1900)
        #expect(top.red > 200 && top.blue < 60)
        #expect(bottom.blue > 200 && bottom.red < 60)
    }

    // A square stored sideways (orientation 6): its shape can't show a
    // quarter turn, so the colours must. The stored left half (red) shows
    // at the top once turned clockwise.
    @Test func aSquareSidewaysPhotoComesOutUpright() throws {
        let sideways = try TestPicture.data(width: 3000, height: 3000,
                                            properties: [kCGImagePropertyOrientation: 6])
        let shrunk = try #require(PhotoSize.shrunk(sideways, .photo))
        let size = try #require(TestPicture.size(of: shrunk))
        #expect(size.width == 2000 && size.height == 2000)
        let top = try TestPicture.colour(of: shrunk, atX: 1000, y: 100)
        let bottom = try TestPicture.colour(of: shrunk, atX: 1000, y: 1900)
        let topLeft = try TestPicture.colour(of: shrunk, atX: 100, y: 100)
        #expect(top.red > 200 && top.blue < 60)
        #expect(bottom.blue > 200 && bottom.red < 60)
        #expect(topLeft.red > 200 && topLeft.blue < 60)
    }

    @Test func aLogoWithTransparencyStaysAPNGWithItsAlpha() throws {
        let logo = try TestPicture.data(width: 1200, height: 600, type: .png, alpha: true)
        let shrunk = try #require(PhotoSize.shrunk(logo, .logo))
        let size = try #require(TestPicture.size(of: shrunk))
        #expect(size.width == 600 && size.height == 300)
        #expect(TestPicture.type(of: shrunk) == UTType.png.identifier)
        let source = try #require(CGImageSourceCreateWithData(shrunk as CFData, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(PhotoSize.hasAlpha(image))
    }

    @Test func anOpaqueLogoMayBecomeAJPEGAndASmallOneIsKept() throws {
        let logo = try TestPicture.data(width: 1500, height: 500, type: .png)
        let shrunk = try #require(PhotoSize.shrunk(logo, .logo))
        let size = try #require(TestPicture.size(of: shrunk))
        #expect(size.width == 600 && size.height == 200)
        #expect(TestPicture.type(of: shrunk) == UTType.jpeg.identifier)
        let small = try TestPicture.data(width: 500, height: 300, type: .png, alpha: true)
        let same: Data? = PhotoSize.shrunk(small, .logo)
        #expect(same == small)
    }

    @Test func notAnImageGivesNothing() {
        #expect(PhotoSize.shrunk(Data("not an image".utf8), .photo) == nil)
        #expect(!PhotoSize.isOversized(Data("not an image".utf8), .photo))
    }

    // A copy that's turned or squashed, too big, or carrying a location
    // isn't taken in place of the original.
    @Test func onlyAGoodCopyStandsInForTheOriginal() throws {
        let original = try TestPicture.data(width: 3000, height: 1500)
        let good = try TestPicture.data(width: 2000, height: 1000)
        let turned = try TestPicture.data(width: 1000, height: 2000)
        let tooBig = try TestPicture.data(width: 2400, height: 1200)
        let located = try TestPicture.data(width: 2000, height: 1000, properties: TestPicture.gps)
        #expect(PhotoSize.isGoodCopy(good, of: original, .photo))
        #expect(!PhotoSize.isGoodCopy(turned, of: original, .photo))
        #expect(!PhotoSize.isGoodCopy(tooBig, of: original, .photo))
        #expect(!PhotoSize.isGoodCopy(located, of: original, .photo))
        #expect(!PhotoSize.isGoodCopy(Data("broken".utf8), of: original, .photo))
    }

    // A tall, narrow picture (a phone screenshot, a long receipt): the
    // copy's short edge is rounded, so working the shape out from it was
    // many pixels off on the long edge and every good copy failed.
    @Test func aTallNarrowPictureShrinksAndItsCopyPasses() throws {
        let sizes: [(width: Int, height: Int)] = [(1290, 8000), (1000, 3333), (8000, 1290)]
        for size in sizes {
            let original = try TestPicture.data(width: size.width, height: size.height)
            let shrunk = try #require(PhotoSize.shrunk(original, .photo))
            let shown = try #require(TestPicture.size(of: shrunk))
            let longEdge = max(shown.width, shown.height)
            let isTall = shown.height > shown.width
            #expect(longEdge == 2000)
            #expect(isTall == (size.height > size.width))
            #expect(PhotoSize.isGoodCopy(shrunk, of: original, .photo))
        }
    }

    // A copy far smaller than the limit loses detail for nothing: it isn't
    // taken, though it has the right shape.
    @Test func aCopyThatIsTooSmallIsNotGood() throws {
        let original = try TestPicture.data(width: 4000, height: 3000)
        let tiny = try TestPicture.data(width: 100, height: 75)
        let atLimit = try TestPicture.data(width: 2000, height: 1500)
        let pixelShort = try TestPicture.data(width: 1999, height: 1499)
        #expect(!PhotoSize.isGoodCopy(tiny, of: original, .photo))
        #expect(PhotoSize.isGoodCopy(atLimit, of: original, .photo))
        #expect(PhotoSize.isGoodCopy(pixelShort, of: original, .photo))
    }

    // MARK: - Save paths

    @Test func aCameraPhotoIsStoredAtMostTheLimit() throws {
        let image = UIImage(cgImage: try TestPicture.cgImage(width: 3000, height: 2250))
        let saved = try #require(PhotoCapture.saving(camera: image, metadata: nil))
        let size = try #require(TestPicture.size(of: saved.data))
        #expect(size.width == 2000 && size.height == 1500)
    }

    // A camera photo comes with its orientation on the UIImage.
    @Test func aCameraPhotoHeldSidewaysIsStoredUpright() throws {
        let image = UIImage(cgImage: try TestPicture.cgImage(width: 3000, height: 1500), scale: 1, orientation: .right)
        let saved = try #require(PhotoCapture.saving(camera: image, metadata: nil))
        let size = try #require(TestPicture.size(of: saved.data))
        #expect(size.width == 1000 && size.height == 2000)
    }

    @Test func aLibraryPhotoIsStoredAtMostTheLimitWithItsTimeFromTheOriginal() async throws {
        let original = try TestPicture.data(width: 4000, height: 3000, properties: [
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2027:01:14 04:55:00",
                                             kCGImagePropertyExifOffsetTimeOriginal: "-05:00"]
        ])
        let saved = try #require(await PhotoCapture.saving(library: original))
        let size = try #require(TestPicture.size(of: saved.data))
        #expect(size.width == 2000 && size.height == 1500)
        #expect(saved.capture.capturedAt == Date(timeIntervalSince1970: 1_799_920_500))
        #expect(saved.capture.source == .file)
    }

    // Should no smaller copy come out, a picked photo is still kept, at
    // full size and without its location, as a camera photo is: never
    // dropped without a word.
    @Test func aLibraryPhotoThatCantBeShrunkIsKeptWithoutItsLocation() async throws {
        let original = try TestPicture.data(width: 3000, height: 2000, properties: TestPicture.gps)
        let saved = try #require(await PhotoCapture.saving(library: original, shrink: { _ in nil }))
        #expect(!PhotoCapture.hasLocation(saved.data))
        #expect(TestPicture.size(of: saved.data) == CGSize(width: 3000, height: 2000))
        // Not an image at all: nothing to keep.
        let broken = await PhotoCapture.saving(library: Data("not an image".utf8), shrink: { _ in nil })
        #expect(broken == nil)
    }

    @Test func aRecordServicesPhotoIsStoredAtMostTheLimit() throws {
        let image = UIImage(cgImage: try TestPicture.cgImage(width: 2500, height: 2500))
        let captured = CapturedPhoto(image: image, capturedAt: Date(timeIntervalSince1970: 1_000), source: .camera)
        let photo = try #require(StopPhoto.make(from: captured, isBefore: true, operatorID: "op", clientID: "c",
                                                routeID: "r", recordID: "rec"))
        let size = try #require(TestPicture.size(of: photo.imageData))
        #expect(size.width == 2000 && size.height == 2000)
        #expect(photo.capturedAt == Date(timeIntervalSince1970: 1_000))
    }

    // MARK: - PDF logo

    @Test func aPDFLogoIsSmallButMeasuresAsTheOriginal() throws {
        let original = try TestPicture.data(width: 3000, height: 1000, type: .png)
        let logo = try #require(PhotoSize.pdfLogo(original, fitting: CGSize(width: 72, height: 48)))
        #expect(abs(logo.size.width - 3000) < 0.5)
        #expect(abs(logo.size.height - 1000) < 20)   // under 0.5 pt once drawn 72 pt wide
        let pixels = try #require(logo.cgImage)
        #expect(pixels.width == 216)
        // A logo already small enough is drawn as it was.
        let small = try TestPicture.data(width: 120, height: 60, type: .png)
        let kept = try #require(PhotoSize.pdfLogo(small, fitting: CGSize(width: 72, height: 48)))
        #expect(kept.size == CGSize(width: 120, height: 60))
    }

    // MARK: - Remove Logo

    @Test func removeLogoSavesNoLogo() {
        let profile = BusinessProfile(operatorID: "op")
        profile.logoData = Data([1, 2, 3])
        BusinessProfiles.setLogo(nil, removed: true, on: profile)
        #expect(profile.logoData == nil)
        // Not removed, a logo the form couldn't load stays.
        profile.logoData = Data([4])
        BusinessProfiles.setLogo(nil, removed: false, on: profile)
        #expect(profile.logoData == Data([4]))
        BusinessProfiles.setLogo(Data([5]), removed: false, on: profile)
        #expect(profile.logoData == Data([5]))
    }
}

/// The pass over photos stored before they were shrunk.
@MainActor
struct PhotoShrinkPassTests {
    @MainActor struct Store {
        let container: ModelContainer
        let defaults: UserDefaults
        let suite: String

        init() throws {
            container = try ModelContainer(
                for: StopPhoto.self, Expense.self, BusinessProfile.self, Client.self,
                configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
            container.mainContext.autosaveEnabled = false   // see ActiveRouteStoreTests.Harness
            suite = "PhotoShrinkPassTests-\(UUID().uuidString)"
            defaults = try #require(UserDefaults(suiteName: suite))
        }

        func erase() { defaults.removePersistentDomain(forName: suite) }

        /// A fresh look at the store, as the next launch would have.
        func photos() throws -> [StopPhoto] {
            try ModelContext(container).fetch(FetchDescriptor<StopPhoto>(sortBy: [SortDescriptor(\.caption)]))
        }
    }

    private static let always: @Sendable () async -> Bool = { true }

    private func addPhoto(_ store: Store, _ caption: String, width: Int, height: Int) throws -> Data {
        let data = try TestPicture.data(width: width, height: height)
        let photo = StopPhoto(operatorID: "op", clientID: "client", routeID: "route", isBefore: false, imageData: data)
        photo.caption = caption
        photo.recordID = "rec-\(caption)"
        photo.checkID = "check-\(caption)"
        photo.capturedAt = Date(timeIntervalSince1970: 1_000)
        photo.captureSourceRaw = CaptureSource.camera.rawValue
        photo.takenAt = Date(timeIntervalSince1970: 2_000)
        store.container.mainContext.insert(photo)
        return data
    }

    @Test func shrinksOnlyOversizedPicturesAndChangesNothingElse() async throws {
        let store = try Store()
        defer { store.erase() }
        let context = store.container.mainContext
        let bigPhoto = try addPhoto(store, "a", width: 3000, height: 2000)
        let smallPhoto = try addPhoto(store, "b", width: 1600, height: 1200)
        let expense = Expense(operatorID: "op", amount: 12)
        expense.setReceipt(try TestPicture.data(width: 2400, height: 3200), capturedAt: Date(timeIntervalSince1970: 3_000))
        context.insert(expense)
        let profile = BusinessProfile(operatorID: "op")
        profile.companyName = "Acme"
        profile.logoData = try TestPicture.data(width: 1800, height: 900, type: .png, alpha: true)
        context.insert(profile)
        try context.save()

        let outcome = await PhotoShrinkPass.run(container: store.container, defaults: store.defaults,
                                                importSettled: Self.always, mayContinue: Self.always)
        #expect(outcome == PhotoShrinkPass.Outcome(shrunk: 3, left: 0, finished: true))
        #expect(PhotoShrinkPass.isDone(store.defaults))

        let photos = try store.photos()
        #expect(photos.count == 2)
        let shrunk = try #require(photos.first { $0.caption == "a" })
        let untouched = try #require(photos.first { $0.caption == "b" })
        #expect(TestPicture.size(of: shrunk.imageData) == CGSize(width: 2000, height: 1333))
        #expect(shrunk.imageData != bigPhoto)
        #expect(untouched.imageData == smallPhoto)
        for photo in photos {
            #expect(photo.recordID == "rec-\(photo.caption)" && photo.checkID == "check-\(photo.caption)")
            #expect(photo.capturedAt == Date(timeIntervalSince1970: 1_000))
            #expect(photo.takenAt == Date(timeIntervalSince1970: 2_000))
            #expect(photo.captureSourceRaw == CaptureSource.camera.rawValue)
            #expect(!photo.isBefore && photo.clientID == "client" && photo.routeID == "route")
        }
        let fresh = ModelContext(store.container)
        let receipt = try #require(try fresh.fetch(FetchDescriptor<Expense>()).first)
        let receiptData = try #require(receipt.receiptData)
        #expect(TestPicture.size(of: receiptData) == CGSize(width: 1500, height: 2000))
        #expect(receipt.receiptCapturedAt == Date(timeIntervalSince1970: 3_000))
        #expect(receipt.amount == 12)
        let logo = try #require(try fresh.fetch(FetchDescriptor<BusinessProfile>()).first)
        let logoData = try #require(logo.logoData)
        #expect(TestPicture.size(of: logoData) == CGSize(width: 600, height: 300))
        #expect(TestPicture.type(of: logoData) == UTType.png.identifier)
        #expect(logo.companyName == "Acme")
    }

    // Stopped after its first batch (the app left the front), a pass
    // carries on next time from what's still large; what it already
    // shrank isn't shrunk again.
    @Test func aPassCutShortCarriesOnAndNeverShrinksTwice() async throws {
        let store = try Store()
        defer { store.erase() }
        for index in 0..<5 { _ = try addPhoto(store, "p\(index)", width: 2600, height: 1300) }
        try store.container.mainContext.save()

        let asked = Counter()
        let first = await PhotoShrinkPass.run(container: store.container, defaults: store.defaults, batchSize: 2,
                                              importSettled: Self.always) {
            await asked.next() == 0
        }
        #expect(first == PhotoShrinkPass.Outcome(shrunk: 2, left: 0, finished: false))
        #expect(!PhotoShrinkPass.isDone(store.defaults))
        let afterFirst = try store.photos()
        let oversized = afterFirst.filter { PhotoSize.isOversized($0.imageData, .photo) }
        #expect(oversized.count == 3)
        let shrunkFirst = Dictionary(uniqueKeysWithValues: afterFirst.filter { !PhotoSize.isOversized($0.imageData, .photo) }
            .map { ($0.caption, $0.imageData) })

        var calls = 0
        let second = await PhotoShrinkPass.run(container: store.container, defaults: store.defaults, batchSize: 2,
                                               importSettled: Self.always, mayContinue: Self.always)
        #expect(second == PhotoShrinkPass.Outcome(shrunk: 3, left: 0, finished: true))
        #expect(PhotoShrinkPass.isDone(store.defaults))
        for photo in try store.photos() {
            #expect(!PhotoSize.isOversized(photo.imageData, .photo))
            if let before = shrunkFirst[photo.caption] { #expect(photo.imageData == before) }
            calls += 1
        }
        #expect(calls == 5)
    }

    // No good copy (none made, or a bad one): the original stays, the pass
    // goes on to the rest, and it isn't marked done.
    @Test func aPictureThatCantBeShrunkIsLeftAsItIs() async throws {
        let store = try Store()
        defer { store.erase() }
        // Different sizes, so each file's bytes are its own.
        let failing = try addPhoto(store, "fails", width: 3000, height: 1500)
        let squashed = try addPhoto(store, "squashed", width: 3010, height: 1505)
        _ = try addPhoto(store, "works", width: 3020, height: 1510)
        try store.container.mainContext.save()
        let bad = try TestPicture.data(width: 1000, height: 1000)
        let shrink: @Sendable (Data, PhotoSize.Kind) -> Data? = { data, kind in
            if data == failing { return nil }
            if data == squashed { return bad }
            return PhotoSize.shrunk(data, kind)
        }
        let outcome = await PhotoShrinkPass.run(container: store.container, defaults: store.defaults,
                                                shrink: shrink, importSettled: Self.always, mayContinue: Self.always)
        #expect(outcome == PhotoShrinkPass.Outcome(shrunk: 1, left: 2, finished: true))
        #expect(!PhotoShrinkPass.isDone(store.defaults))
        let photos = try store.photos()
        #expect(photos.count == 3)
        #expect(photos.first { $0.caption == "fails" }?.imageData == failing)
        #expect(photos.first { $0.caption == "squashed" }?.imageData == squashed)
        let works = try #require(photos.first { $0.caption == "works" })
        #expect(!PhotoSize.isOversized(works.imageData, .photo))
    }

    @Test func aPhotoDeletedMeanwhileIsSkipped() async throws {
        let store = try Store()
        defer { store.erase() }
        _ = try addPhoto(store, "gone", width: 3000, height: 1500)
        _ = try addPhoto(store, "kept", width: 3000, height: 1500)
        try store.container.mainContext.save()
        let listing = PhotoShrinkPass.itemsToCheck(in: store.container)
        let items = listing.items
        #expect(items.count == 2)
        #expect(listing.complete)
        let context = store.container.mainContext
        let gone = try #require(try context.fetch(FetchDescriptor<StopPhoto>()).first { $0.caption == "gone" })
        context.delete(gone)
        try context.save()
        let result = PhotoShrinkPass.shrinkBatch(items, in: store.container) { PhotoSize.shrunk($0, $1) }
        #expect(result.shrunk == 1 && result.left == 0)
        let photos = try store.photos()
        #expect(photos.map(\.caption) == ["kept"])
    }

    @Test func aDonePassDoesNothing() async throws {
        let store = try Store()
        defer { store.erase() }
        let big = try addPhoto(store, "big", width: 3000, height: 1500)
        try store.container.mainContext.save()
        store.defaults.set(Date(), forKey: PhotoShrinkPass.doneKey)
        let outcome = await PhotoShrinkPass.run(container: store.container, defaults: store.defaults,
                                                importSettled: Self.always, mayContinue: Self.always)
        #expect(outcome.shrunk == 0)
        #expect(try store.photos().first?.imageData == big)
    }

    // MARK: - Done only on a complete store

    /// A store whose pictures are all small: nothing for a pass to do.
    private func smallOnlyStore() throws -> Store {
        let store = try Store()
        _ = try addPhoto(store, "small", width: 800, height: 600)
        try store.container.mainContext.save()
        return store
    }

    private static let never: @Sendable () async -> Bool = { false }

    // A fetch that failed isn't "nothing left": the pass isn't done.
    @Test func aFetchErrorLeavesThePassNotDone() async throws {
        let store = try smallOnlyStore()
        defer { store.erase() }
        let unread: @Sendable (ModelContainer) -> PhotoShrinkPass.Listing = { _ in
            PhotoShrinkPass.Listing(items: [], complete: false)
        }
        let outcome = await PhotoShrinkPass.run(container: store.container, defaults: store.defaults, list: unread,
                                                importSettled: Self.always, mayContinue: Self.always)
        #expect(outcome.finished)
        #expect(!PhotoShrinkPass.isDone(store.defaults))
        #expect(store.defaults.object(forKey: PhotoShrinkPass.doneKey) == nil)
    }

    // A new phone: the first look comes before iCloud's first import, so
    // an empty store says nothing about what's coming.
    @Test func anEmptyStoreBeforeTheImportLeavesThePassNotDone() async throws {
        let store = try Store()
        defer { store.erase() }
        let before = await PhotoShrinkPass.run(container: store.container, defaults: store.defaults,
                                               importSettled: Self.never, mayContinue: Self.always)
        #expect(before.finished)
        #expect(!PhotoShrinkPass.isDone(store.defaults))
        // After the import, with nothing over the limit: done.
        _ = try addPhoto(store, "small", width: 800, height: 600)
        try store.container.mainContext.save()
        let after = await PhotoShrinkPass.run(container: store.container, defaults: store.defaults,
                                              importSettled: Self.always, mayContinue: Self.always)
        #expect(after == PhotoShrinkPass.Outcome(shrunk: 0, left: 0, finished: true))
        #expect(PhotoShrinkPass.isDone(store.defaults))
    }

    // Before the import, what's there is still shrunk; the pass just
    // doesn't count as done.
    @Test func beforeTheImportThePassStillShrinksWhatIsThere() async throws {
        let store = try Store()
        defer { store.erase() }
        _ = try addPhoto(store, "big", width: 3000, height: 1500)
        try store.container.mainContext.save()
        let outcome = await PhotoShrinkPass.run(container: store.container, defaults: store.defaults,
                                                importSettled: Self.never, mayContinue: Self.always)
        #expect(outcome == PhotoShrinkPass.Outcome(shrunk: 1, left: 0, finished: true))
        #expect(!PhotoShrinkPass.isDone(store.defaults))
    }

    // The import has finished, or there is none to wait for.
    @Test func theImportIsSettledOnlyWhenFinishedOrThereIsNone() {
        let waiting = PhotoShrinkPass.importSettled(importEnded: false, databaseOpened: true, syncOff: false,
                                                    accountMissing: false)
        let unknownAccount = PhotoShrinkPass.importSettled(importEnded: false, databaseOpened: true, syncOff: false,
                                                           accountMissing: nil)
        let ended = PhotoShrinkPass.importSettled(importEnded: true, databaseOpened: true, syncOff: false,
                                                  accountMissing: false)
        let localOnly = PhotoShrinkPass.importSettled(importEnded: false, databaseOpened: false, syncOff: false,
                                                      accountMissing: nil)
        let syncOff = PhotoShrinkPass.importSettled(importEnded: false, databaseOpened: true, syncOff: true,
                                                    accountMissing: nil)
        let signedOut = PhotoShrinkPass.importSettled(importEnded: false, databaseOpened: true, syncOff: false,
                                                      accountMissing: true)
        #expect(!waiting)
        #expect(!unknownAccount)
        #expect(ended && localOnly && syncOff && signedOut)
    }

    // A finished pass holds for a week, then runs again: full-size photos
    // an older PlowR on another device synced since get shrunk too.
    // The account status, as the app's own check maps it: only none or
    // restricted means nothing to import; one CloudKit couldn't give isn't.
    @Test func theAccountStatusMapsToMissingOrUnknown() {
        #expect(PhotoShrinking.accountMissing(.noAccount) == true)
        #expect(PhotoShrinking.accountMissing(.restricted) == true)
        #expect(PhotoShrinking.accountMissing(.available) == false)
        #expect(PhotoShrinking.accountMissing(.couldNotDetermine) == nil)
        #expect(PhotoShrinking.accountMissing(.temporarilyUnavailable) == nil)
        #expect(PhotoShrinking.accountMissing(nil) == nil)
    }

    // A pass that went through everything runs once per launch, or once
    // more if it ran before the import had worked and one has since.
    @Test func aFullPassRunsOncePerLaunchOrAgainAfterTheImport() {
        #expect(PhotoShrinking.mayStart(finishedPassSawImport: nil, importSucceeded: false))
        #expect(!PhotoShrinking.mayStart(finishedPassSawImport: true, importSucceeded: true))
        #expect(!PhotoShrinking.mayStart(finishedPassSawImport: false, importSucceeded: false))
        #expect(PhotoShrinking.mayStart(finishedPassSawImport: false, importSucceeded: true))
    }

    @Test func aFinishedPassRunsAgainAfterAWeek() async throws {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let defaults = try #require(UserDefaults(suiteName: "PhotoShrinkPassWeek-\(UUID().uuidString)"))
        #expect(!PhotoShrinkPass.isDone(defaults, now: now))
        defaults.set(now.addingTimeInterval(-6 * 24 * 3600), forKey: PhotoShrinkPass.doneKey)
        #expect(PhotoShrinkPass.isDone(defaults, now: now))
        defaults.set(now.addingTimeInterval(-8 * 24 * 3600), forKey: PhotoShrinkPass.doneKey)
        #expect(!PhotoShrinkPass.isDone(defaults, now: now))
        defaults.set(now.addingTimeInterval(3600), forKey: PhotoShrinkPass.doneKey)   // clock moved back
        #expect(!PhotoShrinkPass.isDone(defaults, now: now))

        // A week on, a photo synced since is shrunk, and the date moves on.
        let store = try Store()
        defer { store.erase() }
        _ = try addPhoto(store, "synced later", width: 3000, height: 1500)
        try store.container.mainContext.save()
        store.defaults.set(now.addingTimeInterval(-8 * 24 * 3600), forKey: PhotoShrinkPass.doneKey)
        let outcome = await PhotoShrinkPass.run(container: store.container, defaults: store.defaults, now: { now },
                                                importSettled: Self.always, mayContinue: Self.always)
        #expect(outcome.shrunk == 1)
        #expect(store.defaults.object(forKey: PhotoShrinkPass.doneKey) as? Date == now)
    }

    // A save that fails takes back the whole batch: every original stays
    // byte for byte, and the pass isn't done, so the next one tries again.
    @Test func aFailedSaveLeavesEveryOriginalAsItWas() async throws {
        let store = try Store()
        defer { store.erase() }
        let first = try addPhoto(store, "a", width: 3000, height: 1500)
        let second = try addPhoto(store, "b", width: 2600, height: 1300)
        try store.container.mainContext.save()
        struct SaveFailed: Error {}
        let listing = PhotoShrinkPass.itemsToCheck(in: store.container)
        var failedContext: ModelContext?
        let result = PhotoShrinkPass.shrinkBatch(listing.items, in: store.container,
                                                 shrink: { PhotoSize.shrunk($0, $1) },
                                                 save: { context in
                                                     failedContext = context
                                                     throw SaveFailed()
                                                 })
        #expect(result.shrunk == 0)
        #expect(result.left == 2)
        // Taken back, not left pending for a later save of that context.
        let context = try #require(failedContext)
        #expect(!context.hasChanges)
        let photos = try store.photos()
        #expect(photos.first { $0.caption == "a" }?.imageData == first)
        #expect(photos.first { $0.caption == "b" }?.imageData == second)
        // The next pass, saving as usual, shrinks them.
        let next = await PhotoShrinkPass.run(container: store.container, defaults: store.defaults,
                                             importSettled: Self.always, mayContinue: Self.always)
        #expect(next.shrunk == 2)
    }

    // MARK: - Gallery

    @Test func theGalleryAsksOnlyForItsClientsPhotos() throws {
        let store = try Store()
        defer { store.erase() }
        let context = store.container.mainContext
        for (client, caption) in [("mine", "1"), ("other", "2"), ("mine", "3")] {
            let photo = StopPhoto(operatorID: "op", clientID: client, routeID: "", isBefore: true, imageData: Data())
            photo.caption = caption
            context.insert(photo)
        }
        try context.save()
        let found = try context.fetch(ClientPhotoGalleryView.photos(of: "mine"))
        #expect(Set(found.map(\.caption)) == ["1", "3"])
    }
}

/// Counts calls across the pass's hops off the main actor.
actor Counter {
    private var count = 0
    func next() -> Int {
        defer { count += 1 }
        return count
    }
}
