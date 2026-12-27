import Dispatch
import Edits
import Engine
import Metal
import simd

/// The finished pixels of a stroke's box, already mixed with what was there along the brush's soft edge.
struct HealedPatch: Sendable {
    /// The same for a gain map, in its own pixels.
    struct Part<Pixel: Sendable>: Sendable {
        let box: PixelBox
        let pixels: [Pixel]
    }

    let box: PixelBox
    /// Alpha multiplied in, as in the photo. Only the parts of the box that the stroke touches.
    let color: [Part<SIMD4<Float16>>]
    /// In the maps' own pixels. Neighbors may share a few, which are the same in both.
    let gain: [Part<Float16>]
    let colorGain: [Part<SIMD4<Float16>>]

    var bytes: Int { color.reduce(0) { $0 + $1.pixels.count * 8 } + gain.reduce(0) { $0 + $1.pixels.count * 2 } + colorGain.reduce(0) { $0 + $1.pixels.count * 8 } }
}

/// Restores a painted place by copying the best place around it, and fitting the copy's tone to the edge.
enum Healing {
    /// What a pixel is to the piece that's being healed.
    enum Role {
        static let open: UInt8 = 0, hole: UInt8 = 1
        /// Done just now: the next piece has to meet it, but not to copy it.
        static let healed: UInt8 = 2
        /// More clear than not, or under another stroke.
        static let barred: UInt8 = 3
    }

    /// For tests: the same work on one core.
    @TaskLocal static var isInOneThread = false

    static func parallel(_ count: Int, _ body: (Int) -> Void) {
        if isInOneThread { return (0..<count).forEach(body) }
        withoutActuallyEscaping(body) {
            nonisolated(unsafe) let body = $0
            DispatchQueue.concurrentPerform(iterations: count) { body($0) }
        }
    }

    /// What `body` makes of each, in their order.
    static func each<Item, Result>(_ items: [Item], _ body: (Item) -> Result) -> [Result] {
        [Result](unsafeUninitializedCapacity: items.count) { buffer, count in
            nonisolated(unsafe) let place = buffer.baseAddress!, items = items
            parallel(items.count) { (place + $0).initialize(to: body(items[$0])) }
            count = items.count
        }
    }

    /// With alpha divided out, where there's something of it.
    @inline(__always) static func opaque(_ color: SIMD4<Float16>) -> SIMD4<Float> {
        var color = SIMD4<Float>(color)
        let alpha = color.w
        if alpha < 0.999, alpha > 0.001 {
            color /= alpha
            color.w = alpha
        }
        return color
    }

    static func read(_ texture: MTLTexture, _ box: PixelBox, level: Int = 0) -> [SIMD4<Float16>] {
        [SIMD4<Float16>](unsafeUninitializedCapacity: box.width * box.height) { buffer, count in
            read(texture, box, level: level, into: buffer.baseAddress!)
            count = box.width * box.height
        }
    }

    static func read(_ texture: MTLTexture, _ box: PixelBox, level: Int, into: UnsafeMutablePointer<SIMD4<Float16>>) {
        texture.getBytes(into, bytesPerRow: box.width * 8, from: MTLRegionMake2D(box.x0, box.y0, box.width, box.height), mipmapLevel: level)
    }

    // MARK: A stroke

    /// What repeating a stroke looks at, at most, in the photo as the strokes before it left it: the ring, or what a gain map
    /// needs. That's five of the map's pixels, and of the other stroke two that lie outside its box, and one for rounding.
    static func reads(_ stroke: RetouchStroke, in photo: SourceImage) -> PixelBox {
        let size = photo.size, coarsest = [photo.gain, photo.colorGain].compactMap(\.self).map { max(Double(size.width) / Double($0.width), Double(size.height) / Double($0.height)) }.max() ?? 0
        return StrokeCoverage.box(stroke, in: size).grown(max(StrokeShape.widestRing, Int((8 * coarsest).rounded(.up)))).clipped(size.width, size.height)
    }

    /// Whether sources have to be looked for: there are none yet, or they're of another photo.
    static func hasToSearch(_ stroke: RetouchStroke, in size: PixelSize) -> Bool {
        guard let sources = stroke.sources else { return true }
        return !StrokeShape.fits(sources, StrokeCoverage.box(stroke, in: size), in: size)
    }

