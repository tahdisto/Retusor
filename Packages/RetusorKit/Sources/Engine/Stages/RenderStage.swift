import CoreGraphics
import Edits
import Metal

/// One render, worked out before anything is drawn.
struct RenderPlan {
    let settings: EditSettings
    let source: SourceImage
    let transform: GeometryTransform
    /// Rendered pixels for each finished one.
    let scale: Double
    /// Rendered pixels for each of the photo's, where that isn't the picture.
    let detailScale: Double
    let grid: GridRect
    let showsWholeFrame: Bool
    let showsSharpenMask: Bool
    /// The brightest the picture may be, 1 unless it's in HDR.
    let peak: Double
    /// What will be kept of the picture, in the same pixels as the region at full size.
    let crop: CGRect
    /// Where the picture begins on the turned photo, in rendered pixels. Crystals are counted from the photo's corner, so a
    /// crop doesn't change them.
    let frameOrigin: SIMD2<Int32>
    /// The film, when the photo is shown on one.
    let emulsion: Emulsion?
    let seed: UInt32

    init(_ request: RenderRequest, source: SourceImage) throws {
        let region = request.region
        guard request.scale > 0, request.scale <= 1, region.width > 0, region.height > 0,
              [region.minX, region.minY, region.maxX, region.maxY].allSatisfy(\.isFinite) else { throw EngineError.emptyRegion }
        settings = request.settings.normalized()
        self.source = source
        scale = request.scale
        detailScale = request.scale * min(1, max(0.01, request.detailScale))
        showsWholeFrame = request.showsWholeFrame
        let distortion = settings.optics.distortion
        transform = showsWholeFrame ? GeometryTransform(uncropped: settings.geometry, distortion: distortion, source: source.size)
            : GeometryTransform(settings.geometry, distortion: distortion, source: source.size)
        crop = showsWholeFrame ? GeometryTransform(settings.geometry, distortion: distortion, source: source.size).crop
            : CGRect(origin: .zero, size: transform.crop.size)
        seed = request.seed
        frameOrigin = SIMD2(Int32((transform.crop.minX * scale).rounded()), Int32((transform.crop.minY * scale).rounded()))
        showsSharpenMask = request.overlay == .sharpenMask
        peak = source.isHDR(settings) && request.peak.isFinite ? min(16, max(1, request.peak)) : 1
        emulsion = showsSharpenMask ? nil : Emulsion(settings, source: source.size, scale: scale)
        // Neighboring regions share their rounded edge, so tiles meet.
        let left = Int((region.minX * scale).rounded()), top = Int((region.minY * scale).rounded())
        grid = GridRect(x: left, y: top, width: max(1, Int((region.maxX * scale).rounded()) - left),
                        height: max(1, Int((region.maxY * scale).rounded()) - top))
    }

    /// The region really rendered, in finished pixels.
    var region: CGRect {
        CGRect(x: Double(grid.x) / scale, y: Double(grid.y) / scale, width: Double(grid.width) / scale, height: Double(grid.height) / scale)
    }
}

/// A stage that draws one piece of the picture from the piece before it.
protocol RenderStage {
    var stage: Stage { get }
    /// What the result depends on, or nil when the stage would change nothing.
    func key(_ plan: RenderPlan) -> AnyHashable?
    /// How many rendered pixels around a pixel it looks at.
    func margin(_ plan: RenderPlan) -> Int
    func encode(_ input: StageImage, grid: GridRect, plan: RenderPlan, gpu: GPU, encoder: MTLComputeCommandEncoder) throws -> StageImage
}

extension RenderStage {
    func margin(_ plan: RenderPlan) -> Int { 0 }
}
