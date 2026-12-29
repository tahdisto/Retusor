import CoreGraphics
import CoreImage
import Edits
import Foundation
import ImageIO
import TestSupport
import Testing
import UniformTypeIdentifiers
import os
@testable import Library

@MainActor @Suite struct ThumbnailTests {
    private let folder: URL
    private let cache: ThumbnailCache
    private let store: EditStore
    private let loader: ThumbnailLoader

    init() throws {
        folder = try FixtureFiles.folder()
        cache = ThumbnailCache(folder: folder.appending(path: "Cache", directoryHint: .isDirectory))
        store = EditStore(appData: folder.appending(path: "App", directoryHint: .isDirectory))
        loader = ThumbnailLoader(cache: cache, store: store)
    }

    private func file(_ name: String) -> URL { folder.appending(path: name, directoryHint: .notDirectory) }

    /// 2000 by 1500, red on the left and blue on the right as it lies in the file. ImageIO embeds 320 pixels in a HEIC
    /// and 160 in a JPEG.
    @discardableResult private func photo(_ name: String, embeds: Bool, orientation: Int = 1, blue: Double = 1, space: CFString = CGColorSpace.displayP3) throws -> URL {
        let canvas = CGContext(data: nil, width: 2000, height: 1500, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: space)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        canvas.setFillColor(CGColor(colorSpace: canvas.colorSpace!, components: [1, 0, 0, 1])!)
        canvas.fill(CGRect(x: 0, y: 0, width: 1000, height: 1500))
        canvas.setFillColor(CGColor(colorSpace: canvas.colorSpace!, components: [0, 0, blue, 1])!)
        canvas.fill(CGRect(x: 1000, y: 0, width: 1000, height: 1500))
        try FixtureFiles.write(canvas.makeImage()!, to: file(name), type: UTType(filenameExtension: (name as NSString).pathExtension)!,
                               properties: [kCGImageDestinationEmbedThumbnail: embeds, kCGImagePropertyOrientation: orientation])
        return file(name)
    }

    private func items() async throws -> [PhotoItem] { try await FolderLister(cache: folder.appending(path: "Headers")).list(folder, sort: .name).photos }

    /// In Display P3, 0 to 255, at a place given as a share of the sides from the top left.
    private func color(_ picture: ThumbnailPicture, _ x: Double, _ y: Double) -> SIMD3<Int> {
        let surface = picture.surface
        surface.lock(options: .readOnly, seed: nil)
        defer { surface.unlock(options: .readOnly, seed: nil) }
        let at = Int(y * Double(surface.height)) * surface.bytesPerRow + Int(x * Double(surface.width)) * 4, bytes = surface.baseAddress.assumingMemoryBound(to: UInt8.self)
        return SIMD3(Int(bytes[at + 2]), Int(bytes[at + 1]), Int(bytes[at]))
    }

    private func isClose(_ one: SIMD3<Int>, _ other: SIMD3<Int>, within limit: Int = 8) -> Bool {
        abs(one.x - other.x) <= limit && abs(one.y - other.y) <= limit && abs(one.z - other.z) <= limit
    }

    /// Everything that's shown until the good one is there.
    private func load(_ item: PhotoItem, with loader: ThumbnailLoader? = nil) async -> [ThumbnailPicture] {
        var all: [ThumbnailPicture] = []
        (loader ?? self.loader).load(item) { all.append($0) }
        // One that can't be made never comes.
        let end = ContinuousClock.now + .seconds(10)
        while all.last?.isDraft != false, ContinuousClock.now < end { try? await Task.sleep(for: .milliseconds(1)) }
        return all
    }

