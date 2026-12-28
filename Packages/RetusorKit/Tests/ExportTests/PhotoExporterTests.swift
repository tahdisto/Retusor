import CoreGraphics
import Edits
import Engine
import Foundation
import ImageIO
import Retouch
import TestSupport
import Testing
import UniformTypeIdentifiers
import simd
@testable import Decode
@testable import Export

@Suite struct PhotoExporterTests {
    private static let renderer = try! Renderer(device: TestGPU.device)
    private let decoder = PhotoDecoder(device: TestGPU.device)
    private let exporter = PhotoExporter(renderer: Self.renderer, device: TestGPU.device, retoucher: try! Retoucher(device: TestGPU.device))
    private let folder: URL

    init() throws { folder = try FixtureFiles.folder() }

    /// The values in a file as they are, 0…1, with nothing converted.
    private func stored(_ url: URL) throws -> (image: CGImage, pixels: [SIMD4<Float>]) {
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil)), image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        var pixels = [UInt16](repeating: 0, count: image.width * image.height * 4)
        pixels.withUnsafeMutableBytes {
            let context = CGContext(data: $0.baseAddress, width: image.width, height: image.height, bitsPerComponent: 16, bytesPerRow: image.width * 8, space: image.colorSpace!,
                                    bitmapInfo: CGBitmapInfo.byteOrder16Little.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        return (image, (0..<image.width * image.height).map { SIMD4(Float(pixels[$0 * 4]), Float(pixels[$0 * 4 + 1]), Float(pixels[$0 * 4 + 2]), Float(pixels[$0 * 4 + 3])) / 65535 })
    }

    private func properties(_ url: URL) throws -> [CFString: Any] {
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        return try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
    }

    /// A picture with every kind of color in it.
    private func picture(_ size: PixelSize, space: CFString = CGColorSpace.sRGB) -> CGImage {
        var bytes = [UInt8](repeating: 255, count: size.width * size.height * 4)
        for y in 0..<size.height {
            for x in 0..<size.width {
                let index = (y * size.width + x) * 4
                bytes[index] = UInt8(x * 255 / max(1, size.width - 1))
                bytes[index + 1] = UInt8(y * 255 / max(1, size.height - 1))
                bytes[index + 2] = UInt8((x / 16 + y / 16) % 2 * 200 + 20)
            }
        }
        return bytes.withUnsafeMutableBytes {
            CGContext(data: $0.baseAddress, width: size.width, height: size.height, bitsPerComponent: 8, bytesPerRow: size.width * 4,
                      space: CGColorSpace(name: space)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!.makeImage()!
        }
    }

    private func photo(_ size: PixelSize, _ properties: [CFString: Any] = [:], type: UTType = .png) async throws -> DecodedPhoto {
        let url = folder.appending(path: "photo-\(UUID().uuidString).\(type.preferredFilenameExtension!)")
        try FixtureFiles.write(picture(size), to: url, type: type, properties: properties)
        return try await decoder.decode(url)
    }

    @Test(arguments: [UTType.png, .tiff]) func untouchedPhotoComesOutTheSame(type: UTType) async throws {
        let original = folder.appending(path: "original.\(type.preferredFilenameExtension!)"), result = folder.appending(path: "result.png")
        try FixtureFiles.write(picture(PixelSize(width: 300, height: 200)), to: original, type: type)
        try await exporter.export(decoder.decode(original), settings: EditSettings(), options: ExportOptions(format: .png, profile: .sRGB), to: result)
        let before = try stored(original), after = try stored(result)
        #expect(after.image.colorSpace?.name == CGColorSpace.sRGB && after.pixels.count == before.pixels.count)
        let differences = zip(before.pixels, after.pixels).map { abs($0 - $1).max() * 255 }
        // Half floats can't place the darkest channel of the purest cyans any closer than two steps of 255.
        #expect(differences.allSatisfy { $0 <= 2.01 } && differences.count { $0 > 1.01 } * 10_000 <= differences.count)
    }

    @Test(arguments: [false, true]) func exportEqualsPreviewAtFullSize(isOnFilm: Bool) async throws {
        var settings = EditSettings()
        if isOnFilm {
            settings.film.isOn = true
            settings.halation.isOn = true
            settings.halation.antiHalation = 0
            settings.grain.isOn = true
        }
        settings.light.exposure = 0.4
        settings.light.highlights = -40
        settings.light.shadows = 30
        settings.color.vibrance = 20
        settings.curve.lights = 25
        settings.mixer.hue[2] = 20
        settings.grading.shadows.saturation = 30
        settings.grading.shadows.hue = 220
        settings.effects.clarity = 30
        settings.effects.vignetteAmount = -30
        settings.detail.sharpenAmount = 60
        settings.detail.noiseLuminance = 20
        settings.optics.distortion = 5
        settings.geometry.angle = 2
        let photo = try await photo(PixelSize(width: 3000, height: 2200)), url = folder.appending(path: "tiles.tiff")
        try await exporter.export(photo, settings: settings, options: ExportOptions(format: .tiff, profile: .displayP3), to: url)
        let preview = try await Self.renderer.whole(photo.source, settings), file = try stored(url)
        #expect(file.image.width == preview.size.width && file.image.height == preview.size.height)
        #expect(preview.size.width > 2048)
        let toP3 = simd_float3x3(rows: [SIMD3(1.343578, -0.282180, -0.061399), SIMD3(-0.065297, 1.075788, -0.010490), SIMD3(0.002822, -0.019598, 1.016777)])
        func encoded(_ x: Float) -> Float { let x = min(max(x, 0), 1); return x <= 0.0031308 ? x * 12.92 : 1.055 * pow(x, 1 / 2.4) - 0.055 }
        var worst: Float = 0, off = 0
        for (index, pixel) in preview.values.enumerated() {
            let p3 = toP3 * SIMD3(pixel.x, pixel.y, pixel.z), there = file.pixels[index]
            let difference = max(abs(encoded(p3.x) - there.x), abs(encoded(p3.y) - there.y), abs(encoded(p3.z) - there.z))
            worst = max(worst, difference)
            if difference > 1.5 / 255 { off += 1 }
        }
        // A turned photo is rounded differently in each tile. For one pixel in a million that's enough to develop another crystal.
        #expect(isOnFilm ? off * 100_000 <= preview.values.count : worst <= 1.5 / 255, "\(worst * 255), \(off) pixels")
    }

    @Test func sizeAndFormats() async throws {
        let photo = try await photo(PixelSize(width: 4032, height: 3024))
        for (format, bits) in [(ExportOptions.Format.jpeg, 8), (.heic, 10), (.tiff, 16), (.png, 8)] {
            let url = folder.appending(path: "small.\(format.fileExtension)")
            try await exporter.export(photo, settings: EditSettings(), options: ExportOptions(format: format, longSide: 1000), to: url)
            let info = try properties(url)
            #expect(info[kCGImagePropertyPixelWidth] as? Int == 1000 && info[kCGImagePropertyPixelHeight] as? Int == 750)
            #expect(info[kCGImagePropertyDepth] as? Int == bits, "\(format)")
            #expect(info[kCGImagePropertyProfileName] as? String == "Display P3")
            let again = try await decoder.decode(url)
            #expect(again.source.size == PixelSize(width: 1000, height: 750))
            // Same colors in the same corners.
            #expect(abs(again.source.pixel(995, 5).x - photo.source.pixel(4012, 20).x) < 0.06 && again.source.pixel(5, 5).x < 0.05)
        }
        // Never made larger.
        let url = folder.appending(path: "large.jpg")
        try await exporter.export(self.photo(PixelSize(width: 90, height: 60)), settings: EditSettings(), options: ExportOptions(longSide: 1000), to: url)
        #expect(try properties(url)[kCGImagePropertyPixelWidth] as? Int == 90)
    }

    @Test func edgesStayCleanWhenMadeSmaller() async throws {
        let white = folder.appending(path: "white.png"), url = folder.appending(path: "whitesmall.png")
        try FixtureFiles.flat(at: white, type: .png, size: PixelSize(width: 1500, height: 900), color: CGColor(gray: 1, alpha: 1), space: CGColorSpace.sRGB)
        try await exporter.export(decoder.decode(white), settings: EditSettings(), options: ExportOptions(format: .png, longSide: 333, profile: .sRGB), to: url)
        #expect(try stored(url).pixels.allSatisfy { $0.min() > 0.998 })
    }

    @Test(arguments: ExportOptions.Format.allCases) func metadataRules(format: ExportOptions.Format) async throws {
        let photo = try await photo(PixelSize(width: 60, height: 40), [
            kCGImagePropertyOrientation: 6,
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: "iPhone 17", kCGImagePropertyTIFFMake: "Apple", kCGImagePropertyTIFFOrientation: 6],
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifLensModel: "back camera", kCGImagePropertyExifDateTimeOriginal: "2026:07:14 18:30:05", kCGImagePropertyExifISOSpeedRatings: [100],
                                            kCGImagePropertyExifSubjectArea: [30, 20, 10, 10], kCGImagePropertyExifFocalPlaneXResolution: 4000, kCGImagePropertyExifFocalPlaneYResolution: 4000, kCGImagePropertyExifFocalPlaneResolutionUnit: 3],
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 64.15, kCGImagePropertyGPSLatitudeRef: "N", kCGImagePropertyGPSLongitude: 21.94, kCGImagePropertyGPSLongitudeRef: "W"],
            kCGImagePropertyIPTCDictionary: [kCGImagePropertyIPTCCity: "Reykjavik", kCGImagePropertyIPTCKeywords: ["summer"]],
        ], type: .jpeg)
        func export(_ options: ExportOptions) async throws -> [CFString: Any] {
            let url = folder.appending(path: "\(UUID().uuidString).\(options.format.fileExtension)")
            try await exporter.export(photo, settings: EditSettings(), options: options, to: url)
            return try properties(url)
        }
        func group(_ all: [CFString: Any], _ key: CFString) -> [CFString: Any] { all[key] as? [CFString: Any] ?? [:] }

        let all = try await export(ExportOptions(format: format))
        #expect(all[kCGImagePropertyOrientation] as? Int ?? 1 == 1 && all[kCGImagePropertyPixelWidth] as? Int == 40 && all[kCGImagePropertyPixelHeight] as? Int == 60)
        #expect(group(all, kCGImagePropertyTIFFDictionary)[kCGImagePropertyTIFFModel] as? String == "iPhone 17")
        #expect(group(all, kCGImagePropertyExifDictionary)[kCGImagePropertyExifLensModel] as? String == "back camera")
        #expect(group(all, kCGImagePropertyExifDictionary)[kCGImagePropertyExifDateTimeOriginal] as? String == "2026:07:14 18:30:05")
        #expect(abs((group(all, kCGImagePropertyGPSDictionary)[kCGImagePropertyGPSLatitude] as? Double ?? 0) - 64.15) < 0.001)
        // Places and measures in the pixels of the original, which it no longer has.
        for key in [kCGImagePropertyExifSubjectArea, kCGImagePropertyExifSubjectLocation, kCGImagePropertyExifFocalPlaneXResolution, kCGImagePropertyExifFocalPlaneYResolution] {
            #expect(group(all, kCGImagePropertyExifDictionary)[key] == nil, "\(key)")
        }

        let noPlace = try await export(ExportOptions(format: format, keepsLocation: false))
        #expect(group(noPlace, kCGImagePropertyGPSDictionary).isEmpty && group(noPlace, kCGImagePropertyIPTCDictionary)[kCGImagePropertyIPTCCity] == nil)
        #expect(group(noPlace, kCGImagePropertyTIFFDictionary)[kCGImagePropertyTIFFModel] as? String == "iPhone 17")

        let nothing = try await export(ExportOptions(format: format, keepsMetadata: false))
        #expect(group(nothing, kCGImagePropertyGPSDictionary).isEmpty && group(nothing, kCGImagePropertyIPTCDictionary).isEmpty)
        #expect(group(nothing, kCGImagePropertyTIFFDictionary)[kCGImagePropertyTIFFModel] == nil)
        #expect(group(nothing, kCGImagePropertyExifDictionary)[kCGImagePropertyExifDateTimeOriginal] == nil)
    }

    /// As other apps keep words and stars: in XMP alone.
    @Test(arguments: ExportOptions.Format.allCases, [false, true]) func wordsAndStarsFromXMPAreKept(format: ExportOptions.Format, isHDR: Bool) async throws {
        let xmp = """
        <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"><rdf:Description rdf:about="" xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:xmp="http://ns.adobe.com/xap/1.0/" xmlns:photoshop="http://ns.adobe.com/photoshop/1.0/" xmp:Rating="4" photoshop:City="Reykjavik">
        <dc:title><rdf:Alt><rdf:li xml:lang="x-default">A title</rdf:li></rdf:Alt></dc:title><dc:description><rdf:Alt><rdf:li xml:lang="x-default">Some words</rdf:li></rdf:Alt></dc:description><dc:subject><rdf:Bag><rdf:li>lake</rdf:li><rdf:li>winter</rdf:li></rdf:Bag></dc:subject><dc:creator><rdf:Seq><rdf:li>Me</rdf:li></rdf:Seq></dc:creator></rdf:Description></rdf:RDF></x:xmpmeta>
        """
        let from = folder.appending(path: "words.jpg"), to = folder.appending(path: "\(UUID().uuidString).\(format.fileExtension)")
        let file = try #require(CGImageDestinationCreateWithURL(from as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImageAndMetadata(file, picture(PixelSize(width: 60, height: 40)), CGImageMetadataCreateFromXMPData(Data(xmp.utf8) as CFData), nil)
        #expect(CGImageDestinationFinalize(file))
        var settings = EditSettings()
        settings.hdr = isHDR
        try await exporter.export(try await decoder.decode(from), settings: settings, options: ExportOptions(format: format, keepsLocation: false), to: to)
        let words = try properties(to)[kCGImagePropertyIPTCDictionary] as? [CFString: Any] ?? [:]
        #expect(words[kCGImagePropertyIPTCObjectName] as? String == "A title" && words[kCGImagePropertyIPTCCaptionAbstract] as? String == "Some words")
        #expect(words[kCGImagePropertyIPTCKeywords] as? [String] == ["lake", "winter"] && words[kCGImagePropertyIPTCByline] as? [String] == ["Me"])
        #expect((words[kCGImagePropertyIPTCStarRating] as? NSNumber)?.intValue == 4 && words[kCGImagePropertyIPTCCity] == nil)
    }

    @Test func transparency() async throws {
        let clear = folder.appending(path: "clear.png")
        try FixtureFiles.png16(at: clear, alpha: true)
        let photo = try await decoder.decode(clear), index = 12 * 1024 + 700
        for format in ExportOptions.Format.allCases {
            let url = folder.appending(path: "clear-out.\(format.fileExtension)")
            try await exporter.export(photo, settings: EditSettings(), options: ExportOptions(format: format, quality: 1, profile: .sRGB), to: url)
            let pixel = try stored(url).pixels[index], solid = Float(700) / 1023
            if format == .png || format == .tiff {
                #expect(abs(pixel.w - 0.5) < 0.004 && abs(pixel.x / pixel.w - solid) < 0.008, "\(format) \(pixel)")
            } else {
                // Half of it and half white, as light mixes.
                func light(_ x: Float) -> Float { pow((x + 0.055) / 1.055, 2.4) }
                #expect(pixel.w == 1 && abs(light(pixel.x) - (light(solid) + 1) / 2) < 0.02, "\(format) \(pixel)")
            }
        }
    }

    @Test func neverOverwritesSilently() async throws {
        let photo = try await photo(PixelSize(width: 60, height: 40)), url = folder.appending(path: "there.jpg"), old = Data("something of mine".utf8)
        try old.write(to: url)
        await #expect(throws: ExportError.exists) { try await exporter.export(photo, settings: EditSettings(), options: ExportOptions(), to: url) }
        #expect(try Data(contentsOf: url) == old)
        try await exporter.export(photo, settings: EditSettings(), options: ExportOptions(), to: url, replacing: true)
        #expect(try properties(url)[kCGImagePropertyPixelWidth] as? Int == 60)
    }

    @Test func missingOriginalStillExportsOpenPhoto() async throws {
        let original = folder.appending(path: "gone.png"), url = folder.appending(path: "saved.jpg")
        try FixtureFiles.write(picture(PixelSize(width: 60, height: 40)), to: original, type: .png)
        let photo = try await decoder.decode(original)
        try FileManager.default.removeItem(at: original)
        try await exporter.export(photo, settings: EditSettings(), options: ExportOptions(), to: url)
        #expect(FileManager.default.fileExists(atPath: url.path(percentEncoded: false)))

        let locked = folder.appending(path: "locked", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o555])
        do {
            try await exporter.export(photo, settings: EditSettings(), options: ExportOptions(), to: locked.appending(path: "a.jpg"))
            Issue.record("wrote to a locked folder")
        } catch let error as ExportError {
            if case .cannotWrite(let reason) = error, !reason.isEmpty {} else { Issue.record("\(error)") }
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: locked.path(percentEncoded: false)).isEmpty)
    }

    @Test func progressReachesTheEnd() async throws {
        let photo = try await photo(PixelSize(width: 3000, height: 2200)), url = folder.appending(path: "progress.jpg")
        let seen = Seen()
        try await exporter.export(photo, settings: EditSettings(), options: ExportOptions(), to: url) { seen.add($0) }
        #expect(seen.values == seen.values.sorted() && seen.values.last == 1 && seen.values.count >= 4)

    }

    /// Between two tiles, and after the last one.
    @Test(arguments: [0.3, 0.8]) func cancellingLeavesNothing(at share: Double) async throws {
        let photo = try await photo(PixelSize(width: 3000, height: 2200)), place = folder.appending(path: "Cancelled", directoryHint: .isDirectory), exporter = exporter, seen = Seen()
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        let task = Task {
            try await exporter.export(photo, settings: EditSettings(), options: ExportOptions(), to: place.appending(path: "a.jpg")) { progress in
                seen.add(progress)
                if progress >= share { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(try FileManager.default.contentsOfDirectory(atPath: place.path(percentEncoded: false)).isEmpty)
        #expect(seen.values.count { $0 >= share } == 1, "\(seen.values)")
    }

    private final class Seen: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [Double] = []
        var values: [Double] { lock.withLock { list } }
        func add(_ value: Double) { lock.withLock { list.append(value) } }
    }

    // MARK: HDR

    private func hdrPhoto() async throws -> DecodedPhoto {
        let url = folder.appending(path: "hdr.heic")
        try FixtureFiles.gainMapPhoto(at: url, type: .heic)
        return try await decoder.decode(url)
    }

    private func gainMap(_ url: URL) throws -> Bool {
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        return [kCGImageAuxiliaryDataTypeHDRGainMap, kCGImageAuxiliaryDataTypeISOGainMap].contains { CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, 0, $0) != nil }
    }

    @Test(arguments: [ExportOptions.Format.heic, .jpeg]) func hdrIsWrittenBesideTheOrdinaryPicture(format: ExportOptions.Format) async throws {
        let photo = try await hdrPhoto(), url = folder.appending(path: "out.\(format.fileExtension)"), plain = folder.appending(path: "plain.\(format.fileExtension)")
        try await exporter.export(photo, settings: EditSettings(), options: ExportOptions(format: format, quality: 1), to: url)
        var settings = EditSettings()
        settings.hdr = false
        try await exporter.export(photo, settings: settings, options: ExportOptions(format: format, quality: 1), to: plain)
        #expect(try gainMap(url) && !gainMap(plain))

        // Where HDR can't be shown, both look the same.
        let ordinary = try stored(url).pixels, same = try stored(plain).pixels
        #expect(zip(ordinary, same).allSatisfy { abs($0.x - $1.x) < 0.02 && abs($0.y - $1.y) < 0.02 })
        // Read back, the light is what it was.
        let again = try await decoder.decode(url).source
        #expect(again.opensInHDR && abs(again.headroom - 4) < 0.4, "\(again.headroom)")
        var request = RenderRequest(settings: EditSettings(), region: CGRect(origin: .zero, size: again.size.cgSize), scale: 1)
        request.peak = 8
        let picture = try await Self.renderer.render(request, source: again).read()
        #expect(abs(picture[256, 256].y - 0.5) < 0.03 && abs(picture[768, 256].y - 4) < 0.4, "\(picture[768, 256].y)")
    }

    @Test func otherFormatsGetTheOrdinaryPicture() async throws {
        let photo = try await hdrPhoto()
        for format in [ExportOptions.Format.tiff, .png] {
            let url = folder.appending(path: "out.\(format.fileExtension)")
            try await exporter.export(photo, settings: EditSettings(), options: ExportOptions(format: format), to: url)
            #expect(try !gainMap(url))
            #expect(!format.keepsHDR)
        }
    }

    @Test func hdrFilesKeepMetadataAndLoseLocationWhenAsked() async throws {
        let original = try await hdrPhoto()
        let properties: [CFString: Any] = [
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: "iPhone 17"], kCGImagePropertyExifDictionary: [kCGImagePropertyExifISOSpeedRatings: [64]],
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 64.1, kCGImagePropertyGPSLatitudeRef: "N", kCGImagePropertyGPSLongitude: 21.9, kCGImagePropertyGPSLongitudeRef: "W"],
        ]
        let photo = DecodedPhoto(source: original.source, format: .heic, metadata: PhotoMetadata(properties))
        for (keeps, location) in [(true, true), (true, false), (false, false)] {
            let url = folder.appending(path: "\(keeps)\(location).heic")
            try await exporter.export(photo, settings: EditSettings(), options: ExportOptions(format: .heic, longSide: 512, keepsMetadata: keeps, keepsLocation: location), to: url)
            let saved = try self.properties(url)
            #expect(((saved[kCGImagePropertyTIFFDictionary] as? [CFString: Any])?[kCGImagePropertyTIFFModel] as? String == "iPhone 17") == keeps)
            #expect((saved[kCGImagePropertyGPSDictionary] != nil) == location)
            #expect(try saved[kCGImagePropertyPixelWidth] as? Int == 512 && gainMap(url))
        }
    }

    // MARK: Files

    /// In a process of its own, whose files may not grow past a limit: writing fails as it does on a full disk.
    @Test func aFullDiskIsToldAndTheOldFileStays() async {
        await #expect(processExitsWith: .success) {
            let renderer = try Renderer(device: TestGPU.device), exporter = PhotoExporter(renderer: renderer, device: TestGPU.device, retoucher: try! Retoucher(device: TestGPU.device)), folder = try FixtureFiles.folder()
            defer { try? FileManager.default.removeItem(at: folder) }
            let url = folder.appending(path: "hdr.heic")
            try FixtureFiles.gainMapPhoto(at: url, type: .heic)
            let photo = try await PhotoDecoder(device: TestGPU.device).decode(url), old = Data("an older file".utf8)
            signal(SIGXFSZ, SIG_IGN)
            for hdr in [true, false] {
                for format in ExportOptions.Format.allCases {
                    let result = folder.appending(path: "\(hdr).\(format.fileExtension)")
                    try old.write(to: result)
                    var settings = EditSettings(), limit = rlimit()
                    settings.hdr = hdr
                    getrlimit(RLIMIT_FSIZE, &limit)
                    let usual = limit
                    limit.rlim_cur = 1000
                    setrlimit(RLIMIT_FSIZE, &limit)
                    var isTold = false
                    do { try await exporter.export(photo, settings: settings, options: ExportOptions(format: format), to: result, replacing: true) } catch { isTold = true }
                    limit = usual
                    setrlimit(RLIMIT_FSIZE, &limit)
                    guard isTold, try Data(contentsOf: result) == old else { print("not told or lost:", format, hdr); exit(1) }
                }
            }
            exit(0)
        }
    }

    /// For a TIFF the system only says that it couldn't be finished.
    @Test func aTIFFThatDoesNotFitSaysSo() {
        let url = URL(filePath: "/Volumes/Stick/big.tiff")
        #expect(PhotoExporter.unfinished(url, needs: 1000, available: 999).code == .fileWriteOutOfSpace)
        #expect(PhotoExporter.unfinished(url, needs: 1000, available: 1000).code == .fileWriteUnknown && PhotoExporter.unfinished(url, needs: 1000, available: nil).code == .fileWriteUnknown)
    }

    /// The field that some programs go by instead of the profile.
    @Test(arguments: ExportOptions.Profile.allCases, [false, true]) func hdrJPEGsSayTheRightColorSpace(profile: ExportOptions.Profile, keepsMetadata: Bool) async throws {
        let photo = try await hdrPhoto(), url = folder.appending(path: "space.jpg")
        var options = ExportOptions(format: .jpeg, profile: profile)
        options.keepsMetadata = keepsMetadata
        try await exporter.export(photo, settings: EditSettings(), options: options, to: url)
        let exif = try properties(url)[kCGImagePropertyExifDictionary] as? [CFString: Any]
        #expect(exif?[kCGImagePropertyExifColorSpace] as? Int == (profile == .sRGB ? 1 : 65535))
    }

    /// A PNG has fields of its own for them.
    @Test(arguments: ExportOptions.Format.allCases) func whoMadeAPNGIsKept(format: ExportOptions.Format) async throws {
        let photo = try await photo(PixelSize(width: 64, height: 64), [kCGImagePropertyPNGDictionary: [kCGImagePropertyPNGAuthor: "Ana", kCGImagePropertyPNGSoftware: "Painter 2"]]), url = folder.appending(path: "made.\(format.fileExtension)")
        #expect((photo.metadata.properties[kCGImagePropertyPNGDictionary] as? [CFString: Any])?[kCGImagePropertyPNGAuthor] as? String == "Ana")
        try await exporter.export(photo, settings: EditSettings(), options: ExportOptions(format: format), to: url)
        let tiff = try properties(url)[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
        #expect(tiff?[kCGImagePropertyTIFFArtist] as? String == "Ana" && tiff?[kCGImagePropertyTIFFSoftware] as? String == "Painter 2", "\(tiff ?? [:])")
    }

    @Test func aFolderThatIsGoneIsNamed() async throws {
        let photo = try await photo(PixelSize(width: 60, height: 40)), gone = folder.appending(path: "Stick/out.jpg")
        await #expect(throws: ExportError.folderGone("Stick")) { try await exporter.export(photo, settings: EditSettings(), options: ExportOptions(), to: gone) }
    }

    /// Whichever part of the system says it.
    @Test func aFullDiskIsToldApart() {
        let deep = CocoaError(.fileWriteUnknown, userInfo: [NSUnderlyingErrorKey: POSIXError(.ENOSPC)])
        for error in [CocoaError(.fileWriteOutOfSpace), POSIXError(.ENOSPC), POSIXError(.EDQUOT), deep] as [any Error] { #expect(PhotoExporter.told(error) == .noSpace) }
        #expect(PhotoExporter.told(CocoaError(.fileWriteNoPermission)) == .cannotWrite(CocoaError(.fileWriteNoPermission).localizedDescription))
    }

    @Test func everyFormatKeepsThePrintResolution() async throws {
        let url = folder.appending(path: "print.jpg")
        try FixtureFiles.write(picture(PixelSize(width: 60, height: 40)), to: url, type: .jpeg, properties: [kCGImagePropertyDPIWidth: 300, kCGImagePropertyDPIHeight: 300])
        let photo = try await decoder.decode(url)
        for format in ExportOptions.Format.allCases {
            let result = folder.appending(path: "result.\(format.fileExtension)")
            try await exporter.export(photo, settings: EditSettings(), options: ExportOptions(format: format), to: result)
            #expect((try properties(result)[kCGImagePropertyDPIWidth] as? Double).map { abs($0 - 300) < 1 } == true, "\(format)")
        }
    }

    @Test func onlyTransparentPhotosGetAnAlphaChannel() async throws {
        let solid = folder.appending(path: "solid.png"), clear = folder.appending(path: "clear.png")
        try FixtureFiles.png16(at: solid, alpha: false)
        try FixtureFiles.png16(at: clear, alpha: true)
        for (url, hasAlpha) in [(solid, false), (clear, true)] {
            let photo = try await decoder.decode(url)
            for format in [ExportOptions.Format.tiff, .png] {
                let result = folder.appending(path: "result\(hasAlpha).\(format.fileExtension)")
                try await exporter.export(photo, settings: EditSettings(), options: ExportOptions(format: format), to: result)
                #expect(try properties(result)[kCGImagePropertyHasAlpha] as? Bool ?? false == hasAlpha, "\(format) \(hasAlpha)")
            }
        }
    }

    // MARK: What the screen shows

    private func seen(_ source: SourceImage, _ settings: EditSettings, scale: Double = 1, peak: Double = 8) async throws -> PixelBuffer {
        var request = RenderRequest(settings: settings, region: CGRect(origin: .zero, size: Self.renderer.outputSize(settings, source: source).cgSize), scale: scale)
        request.peak = peak
        return try await Self.renderer.render(request, source: source).read()
    }

    /// The ordinary picture has rolled such light off to a paler color, so one number a pixel can't bring it back.
    @Test(arguments: [ExportOptions.Format.heic, .jpeg]) func coloredLightKeepsItsColorInHDR(format: ExportOptions.Format) async throws {
        let sunset = TestImages.source(PixelSize(width: 256, height: 128), headroom: 4, gain: { x, _ in x > 128 ? 1.5 : 0 }) { x, _ in x > 128 ? SIMD4(0.9, 0.5, 0.15, 1) : SIMD4(0.2, 0.25, 0.3, 1) }
        let photo = DecodedPhoto(source: sunset, format: .heic, metadata: PhotoMetadata([:])), url = folder.appending(path: "sunset.\(format.fileExtension)")
        var settings = EditSettings()
        settings.light.exposure = 1.3
        try await exporter.export(photo, settings: settings, options: ExportOptions(format: format, quality: 1), to: url)
        let here = try await seen(sunset, settings)[200, 64], there = try await seen(decoder.decode(url).source, EditSettings())[200, 64]
        #expect(here.x > 2 && zip([here.x, here.y, here.z], [there.x, there.y, there.z]).allSatisfy { abs(log2($0 / $1)) < 0.12 }, "\(here) and \(there)")
    }

    /// A lamp on a dark wall got a dark line around it.
    @Test func aSmallerFileLooksLikeThePreview() async throws {
        let lamp = TestImages.source(PixelSize(width: 1200, height: 800)) { x, y in TestImages.gray((400..<800).contains(x) && (300..<500).contains(y) ? 1 : 0.1) }
        let photo = DecodedPhoto(source: lamp, format: .png, metadata: PhotoMetadata([:])), url = folder.appending(path: "small.tiff")
        try await exporter.export(photo, settings: EditSettings(), options: ExportOptions(format: .tiff, longSide: 1000), to: url)
        let file = try await decoder.decode(url).source, preview = try await seen(lamp, EditSettings(), scale: 1000.0 / 1200, peak: 1)
        #expect(file.size == PixelSize(width: 1000, height: 667) && preview.size == file.size)
        let difference = (300..<700).map { abs(file.pixel($0, 333).y - preview[$0, 333].y) }.max()!, darkest = (300..<700).map { file.pixel($0, 333).y }.min()!
        #expect(difference < 0.01 && darkest > 0.095, "\(difference), \(darkest)")
    }

    @Test func hdrFilesKeepThePrintResolutionToo() async throws {
        let original = try await hdrPhoto()
        let photo = DecodedPhoto(source: original.source, format: .heic, metadata: PhotoMetadata([kCGImagePropertyDPIWidth: 300, kCGImagePropertyDPIHeight: 300]))
        for format in [ExportOptions.Format.heic, .jpeg] {
            let url = folder.appending(path: "print.\(format.fileExtension)")
            try await exporter.export(photo, settings: EditSettings(), options: ExportOptions(format: format), to: url)
            #expect((try properties(url)[kCGImagePropertyDPIWidth] as? Double)
                .map { abs($0 - 300) < 1 } == true, "\(format)")
            #expect(try gainMap(url))
            #expect(try await !decoder.decode(url).isCutShort)
        }
    }
}
