import Foundation

/// Reads a number the way people type it, with a point or a comma whatever the region.
public enum TypedNumber {
    /// Where only whole numbers make sense, a mark with three digits after it stands between thousands.
    public static func value(of text: String, isWhole: Bool = false) -> Double? {
        var text = text.filter { !$0.isWhitespace }.replacingOccurrences(of: "−", with: "-").replacingOccurrences(of: ",", with: ".")
        let marks = text.filter { $0 == "." }.count
        if marks > 0, let last = text.lastIndex(of: ".") {
            let isThousands = isWhole && marks == 1 && text.distance(from: last, to: text.endIndex) == 4
            let groups = text[..<last].split(separator: ".", omittingEmptySubsequences: false).dropFirst()
            // Any mark before the last one has to be between thousands.
            guard groups.allSatisfy({ $0.count == 3 }) else { return nil }
            text = text[..<last].filter { $0 != "." } + (isThousands ? "" : ".") + text[text.index(after: last)...]
        }
        guard text.contains(where: \.isNumber), text.enumerated().allSatisfy({ $0.element.isASCII && ($0.element.isNumber || $0.element == "." || ($0.offset == 0 && "+-".contains($0.element))) }) else { return nil }
        return Double(text)
    }
}
