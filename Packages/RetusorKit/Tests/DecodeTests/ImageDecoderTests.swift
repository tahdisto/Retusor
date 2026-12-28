import CoreGraphics
import CoreImage
import Edits
import Engine
import Foundation
import ImageIO
import TestSupport
import Testing
import UniformTypeIdentifiers
import simd
@testable import Decode

@Suite struct ImageDecoderTests {
    private let decoder = PhotoDecoder(device: TestGPU.device)
    private let folder: URL

    init() throws { folder = try FixtureFiles.folder() }

    @Test(arguments: [UTType.heic, .jpeg]) func gainMapGivesRealHighlights(type: UTType) async throws {
        let url = folder.appending(path: "photo.\(type.preferredFilenameExtension!)")
        try FixtureFiles.gainMapPhoto(at: url, type: type)
        let photo = try await decoder.decode(url)
        #expect(photo.format == (type == .heic ? .heic : .jpeg) && photo.source.encoding == .display && photo.source.size == PixelSize(width: 1024, height: 512))
        #expect(abs(photo.source.pixel(800, 200).x - 1) < 0.01 && abs(photo.source.pixel(200, 200).x - 0.5) < 0.01)
        #expect(abs(try #require(photo.source.gain(at: 0.8, 0.5)) - 2) < 0.05)
        #expect(abs(try #require(photo.source.gain(at: 0.2, 0.5))) < 0.02)
        #expect(photo.source.headroom >= 3.9 && !photo.source.hasAlpha)
    }

    @Test func gainMapTurnsWithThePhoto() async throws {
        let url = folder.appending(path: "portrait.heic")
        try FixtureFiles.gainMapPhoto(at: url, type: .heic, orientation: .right)
        let photo = try await decoder.decode(url)
        #expect(photo.source.size == PixelSize(width: 512, height: 1024))
        // Turned clockwise, what was on the right is at the bottom.
        #expect(photo.source.pixel(250, 800).x > 0.98 && photo.source.pixel(250, 200).x < 0.52)
        #expect(try #require(photo.source.gain(at: 0.5, 0.8)) > 1.9)
        #expect(abs(try #require(photo.source.gain(at: 0.5, 0.2))) < 0.02)
    }

