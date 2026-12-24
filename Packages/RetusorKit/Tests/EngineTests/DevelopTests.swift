import Edits
import TestSupport
import Testing
import simd
@testable import Engine

@Suite struct DevelopTests {
    @Test func brightWhiteRollsOff() async throws {
        let row = try await Shared.renderer.whole(ramp(), settings { $0.light.exposure = 2 }).row(16).map(\.y)
        #expect(zip(row, row.dropFirst()).allSatisfy { $1 >= $0 })
        #expect(abs(row[511] - 1) < 0.002)
        #expect(row[409] < 0.999 && row[409] > row[300])
    }

    @Test func sceneGrayStays() async throws {
        for headroom in [Float(1), 4] {
            #expect(abs(try await developed(0.18, EditSettings(), encoding: .sceneNeutral, headroom: headroom) - 0.18) < 0.005)
            let bright = try await developed(16, EditSettings(), encoding: .sceneNeutral, headroom: headroom)
            #expect(bright > 0.97 && bright <= 1)
        }
    }

    @Test func aRawIsShownWithoutEdits() async throws {
        let source = ramp(to: 4, encoding: .sceneNeutral)
        let row = try await Shared.renderer.whole(source, EditSettings()).row(16).map(\.y)
        #expect(zip(row, row.dropFirst()).allSatisfy { $1 >= $0 } && row[0] == 0 && row[511] <= 1)
    }

    @Test func brightColorsPaleTowardWhite() async throws {
        let lamp = try await developed(SIMD3(1, 0.5, 0.1), settings { $0.light.exposure = 3 })
        #expect(lamp.x > lamp.y && lamp.y > lamp.z)
        #expect(lamp.z / lamp.x > 0.15 && lamp.x <= 1)
    }
}
