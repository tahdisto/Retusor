import Foundation

/// Everything done to a photo. The defaults leave it as it was taken.
public struct EditSettings: Hashable, Sendable {
    public var light = LightSettings()
    public var color = ColorSettings()
    public var curve = CurveSettings()
    public var mixer = MixerSettings()
    public var grading = GradingSettings()
    public var effects = EffectsSettings()
    public var detail = DetailSettings()
    public var optics = OpticsSettings()
    public var geometry = GeometrySettings()
    public var retouch = RetouchSettings()
    public var masks = MaskSettings()
    /// What's left of the photo without its background, or nil for all of it.
    public var cutout: FoundMask?
    public var film = FilmSettings()
    public var halation = HalationSettings()
    public var grain = GrainSettings()
    /// Whether bright light may be brighter than white, or nil for as the photo was taken.
    public var hdr: Bool?

    public init() {}

    public var isIdentity: Bool { self == Self() }

    /// For the video of a Live Photo. The phone has cleaned it already, and it has no light above white. What a mask or a
    /// stroke lies on moves away in it, and so does the subject.
    public var forVideo: Self {
        var result = self
        (result.detail.noiseLuminance, result.detail.noiseColor, result.optics.removeChromaticAberration, result.hdr) = (0, 0, false, false)
        (result.retouch, result.masks, result.cutout) = (.init(), .init(), nil)
        return result
    }

    /// The settings with every value inside its range.
    public func normalized() -> Self {
        var result = self
        result.light = light.normalized()
        result.color = color.normalized()
        result.curve = curve.normalized()
        result.mixer = mixer.normalized()
        result.grading = grading.normalized()
        result.effects = effects.normalized()
        result.detail = detail.normalized()
        result.optics = optics.normalized()
        result.geometry = geometry.normalized()
        result.retouch = retouch.normalized()
        result.masks = masks.normalized()
        result.film = film.normalized()
        result.halation = halation.normalized()
        result.grain = grain.normalized()
        return result
    }
}

/// Only groups that differ from the defaults are written, and each of those whole: a later change of defaults
/// doesn't change a photo edited before it.
extension EditSettings: Codable {
    private enum Key: String, CodingKey {
        case light, color, curve, mixer, grading, effects, detail, optics, geometry, retouch, masks, cutout, film, halation, grain, hdr
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: Key.self)
        func group<Group: SettingGroup>(_ key: Key) throws -> Group {
            try values.decodeIfPresent(Group.self, forKey: key) ?? Group()
        }
        light = try group(.light)
        color = try group(.color)
        curve = try group(.curve)
        mixer = try group(.mixer)
        grading = try group(.grading)
        effects = try group(.effects)
        detail = try group(.detail)
        optics = try group(.optics)
        geometry = try group(.geometry)
        retouch = try group(.retouch)
        masks = try group(.masks)
        // Damaged, it takes nothing else with it.
        cutout = (try? values.decodeIfPresent(FoundMask.self, forKey: .cutout)) ?? nil
        film = try group(.film)
        halation = try group(.halation)
        grain = try group(.grain)
        hdr = try values.decodeIfPresent(Bool.self, forKey: .hdr)
        // Whoever wrote it: beside the photo, in a preset or in Apple Photos.
        self = normalized()
    }

    public func encode(to encoder: any Encoder) throws {
        var values = encoder.container(keyedBy: Key.self)
        func write<Group: SettingGroup>(_ group: Group, _ key: Key) throws {
            if group != Group() { try values.encode(group, forKey: key) }
        }
        try write(light, .light)
        try write(color, .color)
        try write(curve, .curve)
        try write(mixer, .mixer)
        try write(grading, .grading)
        try write(effects, .effects)
        try write(detail, .detail)
        try write(optics, .optics)
        try write(geometry, .geometry)
        try write(retouch, .retouch)
        try write(masks, .masks)
        try values.encodeIfPresent(cutout, forKey: .cutout)
        try write(film, .film)
        try write(halation, .halation)
        try write(grain, .grain)
        try values.encodeIfPresent(hdr, forKey: .hdr)
    }
}
