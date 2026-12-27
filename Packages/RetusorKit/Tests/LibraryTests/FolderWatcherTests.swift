import Foundation
import TestSupport
import Testing
@testable import Library

@Suite struct FolderWatcherTests {
    private let root: URL

    init() throws {
        root = try FixtureFiles.folder().appending(path: "Photos", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root.appending(path: "Trip"), withIntermediateDirectories: true)
    }

    /// Whether a change like that comes within a few seconds.
    private func waits(_ watcher: FolderWatcher, for isWanted: @escaping @Sendable (FolderWatcher.Change) -> Bool) async -> Bool {
        let changes = watcher.changes
        return await withTaskGroup(of: Bool.self) { group in
            group.addTask { for await all in changes where all.contains(where: isWanted) { return true }; return false }
            group.addTask { try? await Task.sleep(for: .seconds(5)); return false }
            let result = await group.next()!
            group.cancelAll()
            return result
        }
    }

    @Test(arguments: ["a.jpg", "Trip/a.jpg"]) func aNewFileIsNoticed(name: String) async throws {
        let watcher = FolderWatcher([root]), file = root.appending(path: name)
        let folder = file.deletingLastPathComponent().lastPathComponent
        try Data("a".utf8).write(to: file)
        #expect(await waits(watcher) { if case .contents(let url) = $0 { url.lastPathComponent == folder } else { false } })
    }

    @Test func aRenamedRootIsNoticed() async throws {
        let watcher = FolderWatcher([root])
        try FileManager.default.moveItem(at: root, to: root.deletingLastPathComponent().appending(path: "Other"))
        #expect(await waits(watcher) { if case .root = $0 { true } else { false } })
    }

    @Test func nothingIsMissedBetweenTwoWatchers() async throws {
        var watcher: FolderWatcher? = FolderWatcher([root])
        try Data("a".utf8).write(to: root.appending(path: "a.jpg"))
        #expect(await waits(watcher!) { if case .contents = $0 { true } else { false } })
        let last = watcher!.lastEvent
        watcher = nil
        try Data("b".utf8).write(to: root.appending(path: "Trip/b.jpg"))
        #expect(await waits(FolderWatcher([root], since: last)) { if case .contents(let url) = $0 { url.lastPathComponent == "Trip" } else { false } })
    }

    @Test func theStreamEndsWithTheWatcher() async throws {
        var watcher: FolderWatcher? = FolderWatcher([root])
        let changes = watcher!.changes, loop = Task { for await _ in changes {} ; return true }
        try await Task.sleep(for: .milliseconds(50))
        watcher = nil
        let limit = Task { try await Task.sleep(for: .seconds(3)); loop.cancel() }
        #expect(await loop.value && !loop.isCancelled)
        limit.cancel()
    }
}
