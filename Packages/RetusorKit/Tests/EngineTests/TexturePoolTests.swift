import Metal
import Testing
import TestSupport
@testable import Engine

@Suite struct TexturePoolTests {
    /// Takes `count` at once, as one frame does, and gives them all back.
    private func frame(_ pool: TexturePool, _ count: Int, _ side: Int = 16) throws -> Set<ObjectIdentifier> {
        let textures = try (0..<count).map { _ in try pool.texture(side, side) }
        return Set(textures.map { ObjectIdentifier($0.texture) })
    }

    /// A frame of a video on film, for which everything is worked out anew, takes 33.
    @Test func theNextFrameNeedsNoNewOnes() throws {
        let pool = TexturePool(device: TestGPU.device), first = try frame(pool, 33)
        #expect(try frame(pool, 33) == first)
    }

    @Test func largeOnesDoNotPileUp() throws {
        // Half a megabyte each, of which there's room for sixteen.
        let pool = TexturePool(device: TestGPU.device, plenty: 8 << 20)
        _ = try frame(pool, 33, 256)
        #expect(pool.unused == 24)
    }

    @Test func largeOnesDoNotTakeThePlaceOfSmallOnes() throws {
        let pool = TexturePool(device: TestGPU.device, plenty: 8 << 20)
        _ = try frame(pool, 40)
        #expect(pool.unused == 40)
        _ = try frame(pool, 33, 256)
        #expect(pool.unused == 24)
    }

    @Test func smallOnesDoNotEither() throws {
        let pool = TexturePool(device: TestGPU.device)
        for side in 1...60 { _ = try frame(pool, 1, side) }
        #expect(pool.unused == 40)
    }
}