    /// `below` are earlier strokes with their patches, in order. They're met, but never copied from. Those that meet `reads` are
    /// enough for a stroke with known sources; a search looks much further and needs them all. Nil when there's nothing to copy.
    /// Between two pieces it looks whether its task was cancelled.
    static func heal(_ stroke: RetouchStroke, in photo: SourceImage, below: [(stroke: RetouchStroke, patch: HealedPatch)]) throws -> (patch: HealedPatch, sources: RetouchSources)? {
        let coverage = StrokeCoverage(stroke, in: photo.size)
        guard !coverage.box.isEmpty else { return nil }
        if let sources = stroke.sources, !hasToSearch(stroke, in: photo.size) {
            guard !sources.pieces.isEmpty else { return nil }
            let work = Work(photo, coverage, StrokeShape(coverage, side: sources.side), below)
            for round in work.rounds(sources.pieces) {
                try Task.checkCancellation()
                parallel(round.count) { work.copy(round[$0]) }
            }
            return (try work.patch(sources), sources)
        }
        func healed(_ shape: StrokeShape) throws -> (HealedPatch, RetouchSources)? {
            guard shape.isWithinReach else { return nil }
            let work = Work(photo, coverage, shape, below)
            var found = try work.search(below.map(\.stroke))
            // For the few with nothing nearby, a look farther away.
            if !found.isEmpty, (1e-9..<0.1).contains(work.leftOver) {
                work.reach *= 3
                found += try work.search(below.map(\.stroke), after: found)
            }
            // Most of it restored and the rest not would be worse than nothing.
            guard !found.isEmpty, work.leftOver < 0.1 else { return nil }
            let sources = RetouchSources(side: shape.isLong ? shape.side : 0, pieces: found)
            return (try work.patch(sources), sources)
        }
        // Too large to be copied from one place, smaller pieces may find one.
        let usual = StrokeShape(coverage)
        return try healed(usual) ?? healed(StrokeShape(coverage, side: StrokeShape.smallSide, thickness: usual.thickness))
    }

    /// Whether a part of the stroke has no source, and still shows what was painted over.
    static func leavesSome(of stroke: RetouchStroke, _ sources: RetouchSources, in size: PixelSize) -> Bool {
        guard sources.side != 0, !sources.pieces.isEmpty else { return false }
        let coverage = StrokeCoverage(stroke, in: size), box = coverage.box, columns = (box.width + sources.side - 1) / sources.side, known = Set(sources.pieces.map(\.index))
        return coverage.tiles.contains { tile in
            (tile.y0..<tile.y1).contains { y in (tile.x0..<tile.x1).contains { coverage[$0, y] > 0 && !known.contains((y - box.y0) / sources.side * columns + ($0 - box.x0) / sources.side) } }
        }
    }

    /// A stroke while it's being healed.
    final class Work {
        let photo: SourceImage
        let coverage: StrokeCoverage
        let shape: StrokeShape
        private let below: [HealedPatch]
        /// The stroke's box with the ring around it.
        let area: PixelBox
        /// The photo there, alpha divided out, with the pieces healed so far; and what each pixel is.
        /// Filled in where the stroke is, and around that.
        let canvas: Plane<SIMD4<Float16>>
        let role: Plane<UInt8>
        /// How far away a source may be.
        var reach: Int
        /// The strokes that nothing is copied from under, once a search has asked for them.
        var barred: [StrokeCoverage] = []

        init(_ photo: SourceImage, _ coverage: StrokeCoverage, _ shape: StrokeShape, _ below: [(stroke: RetouchStroke, patch: HealedPatch)]) {
            (self.photo, self.coverage, self.shape, self.below, reach) = (photo, coverage, shape, below.map(\.patch), shape.reach)
            area = coverage.box.grown(shape.ring).clipped(photo.size.width, photo.size.height)
            canvas = Plane(empty: area.width, area.height)
            // Zero is `Role.open`.
            role = Plane(empty: area.width, area.height)
            for tile in coverage.tiles {
                let box = tile.grown(shape.ring).within(area), before = underneath(box)
                for y in 0..<box.height {
                    for x in 0..<box.width {
                        let color = Healing.opaque(before[y * box.width + x]), p = place(x + box.x0, y + box.y0)
                        if color.w < 0.5 { role.at[p] = Role.barred }
                        canvas.at[p] = SIMD4<Float16>(color)
                    }
                }
            }
            for tile in coverage.tiles { for y in tile.y0..<tile.y1 { for x in tile.x0..<tile.x1 where coverage[x, y] > 0 { role.at[place(x, y)] = Role.hole } } }
        }

