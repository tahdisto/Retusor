import Foundation
import simd

/// Light by wavelength: 41 numbers, 380 to 780 nm.
struct Spectra: Sendable {
    static let count = 41
    /// Points on each side of the table of chromaticities.
    static let side = 33
    static let shared = load()

    /// A spectrum for each chromaticity, x first, whose X, Y and Z add up to 1.
    private let byChromaticity: [Double]
    /// What the eye sees of each wavelength, as X, Y and Z.
    let matching: [SIMD3<Double>]
    /// The enlarger's red, green and blue light.
    let printer: [SIMD3<Double>]
    /// What prints are looked at in: daylight.
    let viewing: [Double]

    /// The spectrum at a point of the table.
    func spectrum(_ x: Int, _ y: Int) -> ArraySlice<Double> {
        let start = (x * Self.side + y) * Self.count
        return byChromaticity[start..<start + Self.count]
    }

    /// The spectrum of any color.
    func spectrum(xyz: SIMD3<Double>) -> [Double] {
        let corners = Self.corners(xyz)
        return (0..<Self.count).map { index in
            corners.reduce(0) { $0 + $1.weight * byChromaticity[($1.x * Self.side + $1.y) * Self.count + index] }
        }
    }

    /// The three points of the table around a color, with the share of each. The shader does the same.
    static func corners(_ xyz: SIMD3<Double>) -> [(x: Int, y: Int, weight: Double)] {
        let sum = xyz.sum(), last = Double(side - 1)
        guard sum > 1e-12 else { return [] }
        let x = xyz.x / sum * last, y = xyz.y / sum * last
        let i = min(side - 2, max(0, Int(x))), j = min(side - 2, max(0, Int(y))), right = x - Double(i), up = y - Double(j)
        return right + up <= 1 ? [(i + 1, j, right * sum), (i, j + 1, up * sum), (i, j, (1 - right - up) * sum)]
            : [(i + 1, j, (1 - up) * sum), (i, j + 1, (1 - right) * sum), (i + 1, j + 1, (right + up - 1) * sum)]
    }

    private static func load() -> Spectra {
        guard let data = try? Data(contentsOf: Bundle.module.url(forResource: "spectra", withExtension: "bin")!) else { fatalError("The spectra can't be read") }
        let values = data.withUnsafeBytes { bytes in
            (0..<bytes.count / 4).map { Double(Float(bitPattern: UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: $0 * 4, as: UInt32.self)))) }
        }
        let table = side * side * count
        precondition(values.count == table + 7 * count)
        func triples(_ start: Int) -> [SIMD3<Double>] { (0..<count).map { SIMD3(values[start + $0 * 3], values[start + $0 * 3 + 1], values[start + $0 * 3 + 2]) } }
        return Spectra(byChromaticity: Array(values[..<table]), matching: triples(table), printer: triples(table + 3 * count), viewing: Array(values[(table + 6 * count)...]))
    }
}

/// Daylight, D65, of brightness 1.
let daylight = SIMD3(0.95047, 1, 1.08883)

/// From linear Rec.2020 to XYZ and back, by columns.
let xyzFromRec2020 = simd_double3x3(SIMD3(0.6369580483, 0.2627002120, 0), SIMD3(0.1446169036, 0.6779980715, 0.0280726930), SIMD3(0.1688809752, 0.0593017165, 1.0609850577))
let rec2020FromXYZ = xyzFromRec2020.inverse

/// What each layer of a film gets from light of any color: X + Y + Z times the number at its chromaticity.
public struct ExposureTable: Sendable {
    public static let side = Spectra.side
    /// x first, y next to each other.
    public let values: [SIMD4<Float>]

    /// `exposure` is in stops.
    public init(_ film: FilmProfile, exposure: Double) {
        let spectra = Spectra.shared
        func layers(_ value: (Int) -> Double) -> SIMD3<Double> { SIMD3(value(0), value(min(1, film.layers - 1)), value(min(2, film.layers - 1))) }
        let raw = (0..<Self.side * Self.side).map { index in
            let spectrum = spectra.spectrum(index / Self.side, index % Self.side)
            return layers { layer in zip(spectrum, film.sensitivity[layer]).reduce(0) { $0 + $1.0 * $1.1 } }
        }
        // Middle gray gets what the film's speed says it should.
        let gray = Spectra.corners(daylight * 0.18).reduce(SIMD3<Double>.zero) { $0 + raw[$1.x * Self.side + $1.y] * $1.weight }
        let scale = layers { pow(10, film.curves[0].logReference[$0]) } / gray * pow(2, exposure)
        values = raw.map { SIMD4(SIMD3<Float>($0 * scale), 0) }
    }
}
