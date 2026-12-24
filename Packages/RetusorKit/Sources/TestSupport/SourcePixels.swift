import Engine
import Metal

public extension SourceImage {
    /// One pixel of the photo as it was decoded, alpha multiplied in.
    func pixel(_ x: Int, _ y: Int) -> SIMD4<Float> {
        var value = SIMD4<Float16>.zero
        color.getBytes(&value, bytesPerRow: 8, from: MTLRegionMake2D(x, y, 1, 1), mipmapLevel: 0)
        return SIMD4<Float>(value)
    }

    /// The gain map at a place in the photo, 0…1 from its top left, in stops.
    func gain(at x: Double, _ y: Double) -> Float? {
        guard let gain else { return nil }
        var value: Float16 = 0
        gain.getBytes(&value, bytesPerRow: 2, from: MTLRegionMake2D(Int(x * Double(gain.width)), Int(y * Double(gain.height)), 1, 1), mipmapLevel: 0)
        return Float(value)
    }
}
