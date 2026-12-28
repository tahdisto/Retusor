import CoreImage
import Edits
import Engine
import Foundation
import ImageIO
import Metal
import UniformTypeIdentifiers
import os

public enum PhotoFormat: Sendable {
    case heic, jpeg, png, tiff, webp, proRAW, raw

    /// Light as the sensor saw it, with white balance still open.
    public var isRaw: Bool { self == .proRAW || self == .raw }
}

/// Choices made while a RAW is decoded. Changing one decodes the photo again.
public struct DecodeOptions: Hashable, Sendable {
    /// The version the photo was first edited with, so it goes on looking the same.
    public var decoderVersion: String?
    public var lensProfile: Bool
    /// The map in a ProRAW that brightens and darkens its areas, as Photos shows it.
    public var localToneMap: Bool

    /// Finds out how much brighter than white a ProRAW's lights are. Other RAW files have them anyway.
    public var hdr: Bool

    public init(decoderVersion: String? = nil, lensProfile: Bool = true, localToneMap: Bool = true, hdr: Bool = false) {
        self.hdr = hdr
        self.decoderVersion = decoderVersion
        self.lensProfile = lensProfile
        self.localToneMap = localToneMap
    }
}

public struct DecodedPhoto: Sendable {
    public let source: SourceImage
    public let format: PhotoFormat
    public let metadata: PhotoMetadata
    /// RAW only: the version used, and a newer one that could be if Apple's files for it were on this Mac.
    public var decoderVersion: String?
    public var newerDecoder: String?
    public var hasLensProfile = false
    /// The end of the file is missing, and with it a part of the picture.
    public var isCutShort = false
}

/// Turns photo files into linear light. The files are only read.
public actor PhotoDecoder {
    private let canvas: DecodeCanvas
    /// Photos decoded so far, for tests.
    public private(set) var decodes = 0

    public init(device: MTLDevice) { canvas = DecodeCanvas(device: device, makesGainMaps: true) }

    /// The preview saved in the file, or a small copy when there's none. Upright. Doesn't wait for a photo being decoded. Nil for a
    /// RAW without one: making it would take longer than reading the photo itself.
    public nonisolated func preview(_ url: URL, maxPixel: Int) async throws -> CGImage? {
        let (source, type) = try Self.open(url)
        if type.conforms(to: .rawImage), Self.hasNoPreview(url) { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageIfAbsent: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: maxPixel]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, CGImageSourceGetPrimaryImageIndex(source), options as CFDictionary) else { throw DecodeError.unreadable }
        return image
    }

    /// A DNG begins with its preview. If it begins with what the sensor saw, it has none, which ImageIO doesn't tell.
    private static func hasNoPreview(_ url: URL) -> Bool {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe), let kind = TIFFDirectory(data)?.numbers(262)?.first else { return false }
        // The colors of the sensor's filters, one after the other, or worked out for each pixel.
        return kind == 32803 || kind == 34892
    }

    /// Cancelled while others are still being decoded, it isn't begun.
    public func decode(_ url: URL, options: DecodeOptions = .init()) async throws -> DecodedPhoto {
        try Task.checkCancellation()
        decodes += 1
        let (source, type) = try Self.open(url)
        if type.conforms(to: .rawImage) { return try RawDecoder(url: url, options: options).decode(on: canvas) }
        let format: PhotoFormat = switch type {
        case .heic, .heif: .heic
        case .jpeg: .jpeg
        case .png: .png
        case .tiff: .tiff
        case .webP: .webp
        default: throw DecodeError.unsupported
        }
        var photo = try ImageDecoder(source: source, format: format).decode(on: canvas)
        photo.isCutShort = FileEnd.isMissing(url, type: type)
        return photo
    }

    /// Read from the file's header.
    public nonisolated func stamp(_ url: URL) async -> PhotoStamp? {
        guard let properties = Self.header(url), let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return PhotoStamp(width: width, height: height, date: (properties[kCGImagePropertyExifDictionary] as? [CFString: Any])?[kCGImagePropertyExifDateTimeOriginal] as? String)
    }

    /// The light a RAW was taken in, without decoding it. Nil for other files, which don't say.
    public nonisolated func asShot(of url: URL) async -> WhitePoint? {
        guard let (_, type) = try? Self.open(url), type.conforms(to: .rawImage), let filter = CIRAWFilter(imageURL: url), filter.nativeSize.width > 0 else { return nil }
        return WhitePoint(temperature: Double(filter.neutralTemperature), tint: Double(filter.neutralTint))
    }

    /// Upright, read from the file's header.
    public nonisolated func size(of url: URL) async -> PixelSize? {
        Self.header(url).flatMap(PhotoMetadata.uprightSize)
    }

    /// Gets Apple's files for the newest RAW decoder this photo can use. The app's only use of the network, and only
    /// when the person asks.
    public func downloadNewerDecoder(for url: URL) async throws {
        guard let filter = CIRAWFilter(imageURL: url), let newest = filter.supportedDecoderVersions.last else { throw DecodeError.unreadable }
        filter.decoderVersion = newest
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
            _ = filter.downloadResources(timeout: 600) { error in
                if let error { done.resume(throwing: error) } else { done.resume() }
            }
        }
    }

    private static func header(_ url: URL) -> [CFString: Any]? {
        guard let (source, _) = try? open(url) else { return nil }
        return CGImageSourceCopyPropertiesAtIndex(source, CGImageSourceGetPrimaryImageIndex(source), nil) as? [CFString: Any]
    }

    private static func open(_ url: URL) throws -> (CGImageSource, UTType) {
        guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else { throw DecodeError.missing }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let type = CGImageSourceGetType(source).flatMap({ UTType($0 as String) }), CGImageSourceGetCount(source) > 0 else {
            // It doesn't say why. The file may be sound, and only not for this person, or out of reach.
            do { _ = try Data(contentsOf: url, options: .mappedIfSafe) } catch { throw DecodeError.failed(error.localizedDescription) }
            throw DecodeError.unreadable
        }
        return (source, type)
    }
}

