import CoreGraphics
import Edits
import Film
import Foundation
import Metal

/// The color of a light: Kelvin, and how far it leans to green (negative) or magenta (positive).
public struct WhitePoint: Codable, Hashable, Sendable {
    public var temperature: Double
    public var tint: Double

    public init(temperature: Double, tint: Double) {
        self.temperature = temperature
        self.tint = tint
    }
}

/// A photo as decoded, on the GPU. It never changes: retouched, it's another one.
public final class SourceImage: @unchecked Sendable {
    public enum Encoding: Sendable {
        /// Already rendered for a screen, as HEIC, JPEG and PNG are: white is 1.
        case display
        /// Light as it was in front of the camera, from a RAW.
        case sceneNeutral
        /// The same, to be shown the way Photos shows a ProRAW.
        case sceneApple
    }

    public let id = UUID()
    /// The photo as decoded that this one is a version of. Nil for that one itself.
    public let untouched: SourceImage?
    /// The same for every version of a photo.
    public var photo: UUID { (untouched ?? self).id }
    /// Linear Rec.2020 multiplied by alpha, upright, with mipmaps.
    public let color: MTLTexture
    /// log2 of HDR over SDR, upright, with mipmaps. It may be smaller than `color`.
    public let gain: MTLTexture?
    /// The same for red, green and blue apart, where the HDR version has other colors and not only more light.
    public let colorGain: MTLTexture?
    /// How far above white the HDR version goes, 1 when there's none.
    public let headroom: Float
    public let encoding: Encoding
    /// RAW only.
    public let asShot: WhitePoint?
    /// What a ProRAW says it should be shown with: 64 values for tones 0…1 whose square roots are evenly spaced.
    public let toneCurve: [Float]?
    public let hasAlpha: Bool
    /// What the light is multiplied by before it exposes a film, so that gray is as it's seen without one.
    public let filmLift: Float

    public var size: PixelSize { PixelSize(width: color.width, height: color.height) }

    /// As bright as the camera could tell. With a gain map the picture itself ends at white.
    var most: Float { encoding == .display || gain != nil ? 1 : headroom }

    /// What a ProRAW without a curve of its own is shown with.
    public static let usualCurve = ToneCurves.apple
    /// How much light a curve adds to what it shows as middle gray.
    public static func lift(for curve: [Float]) -> Float { Float(0.18 / ToneCurves.light(0.18, under: curve)) }

    /// Phones save photos with a gain map, and show them with it.
    public var opensInHDR: Bool { encoding == .display && gain != nil && headroom > 1 }
    /// Paper has a white of its own, and so has a slide on a light table.
    public func isHDR(_ settings: EditSettings) -> Bool { FilmCatalog.shared.film(for: settings.film) == nil && isHDR(settings.hdr) }
    /// `choice` is the person's, nil when there's none.
    public func isHDR(_ choice: Bool?) -> Bool { choice ?? opensInHDR }

    public init(color: MTLTexture, gain: MTLTexture? = nil, colorGain: MTLTexture? = nil, headroom: Float = 1, encoding: Encoding, asShot: WhitePoint? = nil,
                toneCurve: [Float]? = nil, hasAlpha: Bool = false, filmLift: Float? = nil, queue: MTLCommandQueue? = nil) throws {
        precondition(toneCurve?.count ?? ToneCurves.apple.count == ToneCurves.apple.count)
        untouched = nil
        self.color = color
        self.gain = gain
        self.colorGain = colorGain
        self.headroom = max(1, headroom)
        self.encoding = encoding
        self.asShot = asShot
        self.toneCurve = toneCurve
        self.hasAlpha = hasAlpha
        self.filmLift = filmLift ?? (encoding == .sceneApple ? Self.lift(for: toneCurve ?? ToneCurves.apple) : 1)
        guard let queue = queue ?? color.device.makeCommandQueue(), let commands = queue.makeCommandBuffer(),
              let blit = commands.makeBlitCommandEncoder() else { throw EngineError.allocation }
        for texture in [color, gain, colorGain].compactMap(\.self) where texture.mipmapLevelCount > 1 { blit.generateMipmaps(for: texture) }
        blit.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        if let error = commands.error { throw EngineError.failed(error.localizedDescription) }
    }

    /// The same photo with other pixels, whose mipmaps are made already.
    public init(retouching other: SourceImage, color: MTLTexture, gain: MTLTexture?, colorGain: MTLTexture?) {
        untouched = other.untouched ?? other
        (self.color, self.gain, self.colorGain) = (color, gain, colorGain)
        (headroom, encoding, asShot, toneCurve, hasAlpha, filmLift) = (other.headroom, other.encoding, other.asShot, other.toneCurve, other.hasAlpha, other.filmLift)
    }

    /// From numbers in memory: four for each pixel of `pixels`, one for each of `gain`.
    public convenience init(device: MTLDevice, size: PixelSize, pixels: [Float16], gain: [Float16]? = nil, gainSize: PixelSize? = nil,
                            headroom: Float = 1, encoding: Encoding, asShot: WhitePoint? = nil, hasAlpha: Bool = false) throws {
        let color = try Self.makeTexture(device, size, .rgba16Float)
        pixels.withUnsafeBytes {
            color.replace(region: MTLRegionMake2D(0, 0, size.width, size.height), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: size.width * 8)
        }
        let gainTexture = try gain.map { gain in
            let gainSize = gainSize ?? size
            let texture = try Self.makeTexture(device, gainSize, .r16Float)
            gain.withUnsafeBytes {
                texture.replace(region: MTLRegionMake2D(0, 0, gainSize.width, gainSize.height), mipmapLevel: 0, withBytes: $0.baseAddress!,
                                bytesPerRow: gainSize.width * 2)
            }
            return texture
        }
        try self.init(color: color, gain: gainTexture, headroom: headroom, encoding: encoding, asShot: asShot, hasAlpha: hasAlpha)
    }

    /// An empty texture of the kind a source needs, to be filled by a decoder.
    public static func makeTexture(_ device: MTLDevice, _ size: PixelSize, _ format: MTLPixelFormat) throws -> MTLTexture {
        guard size.width > 0, size.height > 0, size.longSide <= GPU.largestSide else {
            throw EngineError.tooLarge(width: size.width, height: size.height)
        }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: size.width, height: size.height, mipmapped: true)
        descriptor.usage = [.shaderRead, .shaderWrite, .renderTarget]
        descriptor.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: descriptor) else { throw EngineError.allocation }
        return texture
    }
}

extension SourceImage {
    /// The mean color of a small square, alpha divided out. Nil off the photo or where it's clear.
    public func average(around point: CGPoint, radius: Int) -> SIMD3<Float>? {
        let left = max(0, Int(point.x.rounded(.down)) - radius), top = max(0, Int(point.y.rounded(.down)) - radius)
        let right = min(size.width, Int(point.x.rounded(.down)) + radius + 1), bottom = min(size.height, Int(point.y.rounded(.down)) + radius + 1)
        guard left < right, top < bottom else { return nil }
        let width = right - left, height = bottom - top
        var pixels = [SIMD4<Float16>](repeating: .zero, count: width * height)
        pixels.withUnsafeMutableBytes {
            color.getBytes($0.baseAddress!, bytesPerRow: width * 8, from: MTLRegionMake2D(left, top, width, height), mipmapLevel: 0)
        }
        let sum = pixels.reduce(SIMD4<Float>.zero) { $0 + SIMD4<Float>($1) }
        return sum.w > 0 ? SIMD3(sum.x, sum.y, sum.z) / sum.w : nil
    }
}
