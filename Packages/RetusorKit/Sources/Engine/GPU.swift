import Metal
import os

public enum EngineError: Error, Equatable {
    case noQueue
    case missingFunction(String)
    case allocation
    /// Wider or taller than a texture can be.
    case tooLarge(width: Int, height: Int)
    /// A region with nothing in it, or a scale outside 0…1.
    case emptyRegion
    case failed(String)
}

/// The engine's compiled shaders.
enum ShaderLibrary {
    static func load(_ device: MTLDevice) throws -> MTLLibrary {
        try device.makeDefaultLibrary(bundle: .module)
    }
}

/// The device with everything made once and used by every stage.
final class GPU {
    static let largestSide = 16384

    let device: MTLDevice
    let queue: MTLCommandQueue
    let pool: TexturePool
    let film = FilmTables()
    let masks = MaskWeights()
    /// White balances for masks, of the last photo's light.
    private var balances: (asShot: WhitePoint?, table: MTLBuffer)?
    private let library: MTLLibrary
    private var pipelines: [String: MTLComputePipelineState] = [:]

    init(device: MTLDevice) throws {
        guard let queue = device.makeCommandQueue() else { throw EngineError.noQueue }
        self.device = device
        self.queue = queue
        pool = TexturePool(device: device)
        library = try ShaderLibrary.load(device)
    }

    func pipeline(_ name: String) throws -> MTLComputePipelineState {
        if let pipeline = pipelines[name] { return pipeline }
        guard let function = library.makeFunction(name: name) else { throw EngineError.missingFunction(name) }
        let pipeline = try device.makeComputePipelineState(function: function)
        pipelines[name] = pipeline
        return pipeline
    }

    func buffer<Value>(_ values: [Value]) throws -> MTLBuffer {
        guard let buffer = values.withUnsafeBytes({ device.makeBuffer(bytes: $0.baseAddress!, length: $0.count) }) else { throw EngineError.allocation }
        return buffer
    }

    func balances(_ source: SourceImage) throws -> MTLBuffer {
        if let balances, balances.asShot == source.asShot { return balances.table }
        let table = try buffer(WhiteBalanceMath.shifts(source))
        balances = (source.asShot, table)
        return table
    }

    /// A cube of colors to look others up in.
    func table(_ side: Int) throws -> MTLTexture {
        let descriptor = MTLTextureDescriptor()
        descriptor.textureType = .type3D
        descriptor.pixelFormat = .rgba16Float
        (descriptor.width, descriptor.height, descriptor.depth) = (side, side, side)
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .private
        guard let texture = device.makeTexture(descriptor: descriptor) else { throw EngineError.allocation }
        return texture
    }

    /// Runs `name` once for each pixel of `size`. `textures` are bound in order, nil ones left out.
    func run<Uniforms>(_ name: String, on encoder: MTLComputeCommandEncoder, textures: [MTLTexture?], buffers: [MTLBuffer] = [],
                       uniforms: Uniforms, size: (width: Int, height: Int), depth: Int = 1) throws {
        let pipeline = try pipeline(name)
        encoder.setComputePipelineState(pipeline)
        for (index, texture) in textures.enumerated() { encoder.setTexture(texture, index: index) }
        // In an array they come with the padding at the end that the shader counts in.
        [uniforms].withUnsafeBytes { encoder.setBytes($0.baseAddress!, length: $0.count, index: 0) }
        for (index, buffer) in buffers.enumerated() { encoder.setBuffer(buffer, offset: 0, index: index + 1) }
        let across = pipeline.threadExecutionWidth
        encoder.dispatchThreads(MTLSize(width: size.width, height: size.height, depth: depth),
                                threadsPerThreadgroup: MTLSize(width: across, height: pipeline.maxTotalThreadsPerThreadgroup / across, depth: 1))
    }
}

/// A texture that goes back to its pool when nothing holds it any more.
final class PooledTexture: @unchecked Sendable {
    let texture: MTLTexture
    private let pool: TexturePool

    fileprivate init(_ texture: MTLTexture, pool: TexturePool) {
        self.texture = texture
        self.pool = pool
    }

    deinit { pool.take(back: texture) }
}

/// Textures ready to be used again: making a screenful of new ones for each frame of a drag costs more than drawing it.
final class TexturePool: @unchecked Sendable {
    private struct Shape: Hashable { var width, height, slices: Int; var format: MTLPixelFormat }
    private let device: MTLDevice
    private let free = OSAllocatedUnfairLock(uncheckedState: [(shape: Shape, texture: MTLTexture)]())
    /// Enough for two frames of every stage on screen and in the histogram's copy, after which the oldest go. A frame of a
    /// video takes a few more, as nothing is known of it yet, and as long as they aren't large they stay too.
    private static let limit = 24, most = 40
    /// What's large, in bytes for all of them.
    private let plenty: Int
    /// Those that are ready, for tests.
    var unused: Int { free.withLockUnchecked { $0.count } }

    private let pressure = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical])

    init(device: MTLDevice, plenty: Int = 1 << 30) {
        (self.device, self.plenty) = (device, plenty)
        // They can take a gigabyte with a large photo.
        pressure.setEventHandler { [free] in free.withLockUnchecked { $0.removeAll() } }
        pressure.activate()
    }

    deinit { pressure.cancel() }

    /// `slices`: given a number, it's an array of as many.
    func texture(_ width: Int, _ height: Int, _ format: MTLPixelFormat = .rgba16Float, slices: Int? = nil) throws -> PooledTexture {
        let shape = Shape(width: width, height: height, slices: slices ?? 0, format: format)
        let used = free.withLockUnchecked { free -> MTLTexture? in
            guard let index = free.lastIndex(where: { $0.shape == shape }) else { return nil }
            return free.remove(at: index).texture
        }
        if let used { return PooledTexture(used, pool: self) }
        guard width <= GPU.largestSide, height <= GPU.largestSide else { throw EngineError.tooLarge(width: width, height: height) }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
        if let slices { (descriptor.textureType, descriptor.arrayLength) = (.type2DArray, slices) }
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .private
        guard let texture = device.makeTexture(descriptor: descriptor) else { throw EngineError.allocation }
        return PooledTexture(texture, pool: self)
    }

    fileprivate func take(back texture: MTLTexture) {
        let shape = Shape(width: texture.width, height: texture.height, slices: texture.textureType == .type2DArray ? texture.arrayLength : 0, format: texture.pixelFormat)
        free.withLockUnchecked { free in
            free.append((shape, texture))
            while free.count > Self.limit, free.count > Self.most || free.reduce(0, { $0 + $1.texture.allocatedSize }) > plenty { free.removeFirst() }
        }
    }
}
