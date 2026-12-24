import Foundation
import Testing
@testable import Library

@Suite struct FolderAccessTests {
    private let root: URL
    private let storage: URL

    init() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "RetusorTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        for name in ["Photos/2026", "Photos2"] { try FileManager.default.createDirectory(at: root.appending(path: name), withIntermediateDirectories: true) }
        storage = root.appending(path: "App/folders.plist")
    }

    @Test func aRememberedFolderOpensAfterRelaunch() async throws {
        let photos = root.appending(path: "Photos", directoryHint: .isDirectory)
        #expect(await !FolderAccess(storage: storage).open(photos))
        try await FolderAccess(storage: storage).remember(photos)
        let access = FolderAccess(storage: storage)
        #expect(await access.open(photos))
        #expect(await access.open(photos.appending(path: "2026", directoryHint: .isDirectory)))
        #expect(await !access.open(root.appending(path: "Photos2", directoryHint: .isDirectory)))
        #expect(await !access.open(root))
    }

    @Test func aFolderThatIsGoneDoesNotOpen() async throws {
        let photos = root.appending(path: "Photos", directoryHint: .isDirectory)
        try await FolderAccess(storage: storage).remember(photos)
        try FileManager.default.removeItem(at: photos)
        #expect(await !FolderAccess(storage: storage).open(photos))
    }

    @Test func asksOncePerFolder() async throws {
        let photos = root.appending(path: "Photos", directoryHint: .isDirectory), other = root.appending(path: "Photos2", directoryHint: .isDirectory)
        let access = FolderAccess(storage: storage)
        #expect(await access.shouldAsk(for: photos))
        #expect(await !access.shouldAsk(for: photos))
        #expect(await !FolderAccess(storage: storage).shouldAsk(for: photos))
        #expect(await access.shouldAsk(for: other))
    }

    @Test func doesNotAskAboutAFolderItMayUse() async throws {
        let access = FolderAccess(storage: storage)
        try await access.remember(root.appending(path: "Photos", directoryHint: .isDirectory))
        #expect(await !access.shouldAsk(for: root.appending(path: "Photos/2026", directoryHint: .isDirectory)))
    }

    @Test func aDamagedListIsStartedAfresh() async throws {
        try FileManager.default.createDirectory(at: storage.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not a list".utf8).write(to: storage)
        let photos = root.appending(path: "Photos", directoryHint: .isDirectory), access = FolderAccess(storage: storage)
        #expect(await !access.open(photos))
        try await access.remember(photos)
        #expect(await FolderAccess(storage: storage).open(photos))
    }
}
