import CoreImage
import Edits
import Engine
import Foundation
import ImageIO
import Metal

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
        var gain: MTLTexture?, headroom = max(1, most.x, most.y, most.z)
        if isProRAW, options.localToneMap, options.hdr {
            filter.extendedDynamicRangeAmount = 2
            if let bright = filter.outputImage, let map = try Self.gain(bright, over: output, size: size, on: canvas) {
                gain = map
                headroom = try exp2(max(0, SourceImage.extremes(map).most.x))
            }
        }
        let image = try SourceImage(color: color, gain: gain, headroom: headroom, encoding: isProRAW && options.localToneMap ? .sceneApple : .sceneNeutral,
                                    asShot: white, toneCurve: isProRAW ? DNGToneCurve.read(url) : nil)
        var photo = DecodedPhoto(source: image, format: isProRAW ? .proRAW : .raw,
                                 metadata: PhotoMetadata(filter.properties as? [CFString: Any] ?? [:], pixelSize: size))
        photo.decoderVersion = filter.decoderVersion.rawValue
        photo.newerDecoder = versions.last.flatMap { $0 == usual || $0 == filter.decoderVersion ? nil : $0.rawValue }
        photo.hasLensProfile = filter.isLensCorrectionSupported
        return photo
    }

    /// How many stops the extended version adds. The system makes all of it darker to have room for the lights, so it's
    /// brought back up to where the tones below white agree.
    private static func gain(_ bright: CIImage, over plain: CIImage, size: PixelSize, on canvas: DecodeCanvas) throws -> MTLTexture? {
        guard let maker = canvas.gainMaps else { return nil }
        func small(_ part: Int) -> PixelSize { PixelSize(width: max(1, size.width / part), height: max(1, size.height / part)) }
        func greens(_ image: CIImage) throws -> [Float] {
            let texture = try canvas.draw(image, size: small(16)), width = texture.width, height = texture.height
            var pixels = [SIMD4<Float16>](repeating: .zero, count: width * height)
            pixels.withUnsafeMutableBytes { texture.getBytes($0.baseAddress!, bytesPerRow: width * 8, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0) }
            return pixels.map { Float($0.y) }
        }
        let ratios = try zip(greens(plain), greens(bright)).filter { (0.05...0.3).contains($0.0) && $0.1 > 0 }.map { $0.0 / $0.1 }.sorted()
        let lift = CGFloat(ratios.isEmpty ? 1 : ratios[ratios.count / 2])
        let lifted = bright.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: lift, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: lift, z: 0, w: 0), "inputBVector": CIVector(x: 0, y: 0, z: lift, w: 0),
        ])
        return try maker.gain(hdr: canvas.draw(lifted, size: small(2)), sdr: canvas.draw(plain, size: small(2))).gain
    }
}
