import Compression
import CoreGraphics
import Foundation

/// Painted with the brush of a mask. Places and sizes of masks are in units: the photo's long side has 10,000 of them, so they
/// mean the same on a small preview and on another photo of this shape. They count from the top left of the upright photo
/// before any crop.
public struct MaskStroke: Hashable, Sendable {
    public static let diameters: ClosedRange<Double> = 2...40000

    /// Where the middle of the brush went. One point for a click.
    public let points: [CGPoint]
    public let diameter: Double
    /// The part of the brush, from its middle, that has all its strength: 0…100. Toward the edge it fades out.
    public let hardness: Double
    /// Takes away from the mask instead of adding to it.
    public let isErasing: Bool

    public init(points: [CGPoint], diameter: Double, hardness: Double, isErasing: Bool = false) {
        self.points = points.map { CGPoint(x: StrokePath.tenths($0.x), y: StrokePath.tenths($0.y)) }
        self.diameter = StrokePath.tenths(diameter)
        self.hardness = hardness.rounded()
        self.isErasing = isErasing
    }

    var isUsable: Bool { !points.isEmpty && points.allSatisfy { $0.x.isFinite && $0.y.isFinite } && Self.diameters.contains(diameter) && (0...100).contains(hardness) }
}

extension MaskStroke: Codable {
    private enum Key: String, CodingKey { case path, diameter, hardness, erases }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: Key.self)
        guard let points = StrokePath.points(try values.decode(String.self, forKey: .path)) else {
            throw DecodingError.dataCorruptedError(forKey: .path, in: values, debugDescription: "Not a list of points")
        }
        self.init(points: points, diameter: try values.decode(Double.self, forKey: .diameter), hardness: try values.decode(Double.self, forKey: .hardness),
                  isErasing: try values.decodeIfPresent(Bool.self, forKey: .erases) ?? false)
    }

    public func encode(to encoder: any Encoder) throws {
        var values = encoder.container(keyedBy: Key.self)
        try values.encode(StrokePath.text(points), forKey: .path)
        try values.encode(diameter, forKey: .diameter)
        try values.encode(hardness, forKey: .hardness)
        if isErasing { try values.encode(true, forKey: .erases) }
    }
}

/// A gradient: all of the mask at `full` and beyond, none of it at `none` and beyond.
public struct MaskLine: Codable, Hashable, Sendable {
    public var full, none: CGPoint
    public init(full: CGPoint, none: CGPoint) { (self.full, self.none) = (full, none) }

    var isUsable: Bool { [full.x, full.y, none.x, none.y].allSatisfy { $0.isFinite && abs($0) < 1e6 } && hypot(full.x - none.x, full.y - none.y) >= 1 }
}

public struct MaskEllipse: Codable, Hashable, Sendable {
    public var center: CGPoint
    public var radii: CGSize
    /// Clockwise, in degrees.
    public var angle: Double
    /// The part of the way from the edge to the middle over which it fades in: 0…100.
    public var feather: Double
    public static let usualFeather = 50.0
    public init(center: CGPoint, radii: CGSize, angle: Double = 0, feather: Double = usualFeather) { (self.center, self.radii, self.angle, self.feather) = (center, radii, angle, feather) }

    var isUsable: Bool {
        [center.x, center.y, radii.width, radii.height, angle].allSatisfy { $0.isFinite && abs($0) < 1e6 } && radii.width >= 1 && radii.height >= 1 && (0...100).contains(feather)
    }
}

/// What macOS found in the photo, as a small picture: another version of macOS might find something else in an old photo.
public struct FoundMask: Hashable, Sendable {
    public enum Kind: Codable, Hashable, Sendable {
        case subject
        /// Counted from the left.
        case person(Int)
        /// Several of them.
        case people
    }

    /// Of the pictures that are kept. Stretched over 12 MP, no pixel is off by a tenth.
    public static let longSide = 1536

    public let kind: Kind
    public let size: PixelSize
    /// One byte for each pixel, row by row from the top, compressed without loss.
    public let data: Data

    public init?(kind: Kind, size: PixelSize, weights: [UInt8]) {
        guard Self.isPossible(size), weights.count == size.width * size.height else { return nil }
        // Noise gets a little larger.
        let room = weights.count + weights.count / 8 + 4096
        let packed = [UInt8](unsafeUninitializedCapacity: room) { buffer, count in count = compression_encode_buffer(buffer.baseAddress!, room, weights, weights.count, nil, COMPRESSION_LZMA) }
        guard !packed.isEmpty else { return nil }
        (self.kind, self.size, data) = (kind, size, Data(packed))
    }

    /// Nil if the picture is damaged.
    public func weights() -> [UInt8]? {
        let count = size.width * size.height
        // Room for one more, to tell a longer one.
        let weights = data.withUnsafeBytes { packed in
            [UInt8](unsafeUninitializedCapacity: count + 1) { buffer, used in
                used = packed.isEmpty ? 0 : compression_decode_buffer(buffer.baseAddress!, count + 1, packed.bindMemory(to: UInt8.self).baseAddress!, packed.count, nil, COMPRESSION_LZMA)
            }
        }
        return weights.count == count ? weights : nil
    }

