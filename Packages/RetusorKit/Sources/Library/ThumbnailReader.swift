import CoreGraphics
import CoreVideo
import Edits
import Foundation
import IOSurface
import ImageIO

/// A small picture, ready to be put on screen: a layer takes the surface as it is.
public struct ThumbnailPicture: @unchecked Sendable {
    /// Display P3, 8 bits.
    public let surface: IOSurface
    public let size: PixelSize
    /// Something to look at until a better one is there.
    public let isDraft: Bool

    public func with(isDraft: Bool) -> Self { Self(surface: surface, size: size, isDraft: isDraft) }
}

/// Small pictures of photo files. Blocks for up to a tenth of a second, so not to be called on Swift's own threads.
public enum ThumbnailReader {
    /// The long side, in pixels.
    public static let side = 512
    /// Of a thumbnail saved in the file that's good enough for the grid.
    private static let leastEmbedded = 320

    private static let space = CGColorSpace(name: CGColorSpace.displayP3)!

    /// The one saved in the file. Nil if there's none, or for a RAW, whose is as large as a photo.
    public static func embedded(_ url: URL) -> ThumbnailPicture? {
        guard !PhotoTypes.isRaw(url.lastPathComponent), let source = source(url) else { return nil }
        let index = CGImageSourceGetPrimaryImageIndex(source)
        // Both have to be said: with a size and without them, ImageIO decodes the whole photo.
        guard let image = image(source, index, [kCGImageSourceCreateThumbnailFromImageIfAbsent: false, kCGImageSourceCreateThumbnailFromImageAlways: false]) else { return nil }
        var isDraft = max(image.width, image.height) < leastEmbedded
        if let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
           let width = properties[kCGImagePropertyPixelWidth] as? Double, let height = properties[kCGImagePropertyPixelHeight] as? Double {
            // Some cameras add black bars.
            let isTurned = (properties[kCGImagePropertyOrientation] as? Int ?? 1) > 4, shape = isTurned ? height / width : width / height
            isDraft = isDraft || abs(Double(image.width) / Double(image.height) / shape - 1) > 0.02
        }
        return picture(image, isDraft: isDraft)
    }

    /// Made from the photo, or for a RAW from the preview in it.
    public static func decoded(_ url: URL) -> ThumbnailPicture? {
        guard let source = source(url) else { return nil }
        let index = CGImageSourceGetPrimaryImageIndex(source)
        var options: [CFString: Any] = PhotoTypes.isRaw(url.lastPathComponent) ? [kCGImageSourceCreateThumbnailFromImageIfAbsent: true] : [kCGImageSourceCreateThumbnailFromImageAlways: true]
        guard var image = image(source, index, options) else { return nil }
        if image.contentHeadroom > 1 {
            options[kCGImageSourceDecodeRequest] = kCGImageSourceDecodeToSDR
            image = self.image(source, index, options) ?? image
        }
        return picture(image, isDraft: false)
    }

    /// On white where it's transparent.
    public static func picture(_ image: CGImage, isDraft: Bool) -> ThumbnailPicture? {
        let size = PixelSize(width: image.width, height: image.height), area = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        guard let surface = IOSurface(properties: [.width: size.width, .height: size.height, .bytesPerElement: 4, .pixelFormat: kCVPixelFormatType_32BGRA]) else { return nil }
        surface.lock(options: [], seed: nil)
        defer { surface.unlock(options: [], seed: nil) }
        guard let canvas = CGContext(data: surface.baseAddress, width: size.width, height: size.height, bitsPerComponent: 8, bytesPerRow: surface.bytesPerRow, space: space,
                                     bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        canvas.setFillColor(CGColor(gray: 1, alpha: 1))
        canvas.fill(area)
        canvas.draw(image, in: area)
        // Or its colors would be taken for the screen's own.
        if let list = space.copyPropertyList() { IOSurfaceSetValue(surface, kIOSurfaceColorSpace, list) }
        return ThumbnailPicture(surface: surface, size: size, isDraft: isDraft)
    }

    private static func source(_ url: URL) -> CGImageSource? { CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) }

    private static func image(_ source: CGImageSource, _ index: Int, _ options: [CFString: Any]) -> CGImage? {
        let all = options.merging([kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: side]) { $1 }
        return CGImageSourceCreateThumbnailAtIndex(source, index, all as CFDictionary)
    }
}
