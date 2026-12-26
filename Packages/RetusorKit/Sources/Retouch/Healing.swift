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
    /// Alpha multiplied in, as in the photo.
    let color: [SIMD4<Float16>]
    let gain: Part<Float16>?
    let colorGain: Part<SIMD4<Float16>>?
}

/// Restores a painted place by copying the best place around it, and fitting the copy's tone to the edge.
enum Healing {
    /// What a pixel is to the piece that's being healed.
    enum Role {
        static let open: UInt8 = 0, hole: UInt8 = 1
        /// Done just now: the next piece has to meet it, but not to copy it.
        static let healed: UInt8 = 2
        /// Clear, or under another stroke.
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

    /// What repeating a stroke looks at in the photo as the strokes before it left it.
    static func reads(_ stroke: RetouchStroke, in size: PixelSize) -> PixelBox {
        let coverage = StrokeCoverage(stroke, in: size)
        return coverage.box.grown(StrokeShape(coverage, side: stroke.sources?.side ?? 0).ring).clipped(size.width, size.height)
    }

    /// Whether sources have to be looked for: there are none yet, or they're of another photo.
    static func hasToSearch(_ stroke: RetouchStroke, in size: PixelSize) -> Bool {
        guard let sources = stroke.sources else { return true }
        let shape = StrokeShape(StrokeCoverage(stroke, in: size), side: sources.side)
        return !sources.pieces.allSatisfy { $0.index < shape.cells && !shape.cell($0.index).moved($0.dx, $0.dy).clipped(size.width, size.height).isEmpty }
    }

