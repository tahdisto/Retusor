import Edits
import Foundation
import simd

/// Everything from the film's density to the color on screen: the enlarger's light through the film, the paper's layers and
/// the light the print is looked at in. For each wavelength, the light that goes through a density is added up.
public struct PrintSetup: Sendable {
    /// By wavelength: the density of a unit of each layer of the film.
    public let negative: [SIMD4<Float>]
    /// What each layer of the paper gets from each wavelength through bare film. Linear Rec.2020 where there's no paper.
    public let light: [SIMD4<Float>]
    /// The same as `negative` and `light` for the paper and the eye, the latter in linear Rec.2020.
    public let paper: [SIMD4<Float>]
    public let viewing: [SIMD4<Float>]
    /// Density over log exposure. Empty when the film itself is looked at.
    public let paperCurves: [SIMD3<Float>]
    public let paperRange: ClosedRange<Float>
    /// The highest density the film can have.
    public let densityRange: Float

    /// Without a paper the film is on a light table. `balancesGray` is off only to compare black-and-white prints with the
    /// source of the data, which prints them darker.
    public init(_ film: FilmProfile, paper: FilmProfile?, curves: FilmCurves, settings: FilmSettings, balancesGray: Bool = true) {
        densityRange = Float(curves.mostDensity * 1.02)
        negative = curves.dyes.map { SIMD4(SIMD3<Float>($0), 0) }
        // The print makes up for the exposure, or is made as it would be for a normal one.
        let exposure = settings.compensates ? settings.exposure * log10(2) : 0
        let reference = film.curves[0].logReference
        let gray = curves.densities(SIMD3(reference[0], reference[min(1, reference.count - 1)], reference[min(2, reference.count - 1)]) + exposure)

        guard let paper else {
            light = Self.table(film: curves, brightness: pow(2, settings.printExposure))
            self.paper = []
            viewing = []
            paperCurves = []
            paperRange = 0...1
            return
        }
        let grade = paper.curves.min { abs($0.at - settings.grade) < abs($1.at - settings.grade) }!
        paperRange = Float(grade.logExposure[0])...Float(grade.logExposure[1])
        paperCurves = (0..<grade.density[0].count).map { index in
            func layer(_ layer: Int) -> Float { Float(grade.density[min(layer, grade.density.count - 1)][index]) }
            return SIMD3(layer(0), layer(1), layer(2))
        }
        // More light darkens ordinary paper and lightens reversal paper. The sliders go by the picture.
        let way = paper.group == .slide ? 1.0 : -1, colors = SIMD3(settings.cyan, settings.magenta, settings.yellow) / 100
        if paper.layers == 1 {
            let target = balancesGray ? Self.exposure(of: -log10(0.18), on: grade) : grade.logReference[0]
            let amount = Float(pow(10, target + gray.x + way * settings.printExposure * log10(2)))
            // One gray layer: a single wavelength stands for all.
            light = Self.single(SIMD3(repeating: amount))
            self.paper = Self.single(SIMD3(1, 0, 0))
            viewing = Self.single(SIMD3<Float>(rec2020FromXYZ * daylight))
            return
        }
        let spectra = Spectra.shared, waves = 0..<Spectra.count
        let sensitivity = waves.map { SIMD3(paper.sensitivity[0][$0], paper.sensitivity[1][$0], paper.sensitivity[2][$0]) }
        // The three lights are set so that gray gives every layer of the paper what it needs for gray.
        var through = simd_double3x3(0)
        for wave in waves {
            let passed = pow(10, -(simd_dot(gray, curves.dyes[wave]) + curves.base[wave]))
            for lamp in 0..<3 { through[lamp] += sensitivity[wave] * (spectra.printer[wave][lamp] * passed) }
        }
        var target = SIMD3<Double>()
        for layer in 0..<3 { target[layer] = pow(10, grade.logReference[layer] + way * settings.printExposure * log10(2) - way * colors[layer]) }
        let lamps = through.inverse * target
        light = waves.map { wave in
            SIMD4(SIMD3<Float>(sensitivity[wave] * (simd_dot(spectra.printer[wave], lamps) * pow(10, -curves.base[wave]))), 0)
        }
        self.paper = waves.map { SIMD4(Float(paper.dyes[0][$0]), Float(paper.dyes[1][$0]), Float(paper.dyes[2][$0]), 0) }
        viewing = Self.seen(waves.map { spectra.matching[$0] * (spectra.viewing[$0] * pow(10, -grade.baseDensity[$0])) })
    }

