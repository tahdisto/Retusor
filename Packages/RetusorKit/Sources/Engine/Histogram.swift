import Metal

public struct Histogram: Equatable, Sendable {
    /// 256 bins from black to white on the scale the eye sees, the fullest one of each channel 1.
    public var red: [Float]
    public var green: [Float]
    public var blue: [Float]
    public var luminance: [Float]
    /// The share of pixels with a channel at its end, 0…1.
    public var clippedHighlights: Double
    public var clippedShadows: Double
}

extension Renderer {
    public func histogram(_ frame: RenderedFrame) async throws -> Histogram {
        let count = 4 * 256 + 3, length = count * MemoryLayout<UInt32>.stride
        guard let bins = gpu.device.makeBuffer(length: length, options: .storageModeShared),
              let commands = gpu.queue.makeCommandBuffer(), let encoder = commands.makeComputeCommandEncoder() else { throw EngineError.allocation }
        memset(bins.contents(), 0, length)
        do {
            try gpu.run("histogram", on: encoder, textures: [frame.texture], buffers: [bins], uniforms: Float(frame.peak), size: (frame.texture.width, frame.texture.height))
        } catch {
            encoder.endEncoding()
            throw error
        }
        encoder.endEncoding()
        try await submit(commands, holding: [frame.image]).value
        let counts = Array(UnsafeBufferPointer(start: bins.contents().assumingMemoryBound(to: UInt32.self), count: count))
        func channel(_ index: Int) -> [Float] {
            let part = counts[index * 256..<(index + 1) * 256], most = max(1, part.max() ?? 1)
            return part.map { Float($0) / Float(most) }
        }
        let total = Double(max(1, counts[1026]))
        return Histogram(red: channel(0), green: channel(1), blue: channel(2), luminance: channel(3),
                         clippedHighlights: Double(counts[1024]) / total, clippedShadows: Double(counts[1025]) / total)
    }
}
