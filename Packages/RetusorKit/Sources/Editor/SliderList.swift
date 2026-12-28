import Edits
import Engine

/// What the panel has to know about one number in the settings.
// Key paths written in code hold nothing that changes.
public struct SliderItem: Identifiable, @unchecked Sendable {
    public let section: EditSection
    public let title: String
    /// What it does, in a sentence or two.
    public let help: String
    public let path: WritableKeyPath<EditSettings, Double>
    public let range: ClosedRange<Double>
    public let initial: Double
    public let decimals: Int
    public let track: SliderTrack
    /// What the canvas shows instead of the photo while the slider is dragged with ⌥ held.
    public let peek: Overlay?
    /// Whether its neighbors in the settings hold it back: it's one end of a range, or a divider between others.
    public let isOrdered: Bool

    public var id: WritableKeyPath<EditSettings, Double> { path }
}

/// Every number a person can change, in the order of the panel. Ranges come from the settings themselves.
public enum SliderList {
    public static let all: [SliderItem] = [light, color, curve, mixer, grading, effects, detail, optics, geometry, film, halation, grain].flatMap(\.self)

    public static subscript(path: WritableKeyPath<EditSettings, Double>) -> SliderItem {
        guard let index = places[path] else { preconditionFailure("No slider for \(path)") }
        return all[index]
    }

    // Key paths written in code hold nothing that changes.
    nonisolated(unsafe) private static let places = Dictionary(uniqueKeysWithValues: all.enumerated().map { ($1.path, $0) })

    private struct Row<Group> {
        var path: WritableKeyPath<Group, Double>, title: String, help: String
        var decimals = 0, track = SliderTrack.plain, peek: Overlay?, isOrdered = false

        init(_ path: WritableKeyPath<Group, Double>, _ title: String, _ help: String, decimals: Int = 0, track: SliderTrack = .plain,
             peek: Overlay? = nil, isOrdered: Bool = false) {
            (self.path, self.title, self.help) = (path, title, help)
            (self.decimals, self.track, self.peek, self.isOrdered) = (decimals, track, peek, isOrdered)
        }
    }

    private static func rows<Group: SettingGroup>(_ section: EditSection, _ group: WritableKeyPath<EditSettings, Group>, _ rows: [Row<Group>]) -> [SliderItem] {
        rows.map { row in
            guard let field = Group.fields.first(where: { $0.path == row.path }) else { preconditionFailure("\(section) has no \(row.title)") }
            return SliderItem(section: section, title: row.title, help: row.help, path: group.appending(path: row.path), range: field.range,
                              initial: field.initial, decimals: row.decimals, track: row.track, peek: row.peek, isOrdered: row.isOrdered)
        }
    }

    private static let highlights = Overlay.clipping(highlights: true, shadows: false)
    private static let shadows = Overlay.clipping(highlights: false, shadows: true)

    private static let light = rows(.light, \.light, [
        Row(\.exposure, "Exposure", "Brightens or darkens the whole photo, in stops of light. Hold Option to see clipped highlights.", decimals: 2, peek: highlights),
        Row(\.contrast, "Contrast", "Makes light and dark tones more or less different, mostly around the middle."),
        Row(\.highlights, "Highlights", "Adjusts the bright parts of the photo. Hold Option to see clipped highlights.", peek: highlights),
        Row(\.shadows, "Shadows", "Adjusts the dark parts of the photo. Hold Option to see clipped shadows.", peek: shadows),
        Row(\.whites, "Whites", "Sets the brightest point. Hold Option to see clipped highlights.", peek: highlights),
        Row(\.blacks, "Blacks", "Sets the darkest point. Hold Option to see clipped shadows.", peek: shadows),
    ])

    private static let color = rows(.color, \.color, [
        Row(\.vibrance, "Vibrance", "Strengthens quiet colors more than strong ones, and protects skin tones.", track: .chroma),
        Row(\.saturation, "Saturation", "Strengthens or weakens every color by the same amount.", track: .chroma),
    ])

    // MARK: Of a mask

    /// What the panel has to know about one number of a mask.
    // Key paths written in code hold nothing that changes.
    public struct MaskItem: Identifiable, @unchecked Sendable {
        public let title, help: String
        public let path: WritableKeyPath<MaskChanges, Double>
        public let range: ClosedRange<Double>
        public let decimals: Int
        public let track: SliderTrack
        public let peek: Overlay?
        public var id: WritableKeyPath<MaskChanges, Double> { path }
    }

