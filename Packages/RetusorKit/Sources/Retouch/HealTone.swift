import simd

/// What healing works on: brightness in stops, so that light copied into shade keeps its contrast. Straight near black, where
/// noise goes below zero. White is about 6, and highlights go on above it.
///
/// Written out rather than asked of the system's math library, whose last digit may differ from one version to the next.
enum HealTone {
    /// log2(1 + 64 x), and a line below zero.
    @inline(__always) static func encode(_ light: SIMD4<Float>) -> SIMD4<Float> {
        let value = simd_max(light, .zero) * 64 + 1, bits = SIMD4<Int32>(truncatingIfNeeded: unsafeBitCast(value, to: SIMD4<UInt32>.self))
        let exponent = SIMD4<Float>(bits &>> 23 &- 127), mantissa = unsafeBitCast(bits & 0x7fffff | 0x3f800000, to: SIMD4<Float>.self)
        let t = (mantissa - 1) / (mantissa + 1), s = t * t
        let e: SIMD4<Float> = s * 0.32059890 + 0.41219858, d: SIMD4<Float> = s * e + 0.57707802
        let c: SIMD4<Float> = s * d + 0.96179669, b: SIMD4<Float> = s * c + 2.88539008
        return (exponent + t * b).replacing(with: light * 92.332482, where: light .< 0)
    }

    @inline(__always) static func decode(_ tone: SIMD4<Float>) -> SIMD4<Float> {
        let value = simd_max(tone, .zero), whole = floor(value), r = (value - whole) * 0.69314718
        let g: SIMD4<Float> = r * 0.00019841270 + 0.0013888889, e: SIMD4<Float> = r * g + 0.0083333333, d: SIMD4<Float> = r * e + 0.041666667
        let c: SIMD4<Float> = r * d + 0.16666667, b: SIMD4<Float> = r * c + 0.5, a: SIMD4<Float> = r * b + 1, power: SIMD4<Float> = r * a + 1
        let two = unsafeBitCast((SIMD4<Int32>(whole) &+ 127) &<< 23, to: SIMD4<Float>.self)
        return ((power * two - 1) / 64).replacing(with: tone / 92.332482, where: tone .< 0)
    }
}
