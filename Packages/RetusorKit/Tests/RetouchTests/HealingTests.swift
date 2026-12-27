import CoreGraphics
import Edits
import Engine
import TestSupport
import Testing
import simd
@testable import Retouch

/// A picture in memory that strokes are healed on one after the other, as `Retoucher` does it.
extension HealedPatch {
    func put(into pixels: inout [SIMD4<Float16>], width: Int) {
        for part in color { for y in 0..<part.box.height { for x in 0..<part.box.width { pixels[(y + part.box.y0) * width + x + part.box.x0] = part.pixels[y * part.box.width + x] } } }
    }
    /// One pixel of the photo's, where the patch has it.
    subscript(x: Int, y: Int) -> SIMD4<Float16>? {
        color.first { x >= $0.box.x0 && y >= $0.box.y0 && x < $0.box.x1 && y < $0.box.y1 }.map { $0.pixels[(y - $0.box.y0) * $0.box.width + x - $0.box.x0] }
    }
}

struct Scene {
    let photo: SourceImage
    var done: [(stroke: RetouchStroke, patch: HealedPatch)] = []
    var width: Int { photo.size.width }
    var height: Int { photo.size.height }

    init(_ width: Int, _ height: Int, gain: ((Int, Int) -> Float)? = nil, _ pixel: (Int, Int) -> SIMD4<Float>) {
        photo = TestImages.source(PixelSize(width: width, height: height), encoding: .sceneNeutral, headroom: gain == nil ? 1 : 8, gain: gain, pixel)
    }

    @discardableResult mutating func heal(_ stroke: RetouchStroke) -> RetouchSources? {
        guard let (patch, sources) = try! Healing.heal(stroke, in: photo, below: done) else { return nil }
        done.append((stroke, patch))
        return sources
    }

    /// Rows from the top, alpha divided out.
    var pixels: [SIMD4<Float>] { raw.map { let c = SIMD4<Float>($0); return c.w > 0 ? SIMD4(c.x / c.w, c.y / c.w, c.z / c.w, c.w) : c } }
    var raw: [SIMD4<Float16>] {
        var all = Healing.read(photo.color, PixelBox(x0: 0, y0: 0, x1: width, y1: height))
        for (_, patch) in done { patch.put(into: &all, width: width) }
        return all
    }
}

/// The same numbers for the same seed.
struct Noise {
    private var state: UInt32
    init(_ seed: UInt32) { state = seed &* 2_654_435_761 | 1 }
    mutating func next(_ low: Float, _ high: Float) -> Float {
        state ^= state << 13; state ^= state >> 17; state ^= state << 5
        return low + (high - low) * Float(state >> 8) / 16_777_216
    }
}

@Suite struct HealingTests {
    private static let magenta = SIMD4<Float>(3, 0, 3, 1)

    private func dot(_ id: Int, _ x: Double, _ y: Double, _ diameter: Double, hardness: Double = 80) -> RetouchStroke {
        RetouchStroke(id: id, points: [CGPoint(x: x, y: y)], diameter: diameter, hardness: hardness)
    }

    /// Sky over ground, 700 × 500, the horizon at 300.
    private static func known(_ y: Int) -> SIMD3<Float> { let sky = 0.5 + 0.2 * Float(y) / 500; return y < 300 ? SIMD3(sky * 0.8, sky * 0.9, sky) : SIMD3(0.1, 0.12, 0.08) }
    private func landscape(_ painted: @escaping (Int, Int) -> SIMD4<Float>?) -> Scene {
        var noise = Noise(11)
        return Scene(700, 500) { x, y in
            let n = noise.next(-0.004, 0.004)
            return painted(x, y) ?? SIMD4(Self.known(y) + n, 1)
        }
    }
    private func spotted(_ spots: [(x: Double, y: Double, radius: Double)]) -> Scene {
        landscape { x, y in spots.contains { hypot(Double(x) + 0.5 - $0.x, Double(y) + 0.5 - $0.y) < $0.radius } ? Self.magenta : nil }
    }