    private func cached() -> Int {
        (FileManager.default.enumerator(at: cache.folder, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []).count { $0.pathExtension == "jpg" }
    }

    // MARK: Reading

    @Test func aGoodEmbeddedThumbnailIsUsed() async throws {
        let picture = try #require(ThumbnailReader.embedded(try photo("a.heic", embeds: true)))
        #expect(!picture.isDraft && picture.size == PixelSize(width: 320, height: 240))
        let shown = await load(try await items()[0])
        cache.settle()
        #expect(shown.count == 1 && shown[0].size == picture.size && loader.decoded == 0 && cached() == 0)
    }

    @Test func aSmallOneIsReplaced() async throws {
        try photo("a.jpg", embeds: true)
        let item = try await items()[0], shown = await load(item)
        #expect(shown.map(\.isDraft) == [true, false] && shown.map(\.size) == [PixelSize(width: 160, height: 120), PixelSize(width: 512, height: 384)])
        #expect(loader.decoded == 1 && loader.picture(item)?.size == shown[1].size)
        // The next time, also after a restart, it isn't decoded.
        cache.settle()
        let again = ThumbnailLoader(cache: ThumbnailCache(folder: cache.folder), store: store), second = await load(item, with: again)
        #expect(second.count == 1 && again.decoded == 0 && isClose(color(second[0], 0.25, 0.5), color(shown[1], 0.25, 0.5)))
    }

    @Test func aFileWithoutOneGivesNil() throws {
        for name in ["a.heic", "a.jpg"] {
            let url = try photo(name, embeds: false)
            #expect(ThumbnailReader.embedded(url) == nil && ThumbnailReader.decoded(url)?.size == PixelSize(width: 512, height: 384))
        }
        try FixtureFiles.bayerDNG(at: file("a.dng"))
        #expect(ThumbnailReader.decoded(file("a.dng")) != nil)
        try Data("no photo".utf8).write(to: file("b.jpg"))
        #expect(ThumbnailReader.embedded(file("b.jpg")) == nil && ThumbnailReader.decoded(file("b.jpg")) == nil)
    }

    @Test(arguments: 1...8) func thumbnailsAreUpright(orientation: Int) throws {
        let url = try photo("a.heic", embeds: true, orientation: orientation)
        for picture in [ThumbnailReader.embedded(url), ThumbnailReader.decoded(url)] {
            let picture = try #require(picture), red = SIMD3(255, 0, 0)
            #expect((picture.size.width > picture.size.height) == (orientation <= 4))
            // Where the left half of the file goes: left, right, top or bottom.
            let place: (Double, Double) = switch orientation {
            case 1, 4: (0.2, 0.5)
            case 2, 3: (0.8, 0.5)
            case 5, 6: (0.5, 0.2)
            default: (0.5, 0.8)
            }
            #expect(isClose(color(picture, place.0, place.1), red, within: 12), "\(orientation): \(color(picture, place.0, place.1))")
        }
    }

    @Test func colorsAreRight() throws {
        let p3 = try #require(ThumbnailReader.decoded(try photo("p3.png", embeds: false)))
        #expect(isClose(color(p3, 0.2, 0.5), SIMD3(255, 0, 0), within: 3))
        // sRGB's red is a paler one in P3.
        let srgb = try #require(ThumbnailReader.decoded(try photo("srgb.png", embeds: false, space: CGColorSpace.sRGB)))
        #expect(isClose(color(srgb, 0.2, 0.5), SIMD3(234, 51, 35), within: 3))
        #expect(IOSurfaceCopyValue(p3.surface, kIOSurfaceColorSpace) != nil)
        // HDR without an ordinary version: white stays white, brighter light doesn't turn it gray.
        let url = file("pq.heic"), space = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)!, area = CGRect(x: 0, y: 0, width: 800, height: 600)
        let bright = CIImage(color: CIColor(red: 4, green: 4, blue: 4, colorSpace: space)!).cropped(to: CGRect(x: 0, y: 0, width: 400, height: 600))
            .composited(over: CIImage(color: CIColor(red: 0.2, green: 0.2, blue: 0.2, colorSpace: space)!).cropped(to: area))
        try CIContext().writeHEIF10Representation(of: bright, to: url, colorSpace: CGColorSpace(name: CGColorSpace.displayP3_PQ)!)
        let picture = try #require(ThumbnailReader.decoded(url)), light = color(picture, 0.2, 0.5), dark = color(picture, 0.8, 0.5)
        #expect(light.x >= 245 && light.y >= 245 && dark.x > 90 && dark.x < 150, "\(light) \(dark)")
    }

    @Test func aTransparentPhotoIsOnWhite() throws {
        try FixtureFiles.png16(at: file("a.png"), alpha: true)
        let picture = try #require(ThumbnailReader.decoded(file("a.png")))
        #expect(color(picture, 0.01, 0.9).x > 110)
    }

    // MARK: Keeping

    @Test func aChangedPhotoGetsANewThumbnail() async throws {
        try photo("a.jpg", embeds: false)
        let before = try await items()[0], first = await load(before)
        try photo("a.jpg", embeds: false, blue: 0.2)
        let after = try await items()[0]
        #expect(before.id == after.id && ThumbnailCache.key(before, edits: nil) != ThumbnailCache.key(after, edits: nil))
        #expect(ThumbnailCache.key(after, edits: "1") != ThumbnailCache.key(after, edits: nil) && ThumbnailCache.key(after, edits: "1") != ThumbnailCache.key(after, edits: "2"))
        // The old one is there until the new one is.
        #expect(loader.picture(after)?.isDraft == true)
        let second = await load(after)
        #expect(color(second.last!, 0.8, 0.5).z < color(first.last!, 0.8, 0.5).z - 100)
    }