    private static func maskRows(_ rows: [Row<MaskChanges>]) -> [MaskItem] {
        rows.map { row in
            guard let field = MaskChanges.fields.first(where: { $0.path == row.path }) else { preconditionFailure("A mask has no \(row.title)") }
            return MaskItem(title: row.title, help: row.help, path: row.path, range: field.range, decimals: row.decimals, track: row.track, peek: row.peek)
        }
    }

    public static let maskLight = maskRows([
        Row(\.exposure, "Exposure", "Brightens or darkens what's in the mask, in stops of light. Hold Option to see clipped highlights.", decimals: 2, peek: highlights),
        Row(\.contrast, "Contrast", "Makes light and dark tones in the mask more or less different."),
        Row(\.highlights, "Highlights", "Adjusts the bright parts of the mask. Hold Option to see clipped highlights.", peek: highlights),
        Row(\.shadows, "Shadows", "Adjusts the dark parts of the mask. Hold Option to see clipped shadows.", peek: shadows),
        Row(\.whites, "Whites", "Moves the brightest tones in the mask. Hold Option to see clipped highlights.", peek: highlights),
        Row(\.blacks, "Blacks", "Moves the darkest tones in the mask. Hold Option to see clipped shadows.", peek: shadows),
    ])
    public static let maskColor = maskRows([
        Row(\.temperature, "Temperature", "Shifts what's in the mask from blue to yellow, starting from the white balance of the photo.", track: .temperature),
        Row(\.tint, "Tint", "Shifts what's in the mask from green to magenta, starting from the white balance of the photo.", track: .tint),
        Row(\.vibrance, "Vibrance", "Strengthens quiet colors in the mask more than strong ones, and protects skin tones.", track: .chroma),
        Row(\.saturation, "Saturation", "Strengthens or weakens every color in the mask by the same amount.", track: .chroma),
    ])
    public static let maskEffects = maskRows([
        Row(\.texture, "Texture", "Brings out or softens small detail in the mask."),
        Row(\.clarity, "Clarity", "Adds or softens contrast along broader shapes in the mask."),
        Row(\.dehaze, "Dehaze", "Clears haze in the mask when raised, and adds haze when lowered."),
        Row(\.sharpness, "Sharpness", "Sharpens what's in the mask. Below zero it takes away from the sharpening of the photo."),
    ])

    private static let curve = rows(.curve, \.curve, [
        Row(\.highlights, "Highlights", "Lifts or lowers the brightest tones."),
        Row(\.lights, "Lights", "Lifts or lowers the light tones."),
        Row(\.darks, "Darks", "Lifts or lowers the dark tones."),
        Row(\.shadows, "Shadows", "Lifts or lowers the darkest tones."),
        Row(\.shadowSplit, "Shadows End", "Where Shadows hand over to Darks.", isOrdered: true),
        Row(\.darkSplit, "Darks End", "Where Darks hand over to Lights.", isOrdered: true),
        Row(\.lightSplit, "Lights End", "Where Lights hand over to Highlights.", isOrdered: true),
    ])

    private static let mixer = rows(.mixer, \.mixer, MixerSettings.names.indices.flatMap { index -> [Row<MixerSettings>] in
        let name = MixerSettings.names[index], hue = MixerSettings.centers[index]
        return [Row(\.hue[index], name, "Shifts \(name.lowercased()) toward the colors next to them.", track: .hue(hue)),
                Row(\.saturation[index], name, "Makes \(name.lowercased()) stronger or quieter.", track: .saturation(hue)),
                Row(\.luminance[index], name, "Makes \(name.lowercased()) lighter or darker.", track: .luminance(hue))]
    })

    private static let grading = rows(.grading, \.grading, [
        Row(\.shadows.hue, "Hue", "The color laid into the shadows."),
        Row(\.shadows.saturation, "Saturation", "How strong the color of the shadows is."),
        Row(\.shadows.luminance, "Luminance", "Makes the shadows lighter or darker."),
        Row(\.midtones.hue, "Hue", "The color laid into the midtones."),
        Row(\.midtones.saturation, "Saturation", "How strong the color of the midtones is."),
        Row(\.midtones.luminance, "Luminance", "Makes the midtones lighter or darker."),
        Row(\.highlights.hue, "Hue", "The color laid into the highlights."),
        Row(\.highlights.saturation, "Saturation", "How strong the color of the highlights is."),
        Row(\.highlights.luminance, "Luminance", "Makes the highlights lighter or darker."),
        Row(\.balance, "Balance", "Gives more of the photo to the color of the shadows or to that of the highlights."),
    ])

