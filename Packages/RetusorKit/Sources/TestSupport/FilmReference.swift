import Foundation

/// What spectral_film_lut makes of 24 patches, made by tools/film-profiles.
public struct FilmReference: Decodable, Sendable {
    public struct Result: Decodable, Sendable {
        public let film: String
        /// Nil for a slide on a light table.
        public let paper: String?
        /// How strong inhibition and masking are, 0…1.
        public let couplers: Double
        /// By exposure, then by patch. One layer for black-and-white.
        public let densities: [[Double]]
        public let xyz: [[Double]]
    }

    public let exposures: [Double]
    /// XYZ under D65.
    public let patches: [[Double]]
    public let results: [Result]

    public static let shared = try! JSONDecoder().decode(FilmReference.self, from: Data(contentsOf: Bundle.module.url(forResource: "reference", withExtension: "json")!))
}

/// CIE Lab under D65, and how far apart two colors look.
public struct Lab: Sendable {
    public let l, a, b: Double

    public init(xyz: SIMD3<Double>) {
        func f(_ t: Double) -> Double { t > 216.0 / 24389 ? cbrt(t) : (24389.0 / 27 * t + 16) / 116 }
        let x = f(max(0, xyz.x) / 0.95047), y = f(max(0, xyz.y)), z = f(max(0, xyz.z) / 1.08883)
        (l, a, b) = (116 * y - 16, 500 * (x - y), 200 * (y - z))
    }

    /// Linear Rec.2020.
    public init(rec2020 c: SIMD3<Double>) {
        self.init(xyz: SIMD3(0.6369580 * c.x + 0.1446169 * c.y + 0.1688810 * c.z, 0.2627002 * c.x + 0.6779981 * c.y + 0.0593017 * c.z, 0.0280727 * c.y + 1.0609851 * c.z))
    }

    /// CIEDE2000.
    public func difference(_ other: Lab) -> Double {
        let c1 = hypot(a, b), c2 = hypot(other.a, other.b), mean7 = pow((c1 + c2) / 2, 7), g = 0.5 * (1 - (mean7 / (mean7 + pow(25, 7))).squareRoot())
        let a1 = a * (1 + g), a2 = other.a * (1 + g), p1 = hypot(a1, b), p2 = hypot(a2, other.b)
        func hue(_ a: Double, _ b: Double) -> Double { a == 0 && b == 0 ? 0 : (atan2(b, a) + 2 * .pi).truncatingRemainder(dividingBy: 2 * .pi) }
        let h1 = hue(a1, b), h2 = hue(a2, other.b), dl = other.l - l, dc = p2 - p1
        var dh = p1 * p2 == 0 ? 0 : h2 - h1
        if dh > .pi { dh -= 2 * .pi } else if dh < -.pi { dh += 2 * .pi }
        let dH = 2 * (p1 * p2).squareRoot() * sin(dh / 2), ml = (l + other.l) / 2, mc = (p1 + p2) / 2
        var mh = h1 + h2
        if p1 * p2 != 0 { mh = abs(h1 - h2) <= .pi ? mh / 2 : (mh < 2 * .pi ? mh / 2 + .pi : mh / 2 - .pi) }
        let t = 1 - 0.17 * cos(mh - .pi / 6) + 0.24 * cos(2 * mh) + 0.32 * cos(3 * mh + .pi / 30) - 0.2 * cos(4 * mh - 63 * .pi / 180)
        let degrees = mh * 180 / .pi, turn = 30 * exp(-pow((degrees - 275) / 25, 2)) * .pi / 180, m7 = pow(mc, 7)
        let rc = 2 * (m7 / (m7 + pow(25, 7))).squareRoot(), sl = 1 + 0.015 * pow(ml - 50, 2) / (20 + pow(ml - 50, 2)).squareRoot()
        let x = dl / sl, y = dc / (1 + 0.045 * mc), z = dH / (1 + 0.015 * mc * t)
        return (x * x + y * y + z * z - sin(2 * turn) * rc * y * z).squareRoot()
    }
}
