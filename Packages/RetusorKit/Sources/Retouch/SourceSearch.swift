import Edits
import Engine
import Metal
import simd

/// The photo around a stroke at one scale: tones, with how busy it is there in `w`, and what each pixel is.
private final class Field: @unchecked Sendable {
    let width, height: Int
    let tone: UnsafeMutablePointer<SIMD4<Float>>
    let role: UnsafeMutablePointer<UInt8>
    /// Whether a pixel may be copied from. At the smaller sizes that's when half of what it stands for may, or a source right
    /// beside the hole, the likeliest of all, would never be looked at.
    let isFree: UnsafeMutablePointer<Bool>

    init(_ width: Int, _ height: Int) {
        (self.width, self.height) = (width, height)
        tone = .allocate(capacity: width * height)
        role = .allocate(capacity: width * height)
        isFree = .allocate(capacity: width * height)
    }

    deinit {
        tone.deallocate()
        role.deallocate()
        isFree.deallocate()
    }

    /// The tones of 0…255 that the weights below were tuned on.
    static let unit: Float = 42.3417

    /// `roles` says what's under each pixel of `box`, at `level` of the photo.
    convenience init(_ photo: MTLTexture, _ box: PixelBox, level: Int, roles: Plane<UInt8>) {
        self.init(box.width, box.height)
        let half = Plane<SIMD4<Float16>>(width, height, .zero)
        Healing.read(photo, box, level: level, into: half.at)
        Healing.parallel(height) { y in
            for p in y * width..<(y + 1) * width {
                let color = Healing.opaque(half.at[p])
                var value = HealTone.encode(color) * Self.unit
                value.w = 0
                tone[p] = value
                role[p] = roles.at[p] == Healing.Role.open && color.w < 0.5 ? Healing.Role.barred : roles.at[p]
                isFree[p] = role[p] == Healing.Role.open
            }
        }
        addBusyness()
    }

    /// How sharply brightness changes around each pixel, at this scale and all finer ones.
    private func addBusyness() {
        let edge = Plane<Float>(width, height, 0), w = width, h = height
        Healing.parallel(h) { y in
            withUnsafeTemporaryAllocation(of: Float.self, capacity: w) { row in
                for x in 0..<w {
                    let p = y * w + x
                    var sum: Float = 0
                    if role[p] == Healing.Role.open {
                        if x + 1 < w, role[p + 1] == Healing.Role.open { let d = tone[p + 1] - tone[p]; sum += abs(d.x + d.y + d.z) }
                        if y + 1 < h, role[p + w] == Healing.Role.open { let d = tone[p + w] - tone[p]; sum += abs(d.x + d.y + d.z) }
                    }
                    row[x] = sum / 3
                }
                for x in 0..<w {
                    let left = max(0, x - 2), right = min(w - 1, x + 2)
                    var sum: Float = 0
                    for q in left...right { sum += row[q] }
                    edge.at[y * w + x] = sum / Float(right - left + 1)
                }
            }
        }
        Healing.parallel(h) { y in
            let top = max(0, y - 2), bottom = min(h - 1, y + 2)
            for x in 0..<w {
                var sum: Float = 0
                for q in top...bottom { sum += edge.at[q * w + x] }
                let new = sum / Float(bottom - top + 1) * Weights.busy, old = tone[y * w + x].w
                tone[y * w + x].w = (old * old + new * new).squareRoot()
            }
        }
    }

    func halved() -> Field {
        let half = Field((width + 1) / 2, (height + 1) / 2)
        Healing.parallel(half.height) { halve(to: half, $0, 0..<half.width) }
        half.addBusyness()
        return half
    }

    func halve(to half: Field, _ y: Int, _ columns: Range<Int>) {
        for x in columns {
            var all = SIMD4<Float>.zero, sure = SIMD4<Float>.zero, count: Float = 0, sureCount: Float = 0, free = 0, hole = false, healed = false, barred = false
            for fy in 2 * y..<min(height, 2 * y + 2) {
                for fx in 2 * x..<min(width, 2 * x + 2) {
                    let p = fy * width + fx, r = role[p]
                    all += tone[p]
                    count += 1
                    if isFree[p] { free += 1 }
                    if r == Healing.Role.open || r == Healing.Role.healed { sure += tone[p]; sureCount += 1 }
                    hole = hole || r == Healing.Role.hole
                    healed = healed || r == Healing.Role.healed
                    barred = barred || r == Healing.Role.barred
                }
            }
            let p = y * half.width + x
            half.role[p] = hole ? Healing.Role.hole : barred ? Healing.Role.barred : healed ? Healing.Role.healed : Healing.Role.open
            half.isFree[p] = 2 * free >= Int(count)
            half.tone[p] = sureCount > 0 ? sure / sureCount : all / count
        }
    }
}

