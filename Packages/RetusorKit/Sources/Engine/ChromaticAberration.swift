import Foundation
import Metal
import simd

/// How much larger the lens drew red and blue than green, which shows as colored edges away from the center.
struct ChromaticAberration: Hashable {
    var red: Float
    var blue: Float

    static let none = Self(red: 1, blue: 1)
    /// The most a lens is taken to be off by.
    private static let reach: Float = 0.003

    /// Compares red and blue with green on the busiest parts of the photo, away from its center where they'd agree.
    static func measure(_ source: SourceImage) -> Self {
        let size = source.size, center = SIMD2(Float(size.width), Float(size.height)) / 2, farthest = simd_length(center)
        let side = 64, margin = Int((farthest * reach).rounded(.up)) + 2, whole = side + 2 * margin
        guard min(size.width, size.height) >= whole else { return none }

        struct Tile { var corner: SIMD2<Float>; var pixels: [SIMD3<Float>]; var busyness: Float }
        var tiles: [Tile] = []
        for row in 0..<8 {
            for column in 0..<12 {
                let x = (size.width - whole) * column / 11, y = (size.height - whole) * row / 7
                let middle = SIMD2(Float(x + whole / 2), Float(y + whole / 2))
                guard simd_distance(middle, center) > 0.35 * farthest else { continue }
                var halves = [SIMD4<Float16>](repeating: .zero, count: whole * whole)
                halves.withUnsafeMutableBytes {
                    source.color.getBytes($0.baseAddress!, bytesPerRow: whole * 8, from: MTLRegionMake2D(x, y, whole, whole), mipmapLevel: 0)
                }
                let pixels = halves.map { pixel in SIMD3(log2(max(0, Float(pixel.x)) + 0.01), log2(max(0, Float(pixel.y)) + 0.01), log2(max(0, Float(pixel.z)) + 0.01)) }
                var busyness: Float = 0
                for index in stride(from: whole + 1, to: pixels.count, by: 3) { busyness += abs(pixels[index].y - pixels[index - 1].y) + abs(pixels[index].y - pixels[index - whole].y) }
                tiles.append(Tile(corner: SIMD2(Float(x), Float(y)), pixels: pixels, busyness: busyness))
            }
        }
        tiles = Array(tiles.sorted { $0.busyness > $1.busyness }.prefix(20))

        /// How badly a channel, drawn at `scale`, disagrees with green: what's left of the difference in each small
        /// block once its average, the block's own color, is taken out.
        func disagreement(_ channel: Int, _ scale: Float) -> Float {
            var sum: Float = 0
            for tile in tiles {
                tile.pixels.withUnsafeBufferPointer { pixels in
                    for block in 0..<16 {
                        let left = margin + block % 4 * 16, top = margin + block / 4 * 16
                        var mean: Float = 0, square: Float = 0, green: Float = 0, greenSquare: Float = 0
                        for y in top..<top + 16 {
                            for x in left..<left + 16 {
                                let place = SIMD2(Float(x) + 0.5, Float(y) + 0.5) + tile.corner - center
                                let moved = place * scale + center - tile.corner - 0.5
                                let i = Int(moved.x), j = Int(moved.y), fx = moved.x - Float(i), fy = moved.y - Float(j), at = j * whole + i
                                let above = pixels[at][channel] * (1 - fx) + pixels[at + 1][channel] * fx
                                let below = pixels[at + whole][channel] * (1 - fx) + pixels[at + whole + 1][channel] * fx
                                let reference = pixels[y * whole + x].y, difference = above * (1 - fy) + below * fy - reference
                                mean += difference
                                square += difference * difference
                                green += reference
                                greenSquare += reference * reference
                            }
                        }
                        // A block with nothing in it can't tell.
                        guard greenSquare / 256 - green * green / 65536 > 0.01 else { continue }
                        sum += max(0, square / 256 - mean * mean / 65536).squareRoot()
                    }
                }
            }
            return sum
        }

        func best(_ channel: Int) -> Float {
            let steps = 12, step = reach / Float(steps)
            let found = (-steps...steps).map { disagreement(channel, 1 + Float($0) * step) }
            guard let least = found.indices.min(by: { found[$0] < found[$1] }), found[least] < 0.97 * found[steps] else { return 1 }
            var offset: Float = 0
            if least > 0, least < found.count - 1 {
                let before = found[least - 1], here = found[least], after = found[least + 1], bend = before - 2 * here + after
                // Two straight sides meet in a point rather than a bowl, which this finds as well.
                if bend > 0 { offset = 0.5 * (before - after) / max(before - here, after - here) }
            }
            return 1 + (Float(least - steps) + offset) * step
        }
        return Self(red: best(0), blue: best(2))
    }
}
