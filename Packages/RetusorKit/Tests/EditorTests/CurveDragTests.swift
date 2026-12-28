import CoreGraphics
import Edits
import Testing
@testable import Editor

@Suite struct CurveDragTests {
    @Test func pressingAnEmptyPlaceAddsAPointAndDragsIt() throws {
        var curve = CurveSettings()
        let drag = try #require(CurveDrag(at: CGPoint(x: 0.5, y: 0.7), page: .rgb, curve: &curve))
        #expect(curve.rgb == [CurvePoint(x: 0, y: 0), CurvePoint(x: 0.5, y: 0.7), CurvePoint(x: 1, y: 1)] && drag.point == 1)
        drag.move(to: CGPoint(x: 0.4, y: 0.2), curve: &curve)
        #expect(curve.rgb[1] == CurvePoint(x: 0.4, y: 0.2) && curve.red == CurveSettings.linear)
    }

    /// ⌘Z with the button still down takes the point away. The next one isn't what's held.
    @Test func aPointThatIsGoneIsNotDragged() throws {
        var curve = CurveSettings()
        let drag = try #require(CurveDrag(at: CGPoint(x: 0.5, y: 0.7), page: .rgb, curve: &curve))
        curve = CurveSettings()
        drag.move(to: CGPoint(x: 0.4, y: 0.3), curve: &curve)
        #expect(curve == CurveSettings())
    }

    @Test func pointsKeepTheirOrderAndEndsTheirPlace() throws {
        var curve = CurveSettings()
        curve.red = [CurvePoint(x: 0, y: 0), CurvePoint(x: 0.3, y: 0.3), CurvePoint(x: 0.6, y: 0.6), CurvePoint(x: 1, y: 1)]
        let drag = try #require(CurveDrag(at: CGPoint(x: 0.31, y: 0.3), page: .red, curve: &curve))
        #expect(drag.point == 1 && curve.red.count == 4)
        drag.move(to: CGPoint(x: 2, y: 2), curve: &curve)
        #expect(curve.red[1].x < 0.6 && curve.red[1].x > 0.58 && curve.red[1].y == 1)
        let end = try #require(CurveDrag(at: CGPoint(x: 1, y: 1), page: .red, curve: &curve))
        end.move(to: CGPoint(x: 0.5, y: 0.8), curve: &curve)
        #expect(curve.red[3] == CurvePoint(x: 1, y: 0.8) && curve.red == curve.normalized().red)
    }

    @Test func aDoubleClickRemovesAPointButNotAnEnd() {
        var curve = CurveSettings()
        curve.blue = [CurvePoint(x: 0, y: 0), CurvePoint(x: 0.3, y: 0.4), CurvePoint(x: 1, y: 1)]
        CurvePage.blue.removePoint(at: CGPoint(x: 0, y: 0), from: &curve)
        #expect(curve.blue.count == 3)
        CurvePage.blue.removePoint(at: CGPoint(x: 0.31, y: 0.4), from: &curve)
        #expect(curve.blue == CurveSettings.linear)
        CurvePage.parametric.removePoint(at: CGPoint(x: 0.3, y: 0.3), from: &curve)
        #expect(curve == CurveSettings())
    }

    @Test func theParametricCurveIsLiftedByTheTonesUnderThePointer() throws {
        var curve = CurveSettings()
        let drag = try #require(CurveDrag(at: CGPoint(x: 0.6, y: 0.5), page: .parametric, curve: &curve))
        #expect(curve == CurveSettings() && drag.point == nil)
        drag.move(to: CGPoint(x: 0.6, y: 0.65), curve: &curve)
        #expect(curve.lights == 30 && curve.darks == 0 && curve.highlights == 0)
        drag.move(to: CGPoint(x: 0.1, y: -2), curve: &curve)
        #expect(curve.lights == -100 && curve.shadows == 0)
    }

    @Test func dividersMoveAlongTheBottomAndStayInOrder() throws {
        var curve = CurveSettings()
        let drag = try #require(CurveDrag(at: CGPoint(x: 0.47, y: 0.05), page: .parametric, curve: &curve))
        drag.move(to: CGPoint(x: 0.4, y: 0.05), curve: &curve)
        #expect(curve.darkSplit == 40 && curve.shadowSplit == 25)
        drag.move(to: CGPoint(x: 0.95, y: 0.5), curve: &curve)
        #expect(curve.darkSplit == 73 && curve.lightSplit == 75 && curve == curve.normalized())
    }

    @Test func pagesShowTheirOwnCurve() {
        var curve = CurveSettings()
        curve.lights = 50
        curve.red = [CurvePoint(x: 0, y: 1), CurvePoint(x: 1, y: 1)]
        #expect(CurvePage.parametric.samples(of: curve, count: 65)[48] > 0.76 && CurvePage.parametric.samples(of: curve, count: 65)[64] == 1)
        #expect(CurvePage.rgb.samples(of: curve, count: 65)[32] == 0.5 && CurvePage.red.samples(of: curve, count: 65)[0] == 1)
    }
}
