import CoreImage
import Metal

extension CIImage {
    /// The engine's colors: linear Rec.2020, with light brighter than white.
    public static let engineSpace = CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020)!

    /// What the engine drew, as Core Image takes pictures: rows from the bottom, alpha multiplied in. It's read when Core Image
    /// likes, so the texture must stay as it is until then.
    public static func drawn(_ texture: MTLTexture) -> CIImage? {
        CIImage(mtlTexture: texture, options: [.colorSpace: engineSpace])?.oriented(.downMirrored).premultiplyingAlpha()
    }
}