/// Turns frames of a video into what the engine reads.
public final class FrameDecoder: @unchecked Sendable {
    private let canvas: DecodeCanvas

    public init(device: MTLDevice) { canvas = DecodeCanvas(device: device, makesGainMaps: false) }

    /// `asShot` is the photo's, whose white balance may be given in kelvins.
    public func source(_ image: CIImage, asShot: WhitePoint?) throws -> SourceImage {
        let plain = image.contentHeadroom > 1 ? image.applyingFilter("CIToneMapHeadroom", parameters: ["inputTargetHeadroom": 1.0]) : image
        let size = PixelSize(width: Int(image.extent.width.rounded()), height: Int(image.extent.height.rounded()))
        guard size.width > 0, size.height > 0 else { throw DecodeError.unreadable }
        return try SourceImage(color: canvas.draw(plain, size: size), encoding: .display, asShot: asShot, queue: canvas.queue)
    }
}

/// Core Image set up to draw into the engine's textures: linear Rec.2020, half floats, nothing clipped.
final class DecodeCanvas {
    let device: MTLDevice
    /// For what's done with each picture once it's drawn. A video has thirty of them a second.
    let queue: MTLCommandQueue?
    let gainMaps: GainMapMaker?
    private let context: CIContext

    init(device: MTLDevice, makesGainMaps: Bool) {
        self.device = device
        queue = device.makeCommandQueue()
        context = CIContext(mtlDevice: device, options: [.workingFormat: CIFormat.RGBAh, .workingColorSpace: CIImage.engineSpace, .cacheIntermediates: false])
        gainMaps = makesGainMaps ? try? GainMapMaker(device: device) : nil
    }

    /// Runs each on a thread of its own and waits for all.
    func together(_ work: [() throws -> [MTLTexture]]) throws -> [[MTLTexture]] {
        nonisolated(unsafe) let work = work
        let results = OSAllocatedUnfairLock(uncheckedState: [Int: Result<[MTLTexture], any Error>]())
        DispatchQueue.concurrentPerform(iterations: work.count) { index in
            let result = Result { try work[index]() }
            results.withLockUnchecked { $0[index] = result }
        }
        return try results.withLockUnchecked { all in try work.indices.map { try all[$0]!.get() } }
    }

    /// `image` at `size`, its first row at the top.
    func draw(_ image: CIImage, size: PixelSize) throws -> MTLTexture {
        let texture = try SourceImage.makeTexture(device, size, .rgba16Float)
        let target = CIRenderDestination(mtlTexture: texture, commandBuffer: nil)
        target.colorSpace = CIImage.engineSpace
        target.isFlipped = true
        target.isClamped = false
        target.isDithered = false
        target.alphaMode = .premultiplied
        let extent = image.extent
        let placed = image.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY)
            .concatenating(CGAffineTransform(scaleX: Double(size.width) / extent.width, y: Double(size.height) / extent.height)))
        do {
            _ = try context.startTask(toRender: placed, from: CGRect(origin: .zero, size: size.cgSize), to: target, at: .zero).waitUntilCompleted()
        } catch {
            throw DecodeError.failed(error.localizedDescription)
        }
        return texture
    }
}
