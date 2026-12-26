// Draws the layers of the app icon, for the light and for the dark appearance:
//
//     swiftc -O -swift-version 5 tools/app-icon/draw.swift -o /tmp/draw
//     /tmp/draw Retusor/AppIcon.icon/Assets && /tmp/draw Retusor/AppIcon.icon/Assets dark
//
// Which of them belongs to which appearance is in icon.json, as Icon Composer writes it.
import AppKit
import CoreImage
import simd

typealias V2 = SIMD2<Double>
typealias V3 = SIMD3<Double>
typealias V4 = SIMD4<Double>
let out = CommandLine.arguments[1], n = 1024, samples = 4
/// The colors of one appearance. The drawing is the same in all of them.
struct Theme {
    /// Of the frame that lies flat, and of the next one, which is on the curl.
    var sky: [(Double, Int)], next: [(Double, Int)]? = nil, glow = 0xFF4A1F, halo = 0xFFB347, sun = 0xFFFBEF, hills = (0x5A1E8C, 0x2A0F5E)
    var base = (0xD9702B, 0xA9461A), rim = 0xFFE2BE, rimStrength = 0.85, sheen = 1.0, gloss = 1.0, back = 0xFFD9B8
    var ground: [(Double, Int)], corners: [(color: Int, strength: Double)], shadow = 0x120A4A, onFilm = 0x2A0A30, shadowStrength = 1.0
}
let light = Theme(sky: [(0, 0x0A1FB8), (0.22, 0x1557F2), (0.42, 0x9A62FF), (0.56, 0xFF5FB4), (0.72, 0xFF8A4C), (0.88, 0xFFC24A), (1, 0xFFE08A)],
                  ground: [(0, 0x2E8BFF), (0.35, 0x1F4DF0), (0.7, 0x3A2BD6), (1, 0x7A35E8)], corners: [(0x6FD3FF, 0.55), (0xFF5FC0, 0.45)])
/// The same evening a little later. The film is what's bright, and the ground is nearly as dark as that of the system's icons.
let dark = Theme(sky: [(0, 0x081890), (0.22, 0x1149CC), (0.42, 0x8250DC), (0.56, 0xD84C98), (0.72, 0xE8783C), (0.88, 0xE0A038), (1, 0xD6B464)],
                 next: [(0, 0x0A1DA8), (0.22, 0x1552E4), (0.42, 0x925CF2), (0.56, 0xF058AA), (0.72, 0xF58446), (0.88, 0xF2B844), (1, 0xEED080)],
                 glow: 0xF0441A, halo: 0xFFA23A, sun: 0xFFF0D2, hills: (0x431870, 0x1E0B45), base: (0xC66022, 0x923C15), rim: 0xFFC894, rimStrength: 0.9, sheen: 0.8, gloss: 0.88, back: 0xE8A87A,
                 ground: [(0, 0x13245C), (0.35, 0x0D1842), (0.7, 0x110E34), (1, 0x20113F)], corners: [(0x2660AE, 0.46), (0x8C3286, 0.46)], shadow: 0x03030F, onFilm: 0x2C0A34, shadowStrength: 1.25)
let isDark = CommandLine.arguments.last == "dark", theme = isDark ? dark : light
let space = CGColorSpace(name: CGColorSpace.displayP3)!
func hex(_ h: Int) -> V3 { V3(Double(h >> 16 & 255), Double(h >> 8 & 255), Double(h & 255)) / 255 }
func mix(_ a: V3, _ b: V3, _ t: Double) -> V3 { a + (b - a) * min(1, max(0, t)) }
func smooth(_ a: Double, _ b: Double, _ x: Double) -> Double { let t = min(1, max(0, (x - a) / (b - a))); return t * t * (3 - 2 * t) }
func ramp(_ stops: [(Double, Int)], _ t: Double) -> V3 {
    if t <= stops[0].0 { return hex(stops[0].1) }
    for (a, b) in zip(stops, stops.dropFirst()) where t <= b.0 { return mix(hex(a.1), hex(b.1), smooth(a.0, b.0, t)) }
    return hex(stops.last!.1)
}

// The strip: millimeters of 35 mm film, `s` along it and `v` across it from its middle.
let mm = 19.5, half = 17.5 * mm
let along = simd_normalize(V2(0.74, -0.673)), across = V2(-along.y, along.x)
let origin = V2(478, 545)
let bend = 150.0, radius = 118.0, lastAngle = 3.9, tail = 40.0
/// Where a point nearer to the viewer lands on the picture: the strip is seen a little from below.
let lift = V2(-0.30, -0.26)
let frameStart = -566.0, frameLength = 36 * mm, frameGap = 2 * mm

