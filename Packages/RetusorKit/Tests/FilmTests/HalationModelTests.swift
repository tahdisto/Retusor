import Edits
import Film
import Foundation
import Testing
import simd

@Suite struct HalationModelTests {
    private func model(_ change: (inout HalationSettings) -> Void = { _ in }) -> HalationModel {
        var settings = HalationSettings()
        change(&settings)
        return HalationModel(settings)
    }

    @Test(arguments: [(100.0, 183.0), (190, 348)]) func ringRadiusFollowsTheBase(thickness: Double, radius: Double) {
        let model = model { $0.baseThickness = thickness; $0.antiHalation = 0 }
        #expect(abs(model.ringRadius - radius) < 1)
        let step = 1.0, jumps = stride(from: 20.0, to: 600, by: step).map { (at: $0, by: model.irradiance(at: $0 + step) - model.irradiance(at: $0)) }
        #expect(abs((jumps.max { $0.by < $1.by }?.at ?? 0) - model.ringRadius) < 0.05 * model.ringRadius)
    }

    /// Of the light that gets into the base, more than half comes back when nothing stops it.
    @Test(arguments: [(0.0, 0.58), (50, 0.046), (100, 0.0054)]) func theLayerHoldsLightBack(amount: Double, share: Double) {
        let model = model { $0.antiHalation = amount }
        #expect(abs(model.share / share - 1) < 0.05, "\(model.share)")
        let sum = stride(from: 0.5, to: 6000, by: 1).reduce(0) { $0 + model.irradiance(at: $1) * 2 * .pi * $1 }
        #expect(abs(sum / model.share - 1) < 0.02, "\(sum)")
        #expect(abs(model.returned.x - HalationModel.passing * model.share) < 1e-9)
    }

    @Test func penetrationGoesLayerByLayer() {
        let red = model { $0.penetration = 0 }.returned, orange = model { $0.penetration = 60 }.returned
        #expect(red.x > 0 && red.y == 0 && red.z == 0)
        #expect(orange.x == red.x && orange.y == red.x * 0.6 && abs(orange.z - red.x * 0.36) < 1e-12)
    }

    @Test(arguments: [34.0, 50, 90]) func theKernelIsWholeAndCentered(micrometers: Double) {
        for scatter in [0.0, 40] {
            let model = model { $0.scatter = scatter; $0.antiHalation = 50 }, kernel = model.kernel(micrometersPerPixel: micrometers)
            let sum = kernel.reduce(SIMD3<Double>.zero) { $0 + SIMD3(Double($1.x), Double($1.y), 1) * Double($1.z) }
            #expect(abs(sum.z - 1) < 1e-4 && abs(sum.x) < 1e-3 && abs(sum.y) < 1e-3)
            #expect(kernel.allSatisfy { $0.z >= 0 } && kernel.count < 600, "\(kernel.count)")
        }
    }
}
