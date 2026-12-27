import CoreImage
import Decode
import Edits
import Engine
import Export
import Foundation
import ImageIO
import Retouch
import TestSupport
import Testing
import simd

/// On real photos from iPhones, which `scripts/fetch-samples.sh` downloads. Without them there's nothing to test.
private enum Samples {
    static let folder = URL(filePath: #filePath).appending(path: "../../../../../Samples").standardizedFileURL
    static let names = ["apple-hdr.heic", "iphone12pro-proraw.dng", "iphonexs-bayer.dng"]
    static var areHere: Bool { names.allSatisfy { FileManager.default.fileExists(atPath: folder.appending(path: $0).path(percentEncoded: false)) } }
    static func url(_ name: String) -> URL { folder.appending(path: name) }
}

@Suite(.enabled(if: Samples.areHere, "Run scripts/fetch-samples.sh first.")) struct SampleTests {
    private static let renderer = try! Renderer(device: TestGPU.device)
    private let decoder = PhotoDecoder(device: TestGPU.device)
    private static let linear = CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020)!

    @Test func realGainMap() async throws {
        let photo = try await decoder.decode(Samples.url("apple-hdr.heic"))
        #expect(photo.format == .heic && photo.source.size == PixelSize(width: 1512, height: 850))
        #expect(photo.source.gain != nil && photo.source.headroom > 1.5, "\(photo.source.headroom)")
    }

    /// The prow sticks out from under the brush. The sea that takes the boat's place has to meet the horizon, and none of it
    /// may be sky.
    @Test func aBoatUnderTheHorizonBecomesSea() async throws {
        let photo = try await decoder.decode(Samples.url("apple-hdr.heic")).source
        let whole = RetouchStroke(id: 1, points: [CGPoint(x: 180, y: 612), CGPoint(x: 350, y: 620)], diameter: 74, hardness: 75)
        let part = RetouchStroke(id: 1, points: [CGPoint(x: 170, y: 605), CGPoint(x: 260, y: 618)], diameter: 40, hardness: 75)
        for (stroke, rows) in [(whole, -1...2), (part, 0...100)] {
            let result = try await Retoucher(device: TestGPU.device).retouched(photo, [stroke]), pieces = try #require(result.strokes[0].sources?.pieces)
            #expect(pieces.count == 1 && rows.contains(pieces[0].dy), "\(pieces)")
        }
    }

