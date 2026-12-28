import CoreGraphics
import Edits
import Metal
import simd

/// How much of each mask lies on each pixel. Worked out when a shape, a stroke or the view changes, and not for a slider.
final class MaskWeights {
    struct Weights {
        /// Four masks in each slice.
        let texture: PooledTexture
        /// Where the pixels that were asked for begin in it.
        let offset: SIMD2<Int32>
        /// In the order of their weights, which is that of their ids.
        let masks: [Mask]
    }

    /// Of the layers with strokes. Enough for soft brushes, and quick to draw.
    private static let layerSide = 2048

    /// Done when the GPU is. Nil until it's sent there.
    private final class Work { var task: Task<Void, any Error>? }

    private struct Place: Equatable {
        let shape: MaskShape
        let isInverted: Bool
        let strokes: [MaskStroke]
    }

    private struct Entry {
        let places: [Place], matrix: simd_float3x3, distortionK: Float
        let grid: GridRect
        let texture: PooledTexture, work: Work
    }

    /// The first few strokes of a mask, or all of them.
    private struct Layer {
        let mask: Int, strokes: [MaskStroke], texture: PooledTexture, work: Work
    }

    private struct Picture {
        let mask: FoundMask, texture: MTLTexture
    }

    private var photo: UUID?
    private var entries: [Entry] = []
    private var layers: [Layer] = []
    private var pictures: [Picture] = []
    private var current = Work()
    private var used: [Work] = []
    /// For the tests: how often weights were worked out, and how many strokes were drawn.
    private(set) var passes = 0, drawn = 0

    // MARK: Keeping

    /// Before anything is encoded into new commands.
    func begin() { (current, used) = (Work(), []) }

    /// What the GPU has to be done with first, and must not have failed at.
    var earlier: [Task<Void, any Error>] { used.compactMap(\.task) }

    /// Everything encoded since `begin` is on its way.
    func sent(_ task: Task<Void, any Error>) { current.task = task }

    /// After an error nothing is sure to be there.
    func removeAll() {
        entries.removeAll()
        layers.removeAll()
        pictures.removeAll()
    }

    private func using<Value>(_ value: Value, _ work: Work) -> Value {
        if work !== current { used.append(work) }
        return value
    }

    private func turn(to other: UUID) {
        guard other != photo else { return }
        removeAll()
        photo = other
    }

    // MARK: Weights

    /// Of the masks that change something, and the one that's shown. Nil when there are none. `grid` is a part of the picture.
    func weights(_ plan: RenderPlan, grid: GridRect, gpu: GPU, encoder: MTLComputeCommandEncoder) throws -> Weights? {
        turn(to: plan.source.photo)
        let masks = plan.masks
        guard !masks.isEmpty else { return nil }
        let places = masks.map { Place(shape: $0.shape, isInverted: $0.isInverted, strokes: $0.strokes) }
        func isSame(_ entry: Entry) -> Bool { entry.matrix == plan.sourceMatrix && entry.distortionK == plan.transform.distortionK && entry.places == places }
        if let index = entries.firstIndex(where: { $0.grid.contains(grid) && isSame($0) }) {
            let entry = entries.remove(at: index)
            entries.append(entry)
            return Weights(texture: using(entry.texture, entry.work), offset: SIMD2(Int32(grid.x - entry.grid.x), Int32(grid.y - entry.grid.y)), masks: masks)
        }

        let size = plan.source.size
        // Held until they're read: let go of, they'd be drawn over by the next one.
        let painted = try masks.map { $0.strokes.isEmpty ? nil : try layer($0, size: size, gpu: gpu, encoder: encoder) }
        let found = try masks.map { mask in if case .found(let picture) = mask.shape { try self.picture(picture, gpu: gpu) } else { nil as MTLTexture? } }
        let texture = try gpu.pool.texture(grid.width, grid.height, .rgba16Unorm, slices: (masks.count + 3) / 4)
        struct Uniforms { var matrix: simd_float3x3, sourceSize: SIMD2<Float>, origin: SIMD2<Int32>, distortionK, unit: Float, count: UInt32 }
        let uniforms = Uniforms(matrix: plan.sourceMatrix, sourceSize: SIMD2(Float(size.width), Float(size.height)), origin: SIMD2(Int32(grid.x), Int32(grid.y)),
                                distortionK: plan.transform.distortionK, unit: Float(MaskSettings.longSide / Double(size.longSide)), count: UInt32(masks.count))
        func eight(_ textures: [MTLTexture?]) -> [MTLTexture?] { textures + [MTLTexture?](repeating: nil, count: MaskSettings.most - textures.count) }
        try withExtendedLifetime(painted) {
            try gpu.run("mask_weights", on: encoder, textures: [texture.texture] + eight(painted.map { $0?.texture }) + eight(found), buffers: [gpu.buffer(masks.map(Self.shader))],
                        uniforms: uniforms, size: (grid.width, grid.height))
        }
        passes += 1
        // While a shape is dragged, only its last place is worth keeping.
        entries.removeAll { $0.grid == grid }
        entries.append(Entry(places: places, matrix: plan.sourceMatrix, distortionK: plan.transform.distortionK, grid: grid, texture: texture, work: current))
        // The screen's, the histogram's, and those of a tile being exported.
        if entries.count > 3 { entries.removeFirst() }
        return Weights(texture: texture, offset: .zero, masks: masks)
    }

