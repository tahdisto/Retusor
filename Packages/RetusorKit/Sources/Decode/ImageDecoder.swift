import CoreImage
import Edits
import Engine
import Foundation
import ImageIO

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
        guard CGImageSourceGetStatusAtIndex(source, index) == .statusComplete,
              var picture = picture(index), !picture.extent.isEmpty else { throw DecodeError.unreadable }

        var bright: CIImage?
        if hasGainMap(index) {
            bright = self.picture(index, [.expandToHDR: true])
        } else if picture.contentHeadroom > 1 {
            // HDR with no ordinary version in the file: the system's own is the starting point. Made from the picture, as
            // asking the file for it gives the same pixels for both.
            bright = picture
            picture = picture.applyingFilter("CIToneMapHeadroom", parameters: ["inputTargetHeadroom": 1.0])
        }
        let color = try canvas.draw(picture, size: size)
        var gain: MTLTexture?, headroom: Float = 1
        if let bright, bright.contentHeadroom > 1.01, let maker = canvas.gainMaps {
            // Phones save the map at half the photo's size or less.
            let half = PixelSize(width: max(1, size.width / 2), height: max(1, size.height / 2))
            gain = try maker.gain(hdr: canvas.draw(bright, size: half), sdr: canvas.draw(picture, size: half))
            headroom = bright.contentHeadroom
        }
        // Many files have the channel with nothing in it.
        let hasAlpha = try properties[kCGImagePropertyHasAlpha] as? Bool ?? false && SourceImage.extremes(color).least.w < 1
        let image = try SourceImage(color: color, gain: gain, headroom: headroom, encoding: .display, hasAlpha: hasAlpha)
        return DecodedPhoto(source: image, format: format, metadata: PhotoMetadata(properties, pixelSize: size))
    }

    /// Upright. Made from the image source: straight from a URL, Core Image turns some HEICs without swapping their sides.
    private func picture(_ index: Int, _ options: [CIImageOption: Any] = [:]) -> CIImage? {
        CIImage(cgImageSource: source, index: index, options: options.merging([.applyOrientationProperty: true]) { $1 })
    }

    private func hasGainMap(_ index: Int) -> Bool {
        [kCGImageAuxiliaryDataTypeHDRGainMap, kCGImageAuxiliaryDataTypeISOGainMap].contains {
            CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, index, $0) != nil
        }
    }
}
