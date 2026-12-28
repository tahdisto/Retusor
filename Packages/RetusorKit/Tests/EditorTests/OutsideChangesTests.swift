import CoreGraphics
import Decode
import Edits
import Engine
import Export
import Foundation
import ImageIO
import Library
import Retouch
import TestSupport
import Testing
import UniformTypeIdentifiers
@testable import Editor

/// What happens to a photo and its edits while the app isn't looking: other Macs, other apps, disks that go away or are full.
@MainActor @Suite(.serialized) struct OutsideChangesTests {
    private static let renderer = try! Renderer(device: TestGPU.device)
    private let files = FileManager.default
    private let folder: URL, app: URL
    private let library: StubLibrary
    private let store: EditStore
    private let model: EditorModel
    private var trip: URL { folder.appending(path: "Trip", directoryHint: .isDirectory) }

    init() throws {
        folder = try FixtureFiles.folder()
        app = folder.appending(path: "App", directoryHint: .isDirectory)
        library = try StubLibrary(folder: folder.appending(path: "Library"))
        store = EditStore(appData: app)
        try files.createDirectory(at: folder.appending(path: "Trip", directoryHint: .isDirectory), withIntermediateDirectories: true)
        try files.createDirectory(at: app, withIntermediateDirectories: true)
        model = Self.make(folder, library)
    }
    private static func make(_ folder: URL, _ library: StubLibrary) -> EditorModel {
        let model = EditorModel(renderer: renderer, decoder: PhotoDecoder(device: TestGPU.device), store: EditStore(appData: folder.appending(path: "App", directoryHint: .isDirectory)),
                                exporter: PhotoExporter(renderer: renderer, device: TestGPU.device, retoucher: try! Retoucher(device: TestGPU.device)), folders: FolderAccess(storage: folder.appending(path: "folders.plist")), library: library,
                                copies: folder.appending(path: "Copies"))
        model.canvasSize = PixelSize(width: 320, height: 200)
        return model
    }
    private func photo(_ name: String, gray: CGFloat = 0.5, type: UTType = .png, size: PixelSize = PixelSize(width: 300, height: 200)) throws -> URL {
        let url = trip.appending(path: name, directoryHint: .notDirectory)
        try FixtureFiles.flat(at: url, type: type, size: size, color: CGColor(colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!, components: [gray, gray, gray, 1])!, space: CGColorSpace.sRGB)
        return url
    }
    private func sidecar(_ url: URL) -> URL { url.appendingPathExtension("retusor") }
    private func exists(_ url: URL) -> Bool { files.fileExists(atPath: url.path(percentEncoded: false)) }
    private func gray(_ model: EditorModel) -> Double {
        guard let color = model.photo?.source.average(around: CGPoint(x: 100, y: 100), radius: 2) else { return -1 }
        let light = Double(color.x)
        return light <= 0.0031308 ? light * 12.92 : 1.055 * pow(light, 1 / 2.4) - 0.055
    }
    private func allow(_ url: URL, _ mode: Int) throws { try files.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path(percentEncoded: false)) }
    private func makeBrowser() -> PhotoBrowser {
        PhotoBrowser(folders: FolderAccess(storage: app.appending(path: "Folders2.plist")), lister: FolderLister(cache: folder.appending(path: "Headers")), store: store, storage: app.appending(path: "Browser.json"), library: library)
    }

    /// The JPEG of a RAW pair is a photo of its own. What's done to it says nothing of the RAW that stands for both in the grid.
    @Test func thePairsJPEGDoesNotMarkItsRaw() async throws {
        try FixtureFiles.bayerDNG(at: trip.appending(path: "IMG_1.DNG"), steps: 8)
        let jpeg = try photo("IMG_1.JPG", gray: 0.9, type: .jpeg), browser = makeBrowser()
        await browser.addFolder(trip)
        await model.open(jpeg, as: .file(jpeg))
        model.change { $0.light.exposure = 1 }
        await model.flush()
        await browser.editsChanged(.file(jpeg))
        let item = try #require(browser.list.index(of: .file(jpeg)).map { browser.list[$0] })
        #expect(item.id != .file(jpeg) && !item.marks.contains(.edited))
    }

    /// Reset while the disk is away.
    @Test func aResetWhileTheDiskIsAwaySticks() async throws {
        let url = try photo("a.png"), away = folder.appending(path: "Away")
        await model.open(url, as: .file(url))
        model.change { $0.light.exposure = 1 }
        await model.flush()
        try files.moveItem(at: trip, to: away)
        await model.lookForFile()
        #expect(model.isFileGone)
        model.resetAll()
        #expect(await model.flush())
        try files.moveItem(at: away, to: trip)
        await model.lookForFile()
        #expect(!model.isFileGone && model.settings.isIdentity)
        await model.flush()
        let again = Self.make(folder, library)
        await again.open(url, as: .file(url))
        #expect(again.settings.isIdentity, "exposure is \(again.settings.light.exposure) again")
    }

    /// The file beside the photo was changed by another Mac, through iCloud Drive for one, while the photo stays open behind the grid.
    @Test func editsThatCameMeanwhileAreNotReplaced() async throws {
        let url = try photo("a.png")
        await model.open(url, as: .file(url))
        model.change { $0.light.exposure = 1 }
        await model.flush()
        var theirs = EditDocument(seed: 1)
        theirs.settings.light.exposure = 1
        theirs.settings.light.contrast = 77
        theirs.photo = await store.peek(.file(url))?.photo
        try JSONEncoder().encode(theirs).write(to: sidecar(url), options: .atomic)
        // The app becomes active.
        await model.lookForFile()
        model.change { $0.light.shadows = 10 }
        await model.flush()
        let now = try #require(await store.peek(.file(url)))
        let all = try files.contentsOfDirectory(atPath: trip.path).sorted()
        #expect(now.settings.light.contrast == 77 && now.settings.light.shadows == 10 && all.count == 2, "contrast \(now.settings.light.contrast), \(all)")
        // And when it comes while something here isn't written yet.
        model.change { $0.light.whites = 5 }
        theirs.settings.light.contrast = 33
        try JSONEncoder().encode(theirs).write(to: sidecar(url), options: .atomic)
        await model.flush()
        let kept = trip.appending(path: "a.png.retusor.bak")
        #expect(try JSONDecoder().decode(EditDocument.self, from: Data(contentsOf: kept)).settings.light.contrast == 33 && model.notice?.contains("a.png.retusor.bak") == true)
    }

    /// Edits that couldn't be saved when the photo was left.
    @Test func editsThatCouldNotBeSavedAreStillThere() async throws {
        let a = try photo("a.png"), b = try photo("b.png")
        await model.open(a, as: .file(a))
        model.change { $0.light.exposure = 1 }
        try allow(trip, 0o555); try allow(app, 0o555)
        await model.open(b, as: .file(b))
        try allow(trip, 0o755); try allow(app, 0o755)
        // There's space again, and the person goes back.
        await model.open(a, as: .file(a))
        #expect(model.settings.light.exposure == 1)
        #expect(await model.saveEverything())
        #expect(await store.peek(.file(a))?.settings.light.exposure == 1)
        #expect(model.notice == nil)
    }

    /// Nor when quitting without going back.
    @Test func quittingMindsEditsLeftBehind() async throws {
        let a = try photo("a.png"), b = try photo("b.png")
        await model.open(a, as: .file(a))
        model.change { $0.light.exposure = 1 }
        try allow(trip, 0o555); try allow(app, 0o555)
        await model.open(b, as: .file(b))
        #expect(model.notice?.contains("a.png") == true)
        #expect(await !model.saveEverything())
        try allow(trip, 0o755); try allow(app, 0o755)
        #expect(await model.saveEverything())
        #expect(await store.peek(.file(a))?.settings.light.exposure == 1)
        #expect(model.notice == nil)
    }

    /// The words about them, once they were saved after all, and for a photo of the library.
    @Test func whatIsSaidAboutEditsThatCannotBeSaved() async throws {
        library.put("one", try photo("taken.png"))
        await model.open(library: "one")
        model.change { $0.light.exposure = 1 }
        try allow(app, 0o555)
        #expect(await !model.flush())
        #expect(model.notice?.contains("IMG_0001.HEIC") == true)
        try allow(app, 0o755)
        #expect(await model.flush())
        #expect(model.notice == nil, "still said: \(model.notice ?? "")")
    }

    /// The library's edits are of a later version.
    @Test func aNewerFormatInTheLibraryIsShownWithItsEdits() async throws {
        library.put("one", try photo("taken.png"))
        library.editElsewhere("one", picture: try photo("bright.png", gray: 0.8), edits: .newer(9))
        await model.open(library: "one")
        #expect(abs(gray(model) - 0.8) < 0.02 && model.notice?.contains("without those edits") != true)
    }

    /// A photo written over in place, as `cp` and sync tools do.
    @Test func aPhotoWrittenOverInPlaceIsReadAgain() async throws {
        let url = try photo("a.png", gray: 0.2), other = try photo("b.png", gray: 0.8)
        await model.open(url, as: .file(url))
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: 0)
        try handle.write(contentsOf: Data(contentsOf: other))
        try handle.close()
        try await Task.sleep(for: .milliseconds(600))
        await model.lookForFile()
        #expect(abs(gray(model) - 0.8) < 0.02, "gray is \(gray(model))")
    }

    /// A card that's locked, with edits of another photo by that name on it.
    @Test func whereAnotherPhotosEditsAre() async throws {
        let url = try photo("a.png")
        await model.open(url, as: .file(url))
        model.change { $0.light.exposure = 1 }
        await model.flush()
        _ = try photo("a.png", size: PixelSize(width: 200, height: 200))
        try allow(trip, 0o555)
        defer { try? allow(trip, 0o755) }
        let again = Self.make(folder, library)
        await again.open(url, as: .file(url))
        #expect(again.notice?.contains("kept in Retușor") != true)
    }

    /// A change elsewhere while a new photo is made of this one.
    @Test func aChangeWhileANewPhotoIsMadeIsNotMissed() async throws {
        library.put("one", try photo("taken.png"))
        await model.open(library: "one")
        model.change { $0.light.exposure = 1 }
        await model.flush()
        let theirs = try photo("theirs.png", gray: 0.8)
        let work = Task { await model.saveAsNewPhoto() }
        #expect(await waits { model.saveProgress != nil })
        library.editElsewhere("one", picture: theirs)
        await work.value
        try await Task.sleep(for: .milliseconds(500))
        #expect(library.calls.contains("add"))
        #expect(model.asksWhichEdits)
    }

    /// Steps back of a photo in a folder that was renamed.
    @Test func historiesFollowTheFolder() async throws {
        let a = try photo("a.png"), b = try photo("b.png"), new = folder.appending(path: "Holiday", directoryHint: .isDirectory)
        await model.open(a, as: .file(a))
        model.change { $0.light.exposure = 1 }
        await model.open(b, as: .file(b))
        try files.moveItem(at: trip, to: new)
        await model.folderMoved(from: trip, to: new)
        let there = new.appending(path: "a.png", directoryHint: .notDirectory)
        await model.open(there, as: .file(there))
        #expect(model.settings.light.exposure == 1 && model.canUndo)
    }

    /// Replaced by another app while the person goes on to the next photo.
    @Test func lookingForTheFileDoesNotPullBack() async throws {
        let a = try photo("a.png", gray: 0.2), b = try photo("b.png", gray: 0.5), c = try photo("c.png", gray: 0.8)
        await model.open(a, as: .file(a))
        model.change { $0.light.exposure = 1 }
        _ = try files.replaceItemAt(a, withItemAt: c)
        let next = Task { await model.open(b, as: .file(b)) }
        while !model.isLeaving { await Task.yield() }
        await model.lookForFile()
        await next.value
        #expect(model.openID == .file(b), "\(String(describing: model.openID))")
    }

    /// Two copies: what was beside the photo is set aside when its folder may be used again.
    @Test func editsSetAsideAreToldOf() async throws {
        let url = try photo("a.png")
        await model.open(url, as: .file(url))
        model.change { $0.light.exposure = 1 }
        await model.flush()
        try allow(sidecar(url), 0o000)
        let second = Self.make(folder, library)
        await second.open(url, as: .file(url))
        second.change { $0.light.contrast = 10 }
        await second.flush()
        try allow(sidecar(url), 0o644)
        await second.folderWasOpened(trip)
        #expect(second.notice != nil)
    }

    /// Pasted onto a photo that was started from the original of someone's edit: what the grid shows.
    @Test func aDraftIsNotDrawnOnSomeonesEdit() async throws {
        library.put("one", try photo("taken.png", gray: 0.2))
        let theirs = try photo("theirs.png", gray: 0.8)
        library.editElsewhere("one", picture: theirs)
        await model.open(library: "one")
        await model.startFromOriginal()
        model.change { $0.light.contrast = 5 }
        await model.flush()
        let edited = EditedThumbnails(renderer: Self.renderer, decoder: PhotoDecoder(device: TestGPU.device), retoucher: try Retoucher(device: TestGPU.device))
        let small = try #require(ThumbnailReader.decoded(theirs)), item = PhotoItem(id: .photos("one"))
        #expect(await edited.draft(small, of: item, from: store) == nil)
    }

    /// Copied in the grid from a photo that has the name of an earlier one.
    @Test func anotherPhotosEditsAreNotCopied() async throws {
        let url = try photo("a.png")
        await model.open(url, as: .file(url))
        model.change { $0.light.exposure = 1 }
        await model.flush()
        let other = try photo("b.png")
        await model.open(other, as: .file(other))
        _ = try photo("a.png", size: PixelSize(width: 200, height: 200))
        let transfer = EditTransfer(model: model)
        let result = await transfer.copy(from: PhotoItem(id: .file(url), name: "a.png", marks: .edited), EditGroup.usual)
        #expect(result == .nothing)
    }

    /// Kept in the app: the name of the damaged file means nothing to anyone. And two of the same.
    @Test func damagedEditsOfALibraryPhoto() async throws {
        library.put("one", try photo("taken.png"))
        await model.open(library: "one")
        model.change { $0.light.exposure = 1 }
        await model.flush()
        let file = try #require(try files.contentsOfDirectory(at: app, includingPropertiesForKeys: nil).first { $0.pathExtension == "retusor" })
        try Data("{".utf8).write(to: file)
        let again = Self.make(folder, library)
        await again.open(library: "one")
        #expect(again.notice?.hasSuffix("kept in Retușor.") == true)
    }

    /// The file beside a photo in the grid was changed by another Mac.
    @Test func theGridSeesEditsThatCame() async throws {
        let url = try photo("a.png"), browser = makeBrowser()
        var first = EditDocument(seed: 1)
        first.settings.light.exposure = 1
        try JSONEncoder().encode(first).write(to: sidecar(url))
        await browser.addFolder(trip)
        let loader = ThumbnailLoader(cache: ThumbnailCache(folder: folder.appending(path: "Thumbs")), store: store, library: library)
        let edited = EditedThumbnails(renderer: Self.renderer, decoder: PhotoDecoder(device: TestGPU.device), retoucher: try Retoucher(device: TestGPU.device)), store = store
        loader.edited = { item in if case .file(let url) = item.id { await edited.picture(of: url, from: store) } else { nil } }
        var shown: [ThumbnailPicture] = []
        loader.load(browser.list[0]) { shown.append($0) }
        #expect(await waits { shown.last.map { !$0.isDraft } ?? false })
        first.settings.light.exposure = -2
        first.settings.geometry.crop = CGRect(x: 0, y: 0, width: 0.5, height: 1)
        try JSONEncoder().encode(first).write(to: sidecar(url), options: .atomic)
        await browser.refresh()
        let item = browser.list[0], picture = loader.picture(item)
        #expect(picture?.isDraft ?? true)
    }

    /// The switch was used while the photo's disk was away.
    @Test(.enabled(if: Sample.hasRAW)) func aRAWThatIsBackFollowsItsSwitches() async throws {
        let url = trip.appending(path: "a.dng", directoryHint: .notDirectory), away = folder.appending(path: "Away")
        try files.copyItem(at: Sample.raw, to: url)
        await model.open(url, as: .file(url))
        await model.settle()
        try files.moveItem(at: trip, to: away)
        await model.lookForFile()
        model.change { $0.optics.lensProfile = false }
        await model.settle()
        #expect(model.decodedWith.lensProfile)
        try files.moveItem(at: away, to: trip)
        await model.lookForFile()
        await model.settle()
        #expect(!model.decodedWith.lensProfile && model.notice == nil, "\(model.notice ?? "")")
    }

    /// The reading with it takes a while, and sliders go on meanwhile.
    @Test(.enabled(if: Sample.hasRAW)) func aNewDecoderSurvivesASave() async throws {
        let url = trip.appending(path: "a.dng", directoryHint: .notDirectory)
        try files.copyItem(at: Sample.raw, to: url)
        await model.open(url, as: .file(url))
        await model.settle()
        let usual = try #require(model.photo?.decoderVersion), other = usual == "7" ? "8" : "7"
        model.change { $0.light.exposure = 1 }
        model.use(decoder: other)
        await model.flush()
        await model.settle()
        #expect(model.photo?.decoderVersion == other)
    }

    /// Nothing in the picture is gray, and what was set stays.
    @Test func aBalanceIsNotTakenBackForNothing() async throws {
        let url = try photo("black.png", gray: 0)
        await model.open(url, as: .file(url))
        model.change { $0.color.whiteBalance = .relative(temperature: 30, tint: 0) }
        await model.autoWhiteBalance()
        #expect(model.settings.color.whiteBalance == .relative(temperature: 30, tint: 0) && model.notice != nil)
        model.notice = nil
        await model.pickWhite(at: CGPoint(x: 100, y: 100))
        #expect(model.settings.color.whiteBalance == .relative(temperature: 30, tint: 0) && model.notice != nil)
    }
}
