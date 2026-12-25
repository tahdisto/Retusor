import Edits
import Film
import Foundation
import Testing

@Suite struct CrystalModelTests {
    private func model(_ film: FilmProfile?, push: Double = 0, _ change: (inout GrainSettings) -> Void = { _ in }) -> CrystalModel {
        var settings = GrainSettings()
        change(&settings)
        return CrystalModel(film, push: push, settings: settings)
    }

    /// Through the same hole the makers measured with, 48 µm wide.
    @Test func deviationMatchesTheDatasheets() throws {
        for film in FilmCatalog.shared.films {
            let model = model(film), data = try #require(film.curves[0].granularity), step = (data.density[1] - data.density[0]) / 63
            for layer in 0..<film.layers {
                for index in stride(from: 3, to: 61, by: 3) {
                    let density = data.density[0] + Double(index) * step, expected = data.sigma[layer][index]
                    #expect(abs(model.deviation(layer: layer, density: density, aperture: 48) / expected - 1) < 0.02, "\(film.id) \(layer) \(density)")
                }
            }
        }
    }

    @Test func sharesAddUpToTheDensity() throws {
        for film in FilmCatalog.shared.films {
            let model = model(film)
            for layer in 0..<film.layers {
                #expect(model.probability[layer].count == CrystalModel.points && model.probability[layer].allSatisfy { $0.min() >= 0 && $0.max() <= 0.51 }, "\(film.id)")
                for (index, chance) in model.probability[layer].enumerated() {
                    let density = Double(index) / Double(CrystalModel.points - 1) * model.densityRange, groups = model.groups[layer]
                    let sum = (0..<3).reduce(0) { $0 + Double(chance[$1]) * groups[$1].perArea * groups[$1].density }
                    #expect(abs(sum - density - CrystalModel.fog) < 1e-3, "\(film.id) \(layer) \(density): \(sum)")
                }
            }
        }
    }

    @Test func largerCrystalsAndPushesAreCoarser() throws {
        let portra = try #require(FilmCatalog.shared.film("kodak-portra-800")), gold = try #require(FilmCatalog.shared.film("kodak-gold-200"))
        func deviation(_ model: CrystalModel, _ density: Double = 0.6) -> Double { model.deviation(layer: 1, density: density, aperture: 48) }
        #expect(abs(deviation(model(gold) { $0.crystalSize = 2 }) / deviation(model(gold)) - 2) < 0.01)
        #expect(abs(deviation(model(portra, push: 2)) / deviation(model(portra)) - 7 / 4.8) < 0.1)
        #expect(abs(deviation(model(gold, push: 1)) / deviation(model(gold)) - 1.2) < 0.03)
        // The more the crystals differ, the more the shadows of a negative differ from its lights.
        func unevenness(_ variation: Double) -> Double {
            let model = model(gold) { $0.sizeVariation = variation }
            return deviation(model, 0.15) / deviation(model, 1.6)
        }
        #expect(unevenness(0) < unevenness(50) && unevenness(50) < unevenness(100))
    }

    /// The emulsion without a film grows coarser toward the shadows, as a negative does.
    @Test func theNeutralEmulsionIsLikePortra400() throws {
        let neutral = model(nil), portra = model(try #require(FilmCatalog.shared.film("kodak-portra-400")))
        let gray = CrystalModel.neutralDensity(0.18)
        #expect(abs(neutral.deviation(layer: 1, density: gray, aperture: 48) / portra.deviation(layer: 1, density: 0.61, aperture: 48) - 1) < 0.03)
        #expect(neutral.deviation(layer: 1, density: CrystalModel.neutralDensity(0.02), aperture: 48) > neutral.deviation(layer: 1, density: CrystalModel.neutralDensity(0.8), aperture: 48))
    }
}
