import CoreGraphics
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
        var keepsTransparency: Bool { self == .tiff || self == .png }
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
}

public enum ExportError: Error, Equatable {
    /// With the system's reason.
    case cannotWrite(String)
    /// There's a file by that name, and nobody said to replace it.
    case exists
    /// The destination is the photo itself, which is never written to.
    case isOriginal
}
