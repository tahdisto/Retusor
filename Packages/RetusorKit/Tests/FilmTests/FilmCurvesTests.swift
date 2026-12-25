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

    /// Whatever the layers do to each other, they do it to a gray card alike, and the gray card stays gray and as light.
    @Test(arguments: FilmCatalog.shared.films.filter { $0.group == .slide }.map(\.id)) func grayStaysWhateverIsPushedOrSeparated(id: String) {
        for separation in [0.0, 50, 100] {
            for push in [-1.0, 0, 1, 1.5, 2, 3] {
                let lab = Lab(rec2020: PaperPicture(id) { $0.separation = separation; $0.push = push }.color(gray: 0.18))
                #expect(abs(lab.l - 52) < 3, "\(separation) \(push): \(lab.l)")
            }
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

    /// No place of the slider turns a gray ramp back or takes color away again.
    @Test(arguments: FilmCatalog.shared.films.filter { $0.group != .bw }.map(\.id)) func separationNeverFolds(id: String) throws {
        let film = try #require(FilmCatalog.shared.film(id))
        let reference = FilmReference.shared.patches[..<18].map { SIMD3($0[0], $0[1], $0[2]) }
        for push in [0.0, 2] {
            var before = 0.0
            for separation in [0.0, 25, 50, 75, 100] {
                let picture = PaperPicture(film.id, paper: film.group == .slide ? nil : "kodak-endura-premier") { $0.separation = separation; $0.push = push }
                // Lightness as the eye sees it. The curves in the datasheets have small waves in the deepest shadows.
                let ramp = stride(from: -8.0, through: 4, by: 0.25).map { Lab(rec2020: picture.color(gray: 0.18 * pow(2, $0))).l }
                let fall = zip(ramp, ramp.dropFirst()).map { $0 - $1 }.max()!
                #expect(fall < 0.5, "\(film.id) \(separation) \(push): \(fall)")
                guard push == 0 else { continue }
                let chroma = reference.reduce(0) { let lab = Lab(rec2020: picture.color(density: picture.density(xyz: $1))); return $0 + hypot(lab.a, lab.b) / 18 }
                #expect(chroma > before, "\(film.id) \(separation): \(chroma) after \(before)")
                before = chroma
            }
        }
    }

    /// The mean chroma of the 18 colors of the chart, as a share of the scene's own.
    private func saturation(_ film: String) -> Double {
        let isSlide = FilmCatalog.shared.film(film)?.group == .slide
        let picture = PaperPicture(film, paper: isSlide ? nil : "kodak-endura-premier"), patches = FilmReference.shared.patches[..<18].map { SIMD3($0[0], $0[1], $0[2]) }
        func mean(_ labs: [Lab]) -> Double { labs.reduce(0) { $0 + hypot($1.a, $1.b) } }
        return mean(patches.map { Lab(rec2020: picture.color(density: picture.density(xyz: $0))) }) / mean(patches.map { Lab(xyz: $0) })
    }

    @Test func velviaIsStrongerThanLifeAndProviaIsTrue() {
        let velvia = saturation("fuji-velvia-50"), provia = saturation("fuji-provia-100f"), kodachrome = saturation("kodak-kodachrome-64")
        #expect(velvia > 1.15 && abs(provia - 1) < 0.12, "\(velvia) \(provia)")
        #expect(velvia > provia * 1.08 && provia > kodachrome * 1.05, "\(velvia) \(provia) \(kodachrome)")
    }

    /// Of the films photographed side by side under one light, UltraMax was the most saturated and Portra 400 among the least.
    @Test func negativesDifferAsRealOnesDo() {
        let ultramax = saturation("kodak-ultramax-400"), portra = saturation("kodak-portra-400")
        for film in ["kodak-gold-200", "kodak-ektar-100", "kodak-portra-800"] {
            let other = saturation(film)
            #expect(ultramax > other * 1.03 && portra < other * 0.97, "\(film): \(ultramax) \(other) \(portra)")
        }
        #expect(saturation("kodak-portra-160") < portra * 1.01)
        for film in ["fuji-pro-160c", "fuji-pro-160s", "fuji-pro-400h", "fuji-superia-reala", "fuji-superia-xtra-400"] { #expect(saturation(film) < ultramax * 0.97, "\(film)") }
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