func picture(_ x: Double, _ y: Double, first: Bool) -> V3 { // 0…1 along the frame, 0 at its top and 1 at its bottom
    let wave = 0.05 * sin(x * 5 + 0.6)
    var c = ramp(first ? theme.sky : theme.next ?? theme.sky, y + wave)
    // The sun, and the light that went through the film and came back.
    let d = first ? hypot((x - 0.60) * 1.5, y - 0.54) : 9
    c = mix(c, hex(theme.glow), 0.75 * exp(-pow(max(0, d - 0.15) / 0.10, 2)))
    c = mix(c, hex(theme.halo), 0.9 * exp(-pow(max(0, d - 0.135) / 0.045, 2)))
    c = mix(c, hex(theme.sun), 1 - smooth(0.128, 0.145, d))
    // Hills.
    let hill = 0.80 + 0.045 * sin(x * 6.5 + 1) + 0.02 * sin(x * 15)
    c = mix(c, mix(hex(theme.hills.0), hex(theme.hills.1), (y - hill) / 0.2), smooth(hill - 0.006, hill + 0.006, y))
    return c
}

/// Color of the film, or nil where there's none: past its edges and in the perforations.
func film(_ s: Double, _ v: Double) -> V3? {
    guard abs(v) <= half else { return nil }
    let fromEdge = half - abs(v), pitch = 4.75 * mm
    let hole = V2(abs((s / pitch - (s / pitch).rounded()) * pitch), abs(fromEdge - 3.4 * mm)), size = V2(1.98, 2.8) * mm / 2, corner = 0.5 * mm
    let q = simd_max(hole - size + corner, V2(0, 0)), inside = simd_length(q) - corner
    if inside < 0, hole.x < size.x, hole.y < size.y { return nil }
    let base = mix(hex(theme.base.0), hex(theme.base.1), 0.5 + 0.5 * sin(s / 260))
    var c = base
    let place = (s - frameStart) / (frameLength + frameGap), index = place.rounded(.down), x = (place - index) * (frameLength + frameGap) / frameLength
    if abs(v) < 12 * mm, x < 1 { c = picture(x + (index == 0 ? 0 : 0.55), v / (24 * mm) + 0.5, first: index == 0) }
    // Light catches every cut edge.
    let rim = min(fromEdge, max(0, inside))
    return mix(c, hex(theme.rim), theme.rimStrength * (1 - smooth(1.5, 5, rim)))
}

struct Hit { var color: V3; var z: Double }
func flat(_ p: V2) -> V3? {
    let q = p - origin, s = simd_dot(q, along), v = simd_dot(q, across)
    guard s <= bend, let c = film(s, v) else { return nil }
    let sheen = exp(-pow((s + 330 + v * 0.35) / 120, 2)) * 0.16 * theme.sheen
    return mix(c * (0.94 + 0.06 * cos(v / half * 1.2)), V3(1, 1, 1), sheen)
}
let ld = simd_dot(lift, along), lw = simd_dot(lift, across)
/// The bent part, nearest first.
func curl(_ p: V2) -> V3? {
    let q = p - origin, a = simd_dot(q, along), b = simd_dot(q, across)
    var hits: [Hit] = []
    func add(_ s: Double, _ v: Double, _ angle: Double, _ z: Double) {
        guard let c = film(s, v) else { return }
        let front = cos(angle)
        // Its face towards the viewer, then its glossy back.
        var shade: V3
        if front >= 0 {
            shade = c * (0.62 + 0.38 * front)
        } else {
            shade = mix(c, hex(theme.back), 0.18) * (0.50 + 0.52 * pow(-front, 0.8))
        }
        let gloss = 0.75 * exp(-pow((angle - 2.18) / 0.17, 2)) + 0.30 * exp(-pow((angle - 0.75) / 0.2, 2)) + 0.35 * exp(-pow((angle - 3.45) / 0.22, 2))
        shade = mix(shade, V3(1, 0.98, 0.95), gloss * theme.gloss)
        hits.append(Hit(color: shade, z: z))
    }
    // bend + r sin t + r (1 - cos t) ld = a
    let length = sqrt(1 + ld * ld), phase = atan2(ld, 1), c = ((a - bend) / radius - ld) / length
    if abs(c) <= 1 {
        for t in [asin(c) + phase, .pi - asin(c) + phase, asin(c) + phase + 2 * .pi] where t > 0 && t <= lastAngle {
            let z = radius * (1 - cos(t))
            add(bend + radius * t, b - z * lw, t, z)
        }
    }
    // Straight on from where the bend ends.
    let ex = bend + radius * sin(lastAngle), ez = radius * (1 - cos(lastAngle)), dx = cos(lastAngle), dz = sin(lastAngle)
    let k = (a - ex - ez * ld) / (dx + dz * ld)
    if k > 0, k < tail { let z = ez + k * dz; add(bend + radius * lastAngle + k, b - z * lw, lastAngle, z) }
    return hits.max { $0.z < $1.z }?.color
}
func ground(_ p: V2) -> V3 {
    let t = (p.x * 0.35 + p.y) / (1024 * 1.35)
    var c = ramp(theme.ground, t)
    c = mix(c, hex(theme.corners[0].color), theme.corners[0].strength * exp(-pow(simd_distance(p, V2(930, 90)) / 330, 2)))
    c = mix(c, hex(theme.corners[1].color), theme.corners[1].strength * exp(-pow(simd_distance(p, V2(960, 990)) / 380, 2)))
    return c
}

