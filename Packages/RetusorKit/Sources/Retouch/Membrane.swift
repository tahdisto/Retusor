import simd

/// Smooth values over a hole that meet the ones around it: averaged down where they're known, then filled from coarse to fine.
enum Membrane {
    static let outside: UInt8 = 0, known: UInt8 = 1, filled: UInt8 = 2

    final class Level {
        let width, height: Int
        let value, spare: UnsafeMutablePointer<SIMD4<Float>>
        /// How much a known value counts.
        let trust: UnsafeMutablePointer<Float>
        let role: UnsafeMutablePointer<UInt8>

        init(_ width: Int, _ height: Int) {
            let count = width * height
            (self.width, self.height) = (width, height)
            (value, spare, trust, role) = (.allocate(capacity: count), .allocate(capacity: count), .allocate(capacity: count), .allocate(capacity: count))
            value.initialize(repeating: .zero, count: count)
            spare.initialize(repeating: .zero, count: count)
            trust.initialize(repeating: 0, count: count)
            role.initialize(repeating: 0, count: count)
        }

        deinit {
            value.deallocate()
            spare.deallocate()
            trust.deallocate()
            role.deallocate()
        }
    }

    static func levels(_ width: Int, _ height: Int) -> [Level] {
        var levels = [Level(width, height)]
        while let last = levels.last, last.width > 2 || last.height > 2 { levels.append(Level((last.width + 1) / 2, (last.height + 1) / 2)) }
        return levels
    }

    @inline(__always) static func square(_ v: SIMD4<Float>) -> Float { let s = v * v; return s.x + s.y + s.z }

    /// How usual each difference is among the ring's. A twig that the copy doesn't have is rare, and mustn't be drawn out into it.
    static func weigh(_ level: Level, _ count: Int) {
        guard count > 0 else { return }
        let all = level.width * level.height, most = 64
        var picks: [SIMD4<Float>] = [], seen = 0
        for p in 0..<all where level.role[p] == known {
            if picks.count < most, seen * most >= picks.count * count { picks.append(level.value[p]) }
            seen += 1
        }
        var apart: [Float] = []
        for i in picks.indices { for j in 1...4 { apart.append(square(picks[i] - picks[(i + j * 13) % picks.count])) } }
        apart.sort()
        let reach = 4 * max(0.009, apart[apart.count / 2])
        picks.withUnsafeBufferPointer { picks in
            @inline(__always) func usual(_ value: SIMD4<Float>) -> Float {
                var sum: Float = 0
                for pick in picks { let u = max(0, 1 - square(value - pick) / reach); sum += u * u }
                return sum
            }
            var top: Float = 0
            for pick in picks { top = max(top, usual(pick)) }
            for p in 0..<all where level.role[p] == known {
                let r = min(1, max(0, (usual(level.value[p]) / top - 0.12) / 0.28))
                level.trust[p] = r * r * (3 - 2 * r)
            }
        }
    }

    static func spread(_ levels: [Level]) {
        for index in 1..<max(1, levels.count) { halve(levels[index - 1], to: levels[index]) }
        let last = levels[levels.count - 1], count = last.width * last.height
        var sum = SIMD4<Float>.zero, weight: Float = 1e-6
        for p in 0..<count where last.role[p] == known { sum += last.value[p] * last.trust[p]; weight += last.trust[p] }
        sum /= weight
        for p in 0..<count { last.value[p] = last.role[p] == known ? last.value[p] * last.trust[p] + sum * (1 - last.trust[p]) : sum }
        for index in stride(from: levels.count - 2, through: 0, by: -1) {
            fill(levels[index], from: levels[index + 1])
            smooth(levels[index], index == 0 ? 2 : 8)
        }
    }

    private static func halve(_ fine: Level, to coarse: Level) {
        for y in 0..<coarse.height {
            for x in 0..<coarse.width {
                var sum = SIMD4<Float>.zero, weight: Float = 0, ring = false, hole = false
                for fy in 2 * y..<min(fine.height, 2 * y + 2) {
                    for fx in 2 * x..<min(fine.width, 2 * x + 2) {
                        let p = fy * fine.width + fx
                        if fine.role[p] == known {
                            sum += fine.value[p] * fine.trust[p]
                            weight += fine.trust[p]
                            ring = true
                        } else if fine.role[p] == filled { hole = true }
                    }
                }
                let p = y * coarse.width + x
                coarse.role[p] = ring ? known : hole ? filled : outside
                coarse.value[p] = weight > 0 ? sum / weight : .zero
                coarse.trust[p] = min(1, weight)
            }
        }
    }

    private static func fill(_ fine: Level, from coarse: Level) {
        for y in 0..<fine.height {
            for x in 0..<fine.width {
                let p = y * fine.width + x
                if fine.role[p] == outside || (fine.role[p] == known && fine.trust[p] >= 1) { continue }
                let cx = (x - 1) >> 1, cy = (y - 1) >> 1
                var sum = SIMD4<Float>.zero, weight: Float = 0
                for j in 0..<2 {
                    for i in 0..<2 {
                        let gx = cx + i, gy = cy + j
                        if gx < 0 || gy < 0 || gx >= coarse.width || gy >= coarse.height || coarse.role[gy * coarse.width + gx] == outside { continue }
                        let share: Float = ((i == 1) == (x & 1 == 1) ? 0.25 : 0.75) * ((j == 1) == (y & 1 == 1) ? 0.25 : 0.75)
                        sum += coarse.value[gy * coarse.width + gx] * share
                        weight += share
                    }
                }
                guard weight > 0 else { continue }
                sum /= weight
                fine.value[p] = fine.role[p] == known ? fine.value[p] * fine.trust[p] + sum * (1 - fine.trust[p]) : sum
            }
        }
    }

    /// An even number of times, so that the last result is in `value`.
    private static func smooth(_ level: Level, _ times: Int) {
        let w = level.width, h = level.height, role = level.role
        var from = level.value, to = level.spare
        to.update(from: from, count: w * h)
        for _ in 0..<times {
            for y in 0..<h {
                for x in 0..<w {
                    let p = y * w + x
                    if role[p] != filled { continue }
                    var sum = SIMD4<Float>.zero, count: Float = 0
                    if x > 0, role[p - 1] != outside { sum += from[p - 1]; count += 1 }
                    if x + 1 < w, role[p + 1] != outside { sum += from[p + 1]; count += 1 }
                    if y > 0, role[p - w] != outside { sum += from[p - w]; count += 1 }
                    if y + 1 < h, role[p + w] != outside { sum += from[p + w]; count += 1 }
                    to[p] = count > 0 ? sum / count : from[p]
                }
            }
            swap(&from, &to)
        }
    }
}