    /// How far the worst pixel that a stroke covers fully is from the landscape without spots, noise included.
    private func worst(_ scene: Scene) -> Float {
        let pixels = scene.pixels
        var worst: Float = 0
        for (stroke, patch) in scene.done {
            let coverage = StrokeCoverage(stroke, in: scene.photo.size)
            for y in patch.box.y0..<patch.box.y1 where abs(y - 300) > 1 {
                for x in patch.box.x0..<patch.box.x1 where coverage[x, y] >= 1 {
                    let pixel = pixels[y * scene.width + x]
                    worst = max(worst, simd_abs(SIMD3(pixel.x, pixel.y, pixel.z) - Self.known(y)).max())
                }
            }
        }
        return worst
    }

    /// Edited again, opened again, on another Mac with another number of cores.
    @Test func theSameEveryTime() {
        func strokes() -> [RetouchStroke] {
            var noise = Noise(3)
            return (1...40).map { id in
                let start = CGPoint(x: Double(noise.next(0, 900)), y: Double(noise.next(0, 700))), radius = Double(6 * pow(8, noise.next(0, 1)))
                let isLine = id % 8 == 0
                return RetouchStroke(id: id, points: isLine ? [start, CGPoint(x: start.x + Double(noise.next(-400, 400)), y: start.y + Double(noise.next(-400, 400)))] : [start], diameter: isLine ? 14 : 2 * radius, hardness: 60)
            }
        }
        func texture() -> Scene {
            Scene(900, 700) { x, y in
                let wave = 0.3 + 0.15 * sin(Float(x) / 9) * cos(Float(y) / 13) + 0.1 * TestImages.noise(x, y)
                return SIMD4(wave, wave * 0.8, 0.2 + 0.3 * Float(y) / 700, 1)
            }
        }
        var first = texture(), found: [RetouchStroke] = []
        for var stroke in strokes() { stroke.sources = first.heal(stroke); found.append(stroke) }
        #expect(found.allSatisfy { $0.sources?.pieces.isEmpty == false } && found.contains { $0.sources!.pieces.count > 1 })
        var second = texture()
        Healing.$isInOneThread.withValue(true) { for stroke in strokes() { second.heal(stroke) } }
        #expect(first.raw == second.raw)
        // From what the strokes remember, with only those below that meet the ring.
        var third = texture()
        for stroke in found {
            let reads = Healing.reads(stroke, in: third.photo), near = third.done.filter { $0.patch.box.meets(reads) }
            let (patch, sources) = try! Healing.heal(stroke, in: third.photo, below: near)!
            #expect(sources == stroke.sources)
            third.done.append((stroke, patch))
        }
        #expect(first.raw == third.raw)
    }

