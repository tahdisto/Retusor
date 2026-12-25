import Edits
import Film
import Foundation
import TestSupport
import simd

/// The film on the CPU, one color at a time, as the shaders do it for every pixel.
struct PaperPicture {
    let film: FilmProfile
    let curves: FilmCurves
    let setup: PrintSetup
    let table: ExposureTable

    init(_ film: String, paper: String? = nil, couplers: Double? = nil, balancesGray: Bool = true, exposure: Double = 0, _ change: (inout FilmSettings) -> Void = { _ in }) {
        let catalog = FilmCatalog.shared, film = catalog.film(film)!
        var settings = FilmSettings()
        settings.film = film.id
        settings.exposure = exposure
        change(&settings)
        self.film = film
        curves = couplers.map { FilmCurves(film, push: settings.push, inhibition: $0, masking: $0) } ?? FilmCurves(film, settings: settings)
        setup = PrintSetup(film, paper: paper.map { catalog.paper($0)! }, curves: curves, settings: settings, balancesGray: balancesGray)
        table = ExposureTable(film, exposure: settings.exposure)
    }

    /// Log exposures of the layers.
    func exposure(xyz: SIMD3<Double>) -> SIMD3<Double> {
        let sum = xyz.sum(), x = xyz.x / sum * 32, y = xyz.y / sum * 32
        guard sum > 1e-12 else { return SIMD3(repeating: -5) }
        let i = min(31, Int(x)), j = min(31, Int(y)), fx = x - Double(i), fy = y - Double(j)
        func at(_ i: Int, _ j: Int) -> SIMD3<Double> { let v = table.values[i * 33 + j]; return SIMD3(Double(v.x), Double(v.y), Double(v.z)) }
        let value = fx + fy <= 1 ? at(i + 1, j) * fx + at(i, j + 1) * fy + at(i, j) * (1 - fx - fy)
            : at(i + 1, j) * (1 - fy) + at(i, j + 1) * (1 - fx) + at(i + 1, j + 1) * (fx + fy - 1)
        return SIMD3(log10(max(1e-5, value.x * sum)), log10(max(1e-5, value.y * sum)), log10(max(1e-5, value.z * sum)))
    }

    func density(xyz: SIMD3<Double>) -> SIMD3<Double> { curves.densities(exposure(xyz: xyz)) }

    /// Linear Rec.2020 of the finished picture.
    func color(density: SIMD3<Double>) -> SIMD3<Double> {
        func sum(_ density: SIMD3<Double>, _ dyes: [SIMD4<Float>], _ light: [SIMD4<Float>]) -> SIMD3<Double> {
            zip(dyes, light).reduce(.zero) { result, pair in
                let d = density.x * Double(pair.0.x) + density.y * Double(pair.0.y) + density.z * Double(pair.0.z)
                return result + SIMD3(Double(pair.1.x), Double(pair.1.y), Double(pair.1.z)) * pow(10, -max(0, d))
            }
        }
        guard !setup.paperCurves.isEmpty else { return sum(density, setup.negative, setup.light) }
        let light = sum(density, setup.negative, setup.light), range = setup.paperRange, last = setup.paperCurves.count - 1
        let printed = SIMD3<Double>((0..<3).map { layer in
            let place = (log10(max(1e-5, light[layer])) - Double(range.lowerBound)) / Double(range.upperBound - range.lowerBound) * Double(last)
            let clamped = min(Double(last), max(0, place)), low = min(last - 1, Int(clamped)), part = clamped - Double(low)
            return Double(setup.paperCurves[low][layer]) * (1 - part) + Double(setup.paperCurves[low + 1][layer]) * part
        })
        return sum(printed, setup.paper, setup.viewing)
    }

    func color(gray: Double) -> SIMD3<Double> { color(density: density(xyz: SIMD3(0.95047, 1, 1.08883) * gray)) }
}