/// Tuned on random undamaged places of photos, and on ones chosen by eye.
private enum Weights {
    static let gray: Float = 1, tint: Float = 3, step: Float = 1, inside: Float = 0.1, outlier: Float = 10, object: Float = 100
    static let busy: Float = 3, far: Float = 0.3, same: Float = 8
    /// For a place smoother than what's around the hole. Two places of the same waves differ more from each other than waves do
    /// from a clear sky, which would win.
    static let smooth: Float = 4
    /// From here on, two tones of 255 apart, something under the stroke stands out. On plain ground every place is like any other.
    static let visible: Float = 4
}

/// Pixels of a field that are looked at, by their place in it.
private struct Points {
    var at: [Int32] = []
    var weight: [Float] = []
    /// What's left of the painted-over thing, or another one like it.
    var isLeftOver: [Bool] = []
    /// The tone of the painted-over thing, and how near to it another is the same. Only if it stands out.
    var thing: (tone: SIMD4<Float>, near: Float) = (.zero, 0)
    /// What a smooth fill from the ring would put there.
    var guess: [SIMD4<Float>] = []
    /// How far each pixel is from that: what was painted over stands out. Then their mean, and the mean of those that stand out.
    var unwanted: [Float] = []
    var mean: Float = 0, standing: Float = 0
}

private struct Candidate { var cost: Float; var dx, dy: Int }

/// The lightest and the darkest of some pixels. In `w`, how warm they are.
private struct Tones {
    var low = SIMD4<Float>(repeating: .infinity), high = SIMD4<Float>(repeating: -.infinity)
    @inline(__always) static func withWarmth(_ tone: SIMD4<Float>) -> SIMD4<Float> { var tone = tone; tone.w = tone.x - tone.z; return tone }
    @inline(__always) mutating func add(_ tone: SIMD4<Float>) { low = simd_min(low, tone); high = simd_max(high, tone) }
}

extension Healing.Work {
    /// Where each piece is best copied from, in the order they were healed. They are when this returns. Those of an earlier search
    /// stay as they are.
    func search(_ others: [RetouchStroke], after earlier: [RetouchSources.Piece] = []) throws -> [RetouchSources.Piece] {
        let size = photo.size, box = coverage.box, longSide = max(box.width, box.height)
        var region = box.grown(shape.ring + reach).clipped(size.width, size.height)
        // Large pieces are looked for at a smaller size first.
        var base = shape.cells > 1 || longSide <= 256 ? 0 : longSide <= 512 ? 1 : 2
        if region.width * region.height >> (2 * base) > 3_000_000 { base += 1 }
        base = min(base, photo.color.mipmapLevelCount - 1)
        let grid = 16 << base
        region.x0 = region.x0 / grid * grid
        region.y0 = region.y0 / grid * grid
        let small = PixelBox(x0: region.x0 >> base, y0: region.y0 >> base, x1: min(size.width >> base, (region.x1 + (1 << base) - 1) >> base), y1: min(size.height >> base, (region.y1 + (1 << base) - 1) >> base))
        guard !small.isEmpty else { return [] }

        let roles = Plane<UInt8>(small.width, small.height, Healing.Role.open)
        func mark(_ stroke: StrokeCoverage, _ role: UInt8) {
            let box = stroke.box
            for y in 0..<box.height {
                let gy = ((y + box.y0) >> base) - small.y0
                guard gy >= 0, gy < small.height else { continue }
                for columns in stroke.columns(y) {
                    for x in columns where stroke.plane.at[y * box.width + x] > 0 {
                        let gx = ((x + box.x0) >> base) - small.x0
                        if gx >= 0, gx < small.width { roles.at[gy * small.width + gx] = role }
                    }
                }
            }
        }
        barred = others.filter { StrokeCoverage.box($0, in: size).meets(region) }.map { StrokeCoverage($0, in: size) }
        for other in barred { mark(other, Healing.Role.barred) }
        mark(coverage, Healing.Role.hole)

        var fields = [Field(photo.color, small, level: base, roles: roles)]
        // Beside a wide band there may only just be room for another, which a coarse look would miss.
        let span = shape.cells == 1 && longSide > 4 * shape.thickness ? min(box.width, box.height) : min(shape.side, longSide)
        while span >> (base + fields.count - 1) > (shape.cells > 1 ? 24 : 48) { fields.append(fields.last!.halved()) }

        let scaled = Scaled(region: region, base: base)
        for piece in earlier { note(piece, in: fields, scaled) }
        var left = piecesToHeal(fields.last!, scaled, fields.count - 1), found: [RetouchSources.Piece] = []
        for piece in earlier { left[piece.index] = nil }
        while let next = nextPiece(&left) {
            try Task.checkCancellation()
            guard let best = source(for: shape.cell(next), fields, scaled) else { continue }
            var piece = RetouchSources.Piece(index: next, dx: best.dx << base, dy: best.dy << base)
            if base > 0 { piece = settled(piece, base) }
            found.append(piece)
            copy(piece)
            if left.isEmpty { break }
            note(piece, in: fields, scaled)
            // More is known around its neighbors now.
            for row in -1...1 {
                for column in -1...1 {
                    let x = next % shape.columns + column, y = next / shape.columns + row, cell = y * shape.columns + x
                    if x >= 0, x < shape.columns, y >= 0, left[cell] != nil { left[cell] = worth(of: cell, fields.last!, scaled, fields.count - 1) }
                }
            }
        }
        return found
    }

