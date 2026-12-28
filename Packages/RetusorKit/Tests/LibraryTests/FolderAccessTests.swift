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

    // MARK: The sidebar's folders

    private func folder(_ name: String) -> URL { root.appending(path: name, directoryHint: .isDirectory) }

    @Test func anOlderListStillLoads() async throws {
        struct Older: Codable { var bookmarks: [String: Data]; var asked: Set<String> }
        let photos = folder("Photos")
        try FileManager.default.createDirectory(at: storage.deletingLastPathComponent(), withIntermediateDirectories: true)
        let older = Older(bookmarks: [photos.standardizedFileURL.path: try photos.bookmarkData(options: .withSecurityScope)], asked: [folder("Photos2").standardizedFileURL.path])
        try PropertyListEncoder().encode(older).write(to: storage)
        let access = FolderAccess(storage: storage)
        #expect(await access.open(photos))
        #expect(await !access.shouldAsk(for: folder("Photos2")))
        #expect(await access.savedFolders().isEmpty)
    }

    @Test func foldersAreThereAfterARestart() async throws {
        let access = FolderAccess(storage: storage), second = try await access.add(folder("Photos2")), first = try await access.add(folder("Photos"))
        let again = FolderAccess(storage: storage), saved = await again.savedFolders()
        #expect(saved.map(\.id) == [second, first] && saved.map(\.name) == ["Photos2", "Photos"] && saved.allSatisfy { $0.state == .ready })
        // What's in them may be used, and isn't asked for.
        #expect(await again.open(folder("Photos/2026")))
        try await again.forget(second)
        #expect(await FolderAccess(storage: storage).savedFolders().map(\.id) == [first])
    }

    @Test func foldersOpenedOnlyForEditsStayOutOfTheSidebar() async throws {
        let access = FolderAccess(storage: storage)
        try await access.remember(folder("Photos"))
        #expect(await access.savedFolders().isEmpty)
    }

    @Test func aRenamedFolderIsFollowed() async throws {
        let access = FolderAccess(storage: storage), id = try await access.add(folder("Photos"))
        try FileManager.default.moveItem(at: folder("Photos"), to: folder("Trip"))
        for access in [access, FolderAccess(storage: storage)] {
            let saved = try #require(await access.savedFolders().first)
            #expect(saved.id == id && saved.name == "Trip" && saved.state == .ready)
            #expect(await access.open(folder("Trip/2026")))
        }
    }

    @Test func aDeletedFolderIsMissing() async throws {
        let access = FolderAccess(storage: storage), id = try await access.add(folder("Photos"))
        try FileManager.default.removeItem(at: folder("Photos"))
        #expect(await access.savedFolders().map(\.state) == [.missing])
        #expect(await access.savedFolders().map(\.name) == ["Photos"])
        try await access.locate(id, at: folder("Photos2"))
        let saved = await FolderAccess(storage: storage).savedFolders()
        #expect(saved.map(\.id) == [id] && saved.map(\.name) == ["Photos2"] && saved.map(\.state) == [.ready])
    }

    @Test func aBrokenBookmarkNeedsAccess() async throws {
        _ = try await FolderAccess(storage: storage).add(folder("Photos"))
        var list = try #require(try PropertyListSerialization.propertyList(from: Data(contentsOf: storage), format: nil) as? [String: Any])
        var folders = try #require(list["folders"] as? [[String: Any]])
        folders[0]["bookmark"] = Data("no bookmark".utf8)
        list["folders"] = folders
        try PropertyListSerialization.data(fromPropertyList: list, format: .binary, options: 0).write(to: storage)
        #expect(await FolderAccess(storage: storage).savedFolders().map(\.state) == [.needsAccess])
    }

    @Test func anotherFolderOfThatNameIsNotIt() async throws {
        let access = FolderAccess(storage: storage)
        _ = try await access.add(folder("Photos"))
        try FileManager.default.moveItem(at: folder("Photos"), to: folder("Trip"))
        try FileManager.default.createDirectory(at: folder("Photos"), withIntermediateDirectories: true)
        #expect(await access.savedFolders().map(\.state) == [.missing])
    }

    /// A folder that needs permission again gets it when it's added once more, and one that's located where another is becomes that.
    @Test func aFolderIsInTheSidebarOnce() async throws {
        let photos = root.appending(path: "Photos", directoryHint: .isDirectory), other = root.appending(path: "Photos2", directoryHint: .isDirectory)
        let id = try await FolderAccess(storage: storage).add(photos)
        // As when the system doesn't accept the bookmark anymore.
        var list = try #require(try PropertyListSerialization.propertyList(from: Data(contentsOf: storage), format: nil) as? [String: Any]), folders = try #require(list["folders"] as? [[String: Any]])
        folders[0]["bookmark"] = Data("broken".utf8)
        list["folders"] = folders
        try PropertyListSerialization.data(fromPropertyList: list, format: .binary, options: 0).write(to: storage)
        let access = FolderAccess(storage: storage)
        #expect(await access.savedFolders().map(\.state) == [.needsAccess])
        #expect(try await access.add(photos) == id)
        #expect(await access.savedFolders().map(\.state) == [.ready])
        let second = try await access.add(other)
        try FileManager.default.removeItem(at: other)
        #expect(try await access.locate(second, at: photos) == id)
        #expect(await access.savedFolders().map(\.id) == [id])
        // What went by the old path goes along.
        #expect(await access.takeMoves().map { [$0.from.lastPathComponent, $0.to.lastPathComponent] } == [["Photos2", "Photos"]])
    }

    @Test func addingTwiceKeepsOne() async throws {
        let access = FolderAccess(storage: storage), id = try await access.add(folder("Photos"))
        #expect(try await access.add(folder("Photos")) == id)
        #expect(await access.savedFolders().count == 1)
    }
}
