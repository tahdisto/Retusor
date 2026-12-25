import Edits
import Testing
@testable import Editor

/// The curve without a pointer, for VoiceOver.
@Suite struct CurveAccessTests {
    @Test func aPointIsAddedWhereThereIsMostRoomAndMovedUpAndDown() {
        var curve = CurveSettings()
        CurvePage.rgb.addPoint(to: &curve)
        #expect(curve.rgb.count == 3 && curve.rgb[1].x == 0.5 && abs(curve.rgb[1].y - 0.5) < 0.01)
        CurvePage.rgb.movePoint(1, by: 0.2, in: &curve)
        #expect(abs(curve.rgb[1].y - 0.7) < 0.01)
        CurvePage.rgb.movePoint(1, by: 5, in: &curve)
        #expect(curve.rgb[1].y == 1)
        CurvePage.rgb.movePoint(7, by: 0.1, in: &curve)
        #expect(curve.red == CurveSettings.linear)
        for _ in 0..<40 { CurvePage.red.addPoint(to: &curve) }
        #expect(curve.red.count == 16 && zip(curve.red, curve.red.dropFirst()).allSatisfy { $0.x < $1.x })
        let before = curve
        CurvePage.parametric.addPoint(to: &curve)
        #expect(curve == before)
    }
}
