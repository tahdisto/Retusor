import CoreImage
import Edits
import Engine
import Foundation
import ImageIO

/// Camera RAW and ProRAW, through the system's decoder with everything it does for looks turned off.
struct RawDecoder {
    let url: URL
    let options: DecodeOptions

    func decode(on canvas: DecodeCanvas) throws -> DecodedPhoto {
        guard let filter = CIRAWFilter(imageURL: url), filter.nativeSize.width > 0 else { throw DecodeError.unreadable }
        let usual = filter.decoderVersion, versions = filter.supportedDecoderVersions
        if let saved = versions.first(where: { $0.rawValue == options.decoderVersion }) { filter.decoderVersion = saved }
        let isProRAW = filter.isLocalToneMapSupported
        let white = WhitePoint(temperature: Double(filter.neutralTemperature), tint: Double(filter.neutralTint))

        filter.boostAmount = 0
        filter.boostShadowAmount = 0
        // Part of how Apple means a ProRAW to look; other files start from what the sensor saw.
        if !(isProRAW && options.localToneMap) { filter.shadowBias = 0 }
        filter.isGamutMappingEnabled = false
        // A ProRAW's own tone map already brings the brightest light under white. Asked for more room, it darkens all the
        // rest to make it.
        filter.extendedDynamicRangeAmount = isProRAW && options.localToneMap ? 0 : 2
        if filter.isLuminanceNoiseReductionSupported { filter.luminanceNoiseReductionAmount = 0 }
        if filter.isColorNoiseReductionSupported { filter.colorNoiseReductionAmount = 0 }
        if filter.isSharpnessSupported { filter.sharpnessAmount = 0 }
        if filter.isContrastSupported { filter.contrastAmount = 0 }
        if filter.isDetailSupported { filter.detailAmount = 0 }
        if filter.isHighlightRecoverySupported { filter.isHighlightRecoveryEnabled = true }
        if filter.isLensCorrectionSupported { filter.isLensCorrectionEnabled = options.lensProfile }
        if isProRAW, !options.localToneMap { filter.localToneMapAmount = 0 }

        var output = filter.outputImage
        if output?.extent.isEmpty ?? true, filter.decoderVersion != usual {
            // The saved version needs files this Mac doesn't have.
            filter.decoderVersion = usual
            output = filter.outputImage
        }
        guard let output, !output.extent.isEmpty, !output.extent.isInfinite else { throw DecodeError.unreadable }
        let size = PixelSize(width: Int(output.extent.width.rounded()), height: Int(output.extent.height.rounded()))
        guard size.longSide <= SourceImage.largestSide else { throw DecodeError.tooLarge(size) }

        let color = try canvas.draw(output, size: size), most = try SourceImage.extremes(color).most
        let image = try SourceImage(color: color, headroom: max(1, most.x, most.y, most.z), encoding: isProRAW && options.localToneMap ? .sceneApple : .sceneNeutral,
                                    asShot: white, toneCurve: isProRAW ? DNGToneCurve.read(url) : nil)
        var photo = DecodedPhoto(source: image, format: isProRAW ? .proRAW : .raw,
                                 metadata: PhotoMetadata(filter.properties as? [CFString: Any] ?? [:], pixelSize: size))
        photo.decoderVersion = filter.decoderVersion.rawValue
        photo.newerDecoder = versions.last.flatMap { $0 == usual || $0 == filter.decoderVersion ? nil : $0.rawValue }
        photo.hasLensProfile = filter.isLensCorrectionSupported
        return photo
    }
}
