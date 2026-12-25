import Edits
import Film
import Foundation
import TestSupport
import Testing

@Suite struct FilmCurvesTests {
    /// The gray card's density, and how fast density changes with exposure there.
    private func gray(_ picture: PaperPicture) -> (density: SIMD3<Double>, slope: SIMD3<Double>) {
        let at = picture.exposure(xyz: SIMD3(0.95047, 1, 1.08883) * 0.18), step = 0.1
        return (picture.curves.densities(at), (picture.curves.densities(at + step) - picture.curves.densities(at - step)) / (2 * step))
    }

    @Test func densitiesMatchTheReference() {
        let reference = FilmReference.shared
        for result in reference.results {
            let picture = PaperPicture(result.film, paper: result.paper, couplers: result.couplers)
            var worst = 0.0
            for (index, expected) in result.densities.enumerated() {
                let patch = reference.patches[index % 24], exposure = pow(2, reference.exposures[index / 24])
                let density = picture.density(xyz: SIMD3(patch[0], patch[1], patch[2]) * exposure)
                for layer in expected.indices { worst = max(worst, abs(density[layer] - expected[layer])) }
            }
            #expect(worst <= 0.01, "\(result.film) \(result.couplers): \(worst)")
        }
    }

    @Test(arguments: ["kodak-portra-400", "fuji-velvia-50"]) func pushKeepsGrayAndAddsContrast(film: String) {
        let normal = gray(PaperPicture(film, couplers: 0)), most = PaperPicture(film, couplers: 0).curves.mostDensity
        for (push, factor) in [(1.0, 1.2), (-1, 1 / 1.2), (3, 1.728)] {
            let pushed = PaperPicture(film, couplers: 0) { $0.push = push }, changed = gray(pushed)
            for layer in 0..<3 {
                #expect(abs(changed.density[layer] - normal.density[layer]) < 0.005, "\(push) \(layer)")
                #expect(abs(changed.slope[layer] / normal.slope[layer] - factor) < 0.03, "\(push) \(layer): \(changed.slope[layer] / normal.slope[layer])")
            }
            #expect(abs(pushed.curves.mostDensity - most) < 0.02 * most)
        }
    }

    /// Kodak's own curves, moved to the speed the film was shot at.
    @Test func portra800PushIsTheMeasuredOne() throws {
        let film = try #require(FilmCatalog.shared.film("kodak-portra-800"))
        for push in [1.0, 2] {
            let curve = try #require(film.curves.first { $0.at == push }), picture = PaperPicture(film.id, couplers: 0) { $0.push = push }
            for stops in [-3.0, -1, 0, 2, 4] {
                let at = film.curves[0].logReference[1] + stops * log10(2), density = picture.curves.densities(SIMD3(repeating: at))
                let place = (at - push * log10(2) - curve.logExposure[0]) / (curve.logExposure[1] - curve.logExposure[0]) * 255, low = Int(place)
                let expected = curve.density[1][low] + (curve.density[1][low + 1] - curve.density[1][low]) * (place - Double(low))
                #expect(abs(density.y - expected) < 0.004, "\(push) \(stops)")
            }
        }
        // Halfway is between the two.
        let steps = [0, 0.5, 1].map { push in PaperPicture(film.id, couplers: 0) { $0.push = push }.curves.densities(SIMD3(repeating: -1)).y }
        #expect(abs(steps[1] - (steps[0] + steps[2]) / 2) < 0.002)
    }

    @Test func separationKeepsColorsApart() {
        func chroma(_ separation: Double) -> Double {
            let picture = PaperPicture("kodak-portra-400", paper: "kodak-endura-premier") { $0.separation = separation }
            let lab = Lab(rec2020: picture.color(density: picture.density(xyz: SIMD3(0.12, 0.20, 0.09))))
            return hypot(lab.a, lab.b)
        }
        #expect(chroma(100) > chroma(50) + 1 && chroma(50) > chroma(0) + 1)
    }
}
