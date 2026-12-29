import CoreGraphics
import Decode
import Edits
import Engine
import Export
import Foundation
import ImageIO
import Library
import Retouch
import TestSupport
import Testing
@testable import Editor

@Suite struct EditedThumbnailsTests {
    private let folder: URL
    private let thumbnails: EditedThumbnails
    private let decoder = PhotoDecoder(device: TestGPU.device)
    private let renderer: Renderer

    init() throws {
        folder = try FixtureFiles.folder()
        renderer = try Renderer(device: TestGPU.device)
        thumbnails = EditedThumbnails(renderer: renderer, decoder: decoder, retoucher: try Retoucher(device: TestGPU.device))
    }

    private func document(_ change: (inout EditSettings) -> Void) -> EditDocument {
        var document = EditDocument(seed: 5)
        change(&document.settings)
        return document
    }

    private func photo() throws -> URL {
        let url = folder.appending(path: "a.heic")
        try FixtureFiles.gainMapPhoto(at: url, type: .heic)
        return url
    }

    /// The mean of each channel, 0 to 255, over a part given as shares of the sides.
    private func mean(_ picture: ThumbnailPicture, _ part: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1)) -> SIMD3<Double> {
        let surface = picture.surface
        surface.lock(options: .readOnly, seed: nil)
        defer { surface.unlock(options: .readOnly, seed: nil) }
        let bytes = surface.baseAddress.assumingMemoryBound(to: UInt8.self), width = Double(surface.width), height = Double(surface.height)
        var sum = SIMD3<Double>(), count = 0.0
        for y in Int(part.minY * height)..<Int(part.maxY * height) {
            for x in Int(part.minX * width)..<Int(part.maxX * width) {
                let at = y * surface.bytesPerRow + x * 4
                sum += SIMD3(Double(bytes[at + 2]), Double(bytes[at + 1]), Double(bytes[at]))
                count += 1
            }
        }
        return sum / count
    }

    @Test func editsShowInTheThumbnail() async throws {
        let url = try photo(), left = CGRect(x: 0.1, y: 0.1, width: 0.3, height: 0.8)
        let plain = try #require(await thumbnails.picture(url, document { _ in })), dark = try #require(await thumbnails.picture(url, document { $0.light.exposure = -1 }))
        #expect(plain.size == PixelSize(width: 512, height: 256) && !plain.isDraft)
        #expect(mean(dark, left).y < mean(plain, left).y - 30)
        let cropped = try #require(await thumbnails.picture(url, document { $0.geometry.crop = CGRect(x: 0, y: 0, width: 0.25, height: 1) }))
        #expect(cropped.size.width < cropped.size.height)
        let red = folder.appending(path: "red.png")
        try FixtureFiles.flat(at: red, type: .png, size: PixelSize(width: 600, height: 400), color: CGColor(red: 0.8, green: 0.2, blue: 0.2, alpha: 1), space: CGColorSpace.sRGB)
        let gray = mean(try #require(await thumbnails.picture(red, document { $0.film.isOn = true; $0.film.film = "kodak-tri-x-400" })))
        #expect(abs(gray.x - gray.y) < 2 && abs(gray.y - gray.z) < 2)
    }

    /// White, as in Apple Photos. In the grid nothing else would tell a clear photo from a dark one.
    @Test func whereTheBackgroundWasItIsWhite() async throws {
        let half = FoundMask(kind: .subject, size: PixelSize(width: 8, height: 4), weights: (0..<32).map { $0 % 8 < 4 ? 255 : 0 })
        let url = folder.appending(path: "red.png"), left = CGRect(x: 0.1, y: 0.1, width: 0.3, height: 0.8), right = CGRect(x: 0.6, y: 0.1, width: 0.3, height: 0.8)
        try FixtureFiles.flat(at: url, type: .png, size: PixelSize(width: 600, height: 300), color: CGColor(red: 0.8, green: 0.2, blue: 0.2, alpha: 1), space: CGColorSpace.sRGB)
        let plain = try #require(await thumbnails.picture(url, document { _ in })), cut = try #require(await thumbnails.picture(url, document { $0.cutout = half }))
        #expect(mean(cut, right).min() > 254 && mean(plain, right).min() < 250)
        #expect(abs(mean(cut, left).y - mean(plain, left).y) < 0.5)
    }

    @Test func itMatchesTheExport() async throws {
        let url = try photo(), document = document { $0.light.contrast = 30; $0.film.isOn = true }, out = folder.appending(path: "out.png")
        let picture = try #require(await thumbnails.picture(url, document))
        try await PhotoExporter(renderer: renderer, device: TestGPU.device, retoucher: try! Retoucher(device: TestGPU.device)).export(try await decoder.decode(url), settings: document.settings,
            options: ExportOptions(format: .png, longSide: 512), to: out, seed: document.seed)
        let file = try #require(ThumbnailReader.decoded(out))
        #expect(file.size == picture.size)
        for part in [CGRect(x: 0, y: 0, width: 0.4, height: 1), CGRect(x: 0.6, y: 0, width: 0.4, height: 1)] {
            let difference = mean(file, part) - mean(picture, part)
            #expect(max(abs(difference.x), abs(difference.y), abs(difference.z)) <= 2, "\(difference)")
        }
    }

    /// Drawn on the small picture in the file, it's near enough to the real one.
    @Test func aDraftLooksLikeThePicture() async throws {
        let url = try photo(), document = document { $0.light.exposure = -1; $0.geometry.crop = CGRect(x: 0, y: 0, width: 0.5, height: 1); $0.retouch.strokes = [RetouchStroke(id: 1, points: [CGPoint(x: 5000, y: 5000)], diameter: 40, hardness: 100)] }
        let small = try #require(ThumbnailReader.decoded(url)), draft = try #require(await thumbnails.draft(small, document)), real = try #require(await thumbnails.picture(url, document))
        #expect(draft.isDraft && abs(Double(draft.size.width) / Double(draft.size.height) - Double(real.size.width) / Double(real.size.height)) < 0.02)
        let difference = mean(draft) - mean(real)
        #expect(max(abs(difference.x), abs(difference.y), abs(difference.z)) < 12, "The small one \(mean(small)), the draft \(mean(draft)), the real one \(mean(real))")
    }

    /// The upper left corner is a stop brighter, in the quick one too.
    @Test func aThumbnailHasTheMasks() async throws {
        let url = folder.appending(path: "flat.png"), corner = CGRect(x: 0.02, y: 0.02, width: 0.15, height: 0.15), other = CGRect(x: 0.7, y: 0.7, width: 0.25, height: 0.25)
        try FixtureFiles.flat(at: url, type: .png, size: PixelSize(width: 900, height: 600), color: CGColor(red: 0.4, green: 0.4, blue: 0.4, alpha: 1), space: CGColorSpace.sRGB)
        let document = document {
            var mask = Mask(id: 1, shape: .linear(MaskLine(full: CGPoint(x: 2500, y: 2500), none: CGPoint(x: 4000, y: 4000))))
            mask.changes.exposure = 1
            $0.masks.masks = [mask]
        }
        let small = try #require(ThumbnailReader.decoded(url)), draft = try #require(await thumbnails.draft(small, document)), real = try #require(await thumbnails.picture(url, document))
        for picture in [draft, real] {
            func light(_ part: CGRect) -> Double { pow((mean(picture, part).y / 255 + 0.055) / 1.055, 2.4) }
            #expect(abs(log2(light(corner) / light(other)) - 1) < 0.1, "\(picture.isDraft) \(light(corner)) \(light(other))")
        }
    }

    @Test func proRawOnFilmIsReadForFilm() {
        var settings = EditSettings()
        #expect(DecodeOptions.needed(for: settings, decoder: "9", format: .proRAW) == DecodeOptions(decoderVersion: "9"))
        settings.hdr = true
        #expect(DecodeOptions.needed(for: settings, decoder: nil, format: .proRAW).hdr && !DecodeOptions.needed(for: settings, decoder: nil, format: .raw).hdr)
        settings.film.isOn = true
        let onFilm = DecodeOptions.needed(for: settings, decoder: nil, format: .proRAW)
        #expect(!onFilm.localToneMap && !onFilm.hdr && DecodeOptions.needed(for: settings, decoder: nil, format: .raw).localToneMap)
    }

    @Test func aFileThatCannotBeReadGivesNone() async throws {
        let url = folder.appending(path: "bad.heic")
        try Data("no photo".utf8).write(to: url)
        #expect(await thumbnails.picture(url, document { $0.light.exposure = 1 }) == nil)
    }

    @Test func anotherPhotosEditsAreNotShown() async throws {
        let url = try photo(), store = EditStore(appData: folder.appending(path: "App")), left = CGRect(x: 0.1, y: 0.1, width: 0.3, height: 0.8)
        #expect(await thumbnails.picture(of: url, from: store) == nil)
        var edited = document { $0.light.exposure = -1 }
        edited.photo = await decoder.stamp(url)
        try await store.save(edited, for: .file(url))
        let dark = try #require(await thumbnails.picture(of: url, from: store)), plain = try #require(await thumbnails.picture(url, document { _ in }))
        #expect(mean(dark, left).y < mean(plain, left).y - 30)
        edited.photo = PhotoStamp(width: 1, height: 1, date: nil)
        try await store.save(edited, for: .file(url))
        #expect(await thumbnails.picture(of: url, from: store) == nil)
    }

    @Test func damagedEditsGiveTheUneditedOne() async throws {
        let url = try photo(), store = EditStore(appData: folder.appending(path: "App"))
        try Data("{".utf8).write(to: url.appendingPathExtension("retusor"))
        #expect(await thumbnails.picture(of: url, from: store) == nil)
        #expect(FileManager.default.fileExists(atPath: url.path + ".retusor"))
    }

    /// Made from memory: by then the file may be on a disk that's gone.
    @Test func theOpenPhotosPictureNeedsNoFile() async throws {
        let url = try photo(), open = try await decoder.decode(url), read = try #require(await thumbnails.picture(url, document { $0.light.exposure = -1 }))
        try FileManager.default.removeItem(at: url)
        let picture = try #require(await thumbnails.picture(open, document { $0.light.exposure = -1 }))
        #expect(picture.size == read.size && abs(mean(picture).y - mean(read).y) < 1)
        #expect(await thumbnails.picture(url, document { $0.light.exposure = -1 }) == nil)
    }

    @Test func theEditsTellWhetherAPhotoIsInHDR() async throws {
        let store = EditStore(appData: folder.appending(path: "App"))
        let bright = PhotoItem(id: .file(try photo()), marks: [.hdr, .edited]), plain = PhotoItem(id: .photos("a"), marks: .edited)
        #expect(await thumbnails.isHDR(bright, from: store) == nil)
        let cases: [(PhotoItem, EditDocument, Bool)] = [
            (bright, document { $0.light.exposure = 1 }, true), (bright, document { $0.hdr = false }, false), (bright, document { $0.hdr = true; $0.film.isOn = true }, false),
            (plain, document { $0.light.exposure = 1 }, false), (plain, document { $0.hdr = true }, true)
        ]
        for (item, document, isHDR) in cases {
            try await store.save(document, for: item.id)
            #expect(await thumbnails.isHDR(item, from: store) == isHDR)
        }
    }
}