        /// As the strokes below left it, alpha multiplied in.
        private func underneath(_ box: PixelBox) -> [SIMD4<Float16>] {
            var pixels = Healing.read(photo.color, box)
            for patch in below where patch.box.meets(box) { for part in patch.color { Healing.lay(part, over: &pixels, box) } }
            return pixels
        }

        /// The share of the stroke that nothing was found for.
        var leftOver: Double {
            var all = 0, left = 0
            for tile in coverage.tiles {
                for y in tile.y0..<tile.y1 {
                    for x in tile.x0..<tile.x1 where coverage[x, y] > 0 {
                        all += 1
                        if role.at[place(x, y)] == Role.hole { left += 1 }
                    }
                }
            }
            return Double(left) / Double(max(1, all))
        }

        @inline(__always) func place(_ x: Int, _ y: Int) -> Int { (y - area.y0) * area.width + x - area.x0 }

        /// Mixed with what was there by how much the brush covers. Alpha stays as it is.
        func patch(_ sources: RetouchSources) throws -> HealedPatch {
            let color = Healing.each(coverage.tiles) { tile in
                var pixels = underneath(tile), index = 0
                for y in tile.y0..<tile.y1 {
                    for x in tile.x0..<tile.x1 {
                        defer { index += 1 }
                        let p = place(x, y), covered = coverage[x, y]
                        guard covered > 0, role.at[p] == Role.healed else { continue }
                        let was = SIMD4<Float>(pixels[index])
                        var now = SIMD4<Float>(canvas.at[p]) * was.w
                        now.w = was.w
                        pixels[index] = SIMD4<Float16>(was + (now - was) * covered)
                    }
                }
                return HealedPatch.Part(box: tile, pixels: pixels)
            }
            return HealedPatch(box: coverage.box, color: color, gain: try photo.gain.map { try gain($0, sources) } ?? [], colorGain: try photo.colorGain.map { try colorGain($0, sources) } ?? [])
        }

        // MARK: Copying

        /// Pieces that can be copied at the same time, as none of them looks at another. Those that do keep their order.
        func rounds(_ pieces: [RetouchSources.Piece]) -> [[RetouchSources.Piece]] {
            var rounds: [[RetouchSources.Piece]] = [], placed: [(cell: PixelBox, round: Int)] = []
            for piece in pieces {
                let cell = shape.cell(piece.index), around = cell.grown(shape.ring), round = placed.reduce(0) { $1.cell.meets(around) ? max($0, $1.round + 1) : $0 }
                placed.append((cell, round))
                if round == rounds.count { rounds.append([]) }
                rounds[round].append(piece)
            }
            return rounds
        }

