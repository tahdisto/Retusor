import CoreGraphics
import Edits
import Metal
import TestSupport
import Testing
import simd
@testable import Engine

/// Weights read back from the GPU, one number for each pixel.
struct WeightPicture: Equatable {
    let width, height: Int
    let values: [Float]
    subscript(x: Int, y: Int) -> Float { values[y * width + x] }
}

/// An engine of its own, asked for nothing but weights.
final class WeightBench {
    let gpu = try! GPU(device: TestGPU.device)

    static func photo(_ size: PixelSize) -> SourceImage { TestImages.source(size) { _, _ in TestImages.gray(0.5) } }

    /// Of each mask that has any, in the order of their ids. `grid` is a part of what's shown.
    func weights(_ settings: EditSettings, _ source: SourceImage, scale: Double = 1, region: CGRect? = nil, shown: Int? = nil, grid: GridRect? = nil) throws -> [WeightPicture]? {
        let size = GeometryTransform(settings.geometry, distortion: settings.optics.distortion, source: source.size).outputSize
        var request = RenderRequest(settings: settings, region: region ?? CGRect(origin: .zero, size: size.cgSize), scale: scale)
        if let shown { request.overlay = .mask(shown) }
        let plan = try RenderPlan(request, source: source), wanted = grid ?? plan.grid
        let commands = gpu.queue.makeCommandBuffer()!, encoder = commands.makeComputeCommandEncoder()!
        gpu.masks.begin()
        let found = try gpu.masks.weights(plan, grid: wanted, gpu: gpu, encoder: encoder)
        encoder.endEncoding()
        guard let found else { return nil }
        let texture = found.texture.texture, rowBytes = texture.width * 8
        let buffer = gpu.device.makeBuffer(length: rowBytes * texture.height * texture.arrayLength, options: .storageModeShared)!
        let blit = commands.makeBlitCommandEncoder()!
        for slice in 0..<texture.arrayLength {
            blit.copy(from: texture, sourceSlice: slice, sourceLevel: 0, sourceOrigin: MTLOrigin(), sourceSize: MTLSize(width: texture.width, height: texture.height, depth: 1),
                      to: buffer, destinationOffset: slice * rowBytes * texture.height, destinationBytesPerRow: rowBytes, destinationBytesPerImage: rowBytes * texture.height)
        }
        blit.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        let all = buffer.contents().assumingMemoryBound(to: SIMD4<UInt16>.self)
        return found.masks.indices.map { index in
            WeightPicture(width: wanted.width, height: wanted.height, values: (0..<wanted.width * wanted.height).map { place in
                let x = place % wanted.width + Int(found.offset.x), y = place / wanted.width + Int(found.offset.y)
                return Float(all[(index / 4 * texture.height + y) * texture.width + x][index % 4]) / 65535
            })
        }
    }

    func weight(_ mask: Mask, _ source: SourceImage, scale: Double = 1, geometry: GeometrySettings = GeometrySettings(), distortion: Double = 0) throws -> WeightPicture {
        try weights(settings { $0.masks.masks = [mask]; $0.geometry = geometry; $0.optics.distortion = distortion }, source, scale: scale)![0]
    }
}

func mask(_ id: Int = 1, _ shape: MaskShape = .none, strokes: [MaskStroke] = [], _ change: (inout MaskChanges) -> Void = { $0.exposure = 1 }) -> Mask {
    var mask = Mask(id: id, shape: shape)
    mask.strokes = strokes
    change(&mask.changes)
    return mask
}

@Suite struct MaskWeightTests {
    /// Ten units for each pixel.
    private let photo = WeightBench.photo(PixelSize(width: 1000, height: 600)), bench = WeightBench()

    private func dot(_ x: Double, _ y: Double, diameter: Double = 1000, hardness: Double = 50, isErasing: Bool = false) -> MaskStroke {
        MaskStroke(points: [CGPoint(x: x, y: y)], diameter: diameter, hardness: hardness, isErasing: isErasing)
    }

    @Test(arguments: [0.0, 37, 90]) func aLineRunsFromFullToNone(angle: Double) throws {
        let way = CGPoint(x: cos(angle * .pi / 180), y: sin(angle * .pi / 180)), middle = CGPoint(x: 5005, y: 3005)
        func place(_ part: Double) -> CGPoint { CGPoint(x: middle.x + way.x * 2000 * part, y: middle.y + way.y * 2000 * part) }
        let result = try bench.weight(mask(1, .linear(MaskLine(full: place(-1), none: place(1)))), photo)
        func at(_ part: Double) -> Float { result[Int(place(part).x / 10), Int(place(part).y / 10)] }
        #expect(at(-1.05) == 1 && at(1.05) == 0 && abs(at(0) - 0.5) < 0.002)
        #expect(at(-0.5) > 0.8 && at(0.5) < 0.2 && abs(at(-0.5) + at(0.5) - 1) < 0.01)
    }