    /// Boxes of the photo in a field's own pixels.
    private struct Scaled {
        let region: PixelBox
        let base: Int
        func box(_ box: PixelBox, _ level: Int) -> PixelBox {
            let shift = level + base, up = (1 << shift) - 1
            return PixelBox(x0: (box.x0 - region.x0) >> shift, y0: (box.y0 - region.y0) >> shift, x1: (box.x1 - region.x0 + up) >> shift, y1: (box.y1 - region.y0 + up) >> shift)
        }
        func length(_ length: Int, _ level: Int) -> Int { box(PixelBox(x0: 0, y0: 0, x1: length, y1: 0), level).x1 - box(PixelBox(x0: 0, y0: 0, x1: 0, y1: 0), level).x1 }
    }

    /// Those with something to heal in them, and how much is known around each.
    private func piecesToHeal(_ field: Field, _ scaled: Scaled, _ level: Int) -> [Int: Float] {
        guard shape.cells > 1 else { return [0: 1] }
        var left: [Int: Float] = [:]
        for cell in 0..<shape.cells {
            let box = scaled.box(shape.cell(cell), level).clipped(field.width, field.height)
            let isNeeded = (box.y0..<max(box.y0, box.y1)).contains { y in (box.x0..<max(box.x0, box.x1)).contains { field.role[y * field.width + $0] == Healing.Role.hole } }
            if isNeeded { left[cell] = worth(of: cell, field, scaled, level) }
        }
        return left
    }

    /// More if more is known around it, and if there's more to see in that. Below zero if there's nothing.
    private func worth(of cell: Int, _ field: Field, _ scaled: Scaled, _ level: Int) -> Float {
        func isKnown(_ p: Int) -> Bool { field.role[p] == Healing.Role.open || field.role[p] == Healing.Role.healed }
        let box = scaled.box(shape.cell(cell), level).grown(2).clipped(field.width, field.height)
        var known: Float = 0, mean = SIMD4<Float>.zero, energy: Float = 0
        for y in box.y0..<box.y1 { for x in box.x0..<box.x1 where isKnown(y * field.width + x) { known += 1; mean += field.tone[y * field.width + x] } }
        guard known > 0 else { return -1 }
        mean /= known
        for y in box.y0..<box.y1 { for x in box.x0..<box.x1 where isKnown(y * field.width + x) { energy += Membrane.square(field.tone[y * field.width + x] - mean) } }
        return known / Float(box.width * box.height) * (1 + 0.02 * (energy / known).squareRoot())
    }

