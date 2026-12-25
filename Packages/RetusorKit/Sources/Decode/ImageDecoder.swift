import CoreImage
import Edits
import Engine
import Foundation
import ImageIO
import Metal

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
        var bright: CIImage?
        if hasGainMap(index) {
            bright = self.picture(index, [.expandToHDR: true])
        } else if picture.contentHeadroom > 1 {
            // HDR with no ordinary version in the file: the system's own is the starting point. Made from the picture, as
            // asking the file for it gives the same pixels for both.
            bright = picture
            picture = picture.applyingFilter("CIToneMapHeadroom", parameters: ["inputTargetHeadroom": 1.0])
        }
        let headroom = canvas.gainMaps == nil ? 1 : bright?.contentHeadroom ?? 1
        let color: MTLTexture, gain: MTLTexture?
        if let bright, headroom > 1.01, let maker = canvas.gainMaps {
            // Phones save the map at half the photo's size or less.
            let half = PixelSize(width: max(1, size.width / 2), height: max(1, size.height / 2)), plain = picture
            // Each version is decoded from the file when it's drawn, so side by side.
            let drawn = try canvas.together([{ [try canvas.draw(plain, size: size), try canvas.draw(plain, size: half)] }, { [try canvas.draw(bright, size: half)] }])
            color = drawn[0][0]
            gain = try maker.gain(hdr: drawn[1][0], sdr: drawn[0][1])
        } else {
            color = try canvas.draw(picture, size: size)
            gain = nil
        }
        // Many files have the channel with nothing in it.
        let hasAlpha = try properties[kCGImagePropertyHasAlpha] as? Bool ?? false && SourceImage.extremes(color).least.w < 1
        let image = try SourceImage(color: color, gain: gain, headroom: gain == nil ? 1 : headroom, encoding: .display, hasAlpha: hasAlpha)
        return DecodedPhoto(source: image, format: format, metadata: PhotoMetadata(properties, pixelSize: size))
    }

    /// Upright. Made from the image source: straight from a URL, Core Image turns some HEICs without swapping their sides.
    private func picture(_ index: Int, _ options: [CIImageOption: Any] = [:]) -> CIImage? {
        CIImage(cgImageSource: source, index: index, options: options.merging([.applyOrientationProperty: true]) { $1 })
    }

    /// By the list of what's in the file: asking for the map itself would decode it.
    private func hasGainMap(_ index: Int) -> Bool {
        let contents = (CGImageSourceCopyProperties(source, nil) as? [CFString: Any])?[kCGImagePropertyFileContentsDictionary] as? [CFString: Any]
        let images = contents?[kCGImagePropertyImages] as? [[CFString: Any]] ?? []
        guard images.indices.contains(index) else { return false }
        return (images[index][kCGImagePropertyAuxiliaryData] as? [[CFString: Any]] ?? []).contains {
            [kCGImageAuxiliaryDataTypeHDRGainMap as String, kCGImageAuxiliaryDataTypeISOGainMap as String].contains($0[kCGImagePropertyAuxiliaryDataType] as? String)
        }
    }
}
