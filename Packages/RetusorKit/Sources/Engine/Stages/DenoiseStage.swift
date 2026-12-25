import CoreGraphics
import Edits
import Foundation
import Metal

/// The part of the photo a stage reads, in a texture of its own that may be smaller.
struct SourcePart {
    let texture: MTLTexture
    /// In pixels of the photo.
    let rect: CGRect
}

/// Noise reduction and defringing, on the photo's own pixels before anything resamples them.
struct DenoiseStage {
    /// The scales noise is looked for at: 1, 2, 4 and 8 pixels.
    private static let levels = 4

    private struct Uniforms {
        var origin: SIMD2<Int32>
        var level: UInt32
        var step: Int32
        var luminance: Float
        var chroma: Float
        var purple: SIMD3<Float>
        var green: SIMD3<Float>
        var fringeStep: Int32
    }

    struct Work {
        let key: AnyHashable
        /// Halvings of the photo before the work: at a small size the finest noise is gone already.
        let level: Int
        /// In pixels of that level.
        let grid: GridRect
        let rect: CGRect
    }

    private struct Key: Hashable {
        var detail: [Double]
        var optics: [Double]
        var level: Int
        var grid: GridRect
    }

    /// Nil when there's nothing to clean. `grid` is what the geometry stage will draw.
    func work(_ plan: RenderPlan, for grid: GridRect) -> Work? {
        let detail = plan.settings.detail, optics = plan.settings.optics
        guard detail.adjustsNoise || optics.defringes else { return nil }
        let source = plan.source
        let level = min(source.color.mipmapLevelCount - 1, max(0, Int(log2(1 / plan.scale))))
        let width = max(1, source.size.width >> level), height = max(1, source.size.height >> level)
        let across = Double(source.size.width) / Double(width), down = Double(source.size.height) / Double(height)

        // Straight edges can come out bent, so the points along them count too.
        var bounds = CGRect.null
        for step in 0...16 {
            let t = Double(step) / 16
            let x = Double(grid.x) + t * Double(grid.width), y = Double(grid.y) + t * Double(grid.height)
            for point in [CGPoint(x: x, y: Double(grid.y)), CGPoint(x: x, y: Double(grid.y + grid.height)),
                          CGPoint(x: Double(grid.x), y: y), CGPoint(x: Double(grid.x + grid.width), y: y)] {
                let place = plan.transform.sourcePoint(CGPoint(x: point.x / plan.scale, y: point.y / plan.scale))
                bounds = bounds.union(CGRect(x: place.x / across, y: place.y / down, width: 0, height: 0))
            }
        }
        // Everything a pixel's cleaning looks at, and the resampling after it.
        let reach = Double((0..<max(0, Self.levels - level)).reduce(0) { $0 + 2 << $1 } + 8)
        let left = Int(max(0, (bounds.minX - reach).rounded(.down))), top = Int(max(0, (bounds.minY - reach).rounded(.down)))
        let right = Int(min(Double(width), (bounds.maxX + reach).rounded(.up))), bottom = Int(min(Double(height), (bounds.maxY + reach).rounded(.up)))
        var part = GridRect(x: min(left, width - 1), y: min(top, height - 1), width: max(1, right - min(left, width - 1)), height: max(1, bottom - min(top, height - 1)))
        // Three quarters of it is nearly all of it, and all of it stays good however perspective moves the picture.
        if 4 * part.width * part.height >= 3 * width * height { part = GridRect(x: 0, y: 0, width: width, height: height) }
        let key = Key(detail: [detail.noiseLuminance, detail.noiseColor],
                      optics: optics.defringes ? [optics.purpleAmount, optics.purpleHueLow, optics.purpleHueHigh, optics.greenAmount, optics.greenHueLow, optics.greenHueHigh] : [],
                      level: level, grid: part)
        return Work(key: key, level: level, grid: part, rect: CGRect(x: Double(part.x) * across, y: Double(part.y) * down,
                                                                     width: Double(part.width) * across, height: Double(part.height) * down))
    }

    func encode(_ work: Work, plan: RenderPlan, gpu: GPU, encoder: MTLComputeCommandEncoder) throws -> StageImage {
        let detail = plan.settings.detail, optics = plan.settings.optics
        func fringe(_ amount: Double, _ low: Double, _ high: Double) -> SIMD3<Float> {
            SIMD3(Float(amount / 100), Float(ColorWheel.even(low)), Float(ColorWheel.even(high)))
        }
        var uniforms = Uniforms(origin: SIMD2(Int32(work.grid.x), Int32(work.grid.y)), level: UInt32(work.level), step: 1, luminance: 0, chroma: 0,
                                purple: fringe(optics.purpleAmount, optics.purpleHueLow, optics.purpleHueHigh),
                                green: fringe(optics.greenAmount, optics.greenHueLow, optics.greenHueHigh), fringeStep: Int32(max(1, 2 >> work.level)))
        let size = (width: work.grid.width, height: work.grid.height)
        var image = try gpu.pool.texture(size.width, size.height)
        try gpu.run("denoise_open", on: encoder, textures: [plan.source.color, image.texture], uniforms: uniforms, size: size)
        if detail.adjustsNoise {
            // White noise is this much weaker at each coarser scale.
            let share = [1, 0.55, 0.35, 0.25]
            for level in work.level..<max(work.level, Self.levels) {
                uniforms.step = Int32(1 << (level - work.level))
                uniforms.luminance = Float(0.15 * pow(detail.noiseLuminance / 100, 1.3) * share[level])
                uniforms.chroma = Float(0.3 * pow(detail.noiseColor / 100, 1.2) * share[level])
                let next = try gpu.pool.texture(size.width, size.height)
                try gpu.run("denoise_pass", on: encoder, textures: [image.texture, next.texture], uniforms: uniforms, size: size)
                image = next
            }
        }
        let result = try gpu.pool.texture(size.width, size.height)
        try gpu.run("denoise_close", on: encoder, textures: [image.texture, result.texture], uniforms: uniforms, size: size)
        return StageImage(color: result, surroundings: nil, grid: work.grid)
    }
}
