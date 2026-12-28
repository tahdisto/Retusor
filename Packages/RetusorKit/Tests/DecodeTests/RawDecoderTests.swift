import CoreImage
import Edits
import Foundation
import TestSupport
import Testing
import simd
@testable import Decode
@testable import Engine

@Suite struct RawDecoderTests {
    private let decoder = PhotoDecoder(device: TestGPU.device)
    private let url: URL

    init() throws {
        url = try FixtureFiles.folder().appending(path: "ramp.dng")
        try FixtureFiles.bayerDNG(at: url)
    }

    @Test func rawIsLinear() async throws {
        let photo = try await decoder.decode(url)
        #expect(photo.format == .raw && photo.source.encoding == .sceneNeutral && photo.source.gain == nil && !photo.hasLensProfile)
        #expect(photo.source.size == PixelSize(width: 512, height: 384))
        for step in 1..<15 {
            let pixel = photo.source.pixel(step * 32 + 16, 190)
            #expect(abs(pixel.y - Float(step) / 15) < 0.012, "step \(step): \(pixel)")
            #expect(max(pixel.x, pixel.y, pixel.z) - min(pixel.x, pixel.y, pixel.z) < 0.03)
        }
        let white = try #require(photo.source.asShot)
        #expect(abs(white.temperature - 6500) < 150)
    }

    @Test func aPortraitRawIsUpright() async throws {
        let turned = url.deletingLastPathComponent().appending(path: "portrait.dng")
        try FixtureFiles.bayerDNG(at: turned, levels: [0.1, 0.8], orientation: 6)
        let photo = try await decoder.decode(turned)
        #expect(photo.source.size == PixelSize(width: 384, height: 512))
        #expect(photo.source.pixel(190, 100).y < 0.2 && photo.source.pixel(190, 400).y > 0.7)
    }

    /// ProRAW brings the curve it's meant to be seen with. Values for tones 0…1 whose square roots are evenly spaced.
    @Test func theFilesOwnToneCurveIsRead() throws {
        let folder = url.deletingLastPathComponent(), curved = folder.appending(path: "curved.dng")
        try FixtureFiles.bayerDNG(at: curved, levels: [0.5], toneCurve: [0, 0, 0.25, 0.1, 1, 1])
        let curve = try #require(DNGToneCurve.read(curved))
        #expect(curve.count == 64 && curve[0] == 0 && curve[63] == 1)
        let tone = Float(20 * 20) / (63 * 63), high = Float(50 * 50) / (63 * 63)
        #expect(abs(curve[20] - tone * 0.4) < 1e-5 && abs(curve[50] - (0.1 + (high - 0.25) * 1.2)) < 1e-5)
        #expect(DNGToneCurve.read(url) == nil)
    }

    @Test func aBrokenToneCurveIsLeftOut() throws {
        let folder = url.deletingLastPathComponent()
        for (name, points) in [("back", [0, 0, 0.6, 0.5, 0.4, 0.7, 1, 1]), ("odd", [0, 0, 1]), ("nan", [0, 0, 0.5, .nan, 1, 1]), ("short", [0, 0])] as [(String, [Float])] {
            let file = folder.appending(path: "\(name).dng")
            try FixtureFiles.bayerDNG(at: file, levels: [0.5], toneCurve: points)
            #expect(DNGToneCurve.read(file) == nil, "\(name)")
        }
        // Cut off anywhere, a file is refused or read, never read past its end.
        let whole = folder.appending(path: "whole.dng"), cut = folder.appending(path: "cut.dng")
        try FixtureFiles.bayerDNG(at: whole, levels: [0.5], toneCurve: [0, 0, 0.5, 0.4, 1, 1])
        let data = try Data(contentsOf: whole)
        for length in [0, 3, 7, 9, 40, 200, 300, 420, 460] {
            try data.prefix(length).write(to: cut)
            #expect(DNGToneCurve.read(cut) == nil, "\(length)")
        }
    }

