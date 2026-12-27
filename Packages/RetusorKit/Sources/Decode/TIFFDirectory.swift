import Foundation

/// The first directory of a TIFF or a DNG, which is where the format puts what's said of the picture. Every number is looked
/// for within the file: a damaged one may point anywhere.
struct TIFFDirectory {
    struct Entry {
        let type: UInt16
        let count: Int
        /// Of the first value, from the start of the file.
        let place: Int
    }

    private let data: Data
    private let isLittle: Bool
    private let start: Int
    private let entries: Int

    /// Nil if it's neither.
    init?(_ data: Data) {
        switch data.prefix(4) {
        case Data("II*\0".utf8): isLittle = true
        case Data("MM\0*".utf8): isLittle = false
        default: return nil
        }
        self.data = data
        guard let start = Self.number(UInt32.self, at: 4, in: data, isLittle), let entries = Self.number(UInt16.self, at: Int(start), in: data, isLittle) else { return nil }
        (self.start, self.entries) = (Int(start), Int(entries))
    }

    private static func number<T: FixedWidthInteger>(_ type: T.Type, at offset: Int, in data: Data, _ isLittle: Bool) -> T? {
        guard offset >= 0, offset <= data.count - MemoryLayout<T>.size else { return nil }
        let value = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: T.self) }
        return isLittle ? T(littleEndian: value) : T(bigEndian: value)
    }

    func number<T: FixedWidthInteger>(_ type: T.Type, at offset: Int) -> T? { Self.number(type, at: offset, in: data, isLittle) }

    func entry(_ tag: UInt16) -> Entry? {
        for index in 0..<entries {
            let place = start + 2 + 12 * index
            guard number(UInt16.self, at: place) == tag else { continue }
            guard let type = number(UInt16.self, at: place + 2), let count = number(UInt32.self, at: place + 4), let away = number(UInt32.self, at: place + 8) else { return nil }
            // Up to four bytes are in the entry itself.
            let size = [1: 1, 2: 1, 3: 2, 4: 4, 6: 1, 7: 1, 8: 2, 9: 4, 11: 4][type] ?? 8
            return Entry(type: type, count: Int(count), place: Int(count) * size <= 4 ? place + 8 : Int(away))
        }
        return nil
    }

    /// Whole numbers of 16 or 32 bits. Those that lie past the end are left out.
    func numbers(_ tag: UInt16) -> [Int]? {
        guard let entry = entry(tag), entry.type == 3 || entry.type == 4 else { return nil }
        let size = entry.type == 3 ? 2 : 4
        return (0..<min(entry.count, data.count / size)).compactMap { index in
            entry.type == 3 ? number(UInt16.self, at: entry.place + index * size).map(Int.init) : number(UInt32.self, at: entry.place + index * size).map(Int.init)
        }
    }
}
