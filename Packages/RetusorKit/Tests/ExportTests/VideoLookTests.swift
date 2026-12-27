import AVFoundation
import CoreImage
import Edits
import Engine
import Foundation
import ImageIO
import Retouch
import TestSupport
import Testing
import UniformTypeIdentifiers
import os
@testable import Decode
@testable import Export

@Suite struct VideoLookTests {
    private static let renderer = try! Renderer(device: TestGPU.device)
    private let linear = CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020)!
    private let context = CIContext(options: [.workingFormat: CIFormat.RGBAf, .workingColorSpace: CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020)!])

    /// Gray with a small white lamp at (0.7, 0.3) from the top left.
    private func scene(_ width: Double, _ height: Double, gray: Double = 0.2) -> CIImage {
        CIImage(color: .white).cropped(to: CGRect(x: width * 0.69, y: height * 0.69, width: width * 0.02, height: height * 0.02))
            .composited(over: CIImage(color: CIColor(red: gray, green: gray, blue: gray, colorSpace: linear)!)).cropped(to: CGRect(x: 0, y: 0, width: width, height: height))
    }

    /// The same with eight fields of color around it.
    private func colors(_ width: Double, _ height: Double) -> CIImage {
        var image = scene(width, height)
        for number in 0..<8 {
            let color = CIColor(red: [0.05, 0.5][number & 1], green: [0.05, 0.5][number >> 1 & 1], blue: [0.05, 0.5][number >> 2], colorSpace: linear)!
            image = CIImage(color: color).cropped(to: CGRect(x: width * (0.04 + 0.24 * Double(number % 4)), y: height * (number < 4 ? 0.05 : 0.35), width: width * 0.2, height: height * 0.25)).composited(over: image)
        }
        return image
    }

    private func photo(_ image: CIImage) throws -> DecodedPhoto {
        DecodedPhoto(source: try FrameDecoder(device: TestGPU.device).source(image, asShot: nil), format: .heic,
                     metadata: PhotoMetadata([:]))
    }

    private func look(_ image: CIImage, _ settings: EditSettings) throws -> VideoLook {
        try VideoLook(renderer: Self.renderer, device: TestGPU.device, photo: photo(image), settings: settings, seed: 7)
    }

    /// Linear Rec.2020, rows from the top.
    private func pixels(_ image: CIImage) -> (size: PixelSize, values: [SIMD4<Float>]) {
        let area = image.extent, width = Int(area.width), height = Int(area.height)
        var values = [SIMD4<Float>](repeating: .zero, count: width * height)
        context.render(image, toBitmap: &values, rowBytes: width * 16, bounds: area, format: .RGBAf, colorSpace: linear)
        return (PixelSize(width: width, height: height), values)
    }

    /// Where the lamp is, as shares of the sides.
    private func lamp(_ image: CIImage) -> SIMD2<Double> {
        let (size, values) = pixels(image), limit = values.map(\.y).max()! * 0.7
        var sum = SIMD2<Double>(), count = 0.0
        for (index, value) in values.enumerated() where value.y > limit { sum += SIMD2(Double(index % size.width) + 0.5, Double(index / size.width) + 0.5); count += 1 }
        return sum / count / SIMD2(Double(size.width), Double(size.height))
    }

    private func still(_ image: CIImage, _ settings: EditSettings) async throws -> CIImage {
        let photo = try photo(image), size = Self.renderer.outputSize(settings, source: photo.source)
        var request = RenderRequest(settings: settings, region: CGRect(origin: .zero, size: size.cgSize), scale: 1)
        request.caching = .none
        let picture = try await Self.renderer.render(request, source: photo.source).read()
        var values = (0..<size.height).flatMap { y in (0..<size.width).map { picture[$0, y] } }
        let data = Data(bytes: &values, count: values.count * 16)
        return CIImage(bitmapData: data, bytesPerRow: size.width * 16, size: size.cgSize, format: .RGBAf, colorSpace: linear)
    }

    /// What was painted over moves in it.
    @Test func aLivePhotosVideoIsNotRetouched() async throws {
        var settings = EditSettings()
        settings.light.exposure = 0.5
        let frame = scene(400, 300), without = pixels(try await look(scene(1200, 900), settings).render(frame, seconds: 0, scale: 1.0 / 3)).values
        settings.retouch.strokes = [RetouchStroke(id: 1, points: [CGPoint(x: 840, y: 270)], diameter: 80, hardness: 100)]
        #expect(pixels(try await look(scene(1200, 900), settings).render(frame, seconds: 0, scale: 1.0 / 3)).values == without)
    }

    @Test func untouchedFramesStayUntouched() async throws {
        let frame = scene(400, 300), result = try await look(scene(1200, 900), EditSettings()).render(frame, seconds: 0, scale: 1.0 / 3)
        let before = pixels(frame), after = pixels(result)
        #expect(after.size == before.size && zip(before.values, after.values).allSatisfy { abs($0.y - $1.y) < 0.004 })
    }

    @Test(arguments: [(0.0, 0.0, 0), (8.0, 0.0, 0), (0.0, 20.0, 0), (5.0, 15.0, 1)]) func aCropLandsInTheSamePlace(angle: Double, vertical: Double, turns: Int) async throws {
        var settings = EditSettings()
        (settings.geometry.angle, settings.geometry.vertical, settings.geometry.quarterTurns, settings.geometry.flippedHorizontally) = (angle, vertical, turns, turns == 1)
        settings.geometry.crop = turns == 1 ? CGRect(x: 0.1, y: 0.1, width: 0.85, height: 0.85) : CGRect(x: 0.3, y: 0.1, width: 0.6, height: 0.7)
        let large = scene(1200, 900), video = try await look(large, settings).render(scene(400, 300), seconds: 0, scale: 1.0 / 3)
        let here = lamp(try await still(large, settings)), there = lamp(video)
        #expect(abs(here.x - there.x) < 0.002 && abs(here.y - there.y) < 0.002, "\(here) \(there)")
    }

    @Test func aWiderVideoHasNoEmptyEdges() async throws {
        let look = try look(scene(1200, 900), EditSettings())
        for frame in [scene(480, 270), scene(320, 400)] {
            let scale = min(frame.extent.width / 1200, frame.extent.height / 900), result = try await look.render(frame, seconds: 0, scale: scale), (size, values) = pixels(result)
            #expect(size == PixelSize(width: Int((1200 * scale).rounded(.up)), height: Int((900 * scale).rounded(.up))))
            #expect(values.allSatisfy { $0.w > 0.99 && $0.y > 0.15 })
        }
    }

    @Test func filmLooksTheSame() async throws {
        var settings = EditSettings()
        settings.film.isOn = true
        settings.light.contrast = 20
        settings.halation.isOn = true
        let large = colors(1200, 900), one = pixels(try await still(large, settings)), other = pixels(try await look(large, settings).render(colors(400, 300), seconds: 0, scale: 1.0 / 3))
        #expect(one.size == PixelSize(width: 1200, height: 900) && other.size == PixelSize(width: 400, height: 300))
        var sum = 0.0
        for y in 0..<300 {
            for x in 0..<400 {
                // The nine pixels of the photo that are one of the frame.
                var photo = SIMD4<Float>()
                for row in 0..<3 { for column in 0..<3 { photo += one.values[(y * 3 + row) * 1200 + x * 3 + column] / 9 } }
                let frame = other.values[y * 400 + x]
                sum += Lab(rec2020: SIMD3(Double(photo.x), Double(photo.y), Double(photo.z))).difference(Lab(rec2020: SIMD3(Double(frame.x), Double(frame.y), Double(frame.z))))
            }
        }
        #expect(sum / 120_000 <= 1.5, "\(sum / 120_000)")
    }

    @Test func grainChangesFifteenTimesASecond() async throws {
        var settings = EditSettings()
        settings.grain.isOn = true
        let look = try look(scene(1200, 900), settings)
        func grain(_ frame: Int) async throws -> [SIMD4<Float>] { pixels(try await look.render(scene(400, 300), seconds: Double(frame) / 30, scale: 1.0 / 3)).values }
        let first = try await grain(0), second = try await grain(1), third = try await grain(2)
        #expect(first == second && first != third && Set(first.prefix(5000).map(\.y)).count > 50)
    }

    @Test func theVideoIsNotCleanedAgain() {
        var settings = EditSettings()
        (settings.detail.noiseLuminance, settings.detail.noiseColor, settings.optics.removeChromaticAberration, settings.hdr, settings.light.exposure) = (30, 30, true, true, 1)
        let video = settings.forVideo
        #expect(video.detail.noiseLuminance == 0 && video.detail.noiseColor == 0 && !video.optics.removeChromaticAberration && video.hdr == false && video.light.exposure == 1)
    }

    @Test func blockingWorksFromAQueue() async throws {
        let look = try look(scene(1200, 900), EditSettings()), frame = scene(200, 150), done = OSAllocatedUnfairLock(initialState: 0)
        await withCheckedContinuation { (finished: CheckedContinuation<Void, Never>) in
            DispatchQueue.global().async {
                DispatchQueue.concurrentPerform(iterations: 48) { number in
                    if (try? look.blocking(frame, seconds: Double(number), scale: 1.0 / 6)) != nil { done.withLock { $0 += 1 } }
                }
                finished.resume()
            }
        }
        #expect(done.withLock { $0 } == 48)
    }
}

