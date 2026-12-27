import Edits
import Foundation
import ImageIO

/// Everything the file says about the photo, kept so that export works when the file is gone.
public struct PhotoMetadata: @unchecked Sendable {
    /// ImageIO's dictionaries: EXIF, TIFF, GPS and the maker's own.
    public let properties: [CFString: Any]

    init(_ properties: [CFString: Any]) { self.properties = properties }

    /// The size of a photo once it's upright, from ImageIO's properties.
    static func uprightSize(_ properties: [CFString: Any]) -> PixelSize? {
        guard let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0 else { return nil }
        let isTurned = (properties[kCGImagePropertyOrientation] as? Int ?? 1) > 4
        return isTurned ? PixelSize(width: height, height: width) : PixelSize(width: width, height: height)
    }
}