    /// What a density of the film looks like in the end, in linear Rec.2020: what the shader does for every pixel.
    public func color(density: SIMD3<Double>) -> SIMD3<Double> { seen(light: light(density: density)) }

    /// Logarithms of the light that gets through the film: to each layer of the paper, or to the eye without one.
    func light(density: SIMD3<Double>) -> SIMD3<Double> {
        let sum = Self.through(density, negative, light)
        return SIMD3(log10(max(1e-5, sum.x)), log10(max(1e-5, sum.y)), log10(max(1e-5, sum.z)))
    }

    func seen(light: SIMD3<Double>) -> SIMD3<Double> {
        guard !paperCurves.isEmpty else { return SIMD3(pow(10, light.x), pow(10, light.y), pow(10, light.z)) }
        let last = Double(paperCurves.count - 1), first = Double(paperRange.lowerBound), step = last / Double(paperRange.upperBound - paperRange.lowerBound)
        var printed = SIMD3<Double>()
        for layer in 0..<3 {
            let place = min(last, max(0, (light[layer] - first) * step)), low = min(paperCurves.count - 2, Int(place)), part = place - Double(low)
            printed[layer] = Double(paperCurves[low][layer]) * (1 - part) + Double(paperCurves[low + 1][layer]) * part
        }
        return Self.through(printed, paper, viewing)
    }

    private static func through(_ density: SIMD3<Double>, _ dyes: [SIMD4<Float>], _ light: [SIMD4<Float>]) -> SIMD3<Double> {
        var sum = SIMD3<Double>()
        for wave in dyes.indices where light[wave] != .zero {
            let dye = SIMD3<Double>(Double(dyes[wave].x), Double(dyes[wave].y), Double(dyes[wave].z)), lamp = SIMD3<Double>(Double(light[wave].x), Double(light[wave].y), Double(light[wave].z))
            sum += lamp * exp(-simd_dot(density, dye) * M_LN10)
        }
        return sum
    }

    /// The slide against a light its bare film looks white in.
    private static func table(film: FilmCurves, brightness: Double) -> [SIMD4<Float>] {
        let spectra = Spectra.shared, waves = 0..<Spectra.count
        let bare = waves.map { spectra.matching[$0] * (spectra.viewing[$0] * pow(10, -film.base[$0])) }
        let white = bare.reduce(.zero, +), spectrum = spectra.spectrum(xyz: white / white.y)
        return seen(waves.map { bare[$0] * (spectra.viewing[$0] / spectrum[$0]) }).map { $0 * Float(brightness) }
    }

    /// In linear Rec.2020, bright enough for the brightest channel of what's bare to be white on an ordinary screen.
    private static func seen(_ light: [SIMD3<Double>]) -> [SIMD4<Float>] {
        let bare = light.reduce(.zero, +)
        let sRGB = simd_double3x3(rows: [SIMD3(3.2404542, -1.5371385, -0.4985314), SIMD3(-0.9692660, 1.8760108, 0.0415560), SIMD3(0.0556434, -0.2040259, 1.0572252)])
        let most = (sRGB * bare).max()
        return light.map { SIMD4(SIMD3<Float>(rec2020FromXYZ * $0 / most), 0) }
    }

    private static func single(_ value: SIMD3<Float>) -> [SIMD4<Float>] {
        [SIMD4(value, 0)] + [SIMD4<Float>](repeating: .zero, count: Spectra.count - 1)
    }

    /// The log exposure that leaves a density. Paper gets darker with light.
    private static func exposure(of density: Double, on curve: FilmProfile.Curve) -> Double {
        let values = curve.density[0], high = values.firstIndex { $0 >= density } ?? values.count - 1, low = max(0, high - 1)
        let part = values[high] == values[low] ? 0 : (density - values[low]) / (values[high] - values[low])
        return curve.logExposure[0] + (Double(low) + part) / Double(values.count - 1) * (curve.logExposure[1] - curve.logExposure[0])
    }
}
