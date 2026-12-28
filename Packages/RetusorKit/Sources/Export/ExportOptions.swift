import CoreGraphics
import Edits
import Foundation
import UniformTypeIdentifiers

public struct ExportOptions: Codable, Equatable, Sendable {
    public enum Format: String, Codable, CaseIterable, Sendable {
        /// 8, 10, 16 and 8 bits a channel.
        case jpeg, heic, tiff, png

        public var type: UTType {
            switch self {
            case .jpeg: .jpeg
            case .heic: .heic
            case .tiff: .tiff
            case .png: .png
            }
        }

        public var fileExtension: String {
            switch self {
            case .jpeg: "jpg"
            case .heic: "heic"
            case .tiff: "tiff"
            case .png: "png"
            }
        }

        public var hasQuality: Bool { self == .jpeg || self == .heic }
        /// With a gain map beside the ordinary picture.
        public var keepsHDR: Bool { self == .jpeg || self == .heic }
        public var keepsTransparency: Bool { self == .tiff || self == .png }
    }

    public enum Profile: String, Codable, CaseIterable, Sendable {
        case sRGB, displayP3, adobeRGB

        var space: CGColorSpace {
            let name = switch self {
            case .sRGB: CGColorSpace.sRGB
            case .displayP3: CGColorSpace.displayP3
            case .adobeRGB: CGColorSpace.adobeRGB1998
            }
            return CGColorSpace(name: name)!
        }
    }

    public var format: Format
    /// 0…1, for JPEG and HEIC.
    public var quality: Double
    /// In pixels. Nil, or more than the photo has, leaves its size.
    public var longSide: Int?
    public var profile: Profile
    /// Camera, date, keywords and the rest of what the file says about the photo.
    public var keepsMetadata: Bool
    /// Where it was taken, as part of that.
    public var keepsLocation: Bool

    public init(format: Format = .jpeg, quality: Double = 0.9, longSide: Int? = nil, profile: Profile = .displayP3,
                keepsMetadata: Bool = true, keepsLocation: Bool = true) {
        self.format = format
        self.quality = quality
        self.longSide = longSide
        self.profile = profile
        self.keepsMetadata = keepsMetadata
        self.keepsLocation = keepsLocation
    }

    /// For a photo in Apple Photos: all of it, whatever is chosen for files.
    public static func library(_ type: UTType) -> ExportOptions { ExportOptions(format: type.conforms(to: .heic) ? .heic : .jpeg) }

    /// The file's, for a finished picture of this size.
    public func size(of picture: PixelSize) -> PixelSize {
        let whole = max(picture.width, picture.height)
        guard let longSide, longSide > 0, longSide < whole else { return picture }
        let scale = Double(longSide) / Double(whole)
        return PixelSize(width: max(1, Int((Double(picture.width) * scale).rounded())), height: max(1, Int((Double(picture.height) * scale).rounded())))
    }

    /// What to call the file, by the photo's name.
    public func fileName(for photo: String) -> String {
        let name = (photo as NSString).deletingPathExtension, result = "\(name).\(format.fileExtension)"
        // Beside a RAW, a JPEG or HEIC of the same name is taken for the camera's own and shown as one photo with it.
        let isRaw = UTType(filenameExtension: (photo as NSString).pathExtension)?.conforms(to: .rawImage) == true
        return result.caseInsensitiveCompare(photo) == .orderedSame || (isRaw && (format == .jpeg || format == .heic)) ? "\(name) Edited.\(format.fileExtension)" : result
    }

    /// The same name with the first number that makes it one that isn't taken.
    public static func freeName(_ name: String, isTaken: (String) -> Bool) -> String {
        guard isTaken(name) else { return name }
        let base = (name as NSString).deletingPathExtension, ending = (name as NSString).pathExtension
        var number = 2
        while isTaken("\(base)-\(number).\(ending)") { number += 1 }
        return "\(base)-\(number).\(ending)"
    }
}

public enum ExportError: Error, Equatable {
    /// With the system's reason.
    case cannotWrite(String)
    case noSpace
    /// With its name. It was moved or deleted, or its disk is gone.
    case folderGone(String)
    /// There's a file by that name, and nobody said to replace it.
    case exists
    /// The destination is the photo itself, which is never written to.
    case isOriginal
    /// Another photo is being written.
    case busy
    /// None is open just now.
    case noPhoto
}
