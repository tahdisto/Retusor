import Edits
import Engine
import Metal

/// Rendered pixels to keep. The engine draws into a frame's texture again as soon as the frame is gone.
enum FrameCopy {
    static func texture(_ device: MTLDevice, _ size: PixelSize) throws -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: size.width, height: size.height, mipmapped: false)
        descriptor.usage = [.shaderRead]
        descriptor.storageMode = .private
        guard let texture = device.makeTexture(descriptor: descriptor) else { throw EngineError.allocation }
        return texture
    }

    /// Copies the first `size` of `frame` to `x` and `y` in `texture`. Returns when the GPU is done.
    static func copy(_ frame: RenderedFrame, _ size: PixelSize, to texture: MTLTexture, x: Int = 0, y: Int = 0, on queue: MTLCommandQueue) async throws {
        guard let commands = queue.makeCommandBuffer(), let encoder = commands.makeBlitCommandEncoder() else { throw EngineError.allocation }
        encoder.copy(from: frame.texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(), sourceSize: MTLSize(width: size.width, height: size.height, depth: 1),
                     to: texture, destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin(x: x, y: y, z: 0))
        encoder.endEncoding()
        commands.commit()
        await commands.completed()
        withExtendedLifetime(frame) {}
        if let error = commands.error { throw EngineError.failed(error.localizedDescription) }
    }
}
