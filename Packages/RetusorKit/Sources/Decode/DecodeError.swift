import Edits

public enum DecodeError: Error, Equatable {
    /// Not a photo, or a damaged one.
    case unreadable
    /// A kind of file the app doesn't edit.
    case unsupported
    /// More pixels across than the GPU can hold.
    case tooLarge(PixelSize)
    case missing
    /// The file may be fine: there was no memory for it, or the graphics processor gave up.
    case failed(String)
}