    private static let effects = rows(.effects, \.effects, [
        Row(\.texture, "Texture", "Brings out or softens small detail."),
        Row(\.clarity, "Clarity", "Adds or softens contrast along broader shapes."),
        Row(\.dehaze, "Dehaze", "Clears haze when raised, and adds haze when lowered."),
        Row(\.vignetteAmount, "Amount", "Darkens or lightens the edges. The center doesn't change."),
        Row(\.vignetteMidpoint, "Midpoint", "Where the vignette begins, from the center outward."),
        Row(\.vignetteRoundness, "Roundness", "Makes the vignette rounder or more like the frame."),
        Row(\.vignetteFeather, "Feather", "Softens the edge of the vignette."),
        Row(\.vignetteHighlights, "Highlights", "Spares bright spots from a dark vignette."),
    ])

    private static let detail = rows(.detail, \.detail, [
        Row(\.sharpenAmount, "Amount", "How strong the sharpening is."),
        Row(\.sharpenRadius, "Radius", "How far from each edge the sharpening reaches."),
        Row(\.sharpenMasking, "Masking", "Limits sharpening to stronger edges. Hold Option to see where it works.", peek: .sharpenMask),
        Row(\.noiseLuminance, "Luminance", "Smooths noise in brightness."),
        Row(\.noiseColor, "Color", "Smooths colored speckles."),
    ])

    private static let optics = rows(.optics, \.optics, [
        Row(\.distortion, "Distortion", "Straightens lines that bulge out or bend in."),
        Row(\.purpleAmount, "Purple", "Weakens purple fringes along bright edges."),
        Row(\.purpleHueLow, "From", "Where the range of purple hues begins, in degrees.", isOrdered: true),
        Row(\.purpleHueHigh, "To", "Where the range of purple hues ends, in degrees.", isOrdered: true),
        Row(\.greenAmount, "Green", "Weakens green fringes along bright edges."),
        Row(\.greenHueLow, "From", "Where the range of green hues begins, in degrees.", isOrdered: true),
        Row(\.greenHueHigh, "To", "Where the range of green hues ends, in degrees.", isOrdered: true),
    ])

    private static let geometry = rows(.geometry, \.geometry, [
        Row(\.angle, "Straighten", "Turns the photo, in degrees.", decimals: 1),
        Row(\.vertical, "Vertical", "Straightens uprights that lean because the camera was tilted up or down."),
        Row(\.horizontal, "Horizontal", "Straightens level lines that converge because the camera was turned."),
    ])

    private static let film = rows(.film, \.film, [
        Row(\.exposure, "Exposure", "How much light the film gets, in stops. More makes a color negative finer in the shadows and softer in the lights.", decimals: 2),
        Row(\.push, "Push/Pull", "Shoots the film faster or slower than it is and develops it to match, in stops. A push adds contrast and grain.", decimals: 1),
        Row(\.separation, "Color Separation", "How strongly the film's layers hold each other back as they develop, which keeps colors apart."),
        Row(\.printExposure, "Print Exposure", "Makes the print lighter or darker, in stops.", decimals: 2),
        Row(\.cyan, "Cyan", "Gives the print more cyan, or more red when lowered."),
        Row(\.magenta, "Magenta", "Gives the print more magenta, or more green when lowered."),
        Row(\.yellow, "Yellow", "Gives the print more yellow, or more blue when lowered."),
        Row(\.grade, "Grade", "The contrast of the paper, from soft to hard."),
    ])

    private static let halation = rows(.halation, \.halation, [
        Row(\.antiHalation, "Anti-Halation Layer", "The layer that keeps light from coming back through the film. At 100 it's as on the film, at 0 it's removed."),
        Row(\.baseThickness, "Base Thickness", "How thick the film's base is, in micrometers. A thicker one makes a wider ring."),
        Row(\.scatter, "Emulsion Scatter", "How far light spreads inside the emulsion, in micrometers. More makes the ring softer."),
        Row(\.penetration, "Layer Penetration", "How deep the returned light reaches. The halo goes from red to orange."),
        Row(\.highlightRecovery, "Highlight Recovery", "Gives light back to what the camera clipped, in stops, so that lamps and the sun make a halo.", decimals: 1),
    ])

    private static let grain = rows(.grain, \.grain, [
        Row(\.crystalSize, "Crystal Size", "The size of the crystals, compared with the film's own.", decimals: 2),
        Row(\.sizeVariation, "Size Variation", "How much the crystals differ in size. More makes the grain less even between shadows and lights."),
        Row(\.dyeCloud, "Dye Cloud", "The width of the dye around each crystal, in micrometers. Wider clouds are softer.", decimals: 1),
    ])
}
