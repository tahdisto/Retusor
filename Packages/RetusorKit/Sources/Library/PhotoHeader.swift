import Edits
import Foundation
import ImageIO

/// What a file says about its photo, without decoding it.
public struct PhotoHeader: Codable, Equatable, Sendable {
    public var taken: Date?
    /// Upright.
    public var size: PixelSize?
    public var isHDR = false
    /// 1 since every kind of HDR is known. Headers kept by earlier versions have none.
    private var format: Int? = Self.currentFormat
    private static let currentFormat = 1
    /// To be read again when the file is there. Until then it's better than nothing.
    var isOld: Bool { format != Self.currentFormat }

    /// Nil if it can't be read, as while it's still being copied.
    public static func read(_ url: URL) -> PhotoHeader? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let index = CGImageSourceGetPrimaryImageIndex(source)
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int else { return nil }
        let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any], isTurned = (properties[kCGImagePropertyOrientation] as? Int ?? 1) > 4
        var header = PhotoHeader()
        header.size = isTurned ? PixelSize(width: height, height: width) : PixelSize(width: width, height: height)
        header.taken = (exif?[kCGImagePropertyExifDateTimeOriginal] as? String).flatMap { date($0, offset: exif?[kCGImagePropertyExifOffsetTimeOriginal] as? String) }
        // Or by itself, as `ImageDecoder` sees by its color space.
        let profile = properties[kCGImagePropertyProfileName] as? String ?? ""
        header.isHDR = hasGainMap(source, index) || profile.hasSuffix(" PQ") || profile.hasSuffix(" HLG")
        return header
    }

    /// By the list of what's in the file: asking for the map itself would decode it.
    /// As `ImageDecoder` in Decode does it.
    private static func hasGainMap(_ source: CGImageSource, _ index: Int) -> Bool {
        let contents = (CGImageSourceCopyProperties(source, nil) as? [CFString: Any])?[kCGImagePropertyFileContentsDictionary] as? [CFString: Any]
        let images = contents?[kCGImagePropertyImages] as? [[CFString: Any]] ?? []
        let image = images.first { $0[kCGImagePropertyImageIndex] as? Int == index }
        return (image?[kCGImagePropertyAuxiliaryData] as? [[CFString: Any]] ?? []).contains {
            [kCGImageAuxiliaryDataTypeHDRGainMap as String, kCGImageAuxiliaryDataTypeISOGainMap as String].contains($0[kCGImagePropertyAuxiliaryDataType] as? String)
        }
    }

    /// From "2026:05:01 10:00:00" and "+02:00"; without an offset, in this Mac's time zone. By hand, as formatters take
    /// twenty times as long.
    static func date(_ text: String, offset: String?) -> Date? {
        let numbers = text.split { $0 == ":" || $0 == " " }.compactMap { Int32($0) }
        guard numbers.count == 6, numbers[0] > 1800, (1...12).contains(numbers[1]), (1...31).contains(numbers[2]) else { return nil }
        var parts = tm()
        (parts.tm_year, parts.tm_mon, parts.tm_mday) = (numbers[0] - 1900, numbers[1] - 1, numbers[2])
        (parts.tm_hour, parts.tm_min, parts.tm_sec) = (numbers[3], numbers[4], numbers[5])
        let there = Double(timegm(&parts))
        if let offset, offset.count == 6, let hours = Int(offset.prefix(3)), let minutes = Int(offset.suffix(2)) {
            return Date(timeIntervalSince1970: there - Double(hours * 3600 + (offset.hasPrefix("-") ? -minutes : minutes) * 60))
        }
        let zone = TimeZone.current, guess = Date(timeIntervalSince1970: there - Double(zone.secondsFromGMT()))
        return Date(timeIntervalSince1970: there - Double(zone.secondsFromGMT(for: guess)))
    }
}
