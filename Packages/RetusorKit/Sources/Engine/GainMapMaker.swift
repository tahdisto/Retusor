import Edits
import Metal
import MetalPerformanceShaders

/// How many stops an HDR version adds to an ordinary one, by its brightest channel.
public struct GainMap {
    public let gain: MTLTexture
    /// Nil when it's the same for every channel, as in photos from phones.
    public let color: MTLTexture?
}

/// Works out how many stops an HDR version adds to an ordinary one.
public final class GainMapMaker {
    private let gpu: GPU

    public init(device: MTLDevice) throws { gpu = try GPU(device: device) }

    /// Both textures are the same size; so is the result, in half floats with room for mipmaps.
    public func gain(hdr: MTLTexture, sdr: MTLTexture) throws -> GainMap {
        let size = PixelSize(width: sdr.width, height: sdr.height)
        let gain = try SourceImage.makeTexture(gpu.device, size, .r16Float), color = try SourceImage.makeTexture(gpu.device, size, .rgba16Float)
        guard let commands = gpu.queue.makeCommandBuffer(), let encoder = commands.makeComputeCommandEncoder() else { throw EngineError.allocation }
        do {
            try gpu.run("gain_from_hdr", on: encoder, textures: [hdr, sdr, gain, color], uniforms: UInt32(0), size: (sdr.width, sdr.height))
        } catch {
            encoder.endEncoding()
            throw error
        }
        encoder.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        if let error = commands.error { throw EngineError.failed(error.localizedDescription) }
        // How far the channels are apart is in alpha.
        return try GainMap(gain: gain, color: SourceImage.extremes(color).most.w > 0.15 ? color : nil)
    }
}

extension SourceImage {
    /// The most pixels a photo can have on a side.
    public static let largestSide = GPU.largestSide

    /// The least and the most of each channel anywhere in a texture of one or four.
    public static func extremes(_ texture: MTLTexture) throws -> (least: SIMD4<Float>, most: SIMD4<Float>) {
        let device = texture.device, isSingle = texture.pixelFormat == .r16Float
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: isSingle ? .r32Float : .rgba32Float, width: 2, height: 1, mipmapped: false)
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .shared
        guard let ends = device.makeTexture(descriptor: descriptor), let commands = device.makeCommandQueue()?.makeCommandBuffer() else { throw EngineError.allocation }
        MPSImageStatisticsMinAndMax(device: device).encode(commandBuffer: commands, sourceTexture: texture, destinationTexture: ends)
        commands.commit()
        commands.waitUntilCompleted()
        if let error = commands.error { throw EngineError.failed(error.localizedDescription) }
        if isSingle {
            var values = SIMD2<Float>()
            ends.getBytes(&values, bytesPerRow: 8, from: MTLRegionMake2D(0, 0, 2, 1), mipmapLevel: 0)
            return (SIMD4(values.x, 0, 0, 0), SIMD4(values.y, 0, 0, 0))
        }
        var values = [SIMD4<Float>](repeating: .zero, count: 2)
        ends.getBytes(&values, bytesPerRow: 32, from: MTLRegionMake2D(0, 0, 2, 1), mipmapLevel: 0)
        return (values[0], values[1])
    }
}