    /// `below` are earlier strokes with their patches, in order. They're met, but never copied from. Those that meet `reads` are
    /// enough for a stroke with known sources; a search looks much further and needs them all. Nil when there's nothing to copy.
    static func heal(_ stroke: RetouchStroke, in photo: SourceImage, below: [(stroke: RetouchStroke, patch: HealedPatch)]) -> (patch: HealedPatch, sources: RetouchSources)? {
        let coverage = StrokeCoverage(stroke, in: photo.size)
        guard !coverage.box.isEmpty else { return nil }
        if let sources = stroke.sources, !hasToSearch(stroke, in: photo.size) {
            guard !sources.pieces.isEmpty else { return nil }
            let work = Work(photo, coverage, StrokeShape(coverage, side: sources.side), below)
            for piece in sources.pieces { work.copy(piece) }
            return (work.patch(sources), sources)
        }
        let shape = StrokeShape(coverage), work = Work(photo, coverage, shape, below)
        let found = work.search(below.map(\.stroke))
        if !found.isEmpty {
            let sources = RetouchSources(side: shape.cells > 1 ? shape.side : 0, pieces: found)
            return (work.patch(sources), sources)
        }
        // Too large to be copied from one place: smaller pieces may find one.
        let small = Work(photo, coverage, StrokeShape(coverage, side: StrokeShape.smallSide), below), pieces = small.search(below.map(\.stroke))
        guard !pieces.isEmpty else { return nil }
        let sources = RetouchSources(side: StrokeShape.smallSide, pieces: pieces)
        return (small.patch(sources), sources)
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
        let canvas: Plane<SIMD4<Float16>>
        let role: Plane<UInt8>
        /// As the strokes below left it, and as it was decoded, alpha multiplied in.
        private let before, decoded: Plane<SIMD4<Float16>>

        init(_ photo: SourceImage, _ coverage: StrokeCoverage, _ shape: StrokeShape, _ below: [(stroke: RetouchStroke, patch: HealedPatch)]) {
            (self.photo, self.coverage, self.shape, self.below) = (photo, coverage, shape, below.map(\.patch))
            area = coverage.box.grown(shape.ring).clipped(photo.size.width, photo.size.height)
            canvas = Plane(area.width, area.height, .zero)
            before = Plane(area.width, area.height, .zero)
            role = Plane(area.width, area.height, Role.open)
            decoded = Plane(area.width, area.height, .zero)
            Healing.read(photo.color, area, level: 0, into: decoded.at)
            before.at.update(from: decoded.at, count: decoded.count)
            for patch in self.below { Healing.lay(patch.color, patch.box, over: before, area) }
            for p in 0..<canvas.count {
                var color = SIMD4<Float>(before.at[p])
                let alpha = color.w
                if alpha < 0.999 { role.at[p] = Role.barred }
                if alpha < 0.999, alpha > 0.001 {
                    color /= alpha
                    color.w = alpha
                }
                canvas.at[p] = SIMD4<Float16>(color)
            }
            let box = coverage.box
            for y in 0..<box.height { for x in 0..<box.width where coverage.plane.at[y * box.width + x] > 0 { role.at[place(x + box.x0, y + box.y0)] = Role.hole } }
        }

        @inline(__always) func place(_ x: Int, _ y: Int) -> Int { (y - area.y0) * area.width + x - area.x0 }

        /// Mixed with what was there by how much the brush covers. Alpha stays as it is.
        func patch(_ sources: RetouchSources) -> HealedPatch {
            let box = coverage.box
            var color = [SIMD4<Float16>]()
            color.reserveCapacity(box.width * box.height)
            for y in box.y0..<box.y1 {
                for x in box.x0..<box.x1 {
                    let p = place(x, y), covered = coverage[x, y]
                    guard covered > 0, role.at[p] == Role.healed else { color.append(before.at[p]); continue }
                    let was = SIMD4<Float>(before.at[p])
                    var now = SIMD4<Float>(canvas.at[p]) * was.w
                    now.w = was.w
                    color.append(SIMD4<Float16>(was + (now - was) * covered))
                }
            }
            return HealedPatch(box: box, color: color, gain: photo.gain.flatMap { gain($0, sources) }, colorGain: photo.colorGain.flatMap { colorGain($0, sources) })
        }

        // MARK: Copying

        /// Copies one piece from its source and fits its tone.
        func copy(_ piece: RetouchSources.Piece) {
            let ring = shape.ring, cell = shape.cell(piece.index), box = cell.grown(ring).clipped(area.x1, area.y1).within(area)
            let from = box.moved(piece.dx, piece.dy), inside = from.clipped(photo.size.width, photo.size.height), w = box.width, h = box.height
            guard !box.isEmpty, !inside.isEmpty else { return }
            let there = Plane<SIMD4<Float16>>(inside.width, inside.height, .zero)
            Healing.read(photo.color, inside, level: 0, into: there.at)

            let levels = Membrane.levels(w, h), first = levels[0], distance = distances(to: cell, in: box), copied = Plane<SIMD4<Float>>(w, h, .zero)
            var count = 0
            for y in 0..<h {
                for x in 0..<w {
                    let p = y * w + x, sx = x + from.x0 - inside.x0, sy = y + from.y0 - inside.y0
                    guard distance.at[p] <= 3 * ring, sx >= 0, sy >= 0, sx < inside.width, sy < inside.height else {
                        if distance.at[p] == 0 { first.role[p] = Membrane.filled }
                        continue
                    }
                    copied.at[p] = HealTone.encode(SIMD4<Float>(there.at[sy * inside.width + sx]))
                    if distance.at[p] == 0 { first.role[p] = Membrane.filled; continue }
                    let c = place(x + box.x0, y + box.y0)
                    guard role.at[c] == Role.open || role.at[c] == Role.healed else { continue }
                    first.role[p] = Membrane.known
                    first.value[p] = HealTone.encode(SIMD4<Float>(canvas.at[c])) - copied.at[p]
                    count += 1
                }
            }
            Membrane.weigh(first, count)
            discount(first, distance, box)
            Membrane.spread(levels)
            for y in 0..<h {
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
            func tone(_ p: Int, _ of: Plane<SIMD4<Float16>>) -> SIMD4<Float> { HealTone.encode(SIMD4<Float>(of.at[place(p % box.width + box.x0, p / box.width + box.y0)])) }
            var around = SIMD4<Float>.zero, outside: Float = 0
            for p in 0..<distance.count where distance.at[p] != 0 && level.role[p] == Membrane.known {
                around += tone(p, canvas)
                outside += 1
            }
            guard outside > 0 else { return }
            around /= outside
            // By the pixels that stand out: a brush much larger than the thing covers more of what's around it.
            var content = SIMD4<Float>.zero, inside: Float = 0
            for p in 0..<distance.count where distance.at[p] == 0 {
                let value = tone(p, decoded), share = Membrane.square(value - around)
                content += value * share
                inside += share
            }
            guard inside > 0 else { return }
            content /= inside
            // Not a little of it either: where there's nothing else, that adds up from size to size.
            let near = 0.25 * Membrane.square(content - around)
            for p in 0..<distance.count where level.role[p] == Membrane.known && Membrane.square(tone(p, canvas) - content) < near { level.trust[p] = 0 }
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

        private func gain(_ map: MTLTexture, _ sources: RetouchSources) -> HealedPatch.Part<Float16>? {
            healedMap(map, sources, { box in
                var values = [Float16](repeating: 0, count: box.width * box.height)
                map.getBytes(&values, bytesPerRow: box.width * 2, from: MTLRegionMake2D(box.x0, box.y0, box.width, box.height), mipmapLevel: 0)
                return values.map { SIMD4<Float>(Float($0), 0, 0, 0) }
            }, \.gain, { SIMD4<Float>(Float($0), 0, 0, 0) }, { Float16($0.x) })
        }

        private func colorGain(_ map: MTLTexture, _ sources: RetouchSources) -> HealedPatch.Part<SIMD4<Float16>>? {
            healedMap(map, sources, { Healing.read(map, $0).map { SIMD4<Float>($0) } }, \.colorGain, { SIMD4<Float>($0) }, { SIMD4<Float16>($0) })
        }

        /// Copied from the same places as the color. What's around a map's pixel is in it as well, so the hole is a pixel wider.
        private func healedMap<Pixel>(_ map: MTLTexture, _ sources: RetouchSources, _ read: (PixelBox) -> [SIMD4<Float>], _ part: KeyPath<HealedPatch, HealedPatch.Part<Pixel>?>,
                                      _ open: (Pixel) -> SIMD4<Float>, _ close: (SIMD4<Float>) -> Pixel) -> HealedPatch.Part<Pixel>? {
            let ring = 3, across = Float(photo.size.width) / Float(map.width), down = Float(photo.size.height) / Float(map.height), hole = coverage.box
            func inMap(_ box: PixelBox, _ more: Int) -> PixelBox {
                PixelBox(x0: Int(Float(box.x0) / across) - more, y0: Int(Float(box.y0) / down) - more, x1: Int(Float(box.x1) / across) + more + 1, y1: Int(Float(box.y1) / down) + more + 1).clipped(map.width, map.height)
            }
            let box = inMap(hole, 2), around = box.grown(ring).clipped(map.width, map.height), w = around.width, h = around.height
            guard !box.isEmpty else { return nil }
            var values = read(around), state = [UInt8](repeating: Membrane.known, count: w * h)
            for patch in below {
                guard let part = patch[keyPath: part] else { continue }
                let shared = part.box.within(around)
                for y in shared.y0..<max(shared.y0, shared.y1) { for x in shared.x0..<max(shared.x0, shared.x1) { values[(y - around.y0) * w + x - around.x0] = open(part.pixels[(y - part.box.y0) * part.box.width + x - part.box.x0]) } }
            }
            // The piece each of the hole's pixels belongs to.
            var piece = [Int](repeating: -1, count: w * h)
            for y in 0..<h {
                for x in 0..<w {
                    let left = Int(Float(x + around.x0 - 1) * across), right = Int(Float(x + around.x0 + 2) * across), top = Int(Float(y + around.y0 - 1) * down), bottom = Int(Float(y + around.y0 + 2) * down)
                    guard (max(top, hole.y0)..<max(top, hole.y0, min(bottom, hole.y1))).contains(where: { row in (max(left, hole.x0)..<max(left, hole.x0, min(right, hole.x1))).contains { coverage[$0, row] > 0 } }) else { continue }
                    let px = min(hole.x1 - 1, max(hole.x0, Int((Float(x + around.x0) + 0.5) * across))), py = min(hole.y1 - 1, max(hole.y0, Int((Float(y + around.y0) + 0.5) * down)))
                    piece[y * w + x] = shape.cells > 1 ? (py - hole.y0) / shape.side * shape.columns + (px - hole.x0) / shape.side : 0
                    state[y * w + x] = Membrane.outside
                }
            }
            for source in sources.pieces {
                let dx = Float(source.dx) / across, dy = Float(source.dy) / down, levels = Membrane.levels(w, h), first = levels[0]
                // Bilinear, as the source needn't fall on the map's pixels.
                let needed = around.moved(Int(dx.rounded(.down)), Int(dy.rounded(.down))).grown(1).clipped(map.width, map.height)
                guard !needed.isEmpty else { continue }
                let there = read(needed)
                func sample(_ x: Int, _ y: Int) -> SIMD4<Float> {
                    let fx = min(Float(needed.width) - 1, max(0, Float(x + around.x0 - needed.x0) + dx)), fy = min(Float(needed.height) - 1, max(0, Float(y + around.y0 - needed.y0) + dy))
                    let i = min(needed.width - 1, Int(fx)), j = min(needed.height - 1, Int(fy)), i1 = min(needed.width - 1, i + 1), j1 = min(needed.height - 1, j + 1), u = fx - Float(i), v = fy - Float(j)
                    let upper = there[j * needed.width + i] * (1 - u) + there[j * needed.width + i1] * u, lower = there[j1 * needed.width + i] * (1 - u) + there[j1 * needed.width + i1] * u
                    return upper * (1 - v) + lower * v
                }
                var copied = [SIMD4<Float>](repeating: .zero, count: w * h), low = SIMD4<Float>(repeating: .infinity)
                for y in 0..<h {
                    for x in 0..<w {
                        let p = y * w + x
                        copied[p] = sample(x, y)
                        if piece[p] == source.index, state[p] == Membrane.outside {
                            first.role[p] = Membrane.filled
                        } else if state[p] == Membrane.known {
                            (first.role[p], first.trust[p], first.value[p]) = (Membrane.known, 1, values[p] - copied[p])
                            low = simd_min(low, simd_min(values[p], copied[p]))
                        }
                    }
                }
                Membrane.spread(levels)
                for p in 0..<w * h where first.role[p] == Membrane.filled {
                    values[p] = simd_max(low, copied[p] + first.value[p])
                    state[p] = Membrane.known
                }
            }
            var pixels: [Pixel] = []
            pixels.reserveCapacity(box.width * box.height)
            for y in box.y0..<box.y1 { for x in box.x0..<box.x1 { pixels.append(close(values[(y - around.y0) * w + x - around.x0])) } }
            return .init(box: box, pixels: pixels)
        }
    }

    /// Where two boxes meet.
    static func lay(_ pixels: [SIMD4<Float16>], _ box: PixelBox, over plane: Plane<SIMD4<Float16>>, _ area: PixelBox) {
        let shared = box.within(area)
        guard !shared.isEmpty else { return }
        for y in shared.y0..<shared.y1 { for x in shared.x0..<shared.x1 { plane.at[(y - area.y0) * area.width + x - area.x0] = pixels[(y - box.y0) * box.width + x - box.x0] } }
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
