import Foundation

/// A named look. Its groups take the place of a photo's, the others stay as they are.
public struct Preset: Codable, Hashable, Identifiable, Sendable {
    public static let longestName = 100

    public var id: UUID
    /// For the person. No two are the same, and upper and lower case make no difference.
    public private(set) var name: String
    /// What it's for. The examples have one.
    public var note: String?
    public var edits: EditCopy

    public init(id: UUID = UUID(), name: String, note: String? = nil, edits: EditCopy) { (self.id, self.name, self.note, self.edits) = (id, Self.cleaned(name), note, edits) }

    public mutating func rename(_ name: String) { self.name = Self.cleaned(name) }

    /// On one line and without spaces around it. Empty if there's nothing left.
    public static func cleaned(_ name: String) -> String {
        String(name.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces).prefix(longestName)).trimmingCharacters(in: .whitespaces)
    }

    public func hasName(_ name: String) -> Bool { self.name.compare(Self.cleaned(name), options: [.caseInsensitive, .widthInsensitive]) == .orderedSame }

    /// Whether a photo looks this way already.
    public func isApplied(to settings: EditSettings, isRaw: Bool) -> Bool { edits.applied(to: settings, isRaw: isRaw) == settings }
}