        /// Copies one piece from its source and fits its tone.
        func copy(_ piece: RetouchSources.Piece) {
            let ring = shape.ring, cell = shape.cell(piece.index), box = cell.grown(ring).clipped(area.x1, area.y1).within(area)
            let from = box.moved(piece.dx, piece.dy), inside = from.clipped(photo.size.width, photo.size.height), w = box.width, h = box.height
            guard !box.isEmpty, !inside.isEmpty else { return }
            let there = Plane<SIMD4<Float16>>(inside.width, inside.height, .zero)
            Healing.read(photo.color, inside, level: 0, into: there.at)

            let levels = Membrane.levels(w, h), first = levels[0], distance = distances(to: cell, in: box), copied = Plane<SIMD4<Float>>(w, h, .zero)
            Healing.parallel(h) { y in
                for x in 0..<w {
                    let p = y * w + x, sx = x + from.x0 - inside.x0, sy = y + from.y0 - inside.y0
                    guard distance.at[p] <= 3 * ring, sx >= 0, sy >= 0, sx < inside.width, sy < inside.height else {
                        if distance.at[p] == 0 { first.role[p] = Membrane.filled }
                        continue
                    }
                    copied.at[p] = HealTone.encode(Healing.opaque(there.at[sy * inside.width + sx]))
                    if distance.at[p] == 0 { first.role[p] = Membrane.filled; continue }
                    let c = place(x + box.x0, y + box.y0)
                    guard role.at[c] == Role.open || role.at[c] == Role.healed else { continue }
                    first.role[p] = Membrane.known
                    first.value[p] = HealTone.encode(SIMD4<Float>(canvas.at[c])) - copied.at[p]
                }
            }
            Membrane.weigh(first, (0..<w * h).reduce(0) { $0 + (first.role[$1] == Membrane.known ? 1 : 0) })
            discount(first, distance, box)
            Membrane.spread(levels)
            Healing.parallel(h) { y in
                for x in 0..<w where distance.at[y * w + x] == 0 {
                    let p = y * w + x, c = place(x + box.x0, y + box.y0)
                    var value = SIMD4<Float16>(HealTone.decode(copied.at[p] + first.value[p]))
                    value.w = 1
                    canvas.at[c] = value
                    role.at[c] = Role.healed
                }
            }
        }

        /// What's left of the painted-over thing beside the hole mustn't color it. What that was is told by the photo as it was
        /// decoded: a stroke before this one may have restored a part of it.
        private func discount(_ level: Membrane.Level, _ distance: Plane<Int32>, _ box: PixelBox) {
            func tone(_ p: Int) -> SIMD4<Float> { HealTone.encode(SIMD4<Float>(canvas.at[place(p % box.width + box.x0, p / box.width + box.y0)])) }
            let decoded = Healing.read(photo.color, box)
            var around = SIMD4<Float>.zero, outside: Float = 0
            for p in 0..<distance.count where distance.at[p] != 0 && level.role[p] == Membrane.known {
                around += tone(p)
                outside += 1
            }
            guard outside > 0 else { return }
            around /= outside
            // By the pixels that stand out: a brush much larger than the thing covers more of what's around it.
            var content = SIMD4<Float>.zero, inside: Float = 0
            for p in 0..<distance.count where distance.at[p] == 0 {
                let value = HealTone.encode(Healing.opaque(decoded[p])), share = Membrane.square(value - around)
                content += value * share
                inside += share
            }
            guard inside > 0 else { return }
            content /= inside
            // Not a little of it either: where there's nothing else, that adds up from size to size.
            let near = 0.25 * Membrane.square(content - around)
            for p in 0..<distance.count where level.role[p] == Membrane.known && Membrane.square(tone(p) - content) < near { level.trust[p] = 0 }
        }

        /// To a piece's own unhealed pixels: 3 for a step to the side, 4 for one to a corner.
        func distances(to cell: PixelBox, in box: PixelBox) -> Plane<Int32> {
            let plane = Plane<Int32>(box.width, box.height, 1 << 20)
            for y in max(cell.y0, box.y0)..<min(cell.y1, box.y1) {
                for x in max(cell.x0, box.x0)..<min(cell.x1, box.x1) where role.at[place(x, y)] == Role.hole { plane.at[(y - box.y0) * box.width + x - box.x0] = 0 }
            }
            plane.spreadDistances()
            return plane
        }

        // MARK: Gain maps

        private func gain(_ map: MTLTexture, _ sources: RetouchSources) throws -> [HealedPatch.Part<Float16>] {
            try healedMap(map, sources, { box in
                var values = [Float16](repeating: 0, count: box.width * box.height)
                map.getBytes(&values, bytesPerRow: box.width * 2, from: MTLRegionMake2D(box.x0, box.y0, box.width, box.height), mipmapLevel: 0)
                return values.map { SIMD4<Float>(Float($0), 0, 0, 0) }
            }, \.gain, { SIMD4<Float>(Float($0), 0, 0, 0) }, { Float16($0.x) })
        }

        private func colorGain(_ map: MTLTexture, _ sources: RetouchSources) throws -> [HealedPatch.Part<SIMD4<Float16>>] {
            try healedMap(map, sources, { Healing.read(map, $0).map { SIMD4<Float>($0) } }, \.colorGain, { SIMD4<Float>($0) }, { SIMD4<Float16>($0) })
        }

