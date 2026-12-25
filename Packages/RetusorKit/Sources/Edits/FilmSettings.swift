/// The size of the frame on the film. The same photo on a larger one has finer grain and a smaller halo.
public enum FilmFormat: String, Codable, CaseIterable, Sendable {
    case half, small, medium645, medium67, sheet

    /// Millimeters.
    public var longSide: Double {
        switch self { case .half: 24; case .small: 36; case .medium645: 56; case .medium67: 70; case .sheet: 120 }
    }

    /// How thick the base of such film usually is, in micrometers.
    public var baseThickness: Double { self == .sheet ? 190 : 100 }
}

/// Exposing the photo on a film, developing it and printing it.
public struct FilmSettings: SettingGroup {
    public var isOn = false
    /// The film's name in the catalog. One this version doesn't have is kept.
    public var film = "kodak-portra-400"
    /// Halation and grain go by it too, with or without a film.
    public var format = FilmFormat.small
    /// Stops.
    public var exposure = 0.0
    /// Whether the print makes up for the exposure.
    public var compensates = true
    /// Stops the film is shot faster or slower than it is, and developed to match.
    public var push = 0.0
    /// How strongly the layers hold each other back, which keeps colors apart.
    public var separation = 50.0
    /// Nil is the one the film is usually printed on.
    public var paper: String?
    /// Stops, up for a lighter print.
    public var printExposure = 0.0
    /// What the print gets more of, in hundredths of density.
    public var cyan = 0.0
    public var magenta = 0.0
    public var yellow = 0.0
    /// The contrast of black-and-white paper, in whole grades.
    public var grade = 2.0

    public init() {}

    public static let fields: [SettingField<Self>] = [
        .init(\.exposure, -3...3),
        .init(\.push, -1...3),
        .init(\.separation, SettingRange.unit, 50),
        .init(\.printExposure, -2...2),
        .init(\.cyan, -50...50),
        .init(\.magenta, -50...50),
        .init(\.yellow, -50...50),
        .init(\.grade, -1...5, 2),
    ]

    public var adjusts: Bool { isOn }

    public mutating func repair() { grade.round() }
}
