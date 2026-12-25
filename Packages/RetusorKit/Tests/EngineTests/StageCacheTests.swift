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
        cache.store(try entry(first), .look, photo: photo)
        #expect(cache.entry(.look, first, photo: photo) != nil)
        #expect(cache.entry(.finish, first, photo: photo) == nil)
        cache.store(try entry(second), .look, photo: photo)
        #expect(cache.entry(.look, first, photo: photo) == nil && cache.entry(.look, second, photo: photo) != nil)
    }

    @Test func aKeyCoversEverythingBeforeIt() {
        #expect(StageKey().adding(1).adding(2) == StageKey().adding(1).adding(2))
        #expect(StageKey().adding(1).adding(2) != StageKey().adding(3).adding(2))
    }

    @Test func theLeastRecentPhotoGoes() throws {
        var cache = StageCache()
        let key = StageKey().adding(1), photos = [UUID(), UUID(), UUID()]
        cache.store(try entry(key), .look, photo: photos[0])
        cache.store(try entry(key), .look, photo: photos[1])
        cache.store(try entry(key), .geometry, photo: photos[0])
        cache.store(try entry(key), .look, photo: photos[2])
        #expect(cache.entry(.look, key, photo: photos[0]) != nil)
        #expect(cache.entry(.look, key, photo: photos[1]) == nil)
        #expect(cache.entry(.look, key, photo: photos[2]) != nil)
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