    @Test func anEllipseHasItsFeather() throws {
        func ellipse(_ feather: Double, angle: Double = 0) throws -> WeightPicture {
            try bench.weight(mask(1, .radial(MaskEllipse(center: CGPoint(x: 5000, y: 3000), radii: CGSize(width: 3000, height: 1000), angle: angle, feather: feather))), photo)
        }
        let hard = try ellipse(0), soft = try ellipse(50), softest = try ellipse(100), turned = try ellipse(0, angle: 30)
        #expect(hard[500, 300] == 1 && hard[797, 300] == 1 && hard[803, 300] == 0 && hard[500, 397] == 1 && hard[500, 403] == 0)
        #expect(soft[645, 300] == 1 && abs(soft[725, 300] - 0.5) < 0.02 && soft[802, 300] == 0)
        #expect(softest[500, 300] > 0.99 && softest[560, 300] < 0.95 && abs(softest[650, 300] - 0.5) < 0.02)
        // Its right end goes down, as on a clock.
        #expect(turned[500 + 250, 300 + 144] == 1 && turned[500 + 250, 300 - 144] == 0 && turned[500 - 250, 300 - 144] == 1)
    }

    @Test(arguments: [0.0, 50, 100]) func aStrokeIsFullInsideItsHardness(hardness: Double) throws {
        let line = MaskStroke(points: [CGPoint(x: 3000, y: 3005), CGPoint(x: 7000, y: 3005)], diameter: 2000, hardness: hardness), result = try bench.weight(mask(strokes: [line]), photo)
        let inside = Int(hardness)
        for x in [300, 500, 699] {
            #expect(result[x, 300] > 0.999 && result[x, 300 + max(0, inside - 2)] > 0.99 && result[x, 300 + 102] == 0)
            if hardness < 100 { #expect(abs(result[x, 300 + (inside + 100) / 2] - 0.5) < 0.02) }
        }
        // Round at its ends.
        #expect(result[300 - 72, 300 - 72] < 0.02 && result[300 - 102, 300] == 0)
    }

    @Test func erasingTakesAwayWhatWasPainted() throws {
        let result = try bench.weight(mask(strokes: [dot(3000, 3000), dot(3000, 3000, diameter: 500, isErasing: true), dot(8000, 3000, isErasing: true)]), photo)
        #expect(result[300, 300] == 0 && result[300 + 24, 300] > 0.9 && result[800, 300] == 0)
        // Painted again, it's there again. Of a gradient it takes away too.
        #expect(try bench.weight(mask(strokes: [dot(3000, 3000), dot(3000, 3000, isErasing: true), dot(3000, 3000)]), photo)[300, 300] == 1)
        let everything = MaskShape.linear(MaskLine(full: CGPoint(x: 9900, y: 0), none: CGPoint(x: 99000, y: 0)))
        let hole = try bench.weight(mask(1, everything, strokes: [dot(3000, 3000, isErasing: true)]), photo)
        #expect(hole[300, 300] == 0 && hole[100, 300] == 1)
    }

    @Test func invertedIsOneMinus() throws {
        let found = FoundMask(kind: .subject, size: PixelSize(width: 50, height: 30), weights: (0..<1500).map { UInt8($0 % 256) })!
        let shapes: [MaskShape] = [.none, .linear(MaskLine(full: CGPoint(x: 1000, y: 0), none: CGPoint(x: 8000, y: 5000))), .radial(MaskEllipse(center: CGPoint(x: 5000, y: 3000), radii: CGSize(width: 2500, height: 1500), angle: 20, feather: 60)), .found(found)]
        for shape in shapes {
            let one = mask(1, shape, strokes: [dot(2000, 2000), dot(2600, 2000, hardness: 0, isErasing: true), dot(6000, 4000, diameter: 3000, hardness: 10)])
            var other = one
            other.invert()
            let a = try bench.weight(one, photo), b = try bench.weight(other, photo)
            #expect(zip(a.values, b.values).allSatisfy { abs($0 + $1 - 1) < 1.0 / 255 })
        }
    }

    static let geometries: [(GeometrySettings, Double)] = {
        func with(_ change: (inout GeometrySettings) -> Void) -> GeometrySettings { var geometry = GeometrySettings(); change(&geometry); return geometry }
        return [(with { $0.crop = CGRect(x: 0.2503, y: 0.1, width: 0.6, height: 0.7) }, 0), (with { $0.quarterTurns = 1 }, 0), (with { $0.flippedHorizontally = true }, 0), (with { $0.angle = 7 }, 0),
                (with { $0.vertical = 40; $0.horizontal = -20 }, 0), (GeometrySettings(), -40)]
    }()

    /// Painted over what's in the photo, it stays over it.
    @Test(arguments: 0..<6) func aMaskStaysOnItsPlace(_ number: Int) async throws {
        let (geometry, distortion) = Self.geometries[number], spot = CGPoint(x: 460.5, y: 280.5)
        // A soft light in the photo, and one of the same shape in the mask.
        let marked = TestImages.source(photo.size) { x, y in TestImages.gray(max(0.001, 1 - Float(hypot(Double(x) + 0.5 - spot.x, Double(y) + 0.5 - spot.y)) / 40)) }
        let plain = settings { $0.geometry = geometry; $0.optics.distortion = distortion }
        let shown = try await Shared.renderer.whole(marked, plain)
        let weights = try bench.weight(mask(strokes: [dot(spot.x * 10, spot.y * 10, diameter: 800, hardness: 0)]), marked, geometry: geometry, distortion: distortion)
        #expect(weights.width == shown.size.width && weights.height == shown.size.height)
        func middle(_ value: (Int, Int) -> Float) -> CGPoint {
            var sum = 0.0, across = 0.0, down = 0.0
            for y in 0..<weights.height { for x in 0..<weights.width {
                let light = Double(max(0, value(x, y) - 0.1))
                (sum, across, down) = (sum + light, across + light * Double(x), down + light * Double(y))
            } }
            return CGPoint(x: across / sum, y: down / sum)
        }
        let light = middle { shown[$0, $1].x }, painted = middle { weights[$0, $1] }
        #expect(hypot(light.x - painted.x, light.y - painted.y) < 0.3, "\(light) \(painted)")
    }

    private let some = settings {
        $0.geometry.angle = 4
        $0.masks.masks = [mask(1, .linear(MaskLine(full: CGPoint(x: 1000, y: 0), none: CGPoint(x: 8000, y: 5000)))),
                          mask(2, .radial(MaskEllipse(center: CGPoint(x: 5000, y: 3000), radii: CGSize(width: 2500, height: 1500), angle: 20, feather: 60))),
                          mask(5, strokes: [MaskStroke(points: [CGPoint(x: 2000, y: 2000), CGPoint(x: 7000, y: 4000)], diameter: 1500, hardness: 50)])]
    }

    @Test func tilesMeet() throws {
        let whole = try #require(try bench.weights(some, photo)), size = PixelSize(width: whole[0].width, height: whole[0].height)
        for (x, y) in [(0, 0), (300, 0), (0, 200), (300, 200)] {
            // From an engine that knows nothing yet, and as a part of what's known.
            for bench in [WeightBench(), bench] {
                let tile = try #require(try bench.weights(some, photo, region: CGRect(x: x, y: y, width: 300, height: 200)))
                #expect(tile.count == 3)
                for (number, part) in tile.enumerated() {
                    #expect((0..<200).allSatisfy { row in (0..<300).allSatisfy { part[$0, row] == whole[number][x + $0, y + row] } }, "\(number) in \(size)")
                }
            }
        }
    }

    @Test func smallAndLargeAgree() throws {
        let found = FoundMask(kind: .subject, size: PixelSize(width: 1500, height: 900), weights: (0..<1500 * 900).map { hypot(Double($0 % 1500) - 700, Double($0 / 1500) - 450) < 300 ? 255 : 0 })!
        let masks = some.masks.masks + [mask(6, .found(found)), mask(7, strokes: [MaskStroke(points: [CGPoint(x: 5000, y: 1000)], diameter: 900, hardness: 100)])]
        let settings = settings { $0.masks.masks = masks }, large = try #require(try bench.weights(settings, photo)), small = try #require(try bench.weights(settings, photo, scale: 0.25))
        for number in masks.indices {
            var worst: Float = 0, off = 0
            for y in 0..<150 { for x in 0..<250 {
                let sum = (0..<16).reduce(Float(0)) { $0 + large[number][x * 4 + $1 % 4, y * 4 + $1 / 4] } / 16, difference = abs(sum - small[number][x, y])
                worst = max(worst, difference)
                if difference > 0.01 { off += 1 }
            } }
            // Along a hard edge a pixel is mixed another way.
            #expect(number < 3 ? worst < 0.01 : worst < 0.2 && off < 700, "\(number): \(worst), \(off)")
        }
    }

    private func strokes(_ count: Int) -> [MaskStroke] {
        (0..<count).map { number in
            func random(_ seed: Int) -> Double { Double(TestImages.noise(number, seed)) }
            let points = (0...number % 7).map { CGPoint(x: 10000 * random($0 * 2), y: 6000 * random($0 * 2 + 1)) }
            return MaskStroke(points: points, diameter: 200 + 1500 * random(50), hardness: 100 * random(51), isErasing: random(52) < 0.3)
        }
    }

    @Test func paintingDrawsOneStroke() throws {
        let earlier = strokes(30)
        _ = try bench.weight(mask(strokes: earlier), photo)
        for length in 2...12 {
            let before = bench.gpu.masks.drawn
            let points = (0..<length).map { CGPoint(x: 1000 + 300 * Double($0), y: 3000 + 100 * Double($0 % 3)) }
            _ = try bench.weight(mask(strokes: earlier + [MaskStroke(points: points, diameter: 500, hardness: 50)]), photo)
            #expect(bench.gpu.masks.drawn == before + 1)
        }
    }

    @Test func addingAStrokeOrStartingAnewIsTheSame() throws {
        let all = strokes(30)
        var last: WeightPicture?
        for count in 1...30 { last = try bench.weight(mask(strokes: Array(all[..<count])), photo) }
        #expect(try WeightBench().weight(mask(strokes: all), photo) == last)
        // Some taken back, and others painted.
        let other = Array(all[..<20]) + strokes(40)[31...]
        #expect(try bench.weight(mask(strokes: other), photo) == WeightBench().weight(mask(strokes: other), photo))
    }

    @Test func slidersDrawNoWeights() throws {
        var settings = some
        _ = try bench.weights(settings, photo)
        let (passes, drawn) = (bench.gpu.masks.passes, bench.gpu.masks.drawn)
        settings.masks.masks[0].changes.exposure = 2
        settings.light.contrast = 30
        _ = try bench.weights(settings, photo)
        #expect(bench.gpu.masks.passes == passes)
        settings.masks.masks[0].shape = .linear(MaskLine(full: CGPoint(x: 1100, y: 0), none: CGPoint(x: 8000, y: 5000)))
        _ = try bench.weights(settings, photo)
        #expect(bench.gpu.masks.passes == passes + 1 && bench.gpu.masks.drawn == drawn)
        // A later stage looks at fewer pixels of the same.
        _ = try bench.weights(settings, photo, grid: GridRect(x: 5, y: 5, width: 100, height: 100))
        #expect(bench.gpu.masks.passes == passes + 1)
    }

    @Test func offAndUntouchedMasksCostNothing() throws {
        var settings = some
        settings.masks.masks[0].isOn = false
        settings.masks.masks[1].changes = MaskChanges()
        settings.masks.masks[2].isOn = false
        #expect(try bench.weights(settings, photo) == nil && bench.gpu.masks.passes == 0)
        // Unless it's to be seen.
        #expect(try bench.weights(settings, photo, shown: 2)?.count == 1)
        #expect(try bench.weights(settings, photo, shown: 9) == nil)
    }

    /// What was never sent to the GPU, or failed there, isn't taken for made.
    @Test func afterAnErrorAllIsMadeAnew() throws {
        _ = try bench.weights(some, photo)
        let passes = bench.gpu.masks.passes
        bench.gpu.masks.removeAll()
        _ = try bench.weights(some, photo)
        #expect(bench.gpu.masks.passes > passes)
    }

    @Test func eightMasksEachHaveTheirOwn() throws {
        let settings = settings { $0.masks.masks = (0..<8).map { number in mask(8 - number, strokes: [dot(1000 * Double(number + 1), 3000, diameter: 600)]) } }
        let all = try #require(try bench.weights(settings, photo))
        #expect(all.count == 8)
        // By their ids.
        for (number, one) in all.enumerated() { for place in 1...8 { #expect(one[place * 100, 300] == (place == 8 - number ? 1 : 0)) } }
        // One is painted on, and the others stay as they are.
        let drawn = bench.gpu.masks.drawn
        var more = settings
        more.masks.masks[3].strokes.append(dot(500, 500))
        _ = try bench.weights(more, photo)
        #expect(bench.gpu.masks.drawn == drawn + 1)
    }
}