    @Test func unknownSavedDecoderFallsBack() async throws {
        let usual = try await decoder.decode(url), photo = try await decoder.decode(url, options: DecodeOptions(decoderVersion: "99"))
        #expect(photo.decoderVersion != nil && photo.decoderVersion == usual.decoderVersion)
        let older = try #require(CIRAWFilter(imageURL: url)?.supportedDecoderVersions.first?.rawValue)
        #expect(try await decoder.decode(url, options: DecodeOptions(decoderVersion: older)).decoderVersion == older)
    }

    @Test func appleCurveMatchesTheSystem() async throws {
        let filter = try #require(CIRAWFilter(imageURL: url)), linear = CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020)!
        let system = try #require(filter.outputImage), context = CIContext(options: [.workingFormat: CIFormat.RGBAf, .workingColorSpace: linear])
        let decoded = try await decoder.decode(url).source
        let asApple = try SourceImage(color: decoded.color, encoding: .sceneApple)
        let ours = try await Renderer(device: TestGPU.device).whole(asApple, EditSettings())
        for step in 0..<16 {
            var pixel = [Float](repeating: 0, count: 4)
            context.render(system, toBitmap: &pixel, rowBytes: 16, bounds: CGRect(x: step * 32 + 16, y: 190, width: 1, height: 1), format: .RGBAf, colorSpace: linear)
            #expect(abs(ours[step * 32 + 16, 190].y - pixel[1]) < 0.02, "step \(step): \(ours[step * 32 + 16, 190].y) and \(pixel[1])")
        }
    }

    /// Made from the photo it would take longer than the photo.
    @Test func aRAWWithoutAPreviewHasNone() async throws {
        #expect(try await decoder.preview(url, maxPixel: 2048) == nil)
        for name in ["iphone12pro-proraw.dng", "iphonexs-bayer.dng"] {
            let sample = URL(filePath: #filePath).appending(path: "../../../../../Samples/\(name)").standardizedFileURL
            guard FileManager.default.fileExists(atPath: sample.path(percentEncoded: false)) else { continue }
            #expect(try await decoder.preview(sample, maxPixel: 2048) != nil, "\(name)")
        }
    }

    /// It says that it takes a newer reader than there is, as a new camera's files may.
    @Test func aRAWTheSystemDoesNotKnowIsNotCalledDamaged() async throws {
        var data = try Data(contentsOf: url)
        let tag = try #require(data.range(of: Data([0x13, 0xC6, 1, 0, 4, 0, 0, 0])))
        data[tag.upperBound] = 9
        let other = url.deletingLastPathComponent().appending(path: "new-camera.dng")
        try data.write(to: other)
        await #expect(throws: DecodeError.unknownRAW) { try await decoder.decode(other) }
    }

    @Test func kelvinMeansWhatItDoesToTheSystem() async throws {
        let filter = try #require(CIRAWFilter(imageURL: url)), linear = CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020)!
        filter.boostAmount = 0
        filter.isGamutMappingEnabled = false
        let context = CIContext(options: [.workingFormat: CIFormat.RGBAf, .workingColorSpace: linear]), source = try await decoder.decode(url).source
        for (temperature, tint) in [(4000.0, 0.0), (9000, 0), (6500, 60), (6500, -60)] {
            filter.neutralTemperature = Float(temperature)
            filter.neutralTint = Float(tint)
            var system = [Float](repeating: 0, count: 4)
            context.render(try #require(filter.outputImage), toBitmap: &system, rowBytes: 16, bounds: CGRect(x: 6 * 32 + 16, y: 190, width: 1, height: 1), format: .RGBAf, colorSpace: linear)
            let matrix = try #require(WhiteBalanceMath.matrix(.kelvin(temperature: temperature, tint: tint), source: source))
            let pixel = source.pixel(6 * 32 + 16, 190), ours = matrix * SIMD3(pixel.x, pixel.y, pixel.z)
            #expect(abs(log2(ours.x / ours.y) - log2(system[0] / system[1])) < 0.12, "\(temperature) \(tint) red \(ours) \(system)")
            #expect(abs(log2(ours.z / ours.y) - log2(system[2] / system[1])) < 0.12, "\(temperature) \(tint) blue \(ours) \(system)")
        }
    }
}
