/// Enough of a photo to tell it from another one by the same name.
public struct PhotoStamp: Codable, Equatable, Sendable {
    /// As the pixels lie in the file.
    public var width, height: Int
    /// When it was taken, in the file's own words.
    public var date: String?

    public init(width: Int, height: Int, date: String?) {
        (self.width, self.height, self.date) = (width, height, date)
    }

    /// Another app may have turned the photo on its side, or dropped its date.
    public func isSamePhoto(as other: Self) -> Bool {
        let sizes = (width, height) == (other.width, other.height) || (width, height) == (other.height, other.width)
        return sizes && (date == nil || other.date == nil || date == other.date)
    }
}
