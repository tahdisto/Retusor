import CoreGraphics
import CoreImage
import Edits
import Engine
import Foundation
import Library
import Retouch
import TestSupport
import Testing
import simd
@testable import Decode
@testable import Export

@Suite struct MaskExportTests {
    private static let renderer = try! Renderer(device: TestGPU.device)
    private let decoder = PhotoDecoder(device: TestGPU.device)
    private let exporter = PhotoExporter(renderer: Self.renderer, device: TestGPU.device, retoucher: try! Retoucher(device: TestGPU.device))
    private let folder: URL

    init() throws { folder = try FixtureFiles.folder() }

    private func photo(_ width: Int, _ height: Int) -> DecodedPhoto {
        let source = TestImages.source(PixelSize(width: width, height: height)) { x, y in
            SIMD4(0.1 + 0.4 * Float(x) / Float(width), 0.1 + 0.4 * Float(y) / Float(height), (x / 40 + y / 40) % 2 == 0 ? 0.15 : 0.35, 1)
        }
        return DecodedPhoto(source: source, format: .heic, metadata: PhotoMetadata([:]))
    }

    /// A gradient, an ellipse with a stroke that erases, and a found half of the photo, each with a change of its own.
    private func masks() -> MaskSettings {
        var line = Mask(id: 1, shape: .linear(MaskLine(full: CGPoint(x: 1000, y: 200), none: CGPoint(x: 5000, y: 3000)))), ellipse = Mask(id: 2, shape: .radial(MaskEllipse(center: CGPoint(x: 6000, y: 4000), radii: CGSize(width: 2500, height: 1500), angle: 20)))
        line.changes.exposure = 0.8
        ellipse.strokes = [MaskStroke(points: [CGPoint(x: 5000, y: 3500), CGPoint(x: 7000, y: 4500)], diameter: 900, hardness: 40, isErasing: true)]
        (ellipse.changes.temperature, ellipse.changes.saturation, ellipse.changes.clarity) = (40, 40, 30)
        let half = FoundMask(kind: .subject, size: PixelSize(width: 64, height: 48), weights: (0..<64 * 48).map { $0 % 64 > 40 ? 255 : 0 })!
        var found = Mask(id: 3, shape: .found(half))
        (found.changes.shadows, found.changes.sharpness) = (50, 60)
        var settings = MaskSettings()
        settings.masks = [line, ellipse, found]
        return settings
    }

    private func whole(_ source: SourceImage, _ settings: EditSettings, longSide: Int) async throws -> PixelBuffer {
        let size = Self.renderer.outputSize(settings, source: source)
        var request = RenderRequest(settings: settings, region: CGRect(origin: .zero, size: size.cgSize), scale: min(1, Double(longSide) / Double(size.longSide)))
        request.peak = 1
        return try await Self.renderer.render(request, source: source).read()
    }

    /// As large as three tiles of the exporter, and small.
    @Test(arguments: [2600, 700]) func theFileLooksLikeTheCanvas(longSide: Int) async throws {
        var settings = EditSettings()
        settings.masks = masks()
        (settings.geometry.angle, settings.geometry.crop) = (5, CGRect(x: 0.08, y: 0.1, width: 0.85, height: 0.8))
        let photo = photo(3200, 2400), url = folder.appending(path: "masks.tiff")
        try await exporter.export(photo, settings: settings, options: ExportOptions(format: .tiff, longSide: longSide), to: url)
        let file = try await decoder.decode(url).source, canvas = try await whole(photo.source, settings, longSide: longSide), without = try await whole(photo.source, EditSettings(), longSide: longSide)
        #expect(file.size == canvas.size && file.size.longSide == longSide)
        var worst: Float = 0
        for y in stride(from: 3, to: file.size.height - 3, by: 7) { for x in stride(from: 3, to: file.size.width - 3, by: 5) {
            let there = file.pixel(x, y), here = canvas[x, y]
            worst = max(worst, abs(there.x - here.x), abs(there.y - here.y), abs(there.z - here.z))
        } }
        #expect(worst < 0.01, "\(worst)")
        #expect(abs(canvas[canvas.size.width / 8, canvas.size.height / 8].y - without[without.size.width / 8, without.size.height / 8].y) > 0.02)
    }

    /// Something else is under them by the next frame.
    @Test func aLivePhotosVideoHasNone() async throws {
        let photo = photo(1200, 900), frame = CIImage(color: CIColor(red: 0.3, green: 0.4, blue: 0.5)).cropped(to: CGRect(x: 0, y: 0, width: 400, height: 300))
        let context = CIContext(options: [.workingFormat: CIFormat.RGBAf])
        func pixels(_ settings: EditSettings) async throws -> [UInt16] {
            let image = try await exporter.videoLook(photo, settings: settings, seed: 1).render(frame, seconds: 0, scale: 1.0 / 3)
            var values = [UInt16](repeating: 0, count: Int(image.extent.width * image.extent.height) * 4)
            context.render(image, toBitmap: &values, rowBytes: Int(image.extent.width) * 8, bounds: image.extent, format: .RGBAh, colorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!)
            return values
        }
        var settings = EditSettings()
        settings.light.exposure = 0.5
        let without = try await pixels(settings), still = try await whole(photo.source, settings, longSide: 1200)
        settings.masks = masks()
        #expect(try await pixels(settings) == without)
        #expect(try await whole(photo.source, settings, longSide: 1200)[100, 60].y > still[100, 60].y + 0.02)
    }

    /// Kept beside the photo and read again, a found mask included.
    @Test func reopenedItsTheSamePicture() async throws {
        let photo = photo(800, 600), url = folder.appending(path: "a.heic"), store = EditStore(appData: folder.appending(path: "App"))
        try FixtureFiles.gainMapPhoto(at: url, type: .heic)
        var document = EditDocument(seed: 3)
        document.settings.masks = masks()
        _ = try await store.save(document, for: .file(url))
        let again = EditStore(appData: folder.appending(path: "App")), read = try #require(await again.peek(.file(url)))
        #expect(read.settings == document.settings)
        #expect(try await whole(photo.source, read.settings, longSide: 800).values == whole(photo.source, document.settings, longSide: 800).values)
    }

    /// Clear where the format can be, and white elsewhere, as Apple Photos gets it.
    @Test(arguments: ExportOptions.Format.allCases) func aPhotoWithoutItsBackground(format: ExportOptions.Format) async throws {
        var settings = EditSettings()
        settings.cutout = FoundMask(kind: .subject, size: PixelSize(width: 64, height: 48), weights: (0..<64 * 48).map { $0 % 64 < 32 ? 255 : 0 })
        for isHDR in [false, true] {
            settings.hdr = isHDR
            let photo = photo(400, 300), url = folder.appending(path: "cut \(isHDR).\(format.fileExtension)")
            try await exporter.export(photo, settings: settings, options: ExportOptions(format: format, quality: 1), to: url)
            let file = try await decoder.decode(url).source, before = try await whole(photo.source, EditSettings(), longSide: 400)
            let inside = file.pixel(100, 150), outside = file.pixel(300, 150)
            #expect(simd_reduce_max(abs(inside - before[100, 150])) < 0.03 && inside.w == 1, "\(isHDR) \(inside)")
            #expect(file.hasAlpha == format.keepsTransparency)
            if format.keepsTransparency { #expect(outside.w == 0) } else { #expect(simd_reduce_max(abs(outside - 1)) < 0.02, "\(isHDR) \(outside)") }
        }
    }
}
