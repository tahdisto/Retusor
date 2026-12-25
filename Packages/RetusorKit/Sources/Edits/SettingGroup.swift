import Foundation

/// One number a slider controls: where it lives, how far it goes and where it starts.
public struct SettingField<Group>: Sendable {
    public let path: any WritableKeyPath<Group, Double> & Sendable
    public let range: ClosedRange<Double>
    public let initial: Double

    public init(_ path: any WritableKeyPath<Group, Double> & Sendable, _ range: ClosedRange<Double>, _ initial: Double = 0) {
        self.path = path
        self.range = range
        self.initial = initial
    }
}

/// A section of the settings that is saved, reset and switched off as a whole.
public protocol SettingGroup: Codable, Hashable, Sendable {
    init()
    /// Every number in the group. The ranges here are the only place they're written down.
    static var fields: [SettingField<Self>] { get }
    /// Whether the picture changes. A radius with no amount changes nothing.
    var adjusts: Bool { get }
    /// Fixes what clamping can't: the length of a list, the order of a pair. Runs before clamping.
    mutating func repair()
}

public extension SettingGroup {
    mutating func repair() {}

    func normalized() -> Self {
        var result = self
        result.repair()
        for field in Self.fields {
            let value = result[keyPath: field.path]
            // A zero added takes the minus off a negative zero.
            result[keyPath: field.path] = value.isFinite
                ? min(field.range.upperBound, max(field.range.lowerBound, value)) + 0 : field.initial
        }
        return result
    }
}

public enum SettingRange {
    public static let tone: ClosedRange<Double> = -100...100
    public static let unit: ClosedRange<Double> = 0...100
    public static let hue: ClosedRange<Double> = 0...360
}
