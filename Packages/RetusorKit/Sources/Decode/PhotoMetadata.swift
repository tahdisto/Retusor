import Edits
import Foundation
import ImageIO

/// Everything the file says about the photo, kept so that export works when the file is gone.
public struct PhotoMetadata: @unchecked Sendable {
    /// ImageIO's dictionaries: EXIF, TIFF, GPS and the maker's own.
    public let properties: [CFString: Any]
    public let captureDate: Date?
    /// Upright.
    public let pixelSize: PixelSize

    init(_ properties: [CFString: Any], pixelSize: PixelSize) {
        self.properties = properties
        self.pixelSize = pixelSize
        let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any]
        captureDate = (exif?[kCGImagePropertyExifDateTimeOriginal] as? String).flatMap { text in
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            if let offset = exif?[kCGImagePropertyExifOffsetTimeOriginal] as? String {
                formatter.dateFormat = "yyyy:MM:dd HH:mm:ssxxx"
                if let date = formatter.date(from: text + offset) { return date }
            }
            formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
            return formatter.date(from: text)
        }
    }

    /// The size of a photo once it's upright, from ImageIO's properties.
    static func uprightSize(_ properties: [CFString: Any]) -> PixelSize? {
        guard let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0 else { return nil }
        let isTurned = (properties[kCGImagePropertyOrientation] as? Int ?? 1) > 4
        return isTurned ? PixelSize(width: height, height: width) : PixelSize(width: width, height: height)
    }
}
