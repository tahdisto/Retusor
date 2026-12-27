import Foundation
import TestSupport
import Testing
@testable import Engine

@Suite struct StageCacheTests {
    private let gpu = try! GPU(device: TestGPU.device)

    private func entry(_ key: StageKey) throws -> StageCache.Entry {
        let image = StageImage(color: try gpu.pool.texture(4, 4), surroundings: nil, grid: GridRect(x: 0, y: 0, width: 4, height: 4))
        return StageCache.Entry(key: key, image: image, work: Task {})
    }

    @Test func aStageKeepsItsLastResultOnly() throws {
        var cache = StageCache()
        let photo = UUID(), first = StageKey().adding(1), second = StageKey().adding(2)
        cache.store(try entry(first), .look, photo: photo, version: photo)
        #expect(cache.entry(.look, first, version: photo) != nil)
        #expect(cache.entry(.finish, first, version: photo) == nil)
        cache.store(try entry(second), .look, photo: photo, version: photo)
        #expect(cache.entry(.look, first, version: photo) == nil && cache.entry(.look, second, version: photo) != nil)
    }

    @Test func aKeyCoversEverythingBeforeIt() {
        #expect(StageKey().adding(1).adding(2) == StageKey().adding(1).adding(2))
        #expect(StageKey().adding(1).adding(2) != StageKey().adding(3).adding(2))
    }

    /// The open photo as decoded and with its strokes, and nothing of one that was closed.
    @Test func theLeastRecentVersionGoesAndAClosedPhotoWhole() throws {
        var cache = StageCache()
        let key = StageKey().adding(1), photo = UUID(), versions = [UUID(), UUID(), UUID()]
        cache.store(try entry(key), .look, photo: photo, version: versions[0])
        cache.store(try entry(key), .look, photo: photo, version: versions[1])
        cache.store(try entry(key), .geometry, photo: photo, version: versions[0])
        cache.store(try entry(key), .look, photo: photo, version: versions[2])
        #expect(cache.entry(.look, key, version: versions[0]) != nil && cache.entry(.look, key, version: versions[1]) == nil && cache.entry(.look, key, version: versions[2]) != nil)
        let other = UUID()
        cache.store(try entry(key), .look, photo: other, version: other)
        #expect(versions.allSatisfy { cache.entry(.look, key, version: $0) == nil } && cache.entry(.look, key, version: other) != nil)
    }

    /// Reading what an earlier one should have drawn, a render is no better than that one.
    @Test func whatIsMadeFromAFailureFails() async throws {
        let renderer = try Renderer(device: TestGPU.device)
        await #expect(throws: EngineError.failed("Out of time.")) { try await renderer.submitNothing(after: [Task { throw EngineError.failed("Out of time.") }]) }
        try await renderer.submitNothing(after: [Task {}])
    }

    @Test func aTextureIsReusedOnlyAfterItsLastUse() throws {
        var first: PooledTexture? = try gpu.pool.texture(32, 16)
        let id = ObjectIdentifier(first!.texture as AnyObject)
        let second = try gpu.pool.texture(32, 16)
        #expect(ObjectIdentifier(second.texture as AnyObject) != id)
        first = nil
        #expect(ObjectIdentifier(try gpu.pool.texture(32, 16).texture as AnyObject) == id)
        #expect(throws: EngineError.tooLarge(width: 20000, height: 8)) { try gpu.pool.texture(20000, 8) }
    }
}

private extension Renderer {
    func submitNothing(after earlier: [Task<Void, any Error>]) async throws {
        try await submit(gpu.queue.makeCommandBuffer()!, holding: [], after: earlier).value
    }
}