    /// The piece that's worth most goes first, and of two alike the one with the lower number. Nil when nothing is known around
    /// any that's left.
    private func nextPiece(_ left: inout [Int: Float]) -> Int? {
        guard let best = left.max(by: { ($0.value, $1.key) < ($1.value, $0.key) }), best.value >= 0 else { return nil }
        left[best.key] = nil
        return best.key
    }

    /// The next pieces have to meet this one.
    private func note(_ piece: RetouchSources.Piece, in fields: [Field], _ scaled: Scaled) {
        let field = fields[0], base = scaled.base, region = scaled.region, cell = shape.cell(piece.index), box = scaled.box(cell, 0).clipped(field.width, field.height)
        for y in box.y0..<box.y1 {
            for x in box.x0..<box.x1 where field.role[y * field.width + x] == Healing.Role.hole {
                // Of the photo's pixels that this one stands for, those on the canvas.
                var tone = SIMD4<Float>.zero, count: Float = 0
                for cy in (y << base) + region.y0 - area.y0..<((y + 1) << base) + region.y0 - area.y0 where cy >= 0 && cy < canvas.height {
                    for cx in (x << base) + region.x0 - area.x0..<((x + 1) << base) + region.x0 - area.x0 where cx >= 0 && cx < canvas.width {
                        tone += HealTone.encode(SIMD4<Float>(canvas.at[cy * canvas.width + cx]))
                        count += 1
                    }
                }
                let p = y * field.width + x, q = (y + (piece.dy >> base)) * field.width + x + (piece.dx >> base)
                tone = count > 0 ? tone / count * Field.unit : field.tone[p]
                tone.w = q >= 0 && q < field.width * field.height ? field.tone[q].w : 0
                field.tone[p] = tone
                field.role[p] = Healing.Role.healed
                field.isFree[p] = false
            }
        }
        for level in 1..<max(1, fields.count) {
            let coarse = fields[level], box = scaled.box(cell, level).grown(1).clipped(coarse.width, coarse.height)
            for y in box.y0..<box.y1 {
                fields[level - 1].halve(to: coarse, y, box.x0..<box.x1)
                for x in box.x0..<box.x1 where coarse.role[y * coarse.width + x] == Healing.Role.healed {
                    let sx = x + (piece.dx >> (level + base)), sy = y + (piece.dy >> (level + base))
                    if sx >= 0, sy >= 0, sx < coarse.width, sy < coarse.height { coarse.tone[y * coarse.width + x].w = coarse.tone[sy * coarse.width + sx].w }
                }
            }
        }
    }

    // MARK: One piece

    /// Every place within reach at the smallest size, then the best of them at each larger one.
    private func source(for cell: PixelBox, _ fields: [Field], _ scaled: Scaled) -> Candidate? {
        var kept: [Candidate] = []
        for level in stride(from: fields.count - 1, through: 0, by: -1) {
            let field = fields[level], box = scaled.box(cell, level), ringWidth = max(3, scaled.length(shape.ring, level)), reach = scaled.length(self.reach, level)
            let isTop = level == fields.count - 1, around = 2 * ringWidth * (box.width + box.height)
            var (ring, hole, bounds) = points(field, box, ringWidth, ringStride: !isTop && around > 4000 ? around / 3000 : 1, holeStride: isTop ? 1 : 1 + box.width * box.height / 2000)
            if ring.at.isEmpty || hole.at.isEmpty {
                if isTop { return nil }
                kept = kept.map { Candidate(cost: $0.cost, dx: 2 * $0.dx, dy: 2 * $0.dy) }
                continue
            }
            discount(field, &ring, hole)
            guess(field, box, ringWidth, for: &hole)
            // Only some of a large hole's pixels are compared, but at the end each has to land on free ground.
            let whole = level == 0 && hole.at.count < box.width * box.height / 2 ? points(field, box, 1, ringStride: 1, holeStride: 1).hole.at : []
            // Where a part of a black boat sticks out from under the stroke, a few pixels are far busier than the water around
            // them, and mustn't decide what it's like there.
            var busiest = Float.infinity
            if ring.isLeftOver.contains(true) { busiest = 1.4 * ring.at.map { field.tone[Int($0)].w }.sorted()[ring.at.count * 4 / 5] }
            var test = Comparison(field: field, ring: ring, busiest: busiest, hole: hole, whole: whole, tones: ring.at.indices.reduce(into: Tones()) { if !ring.isLeftOver[$1] { $0.add(Tones.withWarmth(field.tone[Int(ring.at[$1])])) } }, bounds: bounds,
                                  far: Float(reach), object: level + scaled.base >= 2 ? Weights.object : Weights.outlier, fitsInside: level > 0 || fields.count == 1)
            let coarser = kept
            kept = isTop ? everywhere(test, reach) : refined(kept, test)
            if kept.isEmpty, !whole.isEmpty, !isTop {
                test.whole = []
                kept = refined(coarser, test)
            }
            if kept.isEmpty { return nil }
        }
        return kept.min { $0.cost < $1.cost }
    }