    private struct ShaderPlace {
        var kind: UInt32, isInverted: UInt32, hasStrokes: UInt32
        var first = SIMD2<Float>.zero, second = SIMD2<Float>.zero, turn = SIMD2<Float>(1, 0)
        var inner: Float = 0
    }

    private static func shader(_ mask: Mask) -> ShaderPlace {
        func point(_ point: CGPoint) -> SIMD2<Float> { SIMD2(Float(point.x), Float(point.y)) }
        var place = ShaderPlace(kind: 0, isInverted: mask.isInverted ? 1 : 0, hasStrokes: mask.strokes.isEmpty ? 0 : 1)
        switch mask.shape {
        case .none: break
        case .linear(let line): (place.kind, place.first, place.second) = (1, point(line.full), point(line.none))
        case .radial(let ellipse):
            let angle = ellipse.angle * .pi / 180
            (place.kind, place.first, place.second) = (2, point(ellipse.center), SIMD2(Float(ellipse.radii.width), Float(ellipse.radii.height)))
            (place.turn, place.inner) = (SIMD2(Float(cos(angle)), Float(sin(angle))), Float(1 - ellipse.feather / 100))
        case .found: place.kind = 3
        }
        return place
    }

    // MARK: Strokes

    /// All of a mask's strokes in one picture of the photo. While a stroke is being painted, the picture without it is among
    /// those that are kept, and only that one is drawn.
    private func layer(_ mask: Mask, size: PixelSize, gpu: GPU, encoder: MTLComputeCommandEncoder) throws -> PooledTexture {
        let strokes = mask.strokes
        func take(_ index: Int) -> Layer {
            let layer = layers.remove(at: index)
            layers.append(layer)
            return using(layer, layer.work)
        }
        if let index = layers.firstIndex(where: { $0.strokes == strokes }) { return take(index).texture }
        // The one with most of them.
        let known = layers.indices.filter { layers[$0].strokes.count < strokes.count && strokes.starts(with: layers[$0].strokes) }.max { layers[$0].strokes.count < layers[$1].strokes.count }
        let under = known.map(take)
        let longSide = Double(size.longSide), width = max(1, Int((Double(Self.layerSide * size.width) / longSide).rounded())), height = max(1, Int((Double(Self.layerSide * size.height) / longSide).rounded()))
        let texture = try gpu.pool.texture(width, height, .rg16Unorm)

        struct Uniforms { var size: SIMD2<Float>, count, hasSource: UInt32 }
        struct ShaderStroke { var first, count, isErasing: UInt32, radius, hardness: Float, low, high: SIMD2<Float> }
        var points: [SIMD2<Float>] = [], places: [ShaderStroke] = []
        for stroke in strokes[(under?.strokes.count ?? 0)...] {
            let new = stroke.points.map { SIMD2(Float($0.x), Float($0.y)) }, radius = Float(stroke.diameter / 2)
            places.append(ShaderStroke(first: UInt32(points.count), count: UInt32(new.count), isErasing: stroke.isErasing ? 1 : 0, radius: radius, hardness: Float(stroke.hardness / 100),
                                       low: new.reduce(new[0], simd_min) - radius, high: new.reduce(new[0], simd_max) + radius))
            points += new
        }
        let unit = MaskSettings.longSide / longSide
        try gpu.run("mask_strokes", on: encoder, textures: [under?.texture.texture, texture.texture], buffers: [gpu.buffer(places), gpu.buffer(points)],
                    uniforms: Uniforms(size: SIMD2(Float(Double(size.width) * unit), Float(Double(size.height) * unit)), count: UInt32(places.count), hasSource: under == nil ? 0 : 1), size: (width, height))
        drawn += places.count
        // The same stroke a moment ago, which was shorter then.
        layers.removeAll { $0.mask == mask.id && $0.strokes.count == strokes.count && $0.strokes.dropLast() == strokes.dropLast() }
        layers.append(Layer(mask: mask.id, strokes: strokes, texture: texture, work: current))
        if layers.count > MaskSettings.most + 2 { layers.removeFirst() }
        return texture
    }

    // MARK: Found masks

    /// One of these masks by itself.
    func picture(_ mask: FoundMask, of photo: UUID, gpu: GPU) throws -> MTLTexture {
        turn(to: photo)
        return try picture(mask, gpu: gpu)
    }

    private func picture(_ mask: FoundMask, gpu: GPU) throws -> MTLTexture {
        if let index = pictures.firstIndex(where: { $0.mask == mask }) {
            let picture = pictures.remove(at: index)
            pictures.append(picture)
            return picture.texture
        }
        guard let weights = mask.weights() else { throw EngineError.failed("A found mask is damaged.") }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: mask.size.width, height: mask.size.height, mipmapped: false)
        descriptor.storageMode = .shared
        guard let texture = gpu.device.makeTexture(descriptor: descriptor) else { throw EngineError.allocation }
        weights.withUnsafeBytes { texture.replace(region: MTLRegionMake2D(0, 0, mask.size.width, mask.size.height), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: mask.size.width) }
        pictures.append(Picture(mask: mask, texture: texture))
        // The subject too, when the background is gone.
        if pictures.count > MaskSettings.most + 1 { pictures.removeFirst() }
        return texture
    }
}
