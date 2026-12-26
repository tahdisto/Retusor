import Foundation

/// The last edit of a photo in Apple Photos, to notice one made elsewhere.
public struct EditMark: Codable, Hashable, Sendable {
    public var date: Date?
    /// Whose edit it is. Nil for a photo that isn't edited.
    public var format: String?

    public init(date: Date? = nil, format: String? = nil) { (self.date, self.format) = (date, format) }

    /// Dates may lose fractions of a second on their way through iCloud.
    public func isSame(as other: Self) -> Bool {
        guard format == other.format else { return false }
        guard let date, let theirs = other.date else { return date == other.date }
        return abs(date.timeIntervalSince(theirs)) < 1
    }
}

/// Which pixels edits were made on. Applied to others, such as a picture they're already in, they'd give something else.
public enum EditBase: String, Codable, Sendable {
    /// What Apple Photos shows.
    case current
    /// What was there before our own last edit. The same as `current` if the last one isn't ours.
    case underOurs
    /// The file as the camera saved it.
    case taken
}

/// What edits of a photo in Apple Photos were made on, while they're kept in the app.
public struct LibraryOrigin: Codable, Equatable, Sendable {
    public var base: EditBase
    /// As it was then.
    public var mark: EditMark
    /// Of the save to Apple Photos that was begun last.
    public var revision: UUID?

    public init(base: EditBase, mark: EditMark, revision: UUID? = nil) { (self.base, self.mark, self.revision) = (base, mark, revision) }
}