    /// Whether every pixel of a piece would come from a free one of the photo's own. `there` holds those in `inside`.
    private func isFree(_ cell: PixelBox, _ dx: Int, _ dy: Int, _ there: Plane<SIMD4<Float16>>, _ inside: PixelBox) -> Bool {
        let near = barred.filter { $0.box.meets(cell.moved(dx, dy)) }, rows = Plane<Bool>(cell.height, 1, true)
        Healing.parallel(cell.height) { row in
            let y = cell.y0 + row, sy = y + dy
            rows.at[row] = (cell.x0..<cell.x1).allSatisfy { x in
                let sx = x + dx
                guard coverage[x, y] > 0 else { return true }
                return sx >= inside.x0 && sy >= inside.y0 && sx < inside.x1 && sy < inside.y1 && coverage[sx, sy] == 0 && there.at[(sy - inside.y0) * inside.width + sx - inside.x0].w >= 0.5
                    && near.allSatisfy { $0[sx, sy] == 0 }
            }
        }
        return (0..<cell.height).allSatisfy { rows.at[$0] }
    }

    private func everywhere(_ test: Comparison, _ reach: Int) -> [Candidate] {
        let side = 2 * reach + 1, costs = Plane<Float>(side, side, .infinity)
        Healing.parallel(side) { row in
            for column in 0..<side where column != reach || row != reach { costs.at[row * side + column] = test.cost(column - reach, row - reach, ringOnly: true) }
        }
        // Only for the best of them is it worth looking at what's inside, which can only make them worse.
        let sorted = (0..<side * side).filter { costs.at[$0].isFinite }.sorted { (costs.at[$0], $0) < (costs.at[$1], $1) }, first = Array(sorted.prefix(1200))
        for place in sorted.dropFirst(1200) { costs.at[place] = .infinity }
        Healing.parallel(first.count) { costs.at[first[$0]] = test.cost(first[$0] % side - reach, first[$0] / side - reach) }
        var kept: [Candidate] = []
        while kept.count < 160 {
            var best = Float.infinity, place = -1
            for index in first where costs.at[index] < best { (best, place) = (costs.at[index], index) }
            if place < 0 { break }
            let x = place % side, y = place / side
            kept.append(Candidate(cost: best, dx: x - reach, dy: y - reach))
            // Its neighbors are looked at when it's refined.
            for j in max(0, y - 1)...min(side - 1, y + 1) { for i in max(0, x - 1)...min(side - 1, x + 1) { costs.at[j * side + i] = .infinity } }
        }
        return kept
    }

    private func refined(_ kept: [Candidate], _ test: Comparison) -> [Candidate] {
        let results = Plane<Candidate>(kept.count, 1, Candidate(cost: .infinity, dx: 0, dy: 0))
        Healing.parallel(kept.count) { index in
            var best = Candidate(cost: .infinity, dx: 0, dy: 0)
            for j in -1...2 {
                for i in -1...2 {
                    let dx = 2 * kept[index].dx + i, dy = 2 * kept[index].dy + j, cost = test.cost(dx, dy, giveUp: best.cost)
                    if cost < best.cost { best = Candidate(cost: cost, dx: dx, dy: dy) }
                }
            }
            results.at[index] = best
        }
        let sorted = (0..<kept.count).map { results.at[$0] }.filter { $0.cost.isFinite }.enumerated().sorted { ($0.element.cost, $0.offset) < ($1.element.cost, $1.offset) }.map(\.element)
        return Array(sorted.prefix(max(8, sorted.count / 4)))
    }

