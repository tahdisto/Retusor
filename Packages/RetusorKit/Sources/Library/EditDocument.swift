import Edits

/// What's saved for one photo.
public struct EditDocument: Codable, Equatable, Sendable {
    /// Goes up when a file written by this version could be misread by an older one.
    /// 2: whether the photo is in HDR, and which photo it is.
    /// 3: film, halation and grain.
    /// 4: what edits of a photo in Apple Photos were made on.
    /// 5: retouching.
    /// 6: masks, and a background that is taken away.
    public static let currentFormat = 6

    public var format = Self.currentFormat
    /// The version of the formulas the photo was last edited with.
    public var engine = 1
    /// The pattern of the film's grain, chosen once per photo.
    public var seed: UInt32
    /// The RAW decoder the photo was edited with, so it goes on looking the same.
    public var decoder: String?
    /// The photo these edits were made for.
    public var photo: PhotoStamp?
    /// For a photo in Apple Photos.
    public var origin: LibraryOrigin?
    public var settings = EditSettings()

    public init(seed: UInt32 = .random(in: .min ... .max)) { self.seed = seed }
}
