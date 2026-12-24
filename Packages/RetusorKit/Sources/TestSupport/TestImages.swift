import Edits
import Engine
import Metal

/// The Mac's GPU, for tests and the benchmark.
public enum TestGPU {
    public static let device = MTLCreateSystemDefaultDevice()!
}

/// Pictures made of numbers, so a test knows exactly what should come out.
public enum TestImages {
    /// A photo whose every pixel is given by `pixel`: linear Rec.2020, alpha not multiplied in.
    public static func source(_ size: PixelSize, encoding: SourceImage.Encoding = .display, headroom: Float = 1,
                              asShot: WhitePoint? = nil, gain: ((Int, Int) -> Float)? = nil,
                              _ pixel: (Int, Int) -> SIMD4<Float>) -> SourceImage {
        var hasAlpha = false
        var pixels = [Float16](repeating: 0, count: size.width * size.height * 4)
        for y in 0..<size.height {
            for x in 0..<size.width {
                let value = pixel(x, y)
                if value.w < 1 { hasAlpha = true }
                let index = (y * size.width + x) * 4
                pixels[index] = Float16(value.x * value.w)
                pixels[index + 1] = Float16(value.y * value.w)
                pixels[index + 2] = Float16(value.z * value.w)
                pixels[index + 3] = Float16(value.w)
            }
        }
        let gains = gain.map { gain in
            (0..<size.width * size.height).map { Float16(gain($0 % size.width, $0 / size.width)) }
        }
        return try! SourceImage(device: TestGPU.device, size: size, pixels: pixels, gain: gains, gainSize: size,
                                headroom: headroom, encoding: encoding, asShot: asShot, hasAlpha: hasAlpha)
    }

    public static func gray(_ value: Float) -> SIMD4<Float> { SIMD4(value, value, value, 1) }

    /// The same noise for the same seed, 0…1.
    public static func noise(_ x: Int, _ y: Int, seed: UInt64 = 1) -> Float {
        var state = UInt64(truncatingIfNeeded: x) &* 0x9E37_79B9_7F4A_7C15 ^ UInt64(truncatingIfNeeded: y) &* 0xC2B2_AE3D_27D4_EB4F ^ seed &* 0x1656_67B1_9E37_79F9
        state ^= state >> 30; state &*= 0xBF58_476D_1CE4_E5B9
        state ^= state >> 27; state &*= 0x94D0_49BB_1331_11EB
        state ^= state >> 31
        return Float(state >> 40) / Float(1 << 24)
    }
}