func render(_ f: @escaping @Sendable (V2) -> V3?) -> CGImage {
    let bytes = [UInt16](unsafeUninitializedCapacity: n * n * 4) { buffer, used in
        nonisolated(unsafe) let to = buffer.baseAddress!
        DispatchQueue.concurrentPerform(iterations: n) { y in
            for x in 0..<n {
                var sum = V4()
                for i in 0..<samples { for j in 0..<samples {
                    if let c = f(V2(Double(x) + (Double(i) + 0.5) / Double(samples), Double(y) + (Double(j) + 0.5) / Double(samples))) { sum += V4(simd_clamp(c, V3(), V3(1, 1, 1)), 1) }
                } }
                sum /= Double(samples * samples)
                for k in 0..<4 { to[(y * n + x) * 4 + k] = UInt16((sum[k] * 65535).rounded()) }
            }
        }
        used = n * n * 4
    }
    return CGImage(width: n, height: n, bitsPerComponent: 16, bitsPerPixel: 64, bytesPerRow: n * 8, space: space,
                   bitmapInfo: CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder16Little.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue),
                   provider: CGDataProvider(data: bytes.withUnsafeBytes { Data($0) } as CFData)!, decode: nil, shouldInterpolate: true, intent: .defaultIntent)!
}
let context = CIContext(options: [.workingColorSpace: space, .workingFormat: CIFormat.RGBAh])
func shadow(_ i: CIImage, _ blur: Double, _ dx: Double, _ dy: Double, _ color: V3, _ strength: Double) -> CIImage {
    let v = CIVector(x: 0, y: 0, z: 0, w: 0)
    return i.applyingFilter("CIColorMatrix", parameters: ["inputRVector": v, "inputGVector": v, "inputBVector": v, "inputAVector": CIVector(x: 0, y: 0, z: 0, w: strength),
        "inputBiasVector": v]).applyingFilter("CIColorMatrix", parameters: ["inputRVector": CIVector(x: 0, y: 0, z: 0, w: color.x), "inputGVector": CIVector(x: 0, y: 0, z: 0, w: color.y), "inputBVector": CIVector(x: 0, y: 0, z: 0, w: color.z), "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1)])
        .applyingGaussianBlur(sigma: blur).transformed(by: CGAffineTransform(translationX: dx, y: -dy))
}
let all = CGRect(x: 0, y: 0, width: n, height: n)
func save(_ i: CIImage, _ name: String) { try! context.writePNGRepresentation(of: i.cropped(to: all), to: URL(filePath: "\(out)/\(name)\(isDark ? "-dark" : "").png"), format: .RGBA8, colorSpace: space) }
let g = CIImage(cgImage: render { ground($0) }), f = CIImage(cgImage: render { flat($0) }), c = CIImage(cgImage: render { curl($0) })
let shade = hex(theme.shadow), k = theme.shadowStrength
let back = shadow(f, 26, 14, 26, shade, 0.55 * k).composited(over: shadow(f, 7, 4, 7, shade, 0.35 * k).composited(over: g))
// The curl's shadow falls on the strip and past it.
let onFilm = shadow(c, 30, -34, 40, hex(theme.onFilm), 0.62 * k).composited(over: shadow(c, 9, -8, 10, hex(theme.onFilm), 0.4 * k))
let filmShaded = onFilm.applyingFilter("CISourceAtopCompositing", parameters: [kCIInputBackgroundImageKey: f])
let backShaded = shadow(c, 34, 10, 34, shade, 0.45 * k).composited(over: back)
save(backShaded, "ground"); save(filmShaded, "film"); save(c, "curl")
