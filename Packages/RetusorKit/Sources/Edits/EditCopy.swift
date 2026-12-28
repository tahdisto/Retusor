import CoreGraphics

/// Edits on their way from one photo to others. The groups in it take the place of theirs, also those with nothing in them:
/// the photos then look alike, whatever was done to them before.
public struct EditCopy: Codable, Hashable, Sendable {
    public private(set) var groups: Set<EditGroup>
    /// The other groups are at their defaults.
    public private(set) var settings: EditSettings
    /// The white balance for photos that don't know their light: how much warmer than it was. Nil if that can't be told.
    public private(set) var shift: WhiteBalance?
    /// Of the photo it's from, upright. For the crop, masks and strokes. Not written down: presets have none of them.
    public private(set) var size: PixelSize?

    public init(_ settings: EditSettings, groups: Set<EditGroup>, shift: WhiteBalance? = nil, size: PixelSize? = nil) {
        (self.groups, self.settings, self.size) = (groups, EditSettings(), size)
        for group in groups { self.settings.take(group, from: settings) }
        if groups.contains(.whiteBalance) { self.shift = shift }
        // Halation and grain go by the format too. Without the film it's only theirs.
        if !groups.isDisjoint(with: [.halation, .grain]) { self.settings.film.format = settings.film.format }
    }

    /// Whether there's anything in it but defaults.
    public var isEmpty: Bool { groups.allSatisfy { !$0.isChanged(in: settings) } }

    /// `old` with these in the place of its own. `isRaw`: whether the photo knows the light it was taken in.
    public func applied(to old: EditSettings, isRaw: Bool, size target: PixelSize? = nil) -> EditSettings {
        var new = old
        for group in groups.subtracting([.whiteBalance, .crop, .masks, .retouch, .background]) { new.take(group, from: settings) }
        if groups.contains(.whiteBalance) {
            switch settings.color.whiteBalance {
            // The same light on both, or none that's known.
            case .kelvin where !isRaw: if let shift { new.color.whiteBalance = shift }
            case let balance: new.color.whiteBalance = balance
            }
        }
        if groups.contains(.crop) { new.geometry = if let size, let target { settings.geometry.moved(from: size, to: target) } else { settings.geometry } }
        if groups.contains(.masks), leavesMasksOut(on: target) != .all {
            let going = settings.masks.masks.filter { !$0.isFound }
            if !going.isEmpty || settings.masks.masks.isEmpty { new.masks.masks = going }
        }
        if groups.contains(.retouch), !leavesStrokesOut(on: target) {
            // Places on another photo, where the best ones to copy from are others.
            let first = old.retouch.nextID, scale = if let size, let target { CGSize(width: Double(target.width) / Double(size.width), height: Double(target.height) / Double(size.height)) } else { CGSize(width: 1, height: 1) }
            new.retouch.strokes = settings.retouch.strokes.enumerated().map { $1.scaled(by: scale, id: first + $0) }
        }
        if !groups.contains(.film) {
            // The film's format stays, unless nothing else here goes by it.
            let isUsed = old.film.isOn || (old.halation.isOn && !groups.contains(.halation)) || (old.grain.isOn && !groups.contains(.grain))
            if !isUsed, !groups.isDisjoint(with: [.halation, .grain]) { new.film.format = settings.film.format }
        }
        // A base that's as thick as that of such film usually is stays so on another format.
        let from = groups.contains(.halation) ? settings.film.format : old.film.format
        if new.halation.baseThickness == from.baseThickness { new.halation.baseThickness = new.film.format.baseThickness }
        return new.normalized()
    }
}

extension EditCopy {
    /// Strokes only mean something on a photo of the same shape. Not known, it's taken for another.
    public func leavesStrokesOut(on target: PixelSize?) -> Bool {
        groups.contains(.retouch) && !settings.retouch.strokes.isEmpty && !hasShape(of: target)
    }

    public enum LeftOut: Sendable { case none, found, all }

    /// Masks too. A subject or people that were found are never where they were on another photo.
    public func leavesMasksOut(on target: PixelSize?) -> LeftOut {
        guard groups.contains(.masks), !settings.masks.masks.isEmpty else { return .none }
        guard hasShape(of: target) else { return .all }
        return settings.masks.masks.contains(where: \.isFound) ? .found : .none
    }

    private func hasShape(of target: PixelSize?) -> Bool {
        guard let size, let target, size.width > 0, size.height > 0, target.width > 0, target.height > 0 else { return false }
        return abs(Double(size.width) * Double(target.height) / (Double(size.height) * Double(target.width)) - 1) <= 0.01
    }
}

private extension Mask {
    var isFound: Bool { if case .found = shape { true } else { false } }
}

private extension RetouchStroke {
    func scaled(by scale: CGSize, id: Int) -> Self {
        let diameter = min(Self.diameters.upperBound, max(Self.diameters.lowerBound, diameter * (scale.width + scale.height) / 2))
        return RetouchStroke(id: id, points: points.map { CGPoint(x: $0.x * scale.width, y: $0.y * scale.height) }, diameter: diameter, hardness: hardness)
    }
}

/// The groups in their order, so that the same edits always make the same file.
extension EditCopy {
    private enum Key: String, CodingKey { case groups, settings, shift }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: Key.self)
        self.init(try values.decode(EditSettings.self, forKey: .settings), groups: Set(try values.decode([EditGroup].self, forKey: .groups)), shift: try values.decodeIfPresent(WhiteBalance.self, forKey: .shift))
    }

    public func encode(to encoder: any Encoder) throws {
        var values = encoder.container(keyedBy: Key.self)
        try values.encode(EditGroup.allCases.filter(groups.contains), forKey: .groups)
        try values.encode(settings, forKey: .settings)
        try values.encodeIfPresent(shift, forKey: .shift)
    }
}

extension GeometrySettings {
    /// For another photo. On one of the same shape everything is where it was. On another shape the crop keeps its own, its
    /// middle and how much of the photo it takes; a wide crop of a wide photo becomes a tall one on a tall photo.
    public func moved(from old: PixelSize, to new: PixelSize) -> Self {
        func shape(_ size: PixelSize) -> Double { quarterTurns % 2 == 1 ? Double(size.height) / Double(max(1, size.width)) : Double(size.width) / Double(max(1, size.height)) }
        let from = shape(old), to = shape(new)
        guard from.isFinite, to.isFinite, from > 0, to > 0, abs(from / to - 1) > 0.01 else { return self }
        var result = self
        let own: Double? = if let crop { crop.width / crop.height * from } else { aspect.shape(of: old) }
        guard var own, own.isFinite, own > 0 else { return self }
        if (from > 1) != (to > 1), from != 1, to != 1, (own > 1) == (from > 1) {
            own = 1 / own
            if case .ratio(let width, let height) = aspect { result.aspect = .ratio(width: height, height: width) }
        }
        guard let crop else { return result }
        /// The largest of a shape, in parts of a photo's sides.
        func largest(_ shape: Double, in frame: Double) -> CGSize { shape > frame ? CGSize(width: 1, height: frame / shape) : CGSize(width: shape / frame, height: 1) }
        let part = min(1, crop.width / largest(crop.width / crop.height * from, in: from).width), full = largest(own, in: to)
        let size = CGSize(width: full.width * part, height: full.height * part)
        result.crop = CGRect(x: min(1 - size.width, max(0, crop.midX - size.width / 2)), y: min(1 - size.height, max(0, crop.midY - size.height / 2)), width: size.width, height: size.height)
        return result
    }
}