    /// The last steps of a search that ended at a smaller size, on the photo's own pixels.
    private func settled(_ piece: RetouchSources.Piece, _ base: Int) -> RetouchSources.Piece {
        // Around the piece alone: a long stroke has many.
        let window = shape.cell(piece.index).grown(shape.ring).within(area), reach = 1 << base, from = window.moved(piece.dx, piece.dy).grown(reach), inside = from.clipped(photo.size.width, photo.size.height)
        guard !inside.isEmpty else { return piece }
        let there = Plane<SIMD4<Float16>>(inside.width, inside.height, .zero)
        Healing.read(photo.color, inside, level: 0, into: there.at)
        var spots: [(x: Int, y: Int, tone: SIMD4<Float>)] = []
        let distance = distances(to: shape.cell(piece.index), in: window), every = max(1, 2 * 14 * (window.width + window.height) / 6000)
        for y in 0..<window.height {
            for x in 0..<window.width where (x + y * (every / 2 + 1)) % every == 0 {
                let away = distance.at[y * window.width + x], p = place(x + window.x0, y + window.y0)
                guard away > 0, away <= 3 * shape.ring, role.at[p] == Healing.Role.open || role.at[p] == Healing.Role.healed else { continue }
                spots.append((x, y, HealTone.encode(SIMD4<Float>(canvas.at[p]))))
            }
        }
        let side = 2 * reach + 1, costs = Plane<Float>(side, side, .infinity)
        Healing.parallel(side * side) { index in
            let i = index % side - reach, j = index / side - reach
            var sum = SIMD4<Float>.zero, squares = SIMD4<Float>.zero, count: Float = 0
            for spot in spots {
                let x = spot.x + window.x0 + piece.dx + i - inside.x0, y = spot.y + window.y0 + piece.dy + j - inside.y0
                guard x >= 0, y >= 0, x < inside.width, y < inside.height else { continue }
                let difference = spot.tone - HealTone.encode(Healing.opaque(there.at[y * inside.width + x]))
                sum += difference
                squares += difference * difference
                count += 1
            }
            guard count > 0 else { return }
            let value = squares / count - sum / count * (sum / count) * 0.5
            costs.at[index] = value.x + value.y + value.z
        }
        let sorted = (0..<side * side).sorted { (costs.at[$0], $0) < (costs.at[$1], $1) }, cell = shape.cell(piece.index)
        let best = sorted.first { isFree(cell, piece.dx + $0 % side - reach, piece.dy + $0 / side - reach, there, inside) } ?? sorted[0]
        return .init(index: piece.index, dx: piece.dx + best % side - reach, dy: piece.dy + best / side - reach)
    }

    // MARK: What's compared

    /// The hole's pixels in `cell` and the trusted ones around them.
    private func points(_ field: Field, _ cell: PixelBox, _ ringWidth: Int, ringStride: Int, holeStride: Int) -> (ring: Points, hole: Points, bounds: PixelBox) {
        let w = field.width, cell = cell.clipped(w, field.height), box = cell.grown(ringWidth).clipped(w, field.height)
        var ring = Points(), hole = Points(), bounds = PixelBox(x0: .max, y0: .max, x1: 0, y1: 0)
        guard !box.isEmpty, !cell.isEmpty else { return (ring, hole, bounds) }
        let distance = Plane<Int32>(box.width, box.height, 1 << 20)
        for y in cell.y0..<cell.y1 {
            for x in cell.x0..<cell.x1 where field.role[y * w + x] == Healing.Role.hole {
                distance.at[(y - box.y0) * box.width + x - box.x0] = 0
                bounds = PixelBox(x0: min(bounds.x0, x), y0: min(bounds.y0, y), x1: max(bounds.x1, x + 1), y1: max(bounds.y1, y + 1))
                if holeStride == 1 || (x + y * (holeStride / 2 + 1)) % holeStride == 0 { hole.at.append(Int32(y * w + x)) }
            }
        }
        distance.spreadDistances()
        for y in 0..<box.height {
            for x in 0..<box.width {
                let away = Int(distance.at[y * box.width + x]), fx = x + box.x0, fy = y + box.y0, role = field.role[fy * w + fx]
                guard away > 0, away <= 3 * ringWidth, role == Healing.Role.open || role == Healing.Role.healed, ringStride == 1 || (fx + fy * (ringStride / 2 + 1)) % ringStride == 0 else { continue }
                ring.at.append(Int32(fy * w + fx))
                ring.weight.append(1 / (1 + 2 * Float(away - 3) / Float(3 * ringWidth)))
                ring.isLeftOver.append(false)
            }
        }
        return (ring, hole, bounds)
    }