    private static func isPossible(_ size: PixelSize) -> Bool { (1...4096).contains(size.width) && (1...4096).contains(size.height) }
}

extension FoundMask: Codable {
    private enum Key: String, CodingKey { case kind, size, data }

    /// Looked into here and never again: the settings are gone over at every step of a slider, and unpacking takes long.
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: Key.self)
        (kind, size, data) = (try values.decode(Kind.self, forKey: .kind), try values.decode(PixelSize.self, forKey: .size), try values.decode(Data.self, forKey: .data))
        guard Self.isPossible(size), weights() != nil else { throw DecodingError.dataCorruptedError(forKey: .data, in: values, debugDescription: "Not a picture of this size") }
    }
}

public enum MaskShape: Codable, Hashable, Sendable {
    /// Only what's painted.
    case none
    case linear(MaskLine), radial(MaskEllipse), found(FoundMask)

    var isUsable: Bool {
        switch self {
        case .none, .found: true
        case .linear(let line): line.isUsable
        case .radial(let ellipse): ellipse.isUsable
        }
    }
}

/// What a mask adds to the sliders of the whole photo.
public struct MaskChanges: SettingGroup {
    /// Stops of linear light.
    public var exposure = 0.0
    public var contrast = 0.0
    public var highlights = 0.0
    public var shadows = 0.0
    public var whites = 0.0
    public var blacks = 0.0
    /// From the white balance of the whole photo.
    public var temperature = 0.0
    public var tint = 0.0
    public var vibrance = 0.0
    public var saturation = 0.0
    public var texture = 0.0
    public var clarity = 0.0
    public var dehaze = 0.0
    /// Below zero it takes away from the sharpening of the whole photo.
    public var sharpness = 0.0

    public init() {}

    public static let fields: [SettingField<Self>] = [
        .init(\.exposure, -5...5),
        .init(\.contrast, SettingRange.tone),
        .init(\.highlights, SettingRange.tone),
        .init(\.shadows, SettingRange.tone),
        .init(\.whites, SettingRange.tone),
        .init(\.blacks, SettingRange.tone),
        .init(\.temperature, SettingRange.tone),
        .init(\.tint, SettingRange.tone),
        .init(\.vibrance, SettingRange.tone),
        .init(\.saturation, SettingRange.tone),
        .init(\.texture, SettingRange.tone),
        .init(\.clarity, SettingRange.tone),
        .init(\.dehaze, SettingRange.tone),
        .init(\.sharpness, SettingRange.tone),
    ]
}

/// A part of the photo with changes of its own.
public struct Mask: Codable, Hashable, Sendable, Identifiable {
    /// Its own among the photo's masks.
    public let id: Int
    public var isOn = true
    public var shape: MaskShape
    /// Of the shape alone: the strokes lie over it as they are.
    public var isInverted = false
    /// In the order they were painted.
    public var strokes: [MaskStroke] = []
    public var changes = MaskChanges()

    public init(id: Int, shape: MaskShape = .none) { (self.id, self.shape) = (id, shape) }

    /// Turns it into everything it isn't. What's painted afterwards still adds to it.
    public mutating func invert() {
        isInverted.toggle()
        strokes = strokes.map { MaskStroke(points: $0.points, diameter: $0.diameter, hardness: $0.hardness, isErasing: !$0.isErasing) }
    }

    /// Whether the photo looks different with it.
    public var acts: Bool { isOn && changes != MaskChanges() }

    var isUsable: Bool { (0..<1_000_000_000).contains(id) && shape.isUsable }
}

public struct MaskSettings: SettingGroup {
    /// More would be too slow on film.
    public static let most = 8
    /// How many units the photo's long side has.
    public static let longSide = 10_000.0

    public var masks: [Mask] = []

    public init() {}

    public static let fields: [SettingField<Self>] = []
    /// For the next mask.
    public var nextID: Int { (masks.map(\.id).max() ?? 0) + 1 }

    /// Left alone when there's nothing to repair, which is at every step of every slider.
    public mutating func repair() {
        var known = Set<Int>()
        if masks.count <= Self.most, masks.allSatisfy({ $0.isUsable && known.insert($0.id).inserted && $0.strokes.allSatisfy(\.isUsable) && $0.changes == $0.changes.normalized() }) { return }
        known = []
        masks = Array(masks.filter { $0.isUsable && known.insert($0.id).inserted }.prefix(Self.most))
        for index in masks.indices {
            masks[index].strokes.removeAll { !$0.isUsable }
            masks[index].changes = masks[index].changes.normalized()
        }
    }
}

/// A mask that can't be read takes nothing else with it.
extension MaskSettings {
    private enum Key: String, CodingKey { case masks }
    private struct Readable: Decodable {
        let mask: Mask?
        init(from decoder: any Decoder) { mask = try? Mask(from: decoder) }
    }

    public init(from decoder: any Decoder) throws { masks = try decoder.container(keyedBy: Key.self).decode([Readable].self, forKey: .masks).compactMap(\.mask) }
}