@Suite struct LivePhotoFileTests {
    private let folder: URL
    private let decoder = PhotoDecoder(device: TestGPU.device)
    private let exporter: PhotoExporter

    init() throws {
        folder = try FixtureFiles.folder()
        exporter = PhotoExporter(renderer: try Renderer(device: TestGPU.device), device: TestGPU.device, retoucher: try! Retoucher(device: TestGPU.device))
    }

    private func maker(_ url: URL) throws -> [String: Any] {
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil)), properties = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        return properties[kCGImagePropertyMakerAppleDictionary] as? [String: Any] ?? [:]
    }

    @Test(arguments: [UTTypeName.heic, .jpeg]) func theIdentifierGoesInWithTheGainMap(type: UTTypeName) async throws {
        let taken = folder.appending(path: "taken.heic"), out = folder.appending(path: "out"), identifier = UUID().uuidString
        try FixtureFiles.gainMapPhoto(at: taken, type: .heic)
        let photo = try await decoder.decode(taken)
        let live = DecodedPhoto(source: photo.source, format: .heic, metadata: PhotoMetadata([kCGImagePropertyMakerAppleDictionary: ["17": "old", "4": 1]]))
        try await exporter.export(live, settings: EditSettings(), options: .library(type.type), to: out, livePhotoIdentifier: identifier)
        #expect(try maker(out)["17"] as? String == identifier && maker(out)["4"] as? Int == 1)
        #expect(try await decoder.decode(out).source.headroom > 2)
        // By itself it isn't live.
        try await exporter.export(live, settings: EditSettings(), options: .library(type.type), to: out, replacing: true)
        #expect(try maker(out)["17"] == nil && maker(out)["4"] as? Int == 1)
    }

    enum UTTypeName: Sendable { case heic, jpeg; var type: UTType { self == .heic ? .heic : .jpeg } }

    @Test func theNewVideoIsWhole() async throws {
        let taken = folder.appending(path: "taken.mov"), out = folder.appending(path: "out.mov"), still = folder.appending(path: "still.png"), identifier = UUID().uuidString
        try await FixtureFiles.liveVideo(at: taken)
        try FixtureFiles.flat(at: still, type: .png, size: PixelSize(width: 1920, height: 1440), color: CGColor(gray: 0.5, alpha: 1), space: CGColorSpace.displayP3)
        var settings = EditSettings()
        settings.film.isOn = true
        settings.film.film = "kodak-tri-x-400"
        settings.geometry.crop = CGRect(x: 0.5, y: 0, width: 0.5, height: 0.5)
        let look = try exporter.videoLook(try await decoder.decode(still), settings: settings, seed: 1), told = OSAllocatedUnfairLock(initialState: 0.0)
        try await LivePhotoFile.write(video: taken, look: look, identifier: identifier, to: out) { progress in told.withLock { $0 = max($0, progress) } }
        let before = AVURLAsset(url: taken), after = AVURLAsset(url: out)
        let lengths = (try await before.load(.duration).seconds, try await after.load(.duration).seconds)
        #expect(abs(lengths.0 - lengths.1) < 0.05 && told.withLock { $0 } == 1)
        #expect(try await after.loadTracks(withMediaType: .audio).count == 1)
        #expect(try await after.loadTracks(withMediaType: .metadata).count == 1)
        let size = try await after.loadTracks(withMediaType: .video).first?.load(.naturalSize)
        #expect(size == CGSize(width: 240, height: 180))
        let metadata = try await after.load(.metadata)
        let kept = try await metadata.first { $0.identifier == .quickTimeMetadataContentIdentifier }?.load(.stringValue)
        #expect(kept == identifier && metadata.contains { $0.identifier == .quickTimeMetadataLocationISO6709 })
        // On black and white film, with the lamp where the crop has it.
        let frame = try await AVAssetImageGenerator(asset: after).image(at: CMTime(seconds: 0.5, preferredTimescale: 600)).image
        let canvas = CGContext(data: nil, width: 240, height: 180, bitsPerComponent: 8, bytesPerRow: 960, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        canvas.draw(frame, in: CGRect(x: 0, y: 0, width: 240, height: 180))
        let bytes = canvas.data!.assumingMemoryBound(to: UInt8.self)
        func color(_ x: Double, _ y: Double) -> SIMD3<Int> { let at = Int(y * 180) * 960 + Int(x * 240) * 4; return SIMD3(Int(bytes[at]), Int(bytes[at + 1]), Int(bytes[at + 2])) }
        let lamp = color(0.4, 0.6), gray = color(0.8, 0.2)
        #expect(lamp.y > gray.y + 60 && abs(gray.x - gray.y) < 6 && abs(gray.y - gray.z) < 6, "\(lamp) \(gray)")
    }

    @Test func cancellingStopsTheVideo() async throws {
        let taken = folder.appending(path: "taken.mov"), still = folder.appending(path: "still.png"), out = folder.appending(path: "out.mov")
        try await FixtureFiles.liveVideo(at: taken, size: PixelSize(width: 1440, height: 1080), frames: 90)
        try FixtureFiles.flat(at: still, type: .png, size: PixelSize(width: 1440, height: 1080), color: CGColor(gray: 0.5, alpha: 1), space: CGColorSpace.displayP3)
        var settings = EditSettings()
        (settings.film.isOn, settings.grain.isOn, settings.halation.isOn) = (true, true, true)
        let look = try exporter.videoLook(try await decoder.decode(still), settings: settings, seed: 1), seen = OSAllocatedUnfairLock(initialState: 0.0)
        let work = Task { try await LivePhotoFile.write(video: taken, look: look, identifier: "a", to: out) { progress in seen.withLock { $0 = max($0, progress) } } }
        let end = ContinuousClock.now + .seconds(30)
        while seen.withLock({ $0 }) == 0, ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(1)) }
        work.cancel()
        await #expect(throws: (any Error).self) { try await work.value }
        // By frames and not by the clock, as other tests run beside it.
        let share = seen.withLock { $0 }
        #expect(share > 0 && share < 0.8, "\(share)")
    }
}
