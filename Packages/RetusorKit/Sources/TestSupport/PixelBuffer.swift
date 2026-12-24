import Edits
import Engine
import Metal
import simd

/// A rendered picture read back from the GPU.
public struct PixelBuffer: Sendable {
    public let size: PixelSize
    public let values: [SIMD4<Float>]

    public subscript(x: Int, y: Int) -> SIMD4<Float> { values[y * size.width + x] }

    public init(_ texture: MTLTexture) {
        precondition(texture.pixelFormat == .rgba16Float)
        let width = texture.width, height = texture.height, rowBytes = width * 8
        let buffer = texture.device.makeBuffer(length: rowBytes * height, options: .storageModeShared)!
        let commands = texture.device.makeCommandQueue()!.makeCommandBuffer()!
        let blit = commands.makeBlitCommandEncoder()!
        blit.copy(from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(), sourceSize: MTLSize(width: width, height: height, depth: 1),
                  to: buffer, destinationOffset: 0, destinationBytesPerRow: rowBytes, destinationBytesPerImage: rowBytes * height)
        blit.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        size = PixelSize(width: width, height: height)
        let halves = UnsafeBufferPointer(start: buffer.contents().assumingMemoryBound(to: SIMD4<Float16>.self), count: width * height)
        values = halves.map { SIMD4<Float>($0) }
    }

    /// The largest difference in any channel, alpha included.
    public func difference(from other: PixelBuffer) -> Float {
        guard size == other.size else { return .infinity }
        return zip(values, other.values).reduce(0) { max($0, abs($1.0 - $1.1).max()) }
    }

    public func cropped(x: Int, y: Int, width: Int, height: Int) -> PixelBuffer {
        PixelBuffer(size: PixelSize(width: width, height: height), values: (0..<height).flatMap { row in
            values[((y + row) * size.width + x)..<((y + row) * size.width + x + width)]
        })
    }

    public init(size: PixelSize, values: [SIMD4<Float>]) {
        self.size = size
        self.values = values
    }
}

public extension RenderedFrame {
    func read() -> PixelBuffer { PixelBuffer(texture) }
}

public extension Renderer {
    /// The whole finished picture.
    func whole(_ source: SourceImage, _ settings: EditSettings, scale: Double = 1) async throws -> PixelBuffer {
        let size = outputSize(settings, source: source)
        return try await render(RenderRequest(settings: settings, region: CGRect(origin: .zero, size: size.cgSize), scale: scale), source: source).read()
    }
}
