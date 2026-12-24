import CoreImage
import Decode
import Edits
import Engine
import Foundation
import ImageIO
import Metal

/// Writes a finished photo to a file, from what's in memory: the original isn't read again.
public actor PhotoExporter {
    /// Pixels on a side of the pieces the picture is rendered in, so a large one doesn't hold up the screen.
    private static let tile = 2048
    private static let linear = CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020)!

    private let renderer: Renderer
    private let device: MTLDevice
    private let queue: MTLCommandQueue?
    private let context: CIContext

    public init(renderer: Renderer, device: MTLDevice) {
        self.renderer = renderer
        self.device = device
        queue = device.makeCommandQueue()
        context = CIContext(mtlDevice: device, options: [.workingFormat: CIFormat.RGBAh, .workingColorSpace: Self.linear, .cacheIntermediates: false])
    }

    /// `progress` goes from 0 to 1. Without `replacing`, a file that's there already is left alone.
    public func export(_ photo: DecodedPhoto, settings: EditSettings, options: ExportOptions, to url: URL,
                       replacing: Bool = false, progress: @Sendable (Double) -> Void = { _ in }) async throws {
        guard replacing || !exists(url) else { throw ExportError.exists }
        let picture = try await render(photo.source, settings) { progress($0 * 0.8) }
        try Task.checkCancellation()
        let image = try encoded(picture, options)
        try Task.checkCancellation()
        progress(0.9)
        try write(image, metadata: Self.metadata(photo.metadata, options, image), options, to: url, replacing: replacing)
        progress(1)
    }

    /// The whole picture in linear Rec.2020, alpha not multiplied in.
    private func render(_ source: SourceImage, _ settings: EditSettings, progress: (Double) -> Void) async throws -> MTLTexture {
        let size = renderer.outputSize(settings, source: source)
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: size.width, height: size.height, mipmapped: false)
        descriptor.usage = [.shaderRead]
        descriptor.storageMode = .private
        guard let queue, let picture = device.makeTexture(descriptor: descriptor) else { throw EngineError.allocation }
        let columns = (size.width + Self.tile - 1) / Self.tile, rows = (size.height + Self.tile - 1) / Self.tile
        for index in 0..<columns * rows {
            try Task.checkCancellation()
            let x = index % columns * Self.tile, y = index / columns * Self.tile
            let width = min(Self.tile, size.width - x), height = min(Self.tile, size.height - y)
            var request = RenderRequest(settings: settings, region: CGRect(x: x, y: y, width: width, height: height), scale: 1)
            request.caches = false
            let frame = try await renderer.render(request, source: source)
            guard let commands = queue.makeCommandBuffer(), let encoder = commands.makeBlitCommandEncoder() else { throw EngineError.allocation }
            encoder.copy(from: frame.texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(), sourceSize: MTLSize(width: width, height: height, depth: 1),
                         to: picture, destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin(x: x, y: y, z: 0))
            encoder.endEncoding()
            commands.commit()
            await commands.completed()
            withExtendedLifetime(frame) {}
            if let error = commands.error { throw EngineError.failed(error.localizedDescription) }
            progress(Double(index + 1) / Double(columns * rows))
        }
        return picture
    }

    /// At its final size, in the file's color space and depth.
    private func encoded(_ picture: MTLTexture, _ options: ExportOptions) throws -> CGImage {
        let full = CGRect(x: 0, y: 0, width: picture.width, height: picture.height), longSide = max(picture.width, picture.height)
        // Metal counts rows from the top, Core Image from the bottom.
        guard var image = CIImage(mtlTexture: picture, options: [.colorSpace: Self.linear])?.oriented(.downMirrored).premultiplyingAlpha() else { throw EngineError.allocation }
        var bounds = full
        if let wanted = options.longSide, wanted > 0, wanted < longSide {
            let scale = Double(wanted) / Double(longSide)
            bounds.size = CGSize(width: max(1, (full.width * scale).rounded()), height: max(1, (full.height * scale).rounded()))
            // Past the edges the picture goes on, or they'd fade out.
            image = image.clampedToExtent().applyingFilter("CILanczosScaleTransform", parameters: [
                kCIInputScaleKey: bounds.height / full.height, kCIInputAspectRatioKey: (bounds.width / full.width) / (bounds.height / full.height),
            ]).cropped(to: bounds)
        }
        if !options.format.keepsTransparency { image = image.composited(over: CIImage(color: .white).cropped(to: bounds)) }
        let depth: CIFormat = options.format == .tiff || options.format == .heic ? .RGBA16 : .RGBA8
        guard let result = context.createCGImage(image, from: bounds, format: depth, colorSpace: options.profile.space) else { throw EngineError.allocation }
        // One that's solid is written without the channel.
        return options.format.keepsTransparency ? result : Self.opaque(result)
    }

    private static func opaque(_ image: CGImage) -> CGImage {
        let info = CGBitmapInfo(rawValue: image.bitmapInfo.rawValue & ~CGBitmapInfo.alphaInfoMask.rawValue | CGImageAlphaInfo.noneSkipLast.rawValue)
        guard let provider = image.dataProvider, let space = image.colorSpace else { return image }
        return CGImage(width: image.width, height: image.height, bitsPerComponent: image.bitsPerComponent, bitsPerPixel: image.bitsPerPixel, bytesPerRow: image.bytesPerRow,
                       space: space, bitmapInfo: info, provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) ?? image
    }

    // MARK: Metadata

    private static func metadata(_ metadata: PhotoMetadata, _ options: ExportOptions, _ image: CGImage) -> [CFString: Any] {
        guard options.keepsMetadata else { return [kCGImagePropertyOrientation: 1] }
        var result: [CFString: Any] = [kCGImagePropertyOrientation: 1]
        let kept = [kCGImagePropertyExifDictionary, kCGImagePropertyExifAuxDictionary, kCGImagePropertyTIFFDictionary, kCGImagePropertyIPTCDictionary,
                    kCGImagePropertyMakerAppleDictionary, kCGImagePropertyGPSDictionary]
        for key in kept { result[key] = metadata.properties[key] }

        // What was true of the original's pixels only.
        var exif = result[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        exif[kCGImagePropertyExifPixelXDimension] = image.width
        exif[kCGImagePropertyExifPixelYDimension] = image.height
        exif[kCGImagePropertyExifColorSpace] = nil
        exif[kCGImagePropertyExifCompressedBitsPerPixel] = nil
        result[kCGImagePropertyExifDictionary] = exif
        var tiff = result[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        tiff[kCGImagePropertyTIFFOrientation] = 1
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
    private func write(_ image: CGImage, metadata: [CFString: Any], _ options: ExportOptions, to url: URL, replacing: Bool) throws {
        let files = FileManager.default
        do {
            let folder = try files.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: url, create: true)
            defer { try? files.removeItem(at: folder) }
            let draft = folder.appending(path: url.lastPathComponent, directoryHint: .notDirectory)
            guard let destination = CGImageDestinationCreateWithURL(draft as CFURL, options.format.type.identifier as CFString, 1, nil) else { throw CocoaError(.fileWriteUnknown) }
            var properties = metadata
            if options.format.hasQuality { properties[kCGImageDestinationLossyCompressionQuality] = min(1, max(0, options.quality)) }
            if options.format == .tiff {
                var tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
                tiff[kCGImagePropertyTIFFCompression] = 5 // LZW
                properties[kCGImagePropertyTIFFDictionary] = tiff
            }
            CGImageDestinationAddImage(destination, image, properties as CFDictionary)
            guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
            if replacing, exists(url) {
                _ = try files.replaceItemAt(url, withItemAt: draft)
            } else {
                try files.moveItem(at: draft, to: url)
            }
        } catch CocoaError.fileWriteFileExists {
            throw ExportError.exists
        } catch {
            throw ExportError.cannotWrite(error.localizedDescription)
        }
    }
}
