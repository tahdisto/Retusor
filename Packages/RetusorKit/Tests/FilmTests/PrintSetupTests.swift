import Edits
import Film
import Foundation
import TestSupport
import Testing

@Suite struct PrintSetupTests {
    private let color = FilmCatalog.shared.films.filter { $0.group == .negative }.map(\.id)

    @Test func printsMatchTheReference() {
        let reference = FilmReference.shared
        for result in reference.results {
            let picture = PaperPicture(result.film, paper: result.paper, couplers: result.couplers, balancesGray: false)
            let differences = result.xyz.enumerated().map { index, expected in
                let patch = reference.patches[index % 24], exposure = pow(2, reference.exposures[index / 24])
                let ours = picture.color(density: picture.density(xyz: SIMD3(patch[0], patch[1], patch[2]) * exposure))
                return Lab(rec2020: ours).difference(Lab(xyz: SIMD3(expected[0], expected[1], expected[2])))
            }
            let mean = differences.reduce(0, +) / Double(differences.count), most = differences.max() ?? 0
            #expect(mean <= 0.25 && most <= 1, "\(result.film) on \(result.paper ?? "light") \(result.couplers): \(mean), \(most)")
        }
    }

    @Test func grayPrintsNeutral() {
        for film in color {
            for exposure in [-3.0, 0, 3] {
                let picture = PaperPicture(film, paper: "kodak-endura-premier", exposure: exposure), lab = Lab(rec2020: picture.color(gray: 0.18))
                #expect(abs(lab.a) <= 1 && abs(lab.b) <= 1 && abs(lab.l - 54) < 2, "\(film) \(exposure): \(lab)")
            }
        }
        let radiance = Lab(rec2020: PaperPicture("fuji-velvia-50", paper: "kodak-ektachrome-radiance-iii").color(gray: 0.18))
        #expect(abs(radiance.a) <= 1 && abs(radiance.b) <= 1)
    }

    @Test func withoutCompensationThePrintFollowsTheExposure() {
        func lightness(_ exposure: Double) -> Double { Lab(rec2020: PaperPicture("kodak-gold-200", paper: "kodak-endura-premier", exposure: exposure) { $0.compensates = false }.color(gray: 0.18)).l }
        #expect(lightness(2) > lightness(0) + 10 && lightness(-2) < lightness(0) - 10)
    }

    @Test(arguments: [("kodak-gold-200", "kodak-endura-premier"), ("fuji-velvia-50", "kodak-ektachrome-radiance-iii")])
    func slidersGoByThePicture(film: String, paper: String) {
        func lab(_ change: (inout FilmSettings) -> Void) -> Lab { Lab(rec2020: PaperPicture(film, paper: paper, change).color(gray: 0.18)) }
        let plain = lab { _ in }
        #expect(lab { $0.printExposure = 1 }.l > plain.l + 5 && lab { $0.printExposure = -1 }.l < plain.l - 5)
        #expect(lab { $0.magenta = 20 }.a > plain.a + 3 && lab { $0.cyan = 20 }.a < plain.a - 3 && lab { $0.yellow = 20 }.b > plain.b + 3)
    }

    /// A grade is the range of light the paper goes from white to black in. Right at gray, neighbors can be alike.
    @Test func aHarderGradeHasMoreContrast() throws {
        var before = Double.infinity
        for grade in stride(from: -1.0, through: 5, by: 1) {
            let picture = PaperPicture("kodak-tri-x-400", paper: "kodak-polymax-fine-art") { $0.grade = grade }
            let gray = picture.color(gray: 0.18), curve = picture.setup.paperCurves, range = picture.setup.paperRange
            #expect(abs(gray.y - 0.18) < 0.01 && abs(gray.x - gray.z) < 0.001, "\(grade): \(gray)")
            let light = try #require(curve.firstIndex { $0.x >= 0.3 }), dark = try #require(curve.firstIndex { $0.x >= 1.6 })
            let across = Double(dark - light) / Double(curve.count - 1) * Double(range.upperBound - range.lowerBound)
            #expect(across < before - 0.05, "\(grade): \(across)")
            before = across
        }
    }

    @Test func aSlideOnALightTableHasItsOwnWhite() {
        for film in FilmCatalog.shared.films where film.group == .slide {
            let picture = PaperPicture(film.id), white = picture.color(gray: 16)
            #expect(white.max() <= 1.05 && white.min() > 0.6, "\(film.id): \(white)")
            #expect(abs(Lab(rec2020: picture.color(gray: 0.18)).l - 52) < 3)
        }
    }
}
