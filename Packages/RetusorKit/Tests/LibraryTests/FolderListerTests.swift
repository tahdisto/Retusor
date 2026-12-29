import CoreGraphics
import CoreImage
import Edits
import Foundation
import ImageIO
import TestSupport
import Testing
import UniformTypeIdentifiers
@testable import Library

@Suite struct FolderListerTests {
    private let files = FileManager.default
    private let folder: URL
    private let cache: URL
    private let lister: FolderLister

    init() throws {
        folder = try FixtureFiles.folder()
        cache = try FixtureFiles.folder()
        lister = FolderLister(cache: cache)
    }

    private func file(_ name: String) -> URL { folder.appending(path: name, directoryHint: .notDirectory) }

    private func put(_ names: String...) throws { for name in names { try Data(name.utf8).write(to: file(name)) } }

    /// A small picture that says when it was taken.
    private func photo(_ name: String, taken: String? = nil, offset: String? = nil, changed: Date? = nil) throws {
        let canvas = CGContext(data: nil, width: 40, height: 30, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        var exif: [CFString: Any] = [:]
        exif[kCGImagePropertyExifDateTimeOriginal] = taken
        exif[kCGImagePropertyExifOffsetTimeOriginal] = offset
        try FixtureFiles.write(canvas.makeImage()!, to: file(name), type: UTType(filenameExtension: (name as NSString).pathExtension)!, properties: [kCGImagePropertyExifDictionary: exif])
        if let changed { try files.setAttributes([.modificationDate: changed], ofItemAtPath: file(name).path) }
    }

    private func names(_ listing: FolderListing) -> [String] { listing.photos.compactMap(\.name) }

    @Test func onlyPhotosAreListed() async throws {
        try put("a.heic", "b.JPG", "c.png", "d.tiff", "e.webp", "f.DNG", "g.cr3", "h.jpeg")
        try put("a.heic.retusor", "b.JPG.retusor.bak", "i.mov", "j.aae", "k.jpg.part", ".hidden.jpg", "l.txt", "m")
        try files.createDirectory(at: file("Library.photoslibrary"), withIntermediateDirectories: true)
        try files.createDirectory(at: file("Trip 10"), withIntermediateDirectories: true)
        try files.createDirectory(at: file("Trip 2"), withIntermediateDirectories: true)
        try files.createSymbolicLink(at: file("link.jpg"), withDestinationURL: file("b.JPG"))
        try files.createSymbolicLink(at: file("Link"), withDestinationURL: file("Trip 2"))
        let listing = try await lister.list(folder, sort: .name)
        #expect(names(listing) == ["a.heic", "b.JPG", "c.png", "d.tiff", "e.webp", "f.DNG", "g.cr3", "h.jpeg"])
        #expect(listing.folders.map(\.lastPathComponent) == ["Trip 2", "Trip 10"])
        #expect(listing.photos[0].id == .file(file("a.heic")))
    }

    @Test func aRawAndItsJPEGAreOneItem() async throws {
        try put("IMG_1.DNG", "img_1.jpg", "IMG_1.HEIC", "IMG_1.png", "IMG_2.HEIC", "IMG_2.JPG")
        let photos = try await lister.list(folder, sort: .name).photos
        #expect(photos.count == 4)
        let pair = try #require(photos.first { $0.id == .file(file("IMG_1.DNG")) })
        #expect(Set(pair.others) == [file("img_1.jpg"), file("IMG_1.HEIC")] && pair.marks == [.raw, .paired])
        let list = ItemList(photos)
        #expect(list.index(of: .file(file("img_1.jpg"))) == list.index(of: pair.id) && list.index(of: .file(file("none.jpg"))) == nil)
    }

    @Test func twoRawsOfOneNameStayApart() async throws {
        try put("IMG_1.DNG", "IMG_1.CR3", "IMG_1.JPG")
        let photos = try await lister.list(folder, sort: .name).photos
        #expect(photos.count == 3 && photos.allSatisfy { $0.others.isEmpty && !$0.marks.contains(.paired) })
    }

    @Test func namesSortAsInFinder() async throws {
        try put("IMG_10.jpg", "IMG_2.jpg", "caf\u{e9} 2.jpg", "cafe\u{301} 1.jpg", "img_3.jpg")
        #expect(names(try await lister.list(folder, sort: .name)).map(\.precomposedStringWithCanonicalMapping) == ["caf\u{e9} 1.jpg", "caf\u{e9} 2.jpg", "IMG_2.jpg", "img_3.jpg", "IMG_10.jpg"])
    }

    @Test func datesSortNewestFirst() async throws {
        let noon = Date(timeIntervalSince1970: 1_780_000_000)          // 2026-05-28 20:26:40 UTC
        try photo("old.jpg", taken: "2020:01:01 10:00:00", changed: noon)
        try photo("tokyo.jpg", taken: "2026:05:02 01:00:00", offset: "+09:00", changed: noon)      // 16:00 UTC on the 1st
        try photo("london.jpg", taken: "2026:05:01 18:00:00", offset: "+01:00", changed: noon)    // 17:00 UTC
        try photo("b.jpg", changed: noon)
        try photo("a.jpg", changed: noon)
        let listing = try await lister.list(folder, sort: .taken)
        let dated = await lister.headers(of: listing, in: folder)
        #expect(names(dated) == ["a.jpg", "b.jpg", "london.jpg", "tokyo.jpg", "old.jpg"])
        #expect(dated.photos[2].taken == ISO8601DateFormatter().date(from: "2026-05-01T17:00:00Z") && dated.photos[2].size == PixelSize(width: 40, height: 30))
    }

    @Test func theListIsThereBeforeTheDates() async throws {
        let now = Date.now
        try photo("a.jpg", taken: "2020:01:01 10:00:00", offset: "+00:00", changed: now)
        try photo("b.jpg", taken: "2021:01:01 10:00:00", offset: "+00:00", changed: now.addingTimeInterval(-60))
        let first = try await lister.list(folder, sort: .taken)
        #expect(names(first) == ["a.jpg", "b.jpg"] && first.photos[0].size == nil)
        #expect(names(await lister.headers(of: first, in: folder)) == ["b.jpg", "a.jpg"])
    }

    @Test func knownHeadersAreNotReadAgain() async throws {
        for number in 0..<5 { try photo("\(number).jpg", taken: "2026:01:0\(number + 1) 10:00:00") }
        _ = await lister.headers(of: try await lister.list(folder, sort: .taken), in: folder)
        #expect(await lister.headersRead == 5)
        try files.moveItem(at: file("0.jpg"), to: file("renamed.jpg"))
        try files.removeItem(at: file("1.jpg"))
        try photo("1.jpg", taken: "2027:01:01 10:00:00")
        // Also after a restart, and then the first list is in order at once.
        let again = FolderLister(cache: cache)
        let dated = await again.headers(of: try await again.list(folder, sort: .taken), in: folder)
        #expect(await again.headersRead == 1)
        #expect(names(dated) == ["1.jpg", "4.jpg", "3.jpg", "2.jpg", "renamed.jpg"])
        #expect(names(try await FolderLister(cache: cache).list(folder, sort: .taken)) == names(dated))
    }

    /// Earlier versions didn't know every kind of HDR.
    @Test func headersOfEarlierVersionsAreReadAgain() async throws {
        try FixtureFiles.gainMapPhoto(at: file("bright.heic"), type: .heic)
        _ = await lister.headers(of: try await lister.list(folder, sort: .name), in: folder)
        let kept = try #require(try files.contentsOfDirectory(at: cache, includingPropertiesForKeys: nil).first)
        // They said nothing of their format.
        try String(contentsOf: kept, encoding: .utf8).replacing(/"\w+":true/, with: "\"isHDR\":false").replacing("\"format\"", with: "\"none\"").write(to: kept, atomically: true, encoding: .utf8)
        let again = FolderLister(cache: cache), size = PixelSize(width: 1024, height: 512)
        var listing = try await again.list(folder, sort: .name)
        #expect(listing.photos[0].size == size && listing.photos[0].marks.isEmpty)
        // What's in iCloud only can't be read, and stays as it's known.
        listing.photos[0].marks = .inCloud
        listing = await again.headers(of: listing, in: folder)
        #expect(await again.headersRead == 0)
        #expect(listing.photos[0].size == size)
        listing = await again.headers(of: try await again.list(folder, sort: .name), in: folder)
        #expect(await again.headersRead == 1)
        #expect(listing.photos[0].size == size && listing.photos[0].marks == .hdr)
        _ = await again.headers(of: listing, in: folder)
        #expect(await again.headersRead == 1)
    }

    @Test func aHalfCopiedPhotoIsTriedAgain() async throws {
        try photo("whole.jpg", taken: "2026:01:01 10:00:00", offset: "+00:00")
        let data = try Data(contentsOf: file("whole.jpg"))
        try data.prefix(20).write(to: file("copy.jpg"))
        let half = await lister.headers(of: try await lister.list(folder, sort: .name), in: folder)
        #expect(names(half) == ["copy.jpg", "whole.jpg"] && half.photos[0].size == nil)
        try data.write(to: file("copy.jpg"))
        let whole = await lister.headers(of: try await lister.list(folder, sort: .name), in: folder)
        #expect(whole.photos[0].size == PixelSize(width: 40, height: 30) && whole.photos[0].taken == whole.photos[1].taken)
        #expect(whole.photos[0].version != half.photos[0].version)
    }

    /// Looked at again after every autosave beside it, for nothing.
    @Test func aDamagedPhotoDoesNotHaveEverythingWrittenAgain() async throws {
        try photo("whole.jpg", taken: "2026:01:01 10:00:00", offset: "+00:00")
        try Data("no photo".utf8).write(to: file("damaged.jpg"))
        let kept = folder.appending(path: "Headers")
        func written() throws -> [Int] { try files.contentsOfDirectory(atPath: kept.path(percentEncoded: false)).map { try files.attributesOfItem(atPath: kept.appending(path: $0).path(percentEncoded: false))[.systemFileNumber] as? Int ?? 0 } }
        let lister = FolderLister(cache: kept)
        _ = await lister.headers(of: try await lister.list(folder, sort: .name), in: folder)
        let before = try written()
        _ = await lister.headers(of: try await lister.list(folder, sort: .name), in: folder)
        #expect(try before.count == 1 && written() == before)
    }

    @Test func editedPhotosAreMarked() async throws {
        try put("IMG_1.HEIC", "IMG_1.HEIC.retusor", "IMG_2.HEIC")
        #expect(try await lister.list(folder, sort: .name).photos.map { $0.marks.contains(.edited) } == [true, false])
    }

    @Test func updatesSayWhatChanged() async throws {
        try put("a.jpg", "b.jpg", "c.jpg", "d.jpg")
        let old = try await lister.list(folder, sort: .name).photos
        try files.removeItem(at: file("b.jpg"))
        try put("bb.jpg", "d.jpg.retusor")
        let new = try await lister.list(folder, sort: .name).photos
        let update = FolderLister.update(from: old, to: new)
        #expect(update.list.count == 4 && update.steps == ListUpdate.Steps(removed: [1], inserted: [1], changed: [3]))
        #expect(FolderLister.update(from: new, to: new.reversed()).steps == nil)
        #expect(FolderLister.update(from: new, to: new).steps == ListUpdate.Steps())
    }

    @Test func aFolderThatIsNotThereThrows() async {
        await #expect(throws: (any Error).self) { try await lister.list(file("Nowhere"), sort: .name) }
    }
}

@Suite struct PhotoHeaderTests {
    @Test func hdrIsFoundInTheHeader() throws {
        let folder = try FixtureFiles.folder(), bright = folder.appending(path: "hdr.heic"), plain = folder.appending(path: "plain.heic")
        try FixtureFiles.gainMapPhoto(at: bright, type: .heic, orientation: .right)
        try FixtureFiles.flat(at: plain, type: .heic, size: PixelSize(width: 64, height: 32), color: CGColor(gray: 0.5, alpha: 1), space: CGColorSpace.displayP3)
        let header = try #require(PhotoHeader.read(bright))
        // Upright.
        #expect(header.isHDR && header.size == PixelSize(width: 512, height: 1024))
        #expect(PhotoHeader.read(plain)?.isHDR == false)
        // HDR by itself, without a map.
        for space in [CGColorSpace.itur_2100_PQ, CGColorSpace.itur_2100_HLG, CGColorSpace.displayP3_PQ, CGColorSpace.displayP3_HLG] {
            let url = plain.deletingLastPathComponent().appending(path: "itself.heic")
            try CIContext().writeHEIF10Representation(of: CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 64, height: 64)), to: url, colorSpace: CGColorSpace(name: space)!)
            #expect(PhotoHeader.read(url)?.isHDR == true, "\(space)")
        }
        #expect(PhotoHeader.read(folder.appending(path: "none.heic")) == nil)
    }

    @Test func datesAreReadAsWritten() {
        #expect(PhotoHeader.date("2026:05:01 10:00:00", offset: "-03:30") == ISO8601DateFormatter().date(from: "2026-05-01T13:30:00Z"))
        #expect(PhotoHeader.date("0000:00:00 00:00:00", offset: nil) == nil && PhotoHeader.date("    :  :     :  :  ", offset: nil) == nil)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
        for text in ["2026:01:15 08:30:00", "2026:07:15 08:30:00"] { #expect(PhotoHeader.date(text, offset: nil) == formatter.date(from: text)) }
    }
}
