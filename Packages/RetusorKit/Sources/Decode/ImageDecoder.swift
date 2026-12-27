import CoreImage
import Edits
import Engine
import Foundation
import ImageIO
import Metal
import os

/// HEIC, JPEG, PNG, TIFF and WebP: pictures already made for a screen.
struct ImageDecoder {
    let source: CGImageSource
    let format: PhotoFormat

    func decode(on canvas: DecodeCanvas) throws -> DecodedPhoto {
        let index = CGImageSourceGetPrimaryImageIndex(source)
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
              let size = PhotoMetadata.uprightSize(properties) else { throw DecodeError.unreadable }
        guard size.longSide <= SourceImage.largestSide else { throw DecodeError.tooLarge(size) }
        // A file cut short still has its header; ImageIO only finds out when asked for the pixels.
        guard CGImageSourceGetStatusAtIndex(source, index) == .statusComplete else { throw DecodeError.unreadable }
        guard var picture = picture(index), !picture.extent.isEmpty else { throw DecodeError.unreadable }
        let hasMap = hasGainMap(index), isHDR = !hasMap && picture.contentHeadroom > 1
        // HDR with no ordinary version in the file: the system's own is the starting point. Made from the picture, as
        // asking the file for it gives the same pixels for both.
        let whole = picture
        if isHDR { picture = whole.applyingFilter("CIToneMapHeadroom", parameters: ["inputTargetHeadroom": 1.0]) }
        let color: MTLTexture
        var map: GainMap?, headroom: Float = 1
        if hasMap || isHDR, let maker = canvas.gainMaps {
            // Phones save the map at half the photo's size or less.
            let half = PixelSize(width: max(1, size.width / 2), height: max(1, size.height / 2)), plain = picture
            // Each version is decoded from the file, partly when it's asked for and partly when it's drawn, so side by side.
            let brightness = OSAllocatedUnfairLock(initialState: Float(1))
            let drawn = try canvas.together([{ [try canvas.draw(plain, size: size), try canvas.draw(plain, size: half)] }, {
                guard let bright = isHDR ? whole : self.picture(index, [.expandToHDR: true]), bright.contentHeadroom > 1.01 else { return [] }
                brightness.withLock { $0 = bright.contentHeadroom }
                return [try canvas.draw(bright, size: half)]
            }])
            color = drawn[0][0]
            if let bright = drawn[1].first {
                map = try maker.gain(hdr: bright, sdr: drawn[0][1])
                headroom = brightness.withLock { $0 }
            }
        } else {
            color = try canvas.draw(picture, size: size)
        }
        // Many files have the channel with nothing in it.
        let hasAlpha = try properties[kCGImagePropertyHasAlpha] as? Bool ?? false && SourceImage.extremes(color).least.w < 1
        let image = try SourceImage(color: color, gain: map?.gain, colorGain: map?.color, headroom: headroom, encoding: .display, hasAlpha: hasAlpha)
        return DecodedPhoto(source: image, format: format, metadata: PhotoMetadata(properties))
    }

    /// Upright. Made from the image source: straight from a URL, Core Image turns some HEICs without swapping their sides.
    private func picture(_ index: Int, _ options: [CIImageOption: Any] = [:]) -> CIImage? {
        CIImage(cgImageSource: source, index: index, options: options.merging([.applyOrientationProperty: true]) { $1 })
    }

    /// By the list of what's in the file: asking for the map itself would decode it. `PhotoHeader` in Library does the same, so
    /// that the grid and the open photo agree.
    private func hasGainMap(_ index: Int) -> Bool {
        let contents = (CGImageSourceCopyProperties(source, nil) as? [CFString: Any])?[kCGImagePropertyFileContentsDictionary] as? [CFString: Any]
        let images = contents?[kCGImagePropertyImages] as? [[CFString: Any]] ?? []
        let image = images.first { $0[kCGImagePropertyImageIndex] as? Int == index }
        return (image?[kCGImagePropertyAuxiliaryData] as? [[CFString: Any]] ?? []).contains {
            [kCGImageAuxiliaryDataTypeHDRGainMap as String, kCGImageAuxiliaryDataTypeISOGainMap as String].contains($0[kCGImagePropertyAuxiliaryDataType] as? String)
        }
    }
}