    @Test func png16KeepsPrecisionAndAlpha() async throws {
        func encoded(_ value: Float) -> Float { value <= 0.0031308 ? value * 12.92 : 1.055 * pow(value, 1 / 2.4) - 0.055 }
        let opaque = folder.appending(path: "ramp.png"), clear = folder.appending(path: "clear.png")
        try FixtureFiles.png16(at: opaque, alpha: false)
        try FixtureFiles.png16(at: clear, alpha: true)
        let photo = try await decoder.decode(opaque)
        #expect(photo.format == .png && !photo.source.hasAlpha && photo.source.gain == nil && photo.source.headroom == 1)
        // A 12-bit step, or the space between two half floats where that's wider.
        for x in stride(from: 0, to: 1024, by: 7) { #expect(abs(encoded(photo.source.pixel(x, 4).y) - Float(x) / 1023) <= 1.3 / 4096) }
        let half = try await decoder.decode(clear).source
        #expect(half.hasAlpha)
        let pixel = half.pixel(700, 12), solid = half.pixel(700, 3)
        #expect(abs(pixel.w - 0.5) < 0.001 && solid.w == 1)
        #expect(abs(pixel.y / pixel.w - solid.y) < 0.003)
    }

    @Test func embeddedProfilesAreHonored() async throws {
        let color = CGColor(colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!, components: [0.8, 0.35, 0.2, 1])!
        var results: [SIMD4<Float>] = []
        for (name, space) in [("srgb", CGColorSpace.sRGB), ("p3", CGColorSpace.displayP3), ("adobe", CGColorSpace.adobeRGB1998)] {
            let url = folder.appending(path: "\(name).png")
            try FixtureFiles.flat(at: url, type: .png, size: PixelSize(width: 40, height: 30), color: color, space: space)
            results.append(try await decoder.decode(url).source.pixel(20, 15))
        }
        #expect(abs(results[0] - results[1]).max() < 0.005 && abs(results[0] - results[2]).max() < 0.005)
        #expect(results[0].x > 0.4 && results[0].x < 0.55)
    }

    @Test func aWidePhotoOpensAndATooWideOneIsRefused() async throws {
        let gray = CGColor(gray: 0.5, alpha: 1)
        let wide = folder.appending(path: "wide.png"), tooWide = folder.appending(path: "toowide.png")
        try FixtureFiles.flat(at: wide, type: .png, size: PixelSize(width: 16382, height: 40), color: gray, space: CGColorSpace.sRGB)
        try FixtureFiles.flat(at: tooWide, type: .png, size: PixelSize(width: 16400, height: 8), color: gray, space: CGColorSpace.sRGB)
        #expect(try await decoder.decode(wide).source.size == PixelSize(width: 16382, height: 40))
        await #expect(throws: DecodeError.tooLarge(PixelSize(width: 16400, height: 8))) { try await decoder.decode(tooWide) }
    }

    @Test(arguments: ["heic", "jpg", "png", "dng"]) func brokenFilesAreRefused(_ name: String) async throws {
        let broken = folder.appending(path: "broken.\(name)")
        try Data("this is not a photo".utf8).write(to: broken)
        await #expect(throws: DecodeError.unreadable) { try await decoder.decode(broken) }
        await #expect(throws: DecodeError.unreadable) { try await decoder.preview(broken, maxPixel: 200) }
        await #expect(throws: DecodeError.missing) { try await decoder.decode(folder.appending(path: "gone.\(name)")) }
    }

    @Test func aFileCutShortIsRefusedOrOpens() async throws {
        let whole = folder.appending(path: "whole.heic"), cut = folder.appending(path: "cut.heic")
        try FixtureFiles.gainMapPhoto(at: whole, type: .heic)
        let data = try Data(contentsOf: whole)
        try data.prefix(data.count / 3).write(to: cut)
        await #expect(throws: DecodeError.self) { try await decoder.decode(cut) }
    }

    @Test func otherKindsOfFilesAreRefused() async throws {
        let url = folder.appending(path: "animation.gif")
        try FixtureFiles.flat(at: url, type: .gif, size: PixelSize(width: 8, height: 8), color: CGColor(gray: 0, alpha: 1), space: CGColorSpace.sRGB)
        await #expect(throws: DecodeError.unsupported) { try await decoder.decode(url) }
    }

    @Test func previewIsUprightAndFast() async throws {
        let url = folder.appending(path: "big.heic")
        let context = CGContext(data: nil, width: 5712, height: 4284, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.displayP3)!,
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        for index in 0..<200 {
            context.setFillColor(CGColor(gray: CGFloat(index % 9) / 9, alpha: 1))
            context.fill(CGRect(x: index * 97 % 5000, y: index * 61 % 4000, width: 600, height: 400))
        }
        try FixtureFiles.write(context.makeImage()!, to: url, type: .heic, properties: [kCGImageDestinationEmbedThumbnail: true, kCGImagePropertyOrientation: 6])
        // The best of five, as other tests run beside it. Decoding the whole photo would always take longer.
        var times: [Duration] = []
        for _ in 0..<5 {
            let start = ContinuousClock.now, preview = try #require(try await decoder.preview(url, maxPixel: 1200))
            times.append(ContinuousClock.now - start)
            #expect(preview.height > preview.width && max(preview.width, preview.height) <= 1200)
        }
        #expect(times.min()! < .milliseconds(100), "\(times)")
    }

    @Test func metadataIsKept() async throws {
        let url = folder.appending(path: "dated.jpg")
        let context = CGContext(data: nil, width: 60, height: 40, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        try FixtureFiles.write(context.makeImage()!, to: url, type: .jpeg, properties: [
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2026:07:14 18:30:05", kCGImagePropertyExifOffsetTimeOriginal: "+03:00"],
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: "iPhone 17"],
        ])
        let metadata = try await decoder.decode(url).metadata
        #expect((metadata.properties[kCGImagePropertyExifDictionary] as? [CFString: Any])?[kCGImagePropertyExifDateTimeOriginal] as? String == "2026:07:14 18:30:05")
        #expect((metadata.properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any])?[kCGImagePropertyTIFFModel] as? String == "iPhone 17")
    }

    /// ImageIO says that all of these are complete.
    @Test(arguments: [UTType.heic, .jpeg, .png]) func aFileCutShortIsNoticed(type: UTType) async throws {
        let size = PixelSize(width: 900, height: 700), whole = folder.appending(path: "whole.\(type.preferredFilenameExtension!)")
        var pixels = [UInt8](repeating: 255, count: size.width * size.height * 4)
        for index in 0..<size.width * size.height { for channel in 0..<3 { pixels[index * 4 + channel] = UInt8(TestImages.noise(index % size.width, index / size.width, seed: UInt64(channel + 1)) * 255) } }
        let context = pixels.withUnsafeMutableBytes {
            CGContext(data: $0.baseAddress, width: size.width, height: size.height, bitsPerComponent: 8, bytesPerRow: size.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!.makeImage()!
        }
        try FixtureFiles.write(context, to: whole, type: type)
        #expect(try await !decoder.decode(whole).isCutShort)
        let data = try Data(contentsOf: whole)
        for share in [0.4, 0.7, 0.95] {
            let cut = folder.appending(path: "cut\(share).\(type.preferredFilenameExtension!)")
            try data.prefix(Int(Double(data.count) * share)).write(to: cut)
            do {
                let photo = try await decoder.decode(cut)
                #expect(photo.isCutShort, "\(share)")
            } catch {
                #expect(error as? DecodeError == .unreadable, "\(share)")
            }
        }
    }

    /// Without its end it would open as an ordinary photo, and nobody would know.
    @Test(arguments: [98, 90, 70]) func aJPEGCutInsideItsMapIsNoticed(percent: Int) async throws {
        let whole = folder.appending(path: "map.jpg"), cut = folder.appending(path: "cut.jpg")
        try FixtureFiles.gainMapPhoto(at: whole, type: .jpeg)
        let data = try Data(contentsOf: whole)
        try data.prefix(data.count * percent / 100).write(to: cut)
        #expect(try await decoder.decode(cut).isCutShort)
    }

    /// With its directory in front of the pixels, as many apps write it.
    @Test(arguments: [false, true]) func aTIFFCutShortIsNoticed(isBig: Bool) async throws {
        let width = 300, height = 200
        func number<T: FixedWidthInteger>(_ value: T) -> Data { withUnsafeBytes(of: isBig ? value.bigEndian : value.littleEndian) { Data($0) } }
        func short(_ value: UInt16) -> Data { number(value) + Data(count: 2) }
        let strips = 4, rows = height / strips, bytes = width * 3 * rows, tags: [(UInt16, UInt16, UInt32)] = [(256, 3, 1), (257, 3, 1), (258, 3, 3), (259, 3, 1), (262, 3, 1), (273, 4, 4), (277, 3, 1), (278, 3, 1), (279, 4, 4)]
        let extra = 8 + 2 + 12 * tags.count + 4, pixels = extra + 6 + 32
        let values: [UInt16: Data] = [256: short(UInt16(width)), 257: short(UInt16(height)), 258: number(UInt32(extra)), 259: short(1), 262: short(2), 273: number(UInt32(extra + 6)), 277: short(3), 278: short(UInt16(rows)), 279: number(UInt32(extra + 22))]
        var file = Data((isBig ? "MM\0*" : "II*\0").utf8) + number(UInt32(8)) + number(UInt16(tags.count))
        for (tag, type, count) in tags { file += number(tag) + number(type) + number(count) + values[tag]! }
        file += number(UInt32(0))
        for _ in 0..<3 { file += number(UInt16(8)) }
        for strip in 0..<strips { file += number(UInt32(pixels + strip * bytes)) }
        for _ in 0..<strips { file += number(UInt32(bytes)) }
        file += Data(repeating: 128, count: strips * bytes)
        let whole = folder.appending(path: "whole.tiff"), cut = folder.appending(path: "cut.tiff")
        try file.write(to: whole)
        try file.prefix(file.count * 6 / 10).write(to: cut)
        #expect(try await !decoder.decode(whole).isCutShort)
        #expect(try await decoder.decode(cut).isCutShort)
    }

    /// It may be sound, and nobody should throw it away.
    @Test func aFileThatMayNotBeReadIsNotCalledDamaged() async throws {
        let url = folder.appending(path: "mine.png")
        try FixtureFiles.png16(at: url, alpha: false)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: url.path(percentEncoded: false))
        await #expect { try await decoder.decode(url) } throws: { if case DecodeError.failed(let reason) = $0 { reason.contains("permission") } else { false } }
    }

    @Test(arguments: [UTType.heic, .jpeg]) func aPhotoWithItsMapBehindItIsWhole(type: UTType) async throws {
        let url = folder.appending(path: "map.\(type.preferredFilenameExtension!)")
        try FixtureFiles.gainMapPhoto(at: url, type: type)
        #expect(try await !decoder.decode(url).isCutShort)
    }

    /// HDR with no ordinary version in the file.
    @Test(arguments: [true, false]) func pqAndHLGKeepTheirLights(isPQ: Bool) async throws {
        let space = isPQ ? CGColorSpace.itur_2100_PQ : CGColorSpace.itur_2100_HLG
        let linear = CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020)!, url = folder.appending(path: "hdr.png")
        func gray(_ value: CGFloat, _ x: CGFloat) -> CIImage { CIImage(color: CIColor(red: value, green: value, blue: value, colorSpace: linear)!).cropped(to: CGRect(x: x, y: 0, width: 128, height: 128)) }
        try CIContext(options: [.workingFormat: CIFormat.RGBAf, .workingColorSpace: linear])
            .writePNGRepresentation(of: gray(4, 128).composited(over: gray(0.2, 0)), to: url, format: .RGBA16, colorSpace: CGColorSpace(name: space)!)
        let source = try await decoder.decode(url).source
        #expect(source.opensInHDR && source.headroom > 3)
        let stops = try #require(source.gain(at: 0.75, 0.5)), light = source.pixel(192, 64).y
        #expect(light <= 1.001 && light * exp2(stops) > 3, "\(light) and \(stops) stops")
    }

    @Test func aStampTellsPhotosApart() async throws {
        let one = folder.appending(path: "one.png"), other = folder.appending(path: "other.png")
        try FixtureFiles.flat(at: one, type: .png, size: PixelSize(width: 60, height: 40), color: CGColor(gray: 0.5, alpha: 1), space: CGColorSpace.sRGB)
        try FixtureFiles.flat(at: other, type: .png, size: PixelSize(width: 61, height: 40), color: CGColor(gray: 0.5, alpha: 1), space: CGColorSpace.sRGB)
        let stamp = await decoder.stamp(one), otherStamp = await decoder.stamp(other)
        #expect(stamp == PhotoStamp(width: 60, height: 40, date: nil) && otherStamp == PhotoStamp(width: 61, height: 40, date: nil))
        #expect(await decoder.stamp(folder.appending(path: "none.png")) == nil)
    }
}
