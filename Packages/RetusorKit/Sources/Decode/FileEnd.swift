import Foundation
import UniformTypeIdentifiers

/// Whether a file goes all the way to its end. ImageIO calls a photo complete that was cut short while it was copied, and
/// paints what's missing black or gray.
enum FileEnd {
    static func isMissing(_ url: URL, type: UTType) -> Bool {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return false }
        return data.withUnsafeBytes { bytes in
            switch type {
            case .heic, .heif: isBoxFileCut(bytes)
            case .png: isPNGCut(bytes)
            case .jpeg: isJPEGCut(bytes)
            case .tiff: isTIFFCut(data)
            default: false
            }
        }
    }

    private static func number(_ bytes: UnsafeRawBufferPointer, at place: Int, size: Int) -> Int? {
        guard place >= 0, place <= bytes.count - size else { return nil }
        return bytes[place..<place + size].reduce(0) { $0 << 8 | Int($1) }
    }

    /// Boxes, each with its length in front. Only those a photo is made of count: something else may follow them.
    private static func isBoxFileCut(_ bytes: UnsafeRawBufferPointer) -> Bool {
        var place = 0
        while place < bytes.count {
            guard var length = number(bytes, at: place, size: 4), place <= bytes.count - 8 else { return false }
            // To the end of the file, however long that is.
            if length == 0 { return false }
            if length == 1 {
                // The top bit can't be set: no file is that long.
                guard let long = number(bytes, at: place + 8, size: 8), long > 0 else { return true }
                length = long
            }
            guard length >= 8, length <= bytes.count - place else {
                // ftyp, meta and mdat.
                return [0x6674_7970, 0x6D65_7461, 0x6D64_6174].contains(number(bytes, at: place + 4, size: 4))
            }
            place += length
        }
        return false
    }

    /// Chunks, the last of which is IEND.
    private static func isPNGCut(_ bytes: UnsafeRawBufferPointer) -> Bool {
        var place = 8
        while let length = number(bytes, at: place, size: 4), let name = number(bytes, at: place + 4, size: 4) {
            guard length <= bytes.count - place - 12 else { return true }
            if name == 0x4945_4E44 { return false }
            place += length + 12
        }
        return true
    }

    /// Whether a strip or a tile of the picture lies past the end.
    private static func isTIFFCut(_ data: Data) -> Bool {
        guard let directory = TIFFDirectory(data) else { return false }
        for (places, lengths) in [(273, 279), (324, 325)] as [(UInt16, UInt16)] {
            guard let places = directory.numbers(places), let lengths = directory.numbers(lengths) else { continue }
            if zip(places, lengths).contains(where: { $0 + $1 > data.count }) { return true }
        }
        return false
    }

    /// Segments, then the pictures' own data, in which FF is always followed by 0 or a restart mark until the end mark. A
    /// gain map comes after it as a picture of its own.
    private static func isJPEGCut(_ bytes: UnsafeRawBufferPointer) -> Bool {
        var place = 2
        while place < bytes.count - 1 {
            guard bytes[place] == 0xFF else {
                guard let start = bytes.baseAddress, let next = memchr(start + place, 0xFF, bytes.count - place) else { return true }
                place = UnsafeRawPointer(next) - start
                continue
            }
            switch bytes[place + 1] {
            case 0xD9:
                guard number(bytes, at: place + 2, size: 2) == 0xFFD8 else { return false }
                place += 4
            case 0xFF: place += 1
            case 0, 1, 0xD0...0xD8: place += 2
            default:
                guard let length = number(bytes, at: place + 2, size: 2), length >= 2 else { return true }
                place += 2 + length
            }
        }
        return true
    }
}
