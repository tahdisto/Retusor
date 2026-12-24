import Testing
@testable import Edits

@Suite struct CurveTests {
    @Test func curveIsIdentityByDefault() {
        let tables = CurveSettings().tables(count: 256)
        for index in 0..<256 {
            #expect(abs(Double(tables.red[index]) - Double(index) / 255) < 1e-6)
        }
        #expect(!CurveSettings().adjusts)
    }

    @Test func parametricStaysMonotoneAtItsLimits() {
        for (low, high) in [(-100.0, 100.0), (100.0, -100.0)] {
            var curve = CurveSettings()
            curve.shadows = low; curve.darks = low; curve.lights = high; curve.highlights = high
            let table = curve.tables(count: 1024).green
            #expect(zip(table, table.dropFirst()).allSatisfy { $0 <= $1 })
            #expect(table.first == 0 && table.last == 1)
        }
    }

    @Test func darksDarkenOnlyBelowTheMiddle() {
        var curve = CurveSettings()
        curve.darks = -51
        let table = curve.tables(count: 257).red
        #expect(abs(table[64] - 0.15) < 0.03)
        #expect(abs(table[192] - 0.75) < 0.01)
    }

    @Test func pointsAreHitAndChannelsStaySeparate() {
        var curve = CurveSettings()
        curve.rgb = [CurvePoint(x: 0, y: 0), CurvePoint(x: 0.5, y: 0.7), CurvePoint(x: 1, y: 1)]
        curve.blue = [CurvePoint(x: 0, y: 0.1), CurvePoint(x: 1, y: 1)]
        let tables = curve.tables(count: 257)
        #expect(abs(tables.red[128] - 0.7) < 1e-4)
        #expect(tables.red[0] == 0)
        #expect(abs(tables.blue[0] - 0.1) < 1e-4)
        #expect(tables.red == tables.green)
    }

    @Test func brokenPointsAreRepaired() {
        var settings = EditSettings()
        settings.curve.rgb = [CurvePoint(x: .nan, y: 0), CurvePoint(x: 0.9, y: 7), CurvePoint(x: 0.2, y: 0.3)]
        let points = settings.normalized().curve.rgb
        #expect(points.first?.x == 0 && points.last?.x == 1)
        #expect(points.allSatisfy { (0...1).contains($0.y) })
        settings.curve.rgb = []
        #expect(settings.normalized().curve.rgb == CurveSettings.linear)
    }
}
