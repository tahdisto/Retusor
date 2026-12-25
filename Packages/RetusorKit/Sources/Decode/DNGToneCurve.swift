import Foundation

/// The curve a DNG says it should be developed with, its ProfileToneCurve. Every ProRAW has one, and neither ImageIO nor
/// Core Image tells what it is.
enum DNGToneCurve {
    private static let tag: UInt16 = 50940, float: UInt16 = 11

    /// 64 values for tones 0…1 whose square roots are evenly spaced, or nil without a curve that makes sense.
    static func read(_ url: URL) -> [Float]? {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe), let points = points(in: data) else { return nil }
        var next = 1
        return (0..<64).map { index in
            let tone = Float(index * index) / (63 * 63)
            while next < points.count - 1, points[next].x < tone { next += 1 }
            let from = points[next - 1], to = points[next]
            let part = to.x > from.x ? min(1, max(0, (tone - from.x) / (to.x - from.x))) : 1
            return from.y + (to.y - from.y) * part
        }
    }

    /// From the file's first directory, which is where the format puts it.
    private static func points(in data: Data) -> [SIMD2<Float>]? {
        let isLittle: Bool
        switch data.prefix(4) {
        case Data("II*\0".utf8): isLittle = true
        case Data("MM\0*".utf8): isLittle = false
        default: return nil
        }
        func number<T: FixedWidthInteger>(_ type: T.Type, at offset: Int) -> T? {
            guard offset >= 0, offset <= data.count - MemoryLayout<T>.size else { return nil }
            let value = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: T.self) }
            return isLittle ? T(littleEndian: value) : T(bigEndian: value)
        }
        guard let start = number(UInt32.self, at: 4).map(Int.init), let entries = number(UInt16.self, at: start) else { return nil }
        for index in 0..<Int(entries) {
            let entry = start + 2 + 12 * index
            guard number(UInt16.self, at: entry) == tag else { continue }
            guard number(UInt16.self, at: entry + 2) == float, let count = number(UInt32.self, at: entry + 4).map(Int.init), count % 2 == 0, (4...16384).contains(count),
                  let place = number(UInt32.self, at: entry + 8).map(Int.init) else { return nil }
            var points: [SIMD2<Float>] = []
            for point in 0..<count / 2 {
                guard let x = number(UInt32.self, at: place + 8 * point), let y = number(UInt32.self, at: place + 8 * point + 4) else { return nil }
                points.append(SIMD2(Float(bitPattern: x), Float(bitPattern: y)))
            }
            let isSound = points.allSatisfy { $0.x.isFinite && $0.y.isFinite && (0...1).contains($0.x) && (0...1).contains($0.y) }
            return isSound && zip(points, points.dropFirst()).allSatisfy({ $0.x <= $1.x && $0.y <= $1.y }) ? points : nil
        }
        return nil
    }
}
