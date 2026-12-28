import CoreImage
import Decode
import Edits
import Engine
import Foundation
import ImageIO
import Metal
import Retouch

/// Writes a finished photo to a file, from what's in memory: the original isn't read again.
public actor PhotoExporter {
    /// Pixels on a side of the pieces the picture is rendered in, so a large one doesn't hold up the screen.
    private static let tile = 2048

    /// Lays strokes over the photo, for the screen as well.
    public nonisolated let retoucher: Retoucher
    private let renderer: Renderer
    private let device: MTLDevice
    private let queue: MTLCommandQueue?
    private let context: CIContext

    public init(renderer: Renderer, device: MTLDevice, retoucher: Retoucher) {
        self.retoucher = retoucher
        self.renderer = renderer
        self.device = device
        queue = device.makeCommandQueue()
        context = CIContext(mtlDevice: device, options: [.workingFormat: CIFormat.RGBAh, .workingColorSpace: CIImage.engineSpace, .cacheIntermediates: false])
    }

    /// `livePhotoIdentifier` ties the still of a Live Photo to its video.
    /// `seed` is the photo's own number, for the grain on screen. `progress` goes from 0 to 1. Without `replacing`, a file that's there already is left alone.
    public func export(_ photo: DecodedPhoto, settings: EditSettings, options: ExportOptions, to url: URL,
                       replacing: Bool = false, seed: UInt32 = 0, livePhotoIdentifier: String? = nil, progress: @Sendable (Double) -> Void = { _ in }) async throws {
        guard replacing || !exists(url) else { throw ExportError.exists }
        // From the settings, whatever is on screen: a stroke may still be on its way there.
        let source = try await retoucher.retouched(photo.source, settings.retouch.strokes).source
        let isHDR = photo.source.isHDR(settings) && options.format.keepsHDR, share = isHDR ? 0.4 : 0.8
        let size = options.size(of: renderer.outputSize(settings, source: photo.source))
        let picture = try finished(await render(source, settings, size: size, peak: 1, seed: seed) { progress($0 * share) }, options)
        let bright = isHDR ? try finished(await render(source, settings, size: size, peak: RenderRequest.brightest, seed: seed) { progress(share + $0 * share) }, options) : nil
        try Task.checkCancellation()
        var metadata = Self.metadata(photo.metadata, options, size)
        // Of a photo that isn't live, the old one would tie it to a video that isn't there.
        var maker = metadata[kCGImagePropertyMakerAppleDictionary] as? [String: Any] ?? [:]
        maker["17"] = livePhotoIdentifier
        metadata[kCGImagePropertyMakerAppleDictionary] = maker.isEmpty ? nil : maker
        try write(to: url, replacing: replacing) { draft in
            if let bright {
                if options.format == .jpeg {
                    // Left out, Core Image says that it's sRGB whatever the profile.
                    var exif = metadata[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
                    exif[kCGImagePropertyExifColorSpace] = options.profile == .sRGB ? 1 : 65535
                    metadata[kCGImagePropertyExifDictionary] = exif
                }
                try writeHDR(picture.settingProperties(metadata), bright: bright, options, to: draft)
            } else {
                try writeOrdinary(encoded(picture, options, hasAlpha: photo.source.hasAlpha || settings.cutout != nil), metadata, options, to: draft)
            }
            try Task.checkCancellation()
            progress(0.95)
        }
        progress(1)
    }

    /// For the video of a Live Photo, with a renderer of its own: the open photo's would forget what it has worked out.
    public nonisolated func videoLook(_ photo: DecodedPhoto, settings: EditSettings, seed: UInt32) throws -> VideoLook {
        try VideoLook(renderer: Renderer(device: device), device: device, photo: photo, settings: settings, seed: seed)
    }

    /// The whole picture in linear Rec.2020, alpha not multiplied in. A smaller one is drawn small by the engine, as on
    /// screen, rather than made small afterwards.
    private func render(_ source: SourceImage, _ settings: EditSettings, size: PixelSize, peak: Double, seed: UInt32, progress: (Double) -> Void) async throws -> MTLTexture {
        let scale = min(1, Double(size.longSide) / Double(renderer.outputSize(settings, source: source).longSide))
        guard let queue else { throw EngineError.allocation }
        let picture = try FrameCopy.texture(device, size)
        let columns = (size.width + Self.tile - 1) / Self.tile, rows = (size.height + Self.tile - 1) / Self.tile
        for index in 0..<columns * rows {
            try Task.checkCancellation()
            let x = index % columns * Self.tile, y = index / columns * Self.tile
            let width = min(Self.tile, size.width - x), height = min(Self.tile, size.height - y)
            let region = CGRect(x: Double(x) / scale, y: Double(y) / scale, width: Double(width) / scale, height: Double(height) / scale)
            var request = RenderRequest(settings: settings, region: region, scale: scale)
            request.caching = .none
            request.peak = peak
            request.seed = seed
            let frame = try await renderer.render(request, source: source)
            try await FrameCopy.copy(frame, PixelSize(width: width, height: height), to: picture, x: x, y: y, on: queue)
            progress(Double(index + 1) / Double(columns * rows))
        }
        return picture
    }

    /// On white where the format has no transparency.
    private func finished(_ picture: MTLTexture, _ options: ExportOptions) throws -> CIImage {
        guard let image = CIImage.drawn(picture) else { throw EngineError.allocation }
        return options.format.keepsTransparency ? image : image.composited(over: CIImage(color: .white).cropped(to: image.extent))
    }

    /// In the file's color space and depth.
    private func encoded(_ image: CIImage, _ options: ExportOptions, hasAlpha: Bool) throws -> CGImage {
        let depth: CIFormat = options.format == .tiff || options.format == .heic ? .RGBA16 : .RGBA8
        guard let result = context.createCGImage(image, from: image.extent, format: depth, colorSpace: options.profile.space) else { throw EngineError.allocation }
        // One that's solid is written without the channel.
        return options.format.keepsTransparency && hasAlpha ? result : Self.opaque(result)
    }

    private static func opaque(_ image: CGImage) -> CGImage {
        let info = CGBitmapInfo(rawValue: image.bitmapInfo.rawValue & ~CGBitmapInfo.alphaInfoMask.rawValue | CGImageAlphaInfo.noneSkipLast.rawValue)
        guard let provider = image.dataProvider, let space = image.colorSpace else { return image }
        return CGImage(width: image.width, height: image.height, bitsPerComponent: image.bitsPerComponent, bitsPerPixel: image.bitsPerPixel, bytesPerRow: image.bytesPerRow,
                       space: space, bitmapInfo: info, provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) ?? image
    }

    // MARK: Metadata

    private static func metadata(_ metadata: PhotoMetadata, _ options: ExportOptions, _ size: PixelSize) -> [CFString: Any] {
        guard options.keepsMetadata else { return [kCGImagePropertyOrientation: 1] }
        var result: [CFString: Any] = [kCGImagePropertyOrientation: 1]
        let kept = [kCGImagePropertyExifDictionary, kCGImagePropertyExifAuxDictionary, kCGImagePropertyTIFFDictionary, kCGImagePropertyIPTCDictionary,
                    kCGImagePropertyMakerAppleDictionary, kCGImagePropertyGPSDictionary]
        for key in kept + [kCGImagePropertyDPIWidth, kCGImagePropertyDPIHeight] { result[key] = metadata.properties[key] }

        // What was true of the original's pixels only.
        var exif = result[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        exif[kCGImagePropertyExifPixelXDimension] = size.width
        exif[kCGImagePropertyExifPixelYDimension] = size.height
        exif[kCGImagePropertyExifColorSpace] = nil
        for key in [kCGImagePropertyExifCompressedBitsPerPixel, kCGImagePropertyExifSubjectArea, kCGImagePropertyExifSubjectLocation,
                    kCGImagePropertyExifFocalPlaneXResolution, kCGImagePropertyExifFocalPlaneYResolution, kCGImagePropertyExifFocalPlaneResolutionUnit] { exif[key] = nil }
        result[kCGImagePropertyExifDictionary] = exif
        var tiff = result[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        tiff[kCGImagePropertyTIFFOrientation] = 1
        if let across = metadata.properties[kCGImagePropertyDPIWidth], let down = metadata.properties[kCGImagePropertyDPIHeight] {
            // Core Image looks for them only here. 2 is for inches.
            (tiff[kCGImagePropertyTIFFXResolution], tiff[kCGImagePropertyTIFFYResolution], tiff[kCGImagePropertyTIFFResolutionUnit]) = (across, down, 2)
        }
        // A PNG has fields of its own for these two.
        let png = metadata.properties[kCGImagePropertyPNGDictionary] as? [CFString: Any]
        tiff[kCGImagePropertyTIFFArtist] = tiff[kCGImagePropertyTIFFArtist] ?? png?[kCGImagePropertyPNGAuthor]
        tiff[kCGImagePropertyTIFFSoftware] = tiff[kCGImagePropertyTIFFSoftware] ?? png?[kCGImagePropertyPNGSoftware]
        for key in [kCGImagePropertyTIFFCompression, kCGImagePropertyTIFFPhotometricInterpretation, kCGImagePropertyTIFFTileWidth, kCGImagePropertyTIFFTileLength] { tiff[key] = nil }
        result[kCGImagePropertyTIFFDictionary] = tiff

        if !options.keepsLocation {
            result[kCGImagePropertyGPSDictionary] = nil
            var iptc = result[kCGImagePropertyIPTCDictionary] as? [CFString: Any] ?? [:]
            for key in [kCGImagePropertyIPTCCity, kCGImagePropertyIPTCSubLocation, kCGImagePropertyIPTCProvinceState, kCGImagePropertyIPTCCountryPrimaryLocationCode,
                        kCGImagePropertyIPTCCountryPrimaryLocationName, kCGImagePropertyIPTCContentLocationCode, kCGImagePropertyIPTCContentLocationName] { iptc[key] = nil }
            result[kCGImagePropertyIPTCDictionary] = iptc.isEmpty ? nil : iptc
        }
        return result
    }

    // MARK: Files

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) }

    /// Beside its destination first, then into place, so a failure leaves no half of a file.
    private func write(to url: URL, replacing: Bool, _ writeDraft: (URL) throws -> Void) throws {
        let files = FileManager.default, place = url.deletingLastPathComponent()
        // The system would say that the file isn't there, which is why it's being written.
        guard exists(place) else { throw ExportError.folderGone(place.lastPathComponent) }
        do {
            let folder = try files.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: url, create: true)
            defer { try? files.removeItem(at: folder) }
            let draft = folder.appending(path: url.lastPathComponent, directoryHint: .notDirectory)
            try writeDraft(draft)
            if replacing, exists(url) {
                _ = try files.replaceItemAt(url, withItemAt: draft)
            } else {
                try files.moveItem(at: draft, to: url)
            }
        } catch let error as CancellationError {
            throw error
        } catch let error as EngineError {
            // Not the file's fault.
            throw error
        } catch CocoaError.fileWriteFileExists {
            throw ExportError.exists
        } catch {
            throw exists(place) ? Self.told(error) : ExportError.folderGone(place.lastPathComponent)
        }
    }

    /// The system wraps the reason up in one or more others.
    static func told(_ error: any Error) -> ExportError {
        var next: NSError? = error as NSError
        while let one = next {
            if one.domain == NSCocoaErrorDomain && one.code == CocoaError.fileWriteOutOfSpace.rawValue || one.domain == NSPOSIXErrorDomain && [ENOSPC, EDQUOT].contains(Int32(one.code)) { return .noSpace }
            next = one.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return .cannotWrite(error.localizedDescription)
    }

    private func writeOrdinary(_ image: CGImage, _ metadata: [CFString: Any], _ options: ExportOptions, to url: URL) throws {
        // In memory first: written straight to a full disk, a file is cut short and nothing says so. Except for TIFF, which
        // does say, and is so large that a copy in memory would be felt.
        let data = options.format == .tiff ? nil : NSMutableData(), type = options.format.type.identifier as CFString
        guard let destination = data.map({ CGImageDestinationCreateWithData($0, type, 1, nil) }) ?? CGImageDestinationCreateWithURL(url as CFURL, type, 1, nil) else { throw CocoaError(.fileWriteUnknown) }
        var properties = metadata
        if options.format.hasQuality { properties[kCGImageDestinationLossyCompressionQuality] = min(1, max(0, options.quality)) }
        if options.format == .tiff {
            var tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
            // None: LZW takes six times as long to save a tenth of a 16-bit photo.
            tiff[kCGImagePropertyTIFFCompression] = 1
            properties[kCGImagePropertyTIFFDictionary] = tiff
        }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw Self.unfinished(url, needs: image.bytesPerRow * image.height, available: try? url.deletingLastPathComponent().resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity)
        }
        try (data as Data?)?.write(to: url)
    }

    /// ImageIO only says that it couldn't. A TIFF is large enough to be the one that fills a disk.
    static func unfinished(_ url: URL, needs bytes: Int, available: Int?) -> CocoaError {
        guard let available, available < bytes else { return CocoaError(.fileWriteUnknown) }
        return CocoaError(.fileWriteOutOfSpace, userInfo: [NSFilePathErrorKey: url.path(percentEncoded: false)])
    }

    /// The ordinary picture, and a map of how much brighter each part of it is in HDR. An app that knows nothing of the
    /// map shows the picture.
    private func writeHDR(_ image: CIImage, bright: CIImage, _ options: ExportOptions, to url: URL) throws {
        // A map for each channel: the ordinary picture has paled bright colors, and one for all couldn't bring them back.
        let settings: [CIImageRepresentationOption: Any] = [.hdrImage: bright, .hdrGainMapAsRGB: true, CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): min(1, max(0, options.quality))]
        let data = options.format == .heic ? try context.heif10Representation(of: image, colorSpace: options.profile.space, options: settings)
            : context.jpegRepresentation(of: image, colorSpace: options.profile.space, options: settings)
        guard let data else { throw CocoaError(.fileWriteUnknown) }
        try data.write(to: url)
    }
}