    /// Before anything is changed, ProRAW looks as it does in Photos.
    @Test func proRAWOpensLikePhotos() async throws {
        let url = Samples.url("iphone12pro-proraw.dng"), photo = try await decoder.decode(url)
        #expect(photo.format == .proRAW && photo.source.size == PixelSize(width: 3024, height: 4032))
        let scale = 1024.0 / 4032, ours = try await Self.renderer.whole(photo.source, EditSettings(), scale: scale)

        let filter = try #require(CIRAWFilter(imageURL: url)), system = try #require(filter.outputImage)
        let small = system.applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: scale])
        let context = CIContext(options: [.workingFormat: CIFormat.RGBAf, .workingColorSpace: Self.linear])
        var theirs = [SIMD4<Float>](repeating: .zero, count: ours.size.width * ours.size.height)
        theirs.withUnsafeMutableBytes {
            context.render(small, toBitmap: $0.baseAddress!, rowBytes: ours.size.width * 16, bounds: CGRect(x: 0, y: 0, width: ours.size.width, height: ours.size.height), format: .RGBAf, colorSpace: Self.linear)
        }

        func encoded(_ value: Float) -> Float { let v = min(1, max(0, value)); return v <= 0.0031308 ? v * 12.92 : 1.055 * pow(v, 1 / 2.4) - 0.055 }
        let weights = SIMD3<Float>(0.2627, 0.678, 0.0593)
        var difference: Float = 0, light = (ours: Float(0), theirs: Float(0))
        for y in 0..<ours.size.height {
            for x in 0..<ours.size.width {
                let a = ours[x, y], b = theirs[y * ours.size.width + x]
                for channel in 0..<3 { difference += abs(encoded(a[channel]) - encoded(b[channel])) }
                light.ours += encoded(dot(SIMD3(a.x, a.y, a.z), weights))
                light.theirs += encoded(dot(SIMD3(b.x, b.y, b.z), weights))
            }
        }
        difference /= Float(ours.size.width * ours.size.height * 3)
        #expect(difference <= 8 / 255, "\(difference * 255) of 255")
        #expect(abs(light.ours / light.theirs - 1) < 0.05, "\(light.ours / light.theirs)")
    }

    /// The system darkens a ProRAW to make room for its lights. Here everything under white stays as it was.
    @Test func proRAWHasLightsOfItsOwnInHDR() async throws {
        let url = Samples.url("iphone12pro-proraw.dng"), ordinary = try await decoder.decode(url), photo = try await decoder.decode(url, options: DecodeOptions(hdr: true))
        #expect(ordinary.source.gain == nil && !ordinary.source.opensInHDR)
        #expect(photo.source.gain != nil && photo.source.headroom > 1.3 && photo.source.headroom < 8 && !photo.source.opensInHDR, "\(photo.source.headroom)")
        var settings = EditSettings()
        let plain = try await Self.renderer.whole(photo.source, settings, scale: 0.125)
        settings.hdr = true
        let size = Self.renderer.outputSize(settings, source: photo.source)
        var request = RenderRequest(settings: settings, region: CGRect(origin: .zero, size: size.cgSize), scale: 0.125)
        request.peak = 8
        let bright = try await Self.renderer.render(request, source: photo.source).read()
        var middle: [Float] = [], most: Float = 0
        for (a, b) in zip(plain.values, bright.values) {
            if (0.05...0.3).contains(a.y) { middle.append(b.y / a.y) }
            most = max(most, b.y)
        }
        middle.sort()
        #expect(abs(middle[middle.count / 2] - 1) < 0.06, "\(middle[middle.count / 2])")
        #expect(most > 1.2, "\(most)")
    }

    @Test func bayerRAWEditsAndExports() async throws {
        let photo = try await decoder.decode(Samples.url("iphonexs-bayer.dng"))
        #expect(photo.format == .raw && photo.source.encoding == .sceneNeutral)
        var settings = EditSettings()
        settings.light.exposure = 0.7
        settings.light.highlights = -60
        settings.color.whiteBalance = .kelvin(temperature: 5200, tint: 8)
        settings.color.vibrance = 30
        settings.curve.lights = 20
        settings.mixer.saturation[5] = 30
        settings.grading.shadows.hue = 220
        settings.grading.shadows.saturation = 20
        settings.effects.clarity = 25
        settings.effects.dehaze = 20
        settings.detail.sharpenAmount = 50
        settings.detail.noiseLuminance = 40
        settings.detail.noiseColor = 40
        settings.optics.removeChromaticAberration = true
        settings.geometry.angle = 3
        settings.geometry.vertical = 15
        let picture = try await Self.renderer.whole(photo.source, settings, scale: 0.25)
        for y in stride(from: 0, to: picture.size.height, by: 7) {
            for x in stride(from: 0, to: picture.size.width, by: 7) {
                let pixel = picture[x, y]
                try #require(pixel.x.isFinite && pixel.y.isFinite && pixel.z.isFinite, "\(x), \(y)")
            }
        }
        let folder = try FixtureFiles.folder(), exporter = PhotoExporter(renderer: Self.renderer, device: TestGPU.device, retoucher: try! Retoucher(device: TestGPU.device))
        defer { try? FileManager.default.removeItem(at: folder) }
        for format in ExportOptions.Format.allCases {
            let options = ExportOptions(format: format, longSide: 1200), url = folder.appending(path: options.fileName(for: "iphonexs-bayer.dng"))
            try await exporter.export(photo, settings: settings, options: options, to: url)
            let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil)), properties = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
            #expect(properties[kCGImagePropertyPixelWidth] as? Int == 1200)
            #expect((properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any])?[kCGImagePropertyTIFFModel] as? String == "iPhone XS")
        }
    }
}