        /// Copied from the same places as the color. What's around a map's pixel is in it as well, so the hole is a pixel wider.
        private func healedMap<Pixel>(_ map: MTLTexture, _ sources: RetouchSources, _ read: (PixelBox) -> [SIMD4<Float>], _ part: KeyPath<HealedPatch, [HealedPatch.Part<Pixel>]>,
                                      _ open: (Pixel) -> SIMD4<Float>, _ close: (SIMD4<Float>) -> Pixel) throws -> [HealedPatch.Part<Pixel>] {
            let ring = 3, across = Float(photo.size.width) / Float(map.width), down = Float(photo.size.height) / Float(map.height), hole = coverage.box
            func inMap(_ box: PixelBox, _ more: Int) -> PixelBox {
                PixelBox(x0: Int(Float(box.x0) / across) - more, y0: Int(Float(box.y0) / down) - more, x1: Int(Float(box.x1) / across) + more + 1, y1: Int(Float(box.y1) / down) + more + 1).clipped(map.width, map.height)
            }
            let tiles = coverage.tiles.map { inMap($0, 2) }.filter { !$0.isEmpty }, around = inMap(hole, 2).grown(ring).clipped(map.width, map.height), w = around.width, h = around.height
            guard !tiles.isEmpty else { return [] }
            // Zero is `Membrane.outside`: what isn't looked at, and later the hole. In `piece` it's none, and one is the first.
            let values = Plane<SIMD4<Float>>(empty: w, h), state = Plane<UInt8>(empty: w, h), piece = Plane<Int32>(empty: w, h)
            func place(_ x: Int, _ y: Int) -> Int { (y - around.y0) * w + x - around.x0 }
            for tile in tiles {
                let box = tile.grown(ring).within(around)
                var pixels = read(box)
                for patch in below {
                    for part in patch[keyPath: part] {
                        let shared = part.box.within(box)
                        guard !shared.isEmpty else { continue }
                        for y in shared.y0..<shared.y1 { for x in shared.x0..<shared.x1 { pixels[(y - box.y0) * box.width + x - box.x0] = open(part.pixels[(y - part.box.y0) * part.box.width + x - part.box.x0]) } }
                    }
                }
                for y in box.y0..<box.y1 { for x in box.x0..<box.x1 { (values.at[place(x, y)], state.at[place(x, y)]) = (pixels[(y - box.y0) * box.width + x - box.x0], Membrane.known) } }
            }
            // The piece each of the hole's pixels belongs to.
            for tile in tiles {
                Healing.parallel(tile.height) { row in
                    let y = tile.y0 + row
                    for x in tile.x0..<tile.x1 where piece.at[place(x, y)] == 0 {
                        let left = Int(Float(x - 1) * across), right = Int(Float(x + 2) * across), top = Int(Float(y - 1) * down), bottom = Int(Float(y + 2) * down)
                        guard (max(top, hole.y0)..<max(top, hole.y0, min(bottom, hole.y1))).contains(where: { row in (max(left, hole.x0)..<max(left, hole.x0, min(right, hole.x1))).contains { coverage[$0, row] > 0 } }) else { continue }
                        let px = min(hole.x1 - 1, max(hole.x0, Int((Float(x) + 0.5) * across))), py = min(hole.y1 - 1, max(hole.y0, Int((Float(y) + 0.5) * down)))
                        piece.at[place(x, y)] = Int32(shape.cells > 1 ? (py - hole.y0) / shape.side * shape.columns + (px - hole.x0) / shape.side : 0) + 1
                        state.at[place(x, y)] = Membrane.outside
                    }
                }
            }
            for source in sources.pieces {
                try Task.checkCancellation()
                let window = inMap(shape.cell(source.index), 2).grown(ring).within(around), columns = window.width, rows = window.height
                guard !window.isEmpty else { continue }
                let dx = Float(source.dx) / across, dy = Float(source.dy) / down, levels = Membrane.levels(columns, rows), first = levels[0]
                // Bilinear, as the source needn't fall on the map's pixels.
                let needed = window.moved(Int(dx.rounded(.down)), Int(dy.rounded(.down))).grown(1).clipped(map.width, map.height)
                guard !needed.isEmpty else { continue }
                let there = read(needed)
                func sample(_ x: Int, _ y: Int) -> SIMD4<Float> {
                    let fx = min(Float(needed.width) - 1, max(0, Float(x - needed.x0) + dx)), fy = min(Float(needed.height) - 1, max(0, Float(y - needed.y0) + dy))
                    let i = min(needed.width - 1, Int(fx)), j = min(needed.height - 1, Int(fy)), i1 = min(needed.width - 1, i + 1), j1 = min(needed.height - 1, j + 1), u = fx - Float(i), v = fy - Float(j)
                    let upper = there[j * needed.width + i] * (1 - u) + there[j * needed.width + i1] * u, lower = there[j1 * needed.width + i] * (1 - u) + there[j1 * needed.width + i1] * u
                    return upper * (1 - v) + lower * v
                }
                var copied = [SIMD4<Float>](repeating: .zero, count: columns * rows), low = SIMD4<Float>(repeating: .infinity)
                for y in 0..<rows {
                    for x in 0..<columns {
                        let p = y * columns + x, q = place(x + window.x0, y + window.y0)
                        copied[p] = sample(x + window.x0, y + window.y0)
                        if piece.at[q] == Int32(source.index) + 1, state.at[q] == Membrane.outside {
                            first.role[p] = Membrane.filled
                        } else if state.at[q] == Membrane.known {
                            (first.role[p], first.trust[p], first.value[p]) = (Membrane.known, 1, values.at[q] - copied[p])
                            low = simd_min(low, simd_min(values.at[q], copied[p]))
                        }
                    }
                }
                Membrane.spread(levels)
                for p in 0..<columns * rows where first.role[p] == Membrane.filled {
                    let q = place(p % columns + window.x0, p / columns + window.y0)
                    values.at[q] = simd_max(low, copied[p] + first.value[p])
                    state.at[q] = Membrane.known
                }
            }
            return Healing.each(tiles) { tile in
                var pixels: [Pixel] = []
                pixels.reserveCapacity(tile.width * tile.height)
                for y in tile.y0..<tile.y1 { for x in tile.x0..<tile.x1 { pixels.append(close(values.at[place(x, y)])) } }
                return .init(box: tile, pixels: pixels)
            }
        }
    }

