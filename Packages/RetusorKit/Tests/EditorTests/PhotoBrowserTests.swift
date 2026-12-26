import CoreGraphics
import Edits
import Foundation
import ImageIO
import Library
import Testing
import TestSupport
import UniformTypeIdentifiers
@testable import Editor

@MainActor @Suite struct PhotoBrowserTests {
    private let files = FileManager.default
    private let root: URL
    private let store: EditStore
    private let browser: PhotoBrowser
    private var trip: URL { root.appending(path: "Trip", directoryHint: .isDirectory) }

    init() throws {
        root = try FixtureFiles.folder()
        store = EditStore(appData: root.appending(path: "App/Edits", directoryHint: .isDirectory))
        browser = PhotoBrowser(folders: FolderAccess(storage: root.appending(path: "App/Folders.plist")), lister: FolderLister(cache: root.appending(path: "App/Headers")), store: store, storage: root.appending(path: "App/Browser.json"))
        try files.createDirectory(at: root.appending(path: "Trip/Day 1"), withIntermediateDirectories: true)
    }

    /// Taken a day apart, so the last is the newest.
    private func photo(_ name: String, day: Int, in folder: URL? = nil) throws {
        let canvas = CGContext(data: nil, width: 8, height: 6, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        try FixtureFiles.write(canvas.makeImage()!, to: (folder ?? trip).appending(path: name), type: .jpeg,
                               properties: [kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: String(format: "2026:05:%02d 10:00:00", day)]])
    }

    private func three() throws { for (day, name) in ["c.jpg", "a.jpg", "b.jpg"].enumerated() { try photo(name, day: day + 1) } }

    private var names: [String] { (0..<browser.list.count).compactMap { browser.list[$0].name } }
    private func id(_ name: String) -> PhotoID { .file(trip.appending(path: name, directoryHint: .notDirectory)) }

    private func waits(for condition: @MainActor () -> Bool) async -> Bool {
        for _ in 0..<500 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return false
    }

    @Test func aFolderIsShown() async throws {
        await browser.start()
        #expect(browser.state == .nothingAdded)
        await browser.addFolder(trip)
        #expect(browser.state == .empty && browser.source == .folder(browser.savedFolders[0].url))
        try three()
        await browser.refresh()
        #expect(browser.state == .photos && names == ["b.jpg", "a.jpg", "c.jpg"])
        #expect(await browser.subfolders(of: trip).map(\.lastPathComponent) == ["Day 1"])
    }

    @Test func aNewPhotoAppears() async throws {
        try three()
        await browser.addFolder(trip)
        browser.select(id("c.jpg"))
        try photo("d.jpg", day: 9)
        #expect(await waits { names == ["d.jpg", "b.jpg", "a.jpg", "c.jpg"] })
        #expect(browser.current == id("c.jpg") && browser.selection == [3])
    }

    @Test func aDeletedCurrentPhotoGivesTheNext() async throws {
        try three()
        await browser.addFolder(trip)
        browser.select(id("a.jpg"))
        try files.removeItem(at: trip.appending(path: "a.jpg"))
        #expect(await waits { names == ["b.jpg", "c.jpg"] })
        #expect(browser.current == id("c.jpg") && browser.selection == [1])
        try files.removeItem(at: trip.appending(path: "c.jpg"))
        #expect(await waits { names == ["b.jpg"] })
        #expect(browser.current == id("b.jpg") && browser.selection == [0])
    }

    @Test func aVanishedFolderSaysSo() async throws {
        try three()
        await browser.addFolder(trip)
        let folder = try #require(browser.savedFolders.first)
        try files.removeItem(at: trip)
        #expect(await waits { if case .unavailable(let gone) = browser.state { gone.id == folder.id && gone.state == .missing } else { false } })
        #expect(browser.savedFolders.count == 1)
        let other = root.appending(path: "Other", directoryHint: .isDirectory)
        try files.createDirectory(at: other, withIntermediateDirectories: true)
        try photo("z.jpg", day: 1, in: other)
        await browser.locateFolder(folder.id, at: other)
        #expect(browser.state == .photos && names == ["z.jpg"] && browser.savedFolders.map(\.id) == [folder.id])
    }