    private func guess(_ field: Field, _ cell: PixelBox, _ ringWidth: Int, for hole: inout Points) {
        var (ring, all, _) = points(field, cell, ringWidth, ringStride: 1, holeStride: 1)
        discount(field, &ring, all)
        let box = cell.grown(ringWidth).clipped(field.width, field.height), levels = Membrane.levels(box.width, box.height), first = levels[0]
        func place(_ p: Int32) -> Int { (Int(p) / field.width - box.y0) * box.width + Int(p) % field.width - box.x0 }
        for (p, isLeftOver) in zip(ring.at, ring.isLeftOver) where !isLeftOver { (first.role[place(p)], first.trust[place(p)], first.value[place(p)]) = (Membrane.known, 1, field.tone[Int(p)]) }
        for p in all.at { first.role[place(p)] = Membrane.filled }
        Membrane.spread(levels)
        hole.guess = hole.at.map { first.value[place($0)] }
        hole.unwanted = zip(hole.at, hole.guess).map { Membrane.square(field.tone[Int($0)] - $1) }
        let sum = hole.unwanted.reduce(0, +)
        hole.mean = sum / Float(max(1, hole.at.count))
        hole.standing = max(1e-6, hole.unwanted.reduce(0) { $0 + $1 * $1 } / max(1e-6, sum))
    }

    /// What's left of the painted-over thing beside the hole says little about what belongs there.
    private func discount(_ field: Field, _ ring: inout Points, _ hole: Points) {
        func mean(_ points: Points) -> SIMD4<Float> { points.at.reduce(SIMD4<Float>.zero) { $0 + field.tone[Int($1)] } / Float(max(1, points.at.count)) }
        let around = mean(ring), all = mean(hole), near = 0.25 * Membrane.square(all - around)
        // The thing itself, by the pixels that stand out most: a brush much larger than it covers more of what's around.
        var thing = SIMD4<Float>.zero, sum: Float = 1e-6
        for p in hole.at {
            let away = Membrane.square(field.tone[Int(p)] - around), share = away * away
            thing += field.tone[Int(p)] * share
            sum += share
        }
        thing /= sum
        // Only what's just like it. A sky may well be nearly as bright as a lamp, and belongs there.
        let same = 0.02 * Membrane.square(thing - around)
        var rest = SIMD4<Float>.zero, squares: Float = 0, count: Float = 1e-6
        for index in ring.at.indices {
            let tone = field.tone[Int(ring.at[index])]
            if Membrane.square(tone - all) < near { ring.weight[index] *= 0.05 }
            ring.isLeftOver[index] = Membrane.square(tone - thing) < same
            if !ring.isLeftOver[index] { rest += tone; squares += Membrane.square(tone); count += 1 }
        }
        rest /= count
        // It has to stand out from all the rest. On plain ground everything is alike, and one wave is like the others.
        if same > 1, Membrane.square(thing - rest) > 9 * (squares / count - Membrane.square(rest)) { ring.thing = (thing, same) } else { ring.isLeftOver = ring.isLeftOver.map { _ in false } }
    }
}

/// How badly a place fits: around the hole, where it would have to meet the picture, and inside it.
private struct Comparison: @unchecked Sendable {
    let field: Field
    let ring: Points
    /// No pixel of the ring counts as busier than this.
    let busiest: Float
    let hole: Points
    /// Every pixel of the hole, where `hole` has only some.
    var whole: [Int32]
    let tones: Tones
    let bounds: PixelBox
    let far, object: Float
    /// At the finest size what's inside was looked at already, a size smaller.
    let fitsInside: Bool