    /// Where two boxes meet.
    static func lay(_ part: HealedPatch.Part<SIMD4<Float16>>, over pixels: inout [SIMD4<Float16>], _ box: PixelBox) {
        let shared = part.box.within(box)
        guard !shared.isEmpty else { return }
        for y in shared.y0..<shared.y1 { for x in shared.x0..<shared.x1 { pixels[(y - box.y0) * box.width + x - box.x0] = part.pixels[(y - part.box.y0) * part.box.width + x - part.box.x0] } }
    }
}

extension PixelBox {
    func within(_ other: Self) -> Self { Self(x0: max(x0, other.x0), y0: max(y0, other.y0), x1: min(x1, other.x1), y1: min(y1, other.y1)) }
}

extension Plane where Value == Int32 {
    /// From the zeros outward: 3 for a step to the side, 4 for one to a corner.
    func spreadDistances() {
        let w = width, h = height, d = at
        for y in 0..<h {
            for x in 0..<w {
                let p = y * w + x
                var value = d[p]
                if value == 0 { continue }
                if x > 0 { value = min(value, d[p - 1] + 3) }
                if y > 0 {
                    value = min(value, d[p - w] + 3)
                    if x > 0 { value = min(value, d[p - w - 1] + 4) }
                    if x + 1 < w { value = min(value, d[p - w + 1] + 4) }
                }
                d[p] = value
            }
        }
        for y in stride(from: h - 1, through: 0, by: -1) {
            for x in stride(from: w - 1, through: 0, by: -1) {
                let p = y * w + x
                var value = d[p]
                if value == 0 { continue }
                if x + 1 < w { value = min(value, d[p + 1] + 3) }
                if y + 1 < h {
                    value = min(value, d[p + w] + 3)
                    if x + 1 < w { value = min(value, d[p + w + 1] + 4) }
                    if x > 0 { value = min(value, d[p + w - 1] + 4) }
                }
                d[p] = value
            }
        }
    }
}
