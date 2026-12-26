import CoreGraphics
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

extension PixelBuffer {
    /// Where bright spots are, in pixels, found without knowing where they should be.
    public func spots(radius: Int) -> [CGPoint] {
        let width = size.width, height = size.height
        var found: [CGPoint] = [], taken = Set<Int>()
        for y in radius..<max(radius, height - radius) {
            for x in radius..<max(radius, width - radius) where self[x, y].x > 0.2 && !taken.contains(y * width + x) {
                // Climb to the top.
                var (px, py) = (x, y)
                climb: while true {
                    for (dx, dy) in [(-1, 0), (1, 0), (0, -1), (0, 1), (1, 1), (-1, -1), (1, -1), (-1, 1)] where (0..<width).contains(px + dx) && (0..<height).contains(py + dy) && self[px + dx, py + dy].x > self[px, py].x {
                        (px, py) = (px + dx, py + dy)
                        continue climb
                    }
                    break
                }
                guard px >= radius, py >= radius, px < width - radius, py < height - radius else { continue }
                var sum = 0.0, sx = 0.0, sy = 0.0
                for v in py - radius...py + radius { for u in px - radius...px + radius {
                    let light = Double(self[u, v].x)
                    sum += light; sx += light * (Double(u) + 0.5); sy += light * (Double(v) + 0.5)
                    taken.insert(v * width + u)
                } }
                found.append(CGPoint(x: sx / sum, y: sy / sum))
            }
        }
        return found
    }
}