    /// A gain map is smaller than the photo, so a few of its pixels reach a good way to the next stroke.
    @Test(arguments: [1, 2, 4]) func aGainMapIsTheSameFromWhatAStrokeReads(smaller: Int) throws {
        let size = PixelSize(width: 640, height: 480), half = PixelSize(width: 640 / smaller, height: 480 / smaller)
        var noise = Noise(5)
        let pixels = (0..<size.width * size.height).flatMap { _ in let n = Float16(0.3 + noise.next(-0.05, 0.05)); return [n, n, n, 1] }
        let gain = (0..<half.width * half.height).map { Float16(0.5 + 0.4 * sin(Double($0 % half.width) / 5) + Double(noise.next(-0.1, 0.1))) }
        let photo = try SourceImage(device: TestGPU.device, size: size, pixels: pixels, gain: gain, gainSize: half, headroom: 4, encoding: .display)
        for gap in [4.0, 8, 12, 20, 32] {
            let first = RetouchStroke(id: 1, points: [CGPoint(x: 300, y: 240)], diameter: 20, hardness: 80)
            var second = RetouchStroke(id: 2, points: [CGPoint(x: 320 + gap, y: 240)], diameter: 20, hardness: 80)
            let below = [(stroke: first, patch: try #require(try Healing.heal(first, in: photo, below: [])).patch)]
            let found = try #require(try Healing.heal(second, in: photo, below: below))
            second.sources = found.sources
            let reads = Healing.reads(second, in: photo), again = try #require(try Healing.heal(second, in: photo, below: below.filter { $0.patch.box.meets(reads) }))
            #expect(again.patch.gain.map(\.pixels) == found.patch.gain.map(\.pixels) && again.patch.color.map(\.pixels) == found.patch.color.map(\.pixels), "\(gap)")
        }
    }

    /// The first try reaches three times as far as the spot is wide, the second somewhat further.
    @Test func whatTheSecondTryFoundRepeats() throws {
        let photo = TestImages.source(PixelSize(width: 900, height: 900), encoding: .sceneNeutral) { x, y in SIMD4(0.3 + 0.1 * TestImages.noise(x, y), 0.3, 0.3 + 0.2 * Float(y) / 900, 1) }
        // A wide ring where nothing may be copied from, with a little left around the spot.
        let around = RetouchStroke(id: 1, points: (0...48).map { CGPoint(x: 450 + 108 * cos(Double($0) * .pi / 24), y: 450 + 108 * sin(Double($0) * .pi / 24)) }, diameter: 130, hardness: 100)
        let below = [(stroke: around, patch: HealedPatch(box: StrokeCoverage.box(around, in: photo.size), color: [], gain: [], colorGain: []))]
        var spot = RetouchStroke(id: 2, points: [CGPoint(x: 450, y: 450)], diameter: 40, hardness: 80)
        #expect(!StrokeShape(StrokeCoverage(spot, in: photo.size)).isLong)
        let found = try #require(try Healing.heal(spot, in: photo, below: below))
        spot.sources = found.sources
        let again = try #require(try Healing.heal(spot, in: photo, below: below))
        #expect(found.patch.color.map(\.pixels) == again.patch.color.map(\.pixels) && found.sources.side == StrokeShape.smallSide)
    }

    @Test(arguments: [0, 0.05, 0.3] as [Float]) func aHorizonStaysLevel(slope: Float) {
        var off: [Float] = []
        for (index, size) in [24, 48, 96, 144].enumerated() {
            let across = Double(200 + 90 * index), line = { (x: Float) in 250 + slope * (x - 350) }
            var noise = Noise(UInt32(index + 1))
            var scene = Scene(700, 500) { x, y in
                let above = min(1, max(0, line(Float(x) + 0.5) - Float(y))), value = 0.12 * (1 - above) + 0.6 * above + noise.next(-0.004, 0.004)
                let center = SIMD2(Float(across), line(Float(across)))
                return simd_length(SIMD2(Float(x) + 0.5, Float(y) + 0.5) - center) < Float(size) / 2 - 4 ? Self.magenta : SIMD4(value, value, value, 1)
            }
            scene.heal(dot(1, across, Double(line(Float(across))), Double(size) * 1.25 + 6))
            let pixels = scene.pixels
            for x in Int(across) - size / 4...Int(across) + size / 4 {
                // The height of the sky's edge, by how much sky there is in the column.
                let column = (0..<500).map { (pixels[$0 * 700 + x].y - 0.12) / 0.48 }.reduce(0, +)
                off.append(abs(column - line(Float(x) + 0.5)))
            }
        }
        #expect(off.reduce(0, +) / Float(off.count) < 0.3 && off.max()! < 2, "\(off.reduce(0, +) / Float(off.count)) \(off.max()!)")
    }

    @Test func aSeamGoesOn() {
        var noise = Noise(2)
        var scene = Scene(600, 500) { x, y in
            if hypot(Double(x - 300) / 28, Double(y - 250) / 58) < 1 { return Self.magenta }
            let value: Float = (295..<305).contains(x) ? 0.05 : 0.5 + 0.0002 * Float(x)
            return TestImages.gray(value + noise.next(-0.004, 0.004))
        }
        scene.heal(RetouchStroke(id: 1, points: [CGPoint(x: 300, y: 215), CGPoint(x: 300, y: 285)], diameter: 66, hardness: 80))
        let pixels = scene.pixels
        for y in 200..<300 {
            let row = (260..<340).map { pixels[y * 600 + $0].y }, middle = row.indices.filter { row[$0] < 0.27 }.map { Float($0 + 260) }
            #expect(!middle.isEmpty && abs(middle.reduce(0, +) / Float(middle.count) - 299.5) < 2, "row \(y)")
        }
    }

    @Test(arguments: [0.01, 0.2, 4] as [Float]) func theNoiseGoesOn(light: Float) {
        var noise = Noise(5), scene = Scene(500, 400) { x, y in
            if hypot(Double(x - 250), Double(y - 200)) < 30 { return SIMD4(light * 3, 0, light * 3, 1) }
            // The mean of four is close enough to what a sensor does.
            let n = (0..<4).reduce(Float(0)) { sum, _ in sum + noise.next(-1, 1) } * 0.04 * light
            return SIMD4(light + n, light + n, light + n, 1)
        }
        scene.heal(dot(1, 250, 200, 72))
        let pixels = scene.pixels
        func tones(_ isInside: Bool) -> (mean: Float, deviation: Float) {
            var all: [Float] = []
            for y in 100..<300 { for x in 150..<350 { let away = hypot(Double(x - 250), Double(y - 200)); if isInside ? away < 26 : away > 45 { all.append(pixels[y * 500 + x].y) } } }
            let mean = all.reduce(0, +) / Float(all.count)
            return (mean, (all.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Float(all.count)).squareRoot())
        }
        let (inside, around) = (tones(true), tones(false))
        #expect((0.85...1.15).contains(inside.deviation / around.deviation), "\(inside.deviation / around.deviation)")
        #expect(abs(log2(inside.mean / around.mean)) < 0.03)
    }

    /// Light copied into shade keeps its contrast, and nothing stops at white.
    @Test(arguments: [0.18, 3] as [Float]) func brighterLightKeepsItsContrast(light: Float) {
        // The left part is 1.3 stops darker, and the only place with the texture is on the right.
        func texture(_ x: Int, _ y: Int) -> Float { 1 + 0.25 * sin(Float(x) * 0.7) * sin(Float(y) * 0.9) }
        var scene = Scene(400, 200) { x, y in
            let shade: Float = x < 200 ? pow(2, -1.3) : 1
            return hypot(Double(x - 120), Double(y - 100)) < 14 ? SIMD4(0, 0, light * 4, 1) : TestImages.gray(light * shade * texture(x, y))
        }
        var stroke = dot(1, 120, 100, 40)
        stroke.sources = RetouchSources(side: 0, pieces: [.init(index: 0, dx: 160, dy: 0)])
        scene.heal(stroke)
        let pixels = scene.pixels
        var healed: [Float] = []
        for y in 92..<108 { for x in 112..<128 { healed.append(pixels[y * 400 + x].y) } }
        let mean = healed.reduce(0, +) / 256, contrast = (healed.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / 256).squareRoot() / mean
        #expect((0.9...1.2).contains(contrast / 0.125), "\(contrast / 0.125)")
        #expect(abs(mean / (light * pow(2, -1.3)) - 1) < 0.08)
    }

    @Test func aTwigIsNotSmearedIn() {
        var noise = Noise(9), scene = Scene(600, 400) { x, y in
            let n = noise.next(-0.003, 0.003)
            if (197..<203).contains(y), x < 285 { return TestImages.gray(0.05 + n) }
            return TestImages.gray(0.5 + 0.0001 * Float(x) + n)
        }
        scene.heal(dot(1, 280, 200, 60, hardness: 100))
        let pixels = scene.pixels
        for y in 175..<225 { for x in 255..<305 where hypot(Double(x) + 0.5 - 280, Double(y) + 0.5 - 200) < 25 { #expect(abs(pixels[y * 600 + x].y - 0.5 - 0.0001 * Float(x)) < 0.03) } }
    }

    @Test(arguments: [(350, 300, 30), (0, 300, 40), (700, 500, 60), (350, 3, 25)] as [(Double, Double, Double)]) func edgesAndCornersAreHealed(x: Double, y: Double, radius: Double) {
        var scene = spotted([(x, y, radius)])
        scene.heal(dot(1, x, y, 2 * radius + 8))
        #expect(worst(scene) < 0.02, "\(worst(scene))")
    }

    @Test func dotsInARowAreNotCopied() {
        let places = [200, 250, 300, 350, 400] as [Double]
        var scene = spotted(places.map { ($0, 300, 20) })
        for (index, x) in places.enumerated() { scene.heal(dot(index + 1, x, 300, 48)) }
        #expect(worst(scene) < 0.02, "\(worst(scene))")
    }

    @Test func overlappingStrokesFinishTheJob() {
        let spots = [(300, 300, 25), (320, 300, 25), (340, 310, 25)] as [(x: Double, y: Double, radius: Double)]
        var scene = spotted(spots)
        for (index, spot) in spots.enumerated() { scene.heal(dot(index + 1, spot.x, spot.y, 58)) }
        #expect(worst(scene) < 0.02, "\(worst(scene))")
    }

    @Test func clearPixelsStayClear() {
        var scene = landscape { x, y in
            if x < 200 { return .zero }
            if hypot(Double(x - 260), Double(y - 150)) < 30 { return Self.magenta }
            return x < 240 ? SIMD4(0.5, 0.5, 0.5, Float(x - 200) / 40) : nil
        }
        let before = scene.raw
        scene.heal(dot(1, 250, 150, 90))
        let after = scene.raw
        #expect(zip(before, after).allSatisfy { $0.w == $1.w && ($0.w > 0 || $0 == $1) })
        #expect(before != after)
    }

    /// More of a large photo than sixteen bits can count across.
    @Test func aBrushOverAWholeLargePhotoHasAShape() {
        let shape = StrokeShape(StrokeCoverage(RetouchStroke(id: 1, points: [CGPoint(x: 5500, y: 5500)], diameter: 20_000, hardness: 100), in: PixelSize(width: 11_000, height: 11_000)))
        #expect(shape.cells == 1 && shape.thickness > 7000)
    }

    @Test func shapesArePiecesOrOne() {
        let size = PixelSize(width: 4000, height: 3000)
        func pieces(_ points: [CGPoint], _ diameter: Double) -> Int { StrokeShape(StrokeCoverage(RetouchStroke(id: 1, points: points, diameter: diameter, hardness: 75), in: size)).cells }
        #expect(pieces([CGPoint(x: 900, y: 900)], 200) == 1)
        #expect((12...17).contains(pieces([CGPoint(x: 900, y: 900), CGPoint(x: 2388, y: 910)], 12)))
        #expect(pieces([CGPoint(x: 900, y: 900), CGPoint(x: 1054, y: 900)], 94) == 1)
    }

    /// In the middle of a band this wide, a piece could look no farther than the band itself.
    @Test func aBandAcrossTheSkyIsHealed() throws {
        let size = PixelSize(width: 3200, height: 2400), photo = TestImages.source(size, encoding: .sceneNeutral) { x, y in
            let light = 0.4 + 0.1 * Float(y) / 2400 + 0.02 * Float((x &* 7919 &+ y &* 104_729) % 997) / 997
            return SIMD4(light, light, light, 1)
        }
        let band = RetouchStroke(id: 1, points: [CGPoint(x: 100, y: 1200), CGPoint(x: 3100, y: 1200)], diameter: 700, hardness: 75)
        let found = try #require(try Healing.heal(band, in: photo, below: [])?.sources)
        #expect(found.side == 0 && found.pieces.count == 1)
        // One that was saved in pieces keeps them.
        let coverage = StrokeCoverage(band, in: size)
        #expect(StrokeShape(coverage, side: 128).cells == 150 && StrokeShape(coverage).cells == 1)
    }

    /// Pixels that are only a little clear have a color like any other.
    @Test(arguments: [254.0 / 255, 0.6] as [Float]) func aSlightlyClearPictureIsHealed(alpha: Float) throws {
        let photo = TestImages.source(PixelSize(width: 500, height: 400), encoding: .sceneNeutral) { x, y in
            let light: Float = hypot(Float(x) - 250, Float(y) - 200) < 14 ? 0.01 : 0.4 + 0.02 * Float((x &* 7919 &+ y &* 104_729) % 997) / 997
            return SIMD4(light, light, light, x > 270 ? alpha : 1)
        }
        let (patch, _) = try #require(try Healing.heal(dot(1, 250, 200, 40), in: photo, below: []))
        for x in 238...262 { #expect((0.37...0.45).contains(patch[x, 200].map { Float($0.x) / Float($0.w) } ?? 0), "\(x)") }
        // And with nothing but such pixels.
        let veil = TestImages.source(PixelSize(width: 500, height: 400), encoding: .sceneNeutral) { x, y in SIMD4(SIMD3(repeating: hypot(Float(x) - 250, Float(y) - 200) < 14 ? 0.01 : 0.4), alpha) }
        #expect(try #require(try Healing.heal(dot(1, 250, 200, 40), in: veil, below: [])).patch[250, 200].map { abs(Float($0.x) / Float($0.w) - 0.4) < 0.01 && abs(Float($0.w) - alpha) < 0.001 } == true)
    }

    /// Not a single pixel comes from under the stroke, or from under one before it.
    @Test func sourcesAreOnFreeGround() throws {
        var noise = Noise(5), checked = 0
        for round in 0..<60 {
            let width = Int(noise.next(120, 520)), height = Int(noise.next(120, 520)), size = PixelSize(width: width, height: height), tilt = noise.next(-0.5, 0.5), edge = noise.next(0.3, 0.7) * Float(height)
            let photo = TestImages.source(size, encoding: .sceneNeutral) { x, y in SIMD4(SIMD3(repeating: (Float(y) < edge + tilt * Float(x) ? 0.5 : 0.15) + 0.05 * Float((x &* 7919 &+ y &* 104_729) % 997) / 997), 1) }
            func point() -> CGPoint { CGPoint(x: Double(noise.next(0, Float(width))), y: Double(noise.next(0, Float(height)))) }
            var below: [(stroke: RetouchStroke, patch: HealedPatch)] = []
            for id in 1...4 {
                let from = point(), points = noise.next(0, 1) < 0.5 ? [from] : [from, CGPoint(x: from.x + Double(noise.next(-150, 150)), y: from.y + Double(noise.next(-150, 150)))]
                let stroke = RetouchStroke(id: id, points: points, diameter: Double(noise.next(6, 90)), hardness: 75), covered = StrokeCoverage(stroke, in: size)
                guard !covered.box.isEmpty, let (patch, sources) = try Healing.heal(stroke, in: photo, below: below) else { continue }
                let shape = StrokeShape(covered, side: sources.side), others = below.map { StrokeCoverage($0.stroke, in: size) } + [covered]
                for piece in sources.pieces {
                    let cell = shape.cell(piece.index)
                    var bad = 0
                    for y in cell.y0..<cell.y1 { for x in cell.x0..<cell.x1 where covered[x, y] > 0 {
                        let sx = x + piece.dx, sy = y + piece.dy
                        if sx < 0 || sy < 0 || sx >= width || sy >= height || others.contains(where: { $0[sx, sy] > 0 }) { bad += 1 }
                    } }
                    checked += 1
                    #expect(bad == 0, "\(round) \(id)")
                }
                below.append((stroke, patch))
            }
        }
        #expect(checked > 100)
    }

    /// Next to a large thing just like it, close enough for the brush to touch that one.
    @Test func aLargeSpotIsNotReplacedByItsNeighbor() throws {
        let photo = TestImages.source(PixelSize(width: 2600, height: 1100), encoding: .sceneNeutral) { x, y in
            for place in [900, 1600] where hypot(Double(x) + 0.5 - Double(place), Double(y) + 0.5 - 550) < 280 { return Self.magenta }
            let light = (y < 550 ? 0.5 : 0.12) + 0.008 * (Float((x &* 7919 &+ y &* 104_729) % 997) / 997 - 0.5)
            return SIMD4(light, light, light, 1)
        }
        for more in [1.45, 1.5] {
            let stroke = dot(1, 900, 550, 560 * more, hardness: 75), patch = try #require(try Healing.heal(stroke, in: photo, below: []), "\(more)").patch
            var left = 0
            for y in stride(from: 300, to: 800, by: 5) { for x in stride(from: 650, to: 1150, by: 5) { if let pixel = patch[x, y], pixel.x > 0.7 { left += 1 } } }
            #expect(left == 0, "\(more): \(left)")
        }
    }

    @Test func nothingToCopyFrom() throws {
        var scene = spotted([(350, 250, 215)])
        #expect(try Healing.heal(dot(1, 350, 250, 2000), in: scene.photo, below: []) == nil)
        #expect(scene.heal(dot(2, 350, 250, 440))?.side == 64)
        // It was looked for before, and there was nothing.
        var known = dot(3, 100, 100, 40)
        known.sources = RetouchSources(side: 0, pieces: [])
        #expect(try Healing.heal(known, in: scene.photo, below: []) == nil)
    }

    @Test func sourcesOutsideThePhotoAreLookedForAgain() {
        var stroke = dot(1, 350, 300, 60)
        for piece in [RetouchSources.Piece(index: 0, dx: 5000, dy: 0), .init(index: 9, dx: 50, dy: 0)] {
            stroke.sources = RetouchSources(side: 0, pieces: [piece])
            #expect(Healing.hasToSearch(stroke, in: PixelSize(width: 700, height: 500)))
        }
        stroke.sources = RetouchSources(side: 0, pieces: [.init(index: 0, dx: 90, dy: 0)])
        #expect(!Healing.hasToSearch(stroke, in: PixelSize(width: 700, height: 500)))
    }

    /// A white page, a screenshot, a sky that's all white: every place is like what was painted over, and that's fine.
    @Test func plainGroundIsNoTwinOfItself() throws {
        let photo = TestImages.source(PixelSize(width: 900, height: 600), encoding: .sceneNeutral) { _, _ in SIMD4(1, 1, 1, 1) }
        for (points, diameter) in [([CGPoint(x: 300, y: 300)], 30.0), ([CGPoint(x: 300, y: 300)], 120), ([CGPoint(x: 100, y: 100), CGPoint(x: 800, y: 500)], 24)] {
            let (patch, _) = try #require(try Healing.heal(RetouchStroke(id: 1, points: points, diameter: diameter, hardness: 80), in: photo, below: []), "\(diameter)")
            #expect(patch.color.allSatisfy { $0.pixels.allSatisfy { abs($0.x - 1) < 0.01 } })
        }
    }

    /// Waves are never quite like other waves, and a clear sky must not win by being like nothing.
    @Test func wavesAreCopiedFromWaves() throws {
        // Waves a dozen pixels long, soft at their edges.
        var noise = Noise(21)
        let heights = (0..<80 * 160).map { _ in noise.next(-1, 1) }
        func wave(_ x: Int, _ y: Int) -> Float {
            let u = Float(x) / 12, v = Float(y) / 4, i = Int(u), j = Int(v), a = u - Float(i), b = v - Float(j)
            func at(_ i: Int, _ j: Int) -> Float { heights[j * 80 + i] }
            return (at(i, j) * (1 - a) + at(i + 1, j) * a) * (1 - b) + (at(i, j + 1) * (1 - a) + at(i + 1, j + 1) * a) * b
        }
        let photo = TestImages.source(PixelSize(width: 900, height: 600), encoding: .sceneNeutral) { x, y in
            // A dark boat on the water, right under the horizon.
            if (200..<400).contains(x), (212..<248).contains(y) { return SIMD4(0.005, 0.005, 0.005, 1) }
            let value: Float = y < 200 ? 0.21 : 0.2 * exp(wave(x, y))
            return SIMD4(value, value, value, 1)
        }
        for diameter in [44.0, 52] {
            let stroke = RetouchStroke(id: 1, points: [CGPoint(x: 205, y: 230), CGPoint(x: 395, y: 230)], diameter: diameter, hardness: 100), (patch, _) = try #require(try Healing.heal(stroke, in: photo, below: []))
            var sum: Float = 0, steps: Float = 0, count: Float = 0
            for y in 212..<248 { for x in 205..<395 {
                let value = Float(try #require(patch[x, y]).x)
                sum += value
                steps += abs(Float(try #require(patch[x + 1, y]).x) - value)
                count += 1
            } }
            #expect(abs(sum / count - 0.22) < 0.05 && steps / count > 0.01, "\(diameter): \(sum / count), \(steps / count)")
        }
    }

    /// A lamp's glow goes from the gain map with the lamp.
    @Test func theGainMapIsHealedToo() throws {
        // Half the photo's size on each side, brighter over the horizon.
        let photo = TestImages.source(PixelSize(width: 700, height: 500), headroom: 8, gain: { x, y in hypot(Double(x - 350), Double(y - 296)) < 26 ? 3 : y < 300 ? 1 : 0.2 }) { x, y in
            hypot(Double(x) + 0.5 - 350, Double(y) + 0.5 - 296) < 24 ? SIMD4(1, 1, 1, 1) : SIMD4(Self.known(y), 1)
        }
        let (patch, _) = try Healing.heal(dot(1, 350, 296, 60), in: photo, below: [])!
        let gain = patch.gain[0]
        for y in gain.box.y0..<gain.box.y1 { for x in gain.box.x0..<gain.box.x1 where abs(y - 300) > 2 {
            #expect(abs(Float(gain.pixels[(y - gain.box.y0) * gain.box.width + x - gain.box.x0]) - (y < 300 ? 1 : 0.2)) < 0.1, "\(x) \(y)")
        } }
        #expect(patch.gain.count == 1 && patch.colorGain.isEmpty)
    }
}

@Suite struct HealToneTests {
    @Test func toneGoesThereAndBack() {
        for step in 0...4000 {
            let x = -0.01 + 20.01 * pow(Float(step) / 4000, 3), back = HealTone.decode(HealTone.encode(SIMD4(repeating: x)))
            #expect(abs(back.x - x) <= max(1e-7, abs(x) * 2e-5), "\(x) \(back.x)")
        }
        // White is about six stops up, and light goes on above it.
        #expect(abs(HealTone.encode(SIMD4(repeating: 1)).x - 6.02) < 0.01 && HealTone.encode(SIMD4(repeating: 8)).x > 9)
    }

    // MARK: Long strokes

    /// A wire across a photo costs what lies under it, not what lies between its ends.
    @Test(.timeLimit(.minutes(1))) func aLongSlantedStrokeIsQuick() throws {
        let size = PixelSize(width: 4032, height: 3024), half = PixelSize(width: 2016, height: 1512)
        var pixels = [Float16](repeating: 1, count: size.width * size.height * 4)
        for y in 0..<size.height { for x in 0..<size.width where abs(Double(x) * 0.7 + 60 - Double(y)) < 8 { for c in 0..<3 { pixels[(y * size.width + x) * 4 + c] = 0.05 } } }
        let photo = try SourceImage(device: TestGPU.device, size: size, pixels: pixels, gain: [Float16](repeating: 0.5, count: half.width * half.height), gainSize: half, headroom: 4, encoding: .display)
        let wire = RetouchStroke(id: 1, points: [CGPoint(x: 100, y: 130), CGPoint(x: 3900, y: 2790)], diameter: 30, hardness: 75), clock = ContinuousClock()
        var found: (patch: HealedPatch, sources: RetouchSources)?
        let looking = try clock.measure { found = try Healing.heal(wire, in: photo, below: []) }
        let (patch, sources) = try #require(found)
        // Far above what it takes, as other tests run beside it, and far below what the whole box would take.
        #expect(sources.pieces.count > 40 && looking < .seconds(5), "\(looking)")
        var known = wire
        known.sources = sources
        let repeating = try (0..<3).map { _ in
            try clock.measure {
                // Its pieces are copied side by side then, and come out as they did one after the other.
                let again = try #require(try Healing.heal(known, in: photo, below: [])).patch
                #expect(again.color.map(\.pixels) == patch.color.map(\.pixels) && again.gain.map(\.pixels) == patch.gain.map(\.pixels))
            }
        }.min()!
        #expect(repeating < .milliseconds(600), "\(repeating)")
        // Twelve million pixels lie between its ends.
        #expect(patch.color.reduce(0) { $0 + $1.pixels.count } < 3_000_000 && patch.gain.reduce(0) { $0 + $1.pixels.count } < 1_500_000)
        for step in 1..<20 {
            let x = 100 + 190 * step, y = Int(Double(x) * 0.7 + 60)
            #expect(try #require(patch[x, y]).x > 0.95, "\(x), \(y)")
        }
    }

    /// Nothing within reach of its middle: it says so at once, and doesn't restore only its rim.
    @Test(.timeLimit(.minutes(1))) func aScribbleOverMostOfThePhotoIsRefused() throws {
        let photo = TestImages.source(PixelSize(width: 3000, height: 2400), encoding: .sceneNeutral) { x, y in SIMD4(Float(x % 7) * 0.01 + 0.3, 0.3, 0.3, 1) }
        let scribble = RetouchStroke(id: 1, points: (0..<30).map { CGPoint(x: 700 + 1600 * abs(sin(Double($0) * 0.31)), y: 600 + 40 * Double($0)) }, diameter: 1000, hardness: 75)
        let start = ContinuousClock.now
        #expect(try Healing.heal(scribble, in: photo, below: []) == nil)
        #expect(ContinuousClock.now - start < .seconds(2))
    }

    @Test func aStrokeCanBeStopped() async throws {
        let photo = TestImages.source(PixelSize(width: 2400, height: 1800), encoding: .sceneNeutral) { x, y in SIMD4(Float((x * 7 + y * 3) % 11) * 0.02 + 0.3, 0.3, 0.3, 1) }
        let work = Task.detached { try Healing.heal(RetouchStroke(id: 1, points: [CGPoint(x: 100, y: 100), CGPoint(x: 2300, y: 1700)], diameter: 30, hardness: 75), in: photo, below: []) }
        work.cancel()
        await #expect(throws: CancellationError.self) { _ = try await work.value }
    }
}