    @Test func aRenamedFolderStaysOnScreen() async throws {
        try three()
        await browser.addFolder(trip)
        browser.select(id("a.jpg"))
        var moved: (URL, URL)?
        browser.photoMoved = { moved = ($0, $1) }
        let new = root.appending(path: "Holiday", directoryHint: .isDirectory)
        try files.moveItem(at: trip, to: new)
        let photo = PhotoID.file(new.appending(path: "a.jpg", directoryHint: .notDirectory))
        #expect(await waits { browser.current == photo })
        #expect(browser.savedFolders.map(\.name) == ["Holiday"] && names == ["b.jpg", "a.jpg", "c.jpg"] && browser.selection == [1])
        #expect(moved?.0.lastPathComponent == "a.jpg" && moved.map { PhotoID.file($0.1) } == photo)
        try self.photo("d.jpg", day: 9, in: new)
        #expect(await waits { names.first == "d.jpg" })
    }

    @Test func gridAndFilmstripBothHearOfChanges() async throws {
        try three()
        await browser.addFolder(trip)
        let heard = [0, 1].map { _ in
            let updates = browser.updates()
            return Task { var counts: [Int] = []; for await update in updates { counts.append(update.list.count); if counts.count == 2 { break } }; return counts }
        }
        try photo("d.jpg", day: 9)
        for task in heard { #expect(await task.value == [3, 4]) }
    }

    @Test func steppingStopsAtTheEnds() async throws {
        try three()
        await browser.addFolder(trip)
        browser.select(id("b.jpg"))
        #expect(browser.step(by: -1) == nil && browser.current == id("b.jpg"))
        #expect(browser.step(by: 1)?.name == "a.jpg" && browser.step(by: 1)?.name == "c.jpg" && browser.step(by: 1) == nil)
        #expect(browser.current == id("c.jpg") && browser.selection == [2])
    }

    @Test func sortingKeepsTheSelection() async throws {
        try three()
        await browser.addFolder(trip)
        browser.selection = [0, 2]
        browser.sort = .name
        #expect(await waits { names == ["a.jpg", "b.jpg", "c.jpg"] })
        #expect(browser.selection == [1, 2])
        // The choice is for all folders and stays.
        #expect(PhotoBrowser(folders: FolderAccess(storage: root.appending(path: "x")), lister: FolderLister(cache: root), store: store, storage: root.appending(path: "App/Browser.json")).sort == .name)
    }

    @Test func aSlowFolderDoesNotReplaceANewerOne() async throws {
        for number in 0..<300 { try photo("\(number).jpg", day: 1) }
        let other = root.appending(path: "Other", directoryHint: .isDirectory)
        try files.createDirectory(at: other, withIntermediateDirectories: true)
        try photo("z.jpg", day: 1, in: other)
        let first = Task { await browser.show(.folder(trip)) }
        while browser.source == nil { await Task.yield() }
        await browser.show(.folder(other))
        await first.value
        #expect(browser.source == .folder(other) && names == ["z.jpg"])
    }

    @Test func ourOwnWritesAreQuiet() async throws {
        try three()
        await browser.addFolder(trip)
        let updates = browser.updates()
        let heard = Task { var all: [ListUpdate] = []; for await update in updates { all.append(update); if all.count == 2 { break } }; return all }
        var document = EditDocument(seed: 1)
        document.settings.light.exposure = 1
        _ = try await store.save(document, for: id("a.jpg"))
        await browser.editsChanged(id("a.jpg"))
        let second = try #require(await heard.value.last)
        #expect(second.steps == ListUpdate.Steps(changed: [1]) && second.list[1].marks.contains(.edited))
        try await Task.sleep(for: .milliseconds(800))
        #expect(browser.list[1].marks.contains(.edited) && !browser.list[0].marks.contains(.edited))
    }

    @Test func editsInsideTheAppAreMarked() async throws {
        try three()
        try files.setAttributes([.posixPermissions: 0o555], ofItemAtPath: trip.path)
        defer { try? files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: trip.path) }
        var document = EditDocument(seed: 1)
        document.settings.light.exposure = 1
        #expect(try await store.save(document, for: id("a.jpg")) == .appData)
        await browser.addFolder(trip)
        #expect((0..<3).map { browser.list[$0].marks.contains(.edited) } == [false, true, false])
    }

    @Test func theLastFolderComesBack() async throws {
        try three()
        try photo("in.jpg", day: 1, in: trip.appending(path: "Day 1"))
        await browser.addFolder(trip)
        await browser.show(.folder(trip.appending(path: "Day 1", directoryHint: .isDirectory)))
        let again = PhotoBrowser(folders: FolderAccess(storage: root.appending(path: "App/Folders.plist")), lister: FolderLister(cache: root.appending(path: "App/Headers")), store: store, storage: root.appending(path: "App/Browser.json"))
        await again.start()
        #expect(again.state == .photos && again.list.count == 1 && again.list[0].name == "in.jpg")
        await again.removeFolder(again.savedFolders[0].id)
        #expect(again.state == .nothingAdded && again.list.count == 0 && again.source == nil)
    }
}
