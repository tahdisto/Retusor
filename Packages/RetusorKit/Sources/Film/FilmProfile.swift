/// What a film is, or what's printed from: a negative on ordinary paper, a slide on reversal paper.
public enum FilmGroup: String, Decodable, CaseIterable, Sendable {
    case negative, slide, bw
}

/// How far to trust a group of a film's data.
public enum DataOrigin: String, Decodable, Sendable {
    /// From the film's own datasheet.
    case measured
    /// From a related film's.
    case borrowed
    /// Reconstructed or guessed.
    case estimated
}

/// One film or paper, as its maker describes it. Made by tools/film-profiles. Lists by wavelength have 41 numbers, 380 to
/// 780 nm; lists by layer go red, green, blue, or have the only layer of a black-and-white one.
public struct FilmProfile: Decodable, Identifiable, Sendable {
    /// The characteristic curve: what density an exposure leaves.
    public struct Curve: Decodable, Sendable {
        /// Stops of push for a film, the grade for a black-and-white paper.
        public let at: Double
        /// The first and the last of the evenly spaced log exposures.
        public let logExposure: [Double]
        /// By layer, 256 each, without the base.
        public let density: [[Double]]
        /// By wavelength.
        public let baseDensity: [Double]
        /// The log exposure middle gray gets, by layer.
        public let logReference: [Double]
        /// Nil where only the usual development was measured.
        public let granularity: Granularity?
    }

    /// How uneven an evenly exposed film is, seen through a hole 48 µm wide.
    public struct Granularity: Decodable, Sendable {
        /// The first and the last of the evenly spaced densities.
        public let density: [Double]
        /// Standard deviation, by layer, 64 each.
        public let sigma: [[Double]]
    }

    /// How contrast falls with ever finer detail: (1 + a)·(w·G(s1) + (1 − w)·G(s2)) − a·G(s3), with bells in micrometers.
    public struct Sharpness: Decodable, Hashable, Sendable {
        public let a, w, s1, s2, s3: Double
    }

    public struct Origins: Decodable, Sendable {
        public let sensitivity, curves, dyes, granularity, sharpness: DataOrigin
    }

    public let id: String
    public let name: String
    public let maker: String
    public let group: FilmGroup
    /// Films only, as are the ones below that may be missing.
    public let iso: Int?
    /// How strongly the layers hold each other back while they develop. Always estimated.
    public let separation: Double?
    public let sensitivity: [[Double]]
    /// The density of one unit of each layer's dye, by wavelength.
    public let dyes: [[Double]]
    /// The steepest the middle layer's curve gets.
    public let gamma: Double
    public let curves: [Curve]
    /// Takes apart what the densitometer saw of each dye in the other two. By rows.
    public let unmixing: [[Double]]?
    public let sharpness: [Sharpness]
    public let origins: Origins?

    public var layers: Int { dyes.count }

    private enum Key: CodingKey { case id, name, maker, group, iso, separation, sensitivity, dyes, gamma, curves, unmixing, sharpness, origins }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: Key.self)
        id = try values.decode(String.self, forKey: .id)
        name = try values.decode(String.self, forKey: .name)
        maker = try values.decode(String.self, forKey: .maker)
        group = try values.decode(FilmGroup.self, forKey: .group)
        iso = try values.decodeIfPresent(Int.self, forKey: .iso)
        separation = try values.decodeIfPresent(Double.self, forKey: .separation)
        sensitivity = try values.decode([[Double]].self, forKey: .sensitivity)
        dyes = try values.decode([[Double]].self, forKey: .dyes)
        gamma = try values.decode(Double.self, forKey: .gamma)
        curves = try values.decode([Curve].self, forKey: .curves)
        unmixing = try values.decodeIfPresent([[Double]].self, forKey: .unmixing)
        sharpness = try values.decodeIfPresent([Sharpness].self, forKey: .sharpness) ?? []
        origins = try values.decodeIfPresent(Origins.self, forKey: .origins)
    }

    /// Whether the maker measured the film developed this way, or it's worked out from the usual development.
    public func isMeasured(push: Double) -> Bool { push == 0 || push > 0 && push <= curves[curves.count - 1].at }
}