    @Test func theOldestGoFirst() async throws {
        let small = ThumbnailCache(folder: folder.appending(path: "Small"), limit: 1_000_000), noise = CIFilter(name: "CIRandomGenerator")!.outputImage!.cropped(to: CGRect(x: 0, y: 0, width: 256, height: 256))
        let picture = try #require(ThumbnailReader.picture(CIContext().createCGImage(noise, from: noise.extent)!, isDraft: false))
        for number in 0..<40 { small.write(picture, "\(number + 10)\(String(repeating: "0", count: 62))") }
        small.settle()
        let files = try #require(FileManager.default.enumerator(at: small.folder, includingPropertiesForKeys: nil)?.allObjects as? [URL]).filter { $0.pathExtension == "jpg" }
        for url in files { try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: Double(Int(url.lastPathComponent.prefix(2))!) - 10_000)], ofItemAtPath: url.path) }
        small.trim()
        small.settle()
        let left = try #require(FileManager.default.enumerator(at: small.folder, includingPropertiesForKeys: [.totalFileAllocatedSizeKey])?.allObjects as? [URL]).filter { $0.pathExtension == "jpg" }
        let size = try left.reduce(0) { $0 + (try $1.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize ?? 0) }
        #expect(size <= 900_000 && size > 600_000 && left.allSatisfy { Int($0.lastPathComponent.prefix(2))! >= 50 - left.count }, "\(size) \(left.count)")
    }

    // MARK: Loading

    @Test func cancelledPhotosAreNotDecoded() async throws {
        for number in 100..<160 { try photo("\(number).jpg", embeds: false) }
        let items = try await items()
        let requests = items.map { loader.load($0) { _ in } }
        for request in requests.dropFirst(10) { request.cancel() }
        await loader.settle()
        #expect(loader.decoded >= 10 && loader.decoded <= 14, "\(loader.decoded)")
    }

    @Test func aCancelledPhotoIsNotShown() async throws {
        try photo("a.jpg", embeds: false)
        var shown = 0
        loader.load(try await items()[0]) { _ in shown += 1 }.cancel()
        await loader.settle()
        #expect(shown == 0)
    }

    @Test func decodesWaitWhileAPhotoOpens() async throws {
        try photo("a.heic", embeds: true)
        try photo("b.heic", embeds: false)
        let items = try await items()
        loader.isOpeningPhoto = true
        var hasDecoded = false
        loader.load(items[1]) { _ in hasDecoded = true }
        #expect(await load(items[0]).count == 1)
        try await Task.sleep(for: .milliseconds(300))
        #expect(!hasDecoded)
        loader.isOpeningPhoto = false
        await loader.settle()
        #expect(hasDecoded)
    }

    @Test func editedPhotosGetTheirOwnPicture() async throws {
        let url = try photo("a.jpg", embeds: false)
        var document = EditDocument(seed: 1)
        document.settings.light.exposure = 1
        _ = try await store.save(document, for: .file(url))
        let green = try #require(ThumbnailReader.decoded({ try FixtureFiles.flat(at: file("Green.png"), type: .png, size: PixelSize(width: 512, height: 384), color: CGColor(red: 0, green: 1, blue: 0, alpha: 1), space: CGColorSpace.displayP3); return file("Green.png") }()))
        let asked = OSAllocatedUnfairLock(initialState: 0)
        loader.edited = { _ in asked.withLock { $0 += 1 }; return green }
        let item = try #require(try await items().first { $0.name == "a.jpg" })
        #expect(item.marks.contains(.edited))
        let shown = await load(item)
        #expect(shown.first?.isDraft == true && color(shown.last!, 0.5, 0.5).y > 240 && asked.withLock { $0 } == 1)
        // Kept on disk for these edits, and made anew for others.
        cache.settle()
        let again = ThumbnailLoader(cache: ThumbnailCache(folder: cache.folder), store: store)
        #expect(color(await load(item, with: again).last!, 0.5, 0.5).y > 240)
        document.settings.light.exposure = 1.5
        _ = try await store.save(document, for: .file(url))
        let third = ThumbnailLoader(cache: ThumbnailCache(folder: cache.folder), store: store)
        third.edited = loader.edited
        _ = await load(item, with: third)
        #expect(asked.withLock { $0 } == 2)
    }

    /// The first picture of a photo that edits were pasted onto is never the unedited one.
    @Test(arguments: [true, false]) func aDraftHasTheEdits(embeds: Bool) async throws {
        let url = try photo(embeds ? "a.heic" : "a.jpg", embeds: embeds)
        var document = EditDocument(seed: 1)
        document.settings.light.exposure = 1
        _ = try await store.save(document, for: .file(url))
        let green = try #require(ThumbnailReader.decoded({ try FixtureFiles.flat(at: file("Green.png"), type: .png, size: PixelSize(width: 512, height: 384), color: CGColor(red: 0, green: 1, blue: 0, alpha: 1), space: CGColorSpace.displayP3); return file("Green.png") }()))
        loader.edited = { _ in green }
        loader.draft = { _, _ in green }
        let shown = await load(try #require(try await items().first { $0.name == url.lastPathComponent }))
        #expect(shown.count >= 2 && shown.first?.isDraft == true && shown.last?.isDraft == false && shown.allSatisfy { color($0, 0.2, 0.5).y > 240 })
    }

    @Test func aPictureCanBeReplaced() async throws {
        try photo("a.jpg", embeds: false)
        try photo("b.jpg", embeds: false, blue: 0)
        let items = try await items(), other = try #require(ThumbnailReader.decoded(file("b.jpg")))
        _ = await load(items[0])
        await loader.replace(items[0]) { other }
        #expect(color(try #require(loader.picture(items[0])), 0.8, 0.5).z < 10)
    }

    @Test func whatCannotBeShownIsToldOf() async throws {
        try photo("whole.jpg", embeds: false)
        try Data("no photo".utf8).write(to: file("damaged.jpg"))
        let items = try await items()
        var failed: [String] = []
        for item in items { loader.load(item, failed: { failed.append(item.name ?? "") }) { _ in } }
        await loader.settle()
        #expect(failed == ["damaged.jpg"])
        // Nobody is waiting for it anymore.
        loader.load(items[0], failed: { failed.append("cancelled") }) { _ in }.cancel()
        await loader.settle()
        #expect(failed.count == 1)
    }

    /// Pasted onto while the picture of its last edits was being drawn.
    @Test func aPictureOfOlderEditsIsNotKept() async throws {
        try photo("a.jpg", embeds: false)
        try photo("b.jpg", embeds: false, blue: 0)
        var document = EditDocument(seed: 1)
        document.settings.light.exposure = 1
        _ = try await store.save(document, for: .file(file("a.jpg")))
        let item = try #require(try await items().first), other = try #require(ThumbnailReader.decoded(file("b.jpg")))
        await loader.replace(item) {
            document.settings.light.exposure = 1.25
            _ = try? await store.save(document, for: item.id)
            return other
        }
        #expect(loader.picture(item) == nil)
    }

    // MARK: Marks

    @Test func theMarkForHDRFollowsTheEdits() async throws {
        let answer = OSAllocatedUnfairLock<Bool?>(initialState: false)
        loader.isHDR = { _ in answer.withLock { $0 } }
        let id = PhotoID.photos("a"), edited = PhotoItem(id: id, marks: [.hdr, .edited, .live])
        // Until it's found out, as the file is.
        #expect(loader.marks(edited) == edited.marks)
        #expect(await loader.findMarks(edited) == [.edited, .live] && loader.marks(edited) == [.edited, .live])
        // Without edits they have no say.
        #expect(loader.marks(PhotoItem(id: id, marks: .hdr)) == .hdr)
        #expect(await loader.findMarks(PhotoItem(id: id, marks: .hdr)) == .hdr)
        answer.withLock { $0 = true }
        #expect(await loader.findMarks(PhotoItem(id: id, marks: .edited)) == [.edited, .hdr])
        // Edits that can't be read.
        answer.withLock { $0 = nil }
        #expect(await loader.findMarks(edited) == edited.marks)
    }

    /// Switched and at once taken back: what was asked first may be answered last.
    @Test func anOvertakenMarkIsNotKept() async throws {
        let (gate, opens) = AsyncStream<Void>.makeStream(), asked = OSAllocatedUnfairLock(initialState: 0)
        loader.isHDR = { _ in
            guard asked.withLock({ $0 += 1; return $0 }) == 1 else { return true }
            // Held back, also when it's canceled.
            await Task { for await _ in gate {} }.value
            return false
        }
        let loader = loader, item = PhotoItem(id: .photos("a"), marks: .edited), first = Task { await loader.findMarks(item) }
        while asked.withLock({ $0 }) == 0 { await Task.yield() }
        first.cancel()
        #expect(await loader.findMarks(item) == [.edited, .hdr])
        opens.finish()
        _ = await first.value
        #expect(loader.marks(item) == [.edited, .hdr])
    }
}
