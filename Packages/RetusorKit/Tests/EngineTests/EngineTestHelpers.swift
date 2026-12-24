import Edits
import Metal
import TestSupport
import simd
@testable import Engine

/// One renderer for the whole test run: making the pipelines is the slow part.
enum Shared { static let renderer = try! Renderer(device: TestGPU.device) }

func settings(_ change: (inout EditSettings) -> Void) -> EditSettings {
    var settings = EditSettings()
    change(&settings)
    return settings
}

/// What a flat field of `color` becomes.
func developed(_ color: SIMD3<Float>, _ settings: EditSettings, encoding: SourceImage.Encoding = .display, headroom: Float = 1,
               asShot: WhitePoint? = nil, gain: Float? = nil) async throws -> SIMD3<Float> {
    let source = TestImages.source(PixelSize(width: 24, height: 24), encoding: encoding, headroom: headroom, asShot: asShot,
                                   gain: gain.map { value in { _, _ in value } }) { _, _ in SIMD4(color, 1) }
    let result = try await Shared.renderer.whole(source, settings)[12, 12]
    return SIMD3(result.x, result.y, result.z)
}

func developed(_ gray: Float, _ settings: EditSettings, encoding: SourceImage.Encoding = .display, headroom: Float = 1,
               gain: Float? = nil) async throws -> Float {
    try await developed(SIMD3(repeating: gray), settings, encoding: encoding, headroom: headroom, gain: gain).y
}

/// A left-to-right ramp from 0 to `top`, one value for each column.
func ramp(to top: Float = 1, width: Int = 512, encoding: SourceImage.Encoding = .display) -> SourceImage {
    TestImages.source(PixelSize(width: width, height: 32), encoding: encoding) { x, _ in TestImages.gray(top * Float(x) / Float(width - 1)) }
}

extension PixelBuffer {
    func row(_ y: Int) -> [SIMD4<Float>] { (0..<size.width).map { self[$0, y] } }
}