    func cost(_ dx: Int, _ dy: Int, giveUp: Float = .infinity, ringOnly: Bool = false) -> Float {
        let w = field.width, h = field.height, move = dy * w + dx, tone = field.tone, role = field.role, isFree = field.isFree
        guard bounds.x0 + dx >= 0, bounds.y0 + dy >= 0, bounds.x1 + dx <= w, bounds.y1 + dy <= h else { return .infinity }
        return ring.at.withUnsafeBufferPointer { at in ring.weight.withUnsafeBufferPointer { weight in hole.at.withUnsafeBufferPointer { inner in
            for p in inner where !isFree[Int(p) + move] { return .infinity }
            let thing = ring.thing
            var sum = SIMD4<Float>.zero, squares = SIMD4<Float>.zero, steps = SIMD4<Float>.zero, counted: Float = 0, lost: Float = 0, smoother: Float = 0, there = Tones()
            for i in 0..<at.count {
                let p = Int(at[i]), x = p % w + dx, y = p / w + dy, share = weight[i]
                guard x >= 0, y >= 0, x < w, y < h, isFree[p + move] else { lost += share; continue }
                var here = tone[p]
                here.w = min(here.w, busiest)
                let other = tone[p + move], difference = here - other
                if Membrane.square(other - thing.tone) >= thing.near { there.add(Tones.withWarmth(other)) }
                sum += difference * share
                squares += difference * difference * share
                counted += share
                smoother += max(0, here.w * here.w - other.w * other.w) * share
                // Whether edges go on.
                if x + 1 < w, p % w + 1 < w, isFree[p + move + 1], role[p + 1] != Healing.Role.hole { let step = tone[p + 1] - tone[p + move + 1] - difference; steps += step * step * share }
                if y + 1 < h, p + w < w * h, isFree[p + move + w], role[p + w] != Healing.Role.hole { let step = tone[p + w] - tone[p + move + w] - difference; steps += step * step * share }
            }
            guard counted > 0, lost <= 0.3 * (counted + lost) else { return .infinity }
            var mean = sum / counted
            let spread = squares / counted - mean * mean, gray = (mean.x + mean.y + mean.z) / 3, tint = mean - gray, distance = 1 + Weights.far * Float(dx * dx + dy * dy).squareRoot() / far
            var cost = spread.x + spread.y + spread.z + Weights.step * (steps.x + steps.y + steps.z) / counted + Weights.gray * 3 * gray * gray + Weights.tint * Membrane.square(tint) + spread.w + mean.w * mean.w + Weights.smooth * smoother / counted
            if cost >= giveUp { return .infinity }
            if ringOnly { return (cost + 1) * distance }
            let count = Float(inner.count)
            mean.w = 0
            var inside = SIMD4<Float>.zero, other: Float = 0
            hole.guess.withUnsafeBufferPointer { guess in hole.unwanted.withUnsafeBufferPointer { unwanted in
                for i in 0..<inner.count {
                    let there = tone[Int(inner[i]) + move] + mean, difference = there - guess[i]
                    inside += difference * difference
                    other += Membrane.square(there - tone[Int(inner[i])]) * unwanted[i]
                }
            } }
            // What was painted over is there to go: another one like it is no source, also when it lies a little to the side. By
            // the pixels that stood out alone, as the others are much the same everywhere.
            let unlike = other / max(1e-6, hole.mean * count * hole.standing)
            if fitsInside {
                cost += Weights.inside * inside.sum() / count + Weights.same * hole.mean * max(0, 0.5 - unlike)
            } else if unlike < 0.35, hole.standing > Weights.visible {
                // Here it's only kept from coming back: a cost would pull a seam to the side by a pixel.
                return .infinity
            }
            // Nothing in the copy may stand out more than what's around the spot, or around the source.
            mean.w = mean.x - mean.z
            let low = simd_min(tones.low, there.low + mean) - 3, high = simd_max(tones.high, there.high + mean) + 3
            var off = SIMD4<Float>.zero
            for p in inner {
                let value = Tones.withWarmth(tone[Int(p) + move]) + mean, difference = simd_max(simd_max(value - high, low - value), .zero)
                off += difference * difference
            }
            cost += object * off.sum() / count
            if (cost + 1) * distance < giveUp { for p in whole where !isFree[Int(p) + move] { return .infinity } }
            return (cost + 1) * distance
        } } }
    }
}
