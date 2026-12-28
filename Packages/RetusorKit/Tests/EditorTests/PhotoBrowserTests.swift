import CoreGraphics
import Edits
import Foundation
import ImageIO
import Library
import TestSupport
import Testing
import UniformTypeIdentifiers
import os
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

    @Test func aFolderThatCannotBeAddedIsToldOf() async throws {
        await browser.start()
        try FileManager.default.createDirectory(at: root.appending(path: "App/Folders.plist/x"), withIntermediateDirectories: true)
        let words = await browser.addFolder(trip)
        #expect(words?.contains("Trip") == true && browser.savedFolders.isEmpty, "\(words ?? "nothing")")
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

    /// Until it's known what there is, it isn't said that there's nothing.
    @Test func whatIsThereIsLookedForFirst() async throws {
        #expect(browser.state == .reading)
        try three()
        await browser.addFolder(trip)
        let again = PhotoBrowser(folders: FolderAccess(storage: root.appending(path: "App/Folders.plist")), lister: FolderLister(cache: root.appending(path: "App/Headers")), store: store, storage: root.appending(path: "App/Browser.json"))
        #expect(again.state == .reading)
        await again.start()
        #expect(again.state == .photos)
    }

    /// Copy and Return go by the photo that was clicked last. Of a range that's its far end.
    @Test func theCurrentPhotoIsTheOneClickedLast() async throws {
        for day in 1...8 { try photo("p\(9 - day).jpg", day: day) }
        await browser.addFolder(trip)
        #expect(names.first == "p1.jpg" && names.count == 8)
        browser.selection = [2]
        browser.selection = IndexSet(2...6)
        #expect(browser.current == id("p7.jpg"))
        browser.selection = [6]
        browser.selection = IndexSet(1...6)
        #expect(browser.current == id("p2.jpg"))
        // All of them: nobody pointed at another one.
        for place in [0, 5, 7] {
            browser.selection = [place]
            browser.selection = IndexSet(0..<8)
            #expect(browser.current == id("p\(place + 1).jpg"))
        }
        browser.selection = [1, 4]
        browser.selection = [1, 3, 4]
        #expect(browser.current == id("p4.jpg"))
    }

    /// The open photo was deleted in Finder. From where it was, there's a way on in both directions.
    @Test(arguments: [("c.jpg", [nil, "a.jpg"]), ("a.jpg", ["c.jpg", "b.jpg"]), ("b.jpg", ["a.jpg", nil])] as [(String, [String?])]) func aDeletedPhotoStillHasNeighbors(name: String, neighbors: [String?]) async throws {
        try three()
        await browser.addFolder(trip)
        browser.select(id(name))
        try files.removeItem(at: trip.appending(path: name))
        #expect(await waits { names.count == 2 })
        #expect(browser.hasPlace(id(name)) && !browser.hasPlace(id("other.jpg")))
        for (offset, expected) in zip([1, -1], neighbors) {
            #expect(browser.neighbor(of: id(name), by: offset)?.name == expected, "\(offset)")
        }
        // Once another is chosen, it's forgotten.
        browser.select(browser.list[0].id)
        #expect(!browser.hasPlace(id(name)))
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
        browser.folderMoved = { moved = ($0, $1) }
        let new = root.appending(path: "Holiday", directoryHint: .isDirectory)
        try files.moveItem(at: trip, to: new)
        let photo = PhotoID.file(new.appending(path: "a.jpg", directoryHint: .notDirectory))
        #expect(await waits { browser.current == photo })
        #expect(browser.savedFolders.map(\.name) == ["Holiday"] && names == ["b.jpg", "a.jpg", "c.jpg"] && browser.selection == [1])
        #expect(await waits { moved != nil })
        #expect(moved?.0.lastPathComponent == "Trip" && moved?.1.lastPathComponent == "Holiday")
        try self.photo("d.jpg", day: 9, in: new)
        #expect(await waits { names.first == "d.jpg" })
    }

    @Test func aRenamedSubfolderStaysOnScreen() async throws {
        let day = trip.appending(path: "Day 1", directoryHint: .isDirectory), new = trip.appending(path: "Day one", directoryHint: .isDirectory)
        try photo("a.jpg", day: 1, in: day)
        try photo("b.jpg", day: 2, in: day)
        await browser.addFolder(trip)
        await browser.show(.folder(day))
        browser.select(.file(day.appending(path: "a.jpg", directoryHint: .notDirectory)))
        var moved: (URL, URL)?
        browser.folderMoved = { moved = ($0, $1) }
        try files.moveItem(at: day, to: new)
        #expect(await waits { browser.source == .folder(new) })
        #expect(names == ["b.jpg", "a.jpg"] && browser.current == .file(new.appending(path: "a.jpg", directoryHint: .notDirectory)) && browser.selection == [1])
        #expect(await waits { moved != nil })
        #expect(browser.savedFolders.map(\.name) == ["Trip"] && moved?.0.lastPathComponent == "Day 1" && moved?.1.lastPathComponent == "Day one")
    }

    /// Or its buttons would act on the folder in the sidebar.
    @Test func aVanishedSubfolderIsNotTheSidebarsFolder() async throws {
        let day = trip.appending(path: "Day 1", directoryHint: .isDirectory)
        try photo("a.jpg", day: 1, in: day)
        await browser.addFolder(trip)
        await browser.show(.folder(day))
        try files.removeItem(at: day)
        #expect(await waits { if case .unavailable = browser.state { true } else { false } })
        guard case .unavailable(let gone) = browser.state else { return }
        #expect(gone.name == "Day 1" && gone.state == .missing && gone.id != browser.savedFolders[0].id)
        #expect(browser.sidebarFolder(of: gone)?.name == "Trip")
    }

    /// As that of a locked card: edits of its photos are kept in the app, by their paths.
    private func editedInAReadOnlyFolder() async throws {
        try three()
        try files.setAttributes([.posixPermissions: 0o555], ofItemAtPath: trip.path)
        await browser.addFolder(trip)
        var document = EditDocument(seed: 1)
        document.settings.light.exposure = 1
        #expect(try await store.save(document, for: id("a.jpg")) == .appData)
    }

    @Test func editsInTheAppFollowAFolderThatIsNotOnScreen() async throws {
        try await editedInAReadOnlyFolder()
        let other = root.appending(path: "Other", directoryHint: .isDirectory), new = root.appending(path: "Holiday", directoryHint: .isDirectory)
        defer { try? files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: new.path) }
        try files.createDirectory(at: other, withIntermediateDirectories: true)
        await browser.addFolder(other)
        try files.moveItem(at: trip, to: new)
        #expect(await waits { browser.savedFolders.first?.name == "Holiday" })
        await browser.show(.folder(new))
        #expect((0..<3).map { browser.list[$0].marks.contains(.edited) } == [false, true, false])
        #expect(await store.peek(.file(new.appending(path: "a.jpg", directoryHint: .notDirectory)))?.settings.light.exposure == 1)
    }

    @Test func editsInTheAppFollowAFolderRenamedWhileTheAppWasClosed() async throws {
        try await editedInAReadOnlyFolder()
        let new = root.appending(path: "Holiday", directoryHint: .isDirectory)
        defer { try? files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: new.path) }
        try files.moveItem(at: trip, to: new)
        let again = PhotoBrowser(folders: FolderAccess(storage: root.appending(path: "App/Folders.plist")), lister: FolderLister(cache: root.appending(path: "App/Headers")), store: store, storage: root.appending(path: "App/Browser.json"))
        await again.start()
        #expect(again.source == .folder(new) && again.list.count == 3 && again.list[1].marks.contains(.edited))
        #expect(await store.peek(.file(new.appending(path: "a.jpg", directoryHint: .notDirectory)))?.settings.light.exposure == 1)
    }

    /// A disk that's connected again, or a folder that may be read again.
    @Test func theSelectionComesBackWithItsFolder() async throws {
        try three()
        await browser.addFolder(trip)
        browser.select(id("a.jpg"))
        try files.setAttributes([.posixPermissions: 0o000], ofItemAtPath: trip.path)
        await browser.refresh()
        #expect(browser.list.count == 0 && browser.current == nil)
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: trip.path)
        await browser.refresh()
        #expect(browser.current == id("a.jpg") && browser.selection == [1] && browser.step(by: 1)?.name == "c.jpg")
    }

    /// Reading a tree again takes a while in a large folder, and an autosave changes nothing in it.
    @Test func ourOwnWritesLeaveTheTreeAlone() async throws {
        try three()
        await browser.addFolder(trip)
        try await Task.sleep(for: .milliseconds(700))
        let before = browser.treeVersion
        var document = EditDocument(seed: 1)
        document.settings.light.exposure = 1
        _ = try await store.save(document, for: id("a.jpg"))
        #expect(await waits { browser.list[1].marks.contains(.edited) })
        #expect(browser.treeVersion == before)
        try files.createDirectory(at: trip.appending(path: "Day 2"), withIntermediateDirectories: true)
        #expect(await waits { browser.treeVersion > before })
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
        try #require(await waits { browser.source != nil })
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

    /// After a paste: one change of the list for all of them.
    @Test func manyAreMarkedAtOnce() async throws {
        try three()
        await browser.addFolder(trip)
        let ids = (0..<3).map { browser.list[$0].id }
        var document = EditDocument(seed: 1)
        document.settings.light.exposure = 1
        for id in ids[0...1] { _ = try await store.save(document, for: id) }
        let updates = browser.updates(), heard = Task { var all: [ListUpdate] = []; for await update in updates { all.append(update); if all.count == 2 { break } }; return all }
        await Task.yield()
        await browser.editsChanged(ids)
        #expect(await heard.value.last?.steps == ListUpdate.Steps(changed: [0, 1]))
        #expect((0..<3).map { browser.list[$0].marks.contains(.edited) } == [true, true, false])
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

    // MARK: Apple Photos

    private func makeLibrary(_ count: Int = 3, access: LibraryAccess = .allowed) throws -> (StubLibrary, PhotoBrowser) {
        let library = try StubLibrary(folder: root.appending(path: "Library"), access: access), file = root.appending(path: "any.png")
        try FixtureFiles.flat(at: file, type: .png, size: PixelSize(width: 30, height: 20), color: CGColor(gray: 0.5, alpha: 1), space: CGColorSpace.sRGB)
        for number in 0..<count { library.put("\(number)", file) }
        return (library, PhotoBrowser(folders: FolderAccess(storage: root.appending(path: "App/Folders.plist")), lister: FolderLister(cache: root.appending(path: "App/Headers")), store: store,
                                      storage: root.appending(path: "App/Browser.json"), library: library))
    }

    @Test func theLibraryIsNotTouchedBeforeAccess() async throws {
        let (library, browser) = try makeLibrary(access: .notAsked)
        await browser.start()
        await browser.show(.recents)
        #expect(browser.state == .askAccess && library.calls.isEmpty)
        await browser.allowAccess()
        #expect(browser.state == .photos && browser.list.count == 3 && browser.list[0].id == .photos("2") && library.calls.first == "requestAccess")
    }

    @Test func denyingLeavesFoldersWorking() async throws {
        let (library, browser) = try makeLibrary(access: .denied)
        await browser.start()
        await browser.show(.favorites)
        #expect(browser.state == .noAccess(canChange: true) && library.calls.isEmpty)
        try three()
        await browser.addFolder(trip)
        #expect(browser.state == .photos && browser.list.count == 3)
        // Allowed in System Settings meanwhile.
        await browser.show(.recents)
        library.setAccess(.allowed)
        await browser.refresh()
        #expect(browser.state == .photos && browser.list.count == 3 && browser.list[0].id == .photos("2"))
    }

    @Test func anAlbumIsShownAndFollowed() async throws {
        let (library, browser) = try makeLibrary()
        library.setAlbums([LibraryAlbum(id: "summer", title: "Summer")], members: ["summer": ["1", "0", "2"]])
        await browser.start()
        #expect(await waits { browser.albums.map(\.title) == ["Summer"] })
        await browser.show(.album("summer"))
        #expect((0..<browser.list.count).map { browser.list[$0].id } == [.photos("1"), .photos("0"), .photos("2")])
        browser.select(.photos("0"))
        library.delete("1")
        #expect(await waits { browser.list.count == 2 })
        #expect(browser.current == .photos("0") && browser.selection == [0])
        library.delete("0")
        #expect(await waits { browser.list.count == 1 })
        #expect(browser.current == .photos("2"))
        // Back to a folder, and to the album after a restart.
        try three()
        await browser.addFolder(trip)
        #expect(browser.list.count == 3)
        await browser.show(.album("summer"))
        let again = PhotoBrowser(folders: FolderAccess(storage: root.appending(path: "App/Folders.plist")), lister: FolderLister(cache: root), store: store, storage: root.appending(path: "App/Browser.json"), library: library)
        await again.start()
        #expect(again.source == .album("summer") && again.list.count == 1)
    }

    @Test func editsOfLibraryPhotosAreMarked() async throws {
        let (_, browser) = try makeLibrary()
        await browser.show(.recents)
        #expect(!browser.list[1].marks.contains(.edited))
        var document = EditDocument(seed: 1)
        document.settings.light.exposure = 1
        _ = try await store.save(document, for: .photos("1"))
        await browser.editsChanged(.photos("1"))
        #expect((0..<3).map { browser.list[$0].marks.contains(.edited) } == [false, true, false])
    }

    @Test func fiftyThousandPhotosAreNotRead() async throws {
        let library = FedLibrary(), browser = browser(library)
        library.reader.yield(ListUpdate(list: library.photos(50_000)))
        await browser.show(.recents)
        browser.select(.photos("1000"))
        _ = browser.step(by: 1)
        #expect(browser.list.count == 50_000 && browser.current == .photos("1001") && library.reads.withLock { $0 } < 50 && library.searches.withLock { $0 } < 50)
    }

    /// After ⌘A. In the real library each search is a fetch.
    @Test func aLongSelectionIsNotSearchedFor() async throws {
        let library = FedLibrary(), browser = browser(library)
        library.reader.yield(ListUpdate(list: library.photos(50_000)))
        await browser.show(.recents)
        browser.selection = IndexSet(0..<50_000)
        for counter in [library.reads, library.searches] { counter.withLock { $0 = 0 } }
        library.reader.yield(ListUpdate(list: library.photos(50_001, without: [3, 10]), steps: .init(removed: [3, 10], inserted: [49_998])))
        #expect(await waits { browser.list.count == 49_999 })
        // All but the new one.
        #expect(browser.selection == IndexSet(0..<49_998) && browser.current == .photos("0"))
        #expect(library.searches.withLock { $0 } < 10 && library.reads.withLock { $0 } < 10)
        library.reader.yield(ListUpdate(list: library.photos(50_001)))
        #expect(await waits { browser.list.count == 50_001 })
        #expect(browser.selection == [0] && library.searches.withLock { $0 } < 10)
    }

    /// The library changes while the mark of a photo that was just edited is looked up.
    @Test func anOlderListNeverComesBack() async throws {
        let library = FedLibrary(), browser = browser(library)
        library.reader.yield(ListUpdate(list: library.photos(10)))
        await browser.show(.album("x"))
        var older = 0
        for round in 0..<200 {
            library.reader.yield(ListUpdate(list: library.photos(11 + round), steps: .init(inserted: [10 + round])))
            for _ in 0..<(round % 6) { await Task.yield() }
            await browser.editsChanged(.photos("0"))
            for _ in 0..<100 where browser.list.count != 11 + round { await Task.yield() }
            if browser.list.count != 11 + round { older += 1 }
        }
        #expect(older == 0)
    }

    private func browser(_ library: FedLibrary) -> PhotoBrowser {
        PhotoBrowser(folders: FolderAccess(storage: root.appending(path: "App/Folders.plist")), lister: FolderLister(cache: root.appending(path: "App/Headers")), store: store, storage: root.appending(path: "App/Browser.json"), library: library)
    }

    @Test func thumbnailsOfTheLibraryComeFromIt() async throws {
        let (library, browser) = try makeLibrary()
        await browser.show(.recents)
        let cache = ThumbnailCache(folder: root.appending(path: "Thumbnails")), loader = ThumbnailLoader(cache: cache, store: store, library: library)
        let picture = await withCheckedContinuation { done in loader.load(browser.list[0]) { if !$0.isDraft { done.resume(returning: $0) } } }
        #expect(picture.size == PixelSize(width: 30, height: 20) && library.calls.contains("thumbnail"))
        // With edits here, the one that was made while it was open.
        var document = EditDocument(seed: 1)
        document.settings.light.exposure = 1
        _ = try await store.save(document, for: .photos("2"))
        await browser.editsChanged(.photos("2"))
        let edited = try #require(ThumbnailReader.decoded({ let url = root.appending(path: "e.png"); try FixtureFiles.flat(at: url, type: .png, size: PixelSize(width: 50, height: 20), color: CGColor(gray: 1, alpha: 1), space: CGColorSpace.sRGB); return url }()))
        await loader.replace(browser.list[0]) { edited }
        try await Task.sleep(for: .milliseconds(200))
        let again = ThumbnailLoader(cache: cache, store: store, library: library)
        let kept = await withCheckedContinuation { done in again.load(browser.list[0]) { if !$0.isDraft { done.resume(returning: $0) } } }
        #expect(kept.size.width == 50)
    }
}

/// Any number of photos, which come when the test says so. Counts what's read and what's searched for.
private final class FedLibrary: PhotoLibrary {
    private struct Photos: PhotoList {
        let count: Int, gone: [Int], reads: OSAllocatedUnfairLock<Int>, searches: OSAllocatedUnfairLock<Int>
        private func name(_ index: Int) -> Int { gone.reduce(index) { $1 <= $0 ? $0 + 1 : $0 } }
        subscript(index: Int) -> PhotoItem { reads.withLock { $0 += 1 }; return PhotoItem(id: .photos("\(name(index))"), version: "1") }
        func index(of id: PhotoID) -> Int? {
            searches.withLock { $0 += 1 }
            guard case .photos(let name) = id, let number = Int(name), !gone.contains(number) else { return nil }
            let index = number - gone.count { $0 < number }
            return index < count ? index : nil
        }
    }

    let reads = OSAllocatedUnfairLock(initialState: 0), searches = OSAllocatedUnfairLock(initialState: 0)
    let stream: AsyncStream<ListUpdate>, reader: AsyncStream<ListUpdate>.Continuation
    init() { (stream, reader) = AsyncStream.makeStream(of: ListUpdate.self) }

    /// Named by their numbers.
    func photos(_ count: Int, without gone: [Int] = []) -> any PhotoList { Photos(count: count - gone.count, gone: gone, reads: reads, searches: searches) }

    var access: LibraryAccess { .allowed }
    func requestAccess() async -> LibraryAccess { .allowed }
    func albums() -> AsyncStream<[LibraryAlbum]> { AsyncStream { $0.finish() } }
    func photos(in source: LibrarySource) -> AsyncStream<ListUpdate> { stream }
    func changes(of id: String) -> AsyncStream<LibraryPhoto?> { AsyncStream { $0.finish() } }
    func thumbnail(of id: String, side: Int) -> AsyncStream<ThumbnailPicture> { AsyncStream { $0.finish() } }
    func photo(_ id: String) async -> LibraryPhoto? { nil }
    func name(of id: String) async -> String? { nil }
    func edits(of id: String) async throws -> (photo: LibraryPhoto, edits: OpenedPhoto.Edits) { throw PhotoLibraryError.gone }
    func open(_ id: String, base: EditBase, into folder: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> OpenedPhoto { throw PhotoLibraryError.gone }
    func save(_ save: PhotoSave, to id: String, progress: @escaping @Sendable (Double) -> Void) async throws -> LibraryPhoto { throw PhotoLibraryError.gone }
    func video(of id: String, base: EditBase, into folder: URL) async throws -> URL { throw PhotoLibraryError.gone }
    func add(photo: URL, video: URL?, like id: String?) async throws -> String { throw PhotoLibraryError.gone }
}
