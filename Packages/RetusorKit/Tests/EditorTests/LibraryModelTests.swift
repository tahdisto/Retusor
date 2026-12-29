import CoreGraphics
import Decode
import Edits
import Engine
import Export
import Foundation
import ImageIO
import Library
import TestSupport
import Testing
import UniformTypeIdentifiers
import os
@testable import Editor
@testable import Retouch

@MainActor @Suite struct LibraryModelTests {
    private static let renderer = try! Renderer(device: TestGPU.device)
    private let folder: URL
    private let library: StubLibrary
    private let store: EditStore
    private let model: EditorModel

    init() throws {
        folder = try FixtureFiles.folder()
        library = try StubLibrary(folder: folder.appending(path: "Library"))
        store = EditStore(appData: folder.appending(path: "App"))
        model = Self.make(folder, library)
        library.put("one", try photo("taken.png", gray: 0.5))
    }

    /// As after the app was closed and started again.
    private static func make(_ folder: URL, _ library: StubLibrary) -> EditorModel {
        let model = EditorModel(renderer: renderer, decoder: PhotoDecoder(device: TestGPU.device), store: EditStore(appData: folder.appending(path: "App")),
                                exporter: PhotoExporter(renderer: renderer, device: TestGPU.device, retoucher: try! Retoucher(device: TestGPU.device)), folders: FolderAccess(storage: folder.appending(path: "folders.plist")), library: library,
                                copies: folder.appending(path: "Copies"))
        model.canvasSize = PixelSize(width: 320, height: 200)
        return model
    }

    private func photo(_ name: String, gray: CGFloat) throws -> URL {
        let url = folder.appending(path: name)
        try FixtureFiles.flat(at: url, type: .png, size: PixelSize(width: 300, height: 200), color: CGColor(colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!, components: [gray, gray, gray, 1])!, space: CGColorSpace.sRGB)
        return url
    }

    /// How bright the photo is before any edits, in sRGB.
    private func gray(_ model: EditorModel) -> Double {
        guard let color = model.photo?.source.average(around: CGPoint(x: 100, y: 100), radius: 2) else { return -1 }
        let light = Double(color.x)
        return light <= 0.0031308 ? light * 12.92 : 1.055 * pow(light, 1 / 2.4) - 0.055
    }

    private func isClose(_ one: Double, _ other: Double) -> Bool { abs(one - other) < 0.02 }

    private func ours(_ exposure: Double, base: EditBase = .underOurs) -> OpenedPhoto.Edits {
        var document = EditDocument(seed: 9)
        document.settings.light.exposure = exposure
        return .ours(StoredEdits(base: base, document: document))
    }

    // MARK: Opening

    @Test func anUntouchedPhotoOpens() async throws {
        await model.open(library: "one")
        #expect(model.phase == .ready && model.settings.isIdentity && !model.isReadOnly && model.libraryName == "IMG_0001.HEIC" && model.saveLocation == .appData)
        #expect(isClose(gray(model), 0.5) && !model.hasUnsavedEdits && !model.canStartFromOriginal)
        #expect(await store.peek(.photos("one")) == nil)
    }

    /// The library tells the size of the finished picture. The crop and the strokes are made on the whole one.
    @Test func whatIsCopiedFromACroppedPhotoKnowsItsRealSize() async throws {
        await model.open(library: "one")
        model.change {
            $0.geometry.crop = CGRect(x: 0.25, y: 0, width: 0.5, height: 1)
            $0.retouch.strokes = [RetouchStroke(id: 1, points: [CGPoint(x: 150, y: 100)], diameter: 20, hardness: 75)]
        }
        // At once, before it was saved by itself.
        await model.saveToPhotos()
        #expect(!model.hasUnsavedEdits && model.notice == nil)
        library.put("two", try photo("two.png", gray: 0.4))
        await model.open(library: "two")
        let transfer = EditTransfer(model: model)
        #expect(await transfer.copy(from: PhotoItem(id: .photos("one"), size: PixelSize(width: 150, height: 200)), [.crop, .retouch], isChosen: true) == .copied)
        #expect(transfer.copied?.size == PixelSize(width: 300, height: 200))
        let outcome = await transfer.apply(try #require(transfer.copied), title: "Paste", toOpen: PhotoItem(id: .photos("two")), in: .recents)
        #expect(outcome == nil && model.settings.retouch.strokes.first?.points == [CGPoint(x: 150, y: 100)], "\(model.settings.retouch.strokes)")
        #expect(model.settings.geometry.crop == CGRect(x: 0.25, y: 0, width: 0.5, height: 1))
    }

    /// Pasted onto in the grid and taken back, a photo is as the library has it. Nothing may stay here, or a later change
    /// elsewhere would bring up the question which edits to keep.
    @Test func whatWasTakenBackInTheGridLeavesNothingHere() async throws {
        await model.open(library: "one")
        model.change { $0.light.exposure = 1 }
        await model.saveToPhotos()
        library.put("two", try photo("two.png", gray: 0.4))
        await model.open(library: "two")
        var film = EditSettings()
        film.film.isOn = true
        let transfer = EditTransfer(model: model), items = [PhotoItem(id: .photos("one"))]
        #expect(await transfer.apply(EditCopy(film, groups: [.film]), title: "Paste", to: items, in: .recents).changed == [.photos("one")])
        #expect(await store.peek(.photos("one"))?.settings.film.isOn == true)
        #expect(await transfer.undo(in: .recents)?.changed == [.photos("one")])
        #expect(await store.peek(.photos("one")) == nil)
        // Reverted in Photos.
        library.editElsewhere("one", picture: try photo("back.png", gray: 0.5), edits: OpenedPhoto.Edits.none)
        await model.open(library: "one")
        #expect(!model.asksWhichEdits && model.settings.isIdentity)
    }

    @Test func editsComeBackOverTheOriginal() async throws {
        library.editElsewhere("one", picture: try photo("bright.png", gray: 0.8), edits: ours(1))
        await model.open(library: "one")
        #expect(model.settings.light.exposure == 1 && isClose(gray(model), 0.5) && !model.hasUnsavedEdits && !model.canUndo)
    }

    @Test func anotherAppsEditIsWhatIsShown() async throws {
        library.editElsewhere("one", picture: try photo("theirs.png", gray: 0.8))
        await model.open(library: "one")
        #expect(model.settings.isIdentity && isClose(gray(model), 0.8) && model.canStartFromOriginal)
    }

    @Test func aNewerFormatIsViewOnly() async throws {
        library.editElsewhere("one", picture: try photo("bright.png", gray: 0.8), edits: .newer(9))
        await model.open(library: "one")
        // As the library shows it, with those edits.
        #expect(model.phase == .ready && model.isReadOnly && model.notice != nil && isClose(gray(model), 0.8))
    }

    @Test func unsavedEditsSurviveARestart() async throws {
        await model.open(library: "one")
        model.change { $0.light.exposure = 1 }
        #expect(model.hasUnsavedEdits)
        await model.flush()
        let again = Self.make(folder, library)
        await again.open(library: "one")
        #expect(again.settings.light.exposure == 1 && again.hasUnsavedEdits && isClose(gray(again), 0.5))
        // Of the copies only the open one is left.
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.appending(path: "Copies").path).count == 1)
        #expect(library.calls.filter { $0 == "save" }.isEmpty)
    }

    @Test func aResetOfSavedEditsIsKept() async throws {
        library.editElsewhere("one", picture: try photo("bright.png", gray: 0.8), edits: ours(1))
        await model.open(library: "one")
        model.resetAll()
        await model.flush()
        let again = Self.make(folder, library)
        await again.open(library: "one")
        #expect(again.settings.isIdentity && again.hasUnsavedEdits && !again.canUndo && isClose(gray(again), 0.5))
        // With nothing in the library to hide, the file goes.
        library.put("two", try photo("two.png", gray: 0.3))
        await again.open(library: "two")
        again.change { $0.light.exposure = 1 }
        await again.flush()
        again.resetAll()
        await again.flush()
        #expect(await store.peek(.photos("two")) == nil)
    }

    @Test func editsFromBeforeTheLibraryAreTaken() async throws {
        var document = EditDocument(seed: 3)
        document.settings.light.exposure = 1
        try await store.save(document, for: .photos("one"))
        await model.open(library: "one")
        #expect(model.settings.light.exposure == 1 && !model.asksWhichEdits)
    }

    @Test func aSlowDownloadIsDropped() async throws {
        library.put("two", try photo("two.png", gray: 0.3))
        let wasStopped = OSAllocatedUnfairLock(initialState: false)
        library.hooks.onOpen = { id in
            guard id == "one" else { return }
            do { try await Task.sleep(for: .seconds(20)) } catch { wasStopped.withLock { $0 = true }; throw error }
        }
        let first = Task { await model.open(library: "one") }
        #expect(await waits { library.calls.contains { $0.hasPrefix("open") } })
        await model.open(library: "two")
        await first.value
        #expect(isClose(gray(model), 0.3) && model.openID == .photos("two") && wasStopped.withLock { $0 })
    }

    @Test func whatCannotBeOpenedSaysWhy() async throws {
        await model.open(library: "none")
        #expect(model.phase == .failed("This photo isn't in Apple Photos anymore, or isn't among those that Retușor may see."))
        library.hooks.onOpen = { _ in throw PhotoLibraryError.offline }
        await model.open(library: "one")
        guard case .failed(let words) = model.phase else { Issue.record("opened"); return }
        #expect(words.contains("iCloud"))
    }

    /// The system's picker gives the finished picture, and nobody can be asked what's in it.
    @Test func aPhotoSavedBeforeIsViewOnlyWithoutAccess() async throws {
        let picked = try photo("picked.png", gray: 0.8)
        await model.open(picked, as: .photos("one"))
        #expect(!model.isReadOnly && model.notice == nil)
        try await store.noteSaved(.photos("one"))
        await model.open(picked, as: .photos("one"))
        #expect(model.phase == .ready && model.isReadOnly && model.noticeAction == .allowAccess && !model.canUndo)
        model.change { $0.light.exposure = 1 }
        #expect(model.settings.isIdentity)
        model.notice = nil
        #expect(model.noticeAction == nil)
        // Unsaved edits that belong to other pixels wait for the library too.
        var document = EditDocument(seed: 1)
        document.settings.light.exposure = 1
        document.origin = LibraryOrigin(base: .taken, mark: EditMark())
        try await store.save(document, for: .photos("two"))
        await model.open(picked, as: .photos("two"))
        #expect(model.isReadOnly && model.settings.isIdentity)
        await model.flush()
        #expect(await store.peek(.photos("two"))?.settings.light.exposure == 1)
    }

    // MARK: Changes elsewhere

    @Test func aFavoriteIsNotAnEdit() async throws {
        await model.open(library: "one")
        let before = model.visit
        library.setFavorite("one", true)
        try await Task.sleep(for: .milliseconds(100))
        #expect(model.visit == before && !model.asksWhichEdits)
    }

    @Test func withoutUnsavedEditsTheLibraryWins() async throws {
        await model.open(library: "one")
        library.editElsewhere("one", picture: try photo("theirs.png", gray: 0.8))
        #expect(await waits { model.phase == .ready && isClose(gray(model), 0.8) })
        #expect(!model.asksWhichEdits)
    }

    @Test func aChangeElsewhereAsks() async throws {
        await model.open(library: "one")
        model.change { $0.light.exposure = 1 }
        library.editElsewhere("one", picture: try photo("theirs.png", gray: 0.8))
        #expect(await waits { model.asksWhichEdits })
        // Asked once: the photo isn't opened over and over.
        let visit = model.visit
        try await Task.sleep(for: .milliseconds(150))
        #expect(model.visit == visit)
        // Meanwhile it's shown as the library has it, and nothing can be changed.
        #expect(model.phase == .ready && isClose(gray(model), 0.8) && model.isReadOnly && model.settings.isIdentity)
        model.change { $0.light.exposure = -1 }
        #expect(model.settings.isIdentity)
        await model.flush()
        let again = Self.make(folder, library)
        await again.open(library: "one")
        #expect(again.asksWhichEdits)
        #expect(await store.peek(.photos("one"))?.settings.light.exposure == 1)
    }

    @Test func mineAreKeptOnThePhotoAsItWasTaken() async throws {
        await model.open(library: "one")
        model.change { $0.light.exposure = 1 }
        library.editElsewhere("one", picture: try photo("theirs.png", gray: 0.8))
        #expect(await waits { model.asksWhichEdits })
        await model.keepMine()
        #expect(!model.asksWhichEdits && !model.isReadOnly && model.settings.light.exposure == 1 && isClose(gray(model), 0.5) && model.hasUnsavedEdits)
        #expect(library.shown("one")?.edits == .foreign)
        // Asked once, also after a restart.
        let again = Self.make(folder, library)
        await again.open(library: "one")
        #expect(!again.asksWhichEdits && again.settings.light.exposure == 1 && isClose(gray(again), 0.5))
        // A later change is another question.
        library.editElsewhere("one", picture: try photo("more.png", gray: 0.9))
        #expect(await waits { again.asksWhichEdits })
    }

    @Test func theLibrarysAreUsed() async throws {
        await model.open(library: "one")
        model.change { $0.light.exposure = 1 }
        library.editElsewhere("one", picture: try photo("bright.png", gray: 0.8), edits: ours(2))
        #expect(await waits { model.asksWhichEdits })
        await model.useLibraryVersion()
        #expect(!model.asksWhichEdits && model.settings.light.exposure == 2 && isClose(gray(model), 0.5) && !model.canUndo && !model.hasUnsavedEdits)
        #expect(await store.peek(.photos("one")) == nil)
    }

    @Test func aDeletedPhotoStaysOnScreen() async throws {
        await model.open(library: "one")
        library.delete("one")
        #expect(await waits { model.notice != nil })
        #expect(model.phase == .ready && model.libraryPhoto?.canSave == false)
        let out = folder.appending(path: "out.jpg")
        try await model.export(ExportOptions(), to: out, replacing: false)
        #expect(FileManager.default.fileExists(atPath: out.path))
    }

    @Test func damagedEditsSaySo() async throws {
        await model.open(library: "one")
        model.change { $0.light.exposure = 1 }
        await model.flush()
        let app = folder.appending(path: "App")
        func damage() throws {
            let file = try #require(try FileManager.default.contentsOfDirectory(at: app, includingPropertiesForKeys: nil).first { $0.pathExtension == "retusor" })
            try Data("{".utf8).write(to: file)
        }
        try damage()
        let again = Self.make(folder, library)
        await again.open(library: "one")
        #expect(again.settings.isIdentity && !again.isReadOnly && again.notice?.contains("damaged") == true)
        // Over those of a later version nothing can be changed.
        again.change { $0.light.exposure = 1 }
        await again.flush()
        try damage()
        library.editElsewhere("one", picture: try photo("bright.png", gray: 0.8), edits: .newer(9))
        let last = Self.make(folder, library)
        await last.open(library: "one")
        last.change { $0.light.exposure = 0.3 }
        #expect(last.isReadOnly && !last.canSaveToPhotos && isClose(gray(last), 0.8))
    }

    @Test func keepingMineDoesNotJumpBack() async throws {
        library.put("two", try photo("two.png", gray: 0.3))
        await openedAndChanged()
        library.editElsewhere("one", picture: try photo("theirs.png", gray: 0.8))
        #expect(await waits { model.asksWhichEdits })
        library.hooks.onOpen = { id in if id == "one" { try await Task.sleep(for: .milliseconds(300)) } }
        let keeping = Task { await model.keepMine() }
        #expect(await waits { model.downloadProgress != nil })
        await model.open(library: "two")
        await keeping.value
        #expect(model.openID == .photos("two") && model.downloadProgress == nil && !model.asksWhichEdits)
    }

    @Test func keepingMineSaysWhyItCannot() async throws {
        await openedAndChanged()
        library.editElsewhere("one", picture: try photo("theirs.png", gray: 0.8))
        #expect(await waits { model.asksWhichEdits })
        library.hooks.onOpen = { _ in throw PhotoLibraryError.offline }
        await model.keepMine()
        #expect(model.asksWhichEdits && model.notice == EditorModel.words(PhotoLibraryError.offline) && model.downloadProgress == nil)
        library.hooks.onOpen = nil
        await model.keepMine()
        #expect(!model.asksWhichEdits && model.settings.light.exposure == 1 && model.notice == nil)
    }

    // MARK: From the original

    @Test func startFromOriginalKeepsItsBase() async throws {
        library.editElsewhere("one", picture: try photo("theirs.png", gray: 0.8))
        await model.open(library: "one")
        model.change { $0.light.contrast = 20 }
        await model.startFromOriginal()
        #expect(isClose(gray(model), 0.5) && model.settings.isIdentity && !model.canUndo && !model.canStartFromOriginal)
        model.change { $0.light.exposure = 1 }
        await model.flush()
        let again = Self.make(folder, library)
        await again.open(library: "one")
        #expect(isClose(gray(again), 0.5) && again.settings.light.exposure == 1 && again.settings.light.contrast == 0)
    }

    /// The original may be in iCloud, and the network gone.
    @Test func editsStayUntilTheOriginalIsHere() async throws {
        library.editElsewhere("one", picture: try photo("theirs.png", gray: 0.8))
        await model.open(library: "one")
        model.change { $0.light.exposure = 1 }
        library.hooks.onOpen = { _ in throw PhotoLibraryError.offline }
        await model.startFromOriginal()
        #expect(model.phase == .failed(EditorModel.words(PhotoLibraryError.offline)))
        library.hooks.onOpen = nil
        let again = Self.make(folder, library)
        await again.open(library: "one")
        #expect(again.settings.light.exposure == 1 && again.hasUnsavedEdits)
        await again.startFromOriginal()
        #expect(again.phase == .ready && again.settings.isIdentity)
        #expect(await store.peek(.photos("one")) == nil)
    }

    @Test func historyStaysWithItsBase() async throws {
        library.editElsewhere("one", picture: try photo("theirs.png", gray: 0.8))
        library.put("two", try photo("two.png", gray: 0.3))
        await model.open(library: "one")
        model.change { $0.light.exposure = 1 }
        await model.open(library: "two")
        await model.open(library: "one")
        #expect(model.canUndo)
        await model.startFromOriginal()
        #expect(!model.canUndo)
        model.change { $0.light.exposure = 1 }
        model.undo()
        #expect(model.settings.isIdentity && !model.canUndo)
    }

    // MARK: Saving

    private func openedAndChanged(_ exposure: Double = 1) async {
        await model.open(library: "one")
        model.change { $0.light.exposure = exposure }
    }

    private func stored(_ id: String) -> StoredEdits? { if case .ours(let stored) = library.shown(id)?.edits { stored } else { nil } }

    /// The picture the library shows, in sRGB.
    private func shown(_ id: String) async throws -> Double {
        let photo = try await PhotoDecoder(device: TestGPU.device).decode(#require(library.shown(id)?.picture))
        let light = Double(try #require(photo.source.average(around: CGPoint(x: 100, y: 100), radius: 2)).x)
        return 1.055 * pow(light, 1 / 2.4) - 0.055
    }

    @Test func aSaveRemovesTheUnsavedEdits() async throws {
        await openedAndChanged()
        #expect(model.canSaveToPhotos)
        await model.saveToPhotos()
        #expect(!model.hasUnsavedEdits && !model.canSaveToPhotos && model.notice == nil && model.saveProgress == nil && !model.asksWhichEdits)
        #expect(await store.peek(.photos("one")) == nil)
        #expect(await store.wasSaved(.photos("one")))
        let bright = try await shown("one")
        #expect(bright > 0.6 && stored("one")?.document.settings.light.exposure == 1)
        let again = Self.make(folder, library)
        await again.open(library: "one")
        #expect(again.settings.light.exposure == 1 && isClose(gray(again), 0.5) && !again.hasUnsavedEdits)
        // Once more, on the same original.
        again.change { $0.light.exposure = 0 }
        await again.saveToPhotos()
        #expect(isClose(try await shown("one"), 0.5))
    }

    /// The edits aren't here anymore then.
    @Test func theMarkForHDRStaysAfterASave() async throws {
        let edited = EditedThumbnails(renderer: Self.renderer, decoder: PhotoDecoder(device: TestGPU.device), retoucher: try Retoucher(device: TestGPU.device))
        func isMarked(_ id: String) async throws -> Bool? { await edited.isHDR(try #require(await library.photo(id)).item, from: model.store) }
        await openedAndChanged()
        for isOn in [true, false, true] {
            model.setHDR(isOn)
            await model.saveToPhotos()
            #expect(await model.store.peek(.photos("one")) == nil)
            #expect(try await isMarked("one") == isOn)
        }
        // One that opens in HDR, also with edits made since.
        let bright = folder.appending(path: "bright.heic")
        try FixtureFiles.gainMapPhoto(at: bright, type: .heic)
        library.put("bright", bright)
        await model.open(library: "bright")
        model.change { $0.light.exposure = 1 }
        await model.saveToPhotos()
        #expect(try await isMarked("bright") == true)
        for (isOn, exposure) in [(true, 2.0), (false, 3)] {
            model.setHDR(isOn)
            model.change { $0.light.exposure = exposure }
            await model.flush()
            #expect(try await isMarked("bright") == isOn)
        }
        // Of edits made elsewhere it isn't known.
        library.editElsewhere("one", picture: try photo("theirs.png", gray: 0.8))
        #expect(try await isMarked("one") == nil)
    }

    /// Found ones and strokes too, and what's put into the library is drawn with them.
    @Test func masksGoToTheLibraryAndBack() async throws {
        await openedAndChanged()
        var found = Mask(id: 1, shape: .found(FoundMask(kind: .person(0), size: PixelSize(width: 30, height: 20), weights: (0..<600).map { $0 % 30 < 15 ? 255 : 0 })!)), painted = Mask(id: 2)
        found.changes.exposure = -1
        painted.strokes = [MaskStroke(points: [CGPoint(x: 9000, y: 5000), CGPoint(x: 9000, y: 6000)], diameter: 500, hardness: 80)]
        painted.changes.contrast = 20
        model.change { ($0.light.exposure, $0.masks.masks) = (0, [found, painted]) }
        await model.saveToPhotos()
        #expect(!model.hasUnsavedEdits && model.notice == nil && stored("one")?.document.settings.masks.masks == [found, painted])
        #expect(try await shown("one") < 0.4)
        let again = Self.make(folder, library)
        await again.open(library: "one")
        #expect(again.settings == model.settings && isClose(gray(again), 0.5) && !again.hasUnsavedEdits)
    }

    @Test func whatIsUndoneIsNotUnsaved() async throws {
        await openedAndChanged()
        model.undo()
        await model.flush()
        #expect(!model.hasUnsavedEdits && !model.canSaveToPhotos)
        model.redo()
        #expect(model.hasUnsavedEdits)
        await model.saveToPhotos()
        // The same over edits that are in the library.
        model.change { $0.light.contrast = 10 }
        await model.flush()
        #expect(model.hasUnsavedEdits)
        model.undo()
        await model.flush()
        #expect(!model.hasUnsavedEdits)
        #expect(await store.peek(.photos("one")) == nil)
        // So there's nothing to ask about.
        library.editElsewhere("one", picture: try photo("theirs.png", gray: 0.8))
        #expect(await waits { model.phase == .ready && model.settings.isIdentity })
        #expect(!model.asksWhichEdits && isClose(gray(model), 0.8))
        // Taken back altogether, they're a change to the library's.
        library.editElsewhere("one", picture: nil)
        #expect(await waits { model.phase == .ready && isClose(gray(model), 0.5) })
    }

    /// Undone while they were on their way to the library, which has them then.
    @Test func whatIsUndoneDuringASaveIsAChange() async throws {
        await openedAndChanged()
        library.hooks.onRendered = { [model] _ in
            await MainActor.run { model.undo() }
            await model.flush()
        }
        await model.saveToPhotos()
        #expect(model.settings.isIdentity && model.hasUnsavedEdits)
        await model.flush()
        let again = Self.make(folder, library)
        await again.open(library: "one")
        #expect(again.settings.isIdentity && again.hasUnsavedEdits && !again.asksWhichEdits)
    }


    /// It has to be read again for the file, and by then another photo is open.
    @Test(.enabled(if: Sample.hasProRAW, "Run scripts/fetch-samples.sh first."))
    func proRawOnFilmIsSavedAfterSteppingOn() async throws {
        let raw = folder.appending(path: "raw.dng")
        try FileManager.default.copyItem(at: Sample.proRAW, to: raw)
        library.put("raw", raw, name: "IMG_1.DNG")
        library.put("two", try photo("two.png", gray: 0.3))
        await model.open(library: "raw")
        model.change { $0.film.isOn = true }
        await model.settle()
        model.hiddenSections = [.film]
        await model.settle()
        // Or it would be there from before.
        model.change { $0.optics.lensProfile = false }
        await model.settle()
        let seed = model.document.seed, decoder = try #require(model.document.decoder)
        let saving = Task { await model.saveToPhotos() }
        try #require(await waits { model.saveProgress != nil })
        await model.open(library: "two")
        #expect(model.document.seed != seed)
        await saving.value
        let saved = try #require(stored("raw")).document
        #expect(saved.seed == seed && saved.decoder == decoder && saved.settings.film.isOn)
    }

    @Test func changesDuringASaveStay() async throws {
        await openedAndChanged()
        let model = model
        library.hooks.onSave = { _ in
            await MainActor.run { model.change { $0.light.exposure = -1 } }
            await model.flush()
        }
        await model.saveToPhotos()
        #expect(model.hasUnsavedEdits && model.settings.light.exposure == -1 && stored("one")?.document.settings.light.exposure == 1)
        // Closed right away.
        let again = Self.make(folder, library)
        await again.open(library: "one")
        #expect(!again.asksWhichEdits && again.settings.light.exposure == -1 && again.hasUnsavedEdits && isClose(gray(again), 0.5))
    }

    /// Closed after the library has changed and before anything could be tidied up, having been edited on.
    @Test func aCrashAfterTheSaveIsNoConflict() async throws {
        for goesOn in [false, true] {
            let id = goesOn ? "two" : "three"
            library.put(id, try photo("\(id).png", gray: 0.5))
            await model.open(library: id)
            model.change { $0.light.exposure = 1 }
            await model.saveToPhotos()
            let mark = try #require(model.document.origin), saved = try #require(stored(id))
            var left = saved.document
            left.origin = LibraryOrigin(base: mark.base, mark: EditMark(), revision: saved.revision)
            if goesOn { left.settings.light.exposure = -1 }
            try await store.save(left, for: .photos(id))
            let again = Self.make(folder, library)
            await again.open(library: id)
            #expect(!again.asksWhichEdits && again.settings.light.exposure == (goesOn ? -1 : 1) && again.hasUnsavedEdits == goesOn && isClose(gray(again), 0.5))
        }
    }

    @Test func aSaveGoesOnWithoutItsPhoto() async throws {
        library.put("two", try photo("two.png", gray: 0.3))
        await openedAndChanged()
        let model = model
        library.hooks.onSave = { _ in await model.open(library: "two") }
        await model.saveToPhotos()
        #expect(model.openID == .photos("two") && model.settings.isIdentity && !model.hasUnsavedEdits && isClose(gray(model), 0.3))
        #expect(stored("one")?.document.settings.light.exposure == 1 && library.shown("two")?.edits == OpenedPhoto.Edits.none)
        #expect(await store.peek(.photos("one")) == nil)
        // And back again before it ends.
        library.hooks.onSave = nil
        await model.open(library: "one")
        model.change { $0.light.exposure = 0.5 }
        library.hooks.onSave = { _ in
            await model.open(library: "two")
            await model.open(library: "one")
        }
        await model.saveToPhotos()
        #expect(model.openID == .photos("one") && model.settings.light.exposure == 0.5 && !model.hasUnsavedEdits && !model.asksWhichEdits && isClose(gray(model), 0.5))
    }

    /// Saved right after painting, before the stroke is on screen, or with it hidden, or with another photo open by then.
    @Test(arguments: 0..<3) func theLibraryHoldsTheSources(way: Int) async throws {
        let url = folder.appending(path: "spot.png")
        spottedPhoto(at: url)
        library.put("spot", url)
        library.put("two", try photo("two.png", gray: 0.3))
        await model.open(library: "spot")
        model.change { $0.retouch.strokes = [RetouchStroke(id: 1, points: [CGPoint(x: 100, y: 100)], diameter: 40, hardness: 100)] }
        if way == 1 { model.hiddenSections = [.retouch] }
        let saving = Task { await model.saveToPhotos() }
        if way == 2 {
            try #require(await waits { model.saveProgress != nil })
            await model.open(library: "two")
        }
        await saving.value
        #expect(stored("spot")?.document.settings.retouch.strokes.first?.sources?.pieces.isEmpty == false)
        #expect(try await shown("spot") < 0.3)
        #expect(await store.peek(.photos("spot")) == nil)
        #expect(!model.hasUnsavedEdits && model.notice == nil)
    }

    @Test func whatWasPastedDuringASaveIsKept() async throws {
        library.put("two", try photo("two.png", gray: 0.3))
        await openedAndChanged()
        let gate = Gate()
        await gate.close()
        await model.exporter.retoucher.hold { _ in await gate.pass() }
        model.change { $0.retouch.strokes = [RetouchStroke(id: 1, points: [CGPoint(x: 100, y: 100)], diameter: 40, hardness: 100)] }
        let saving = Task { await model.saveToPhotos() }
        try #require(await waits { model.saveProgress != nil })
        await model.open(library: "two")
        var pasted = try #require(await store.peek(.photos("one")))
        pasted.settings.light.contrast = 33
        try await store.save(pasted, for: .photos("one"))
        await gate.open()
        await saving.value
        #expect(stored("one")?.document.settings.light.contrast == 0)
        #expect(await store.peek(.photos("one"))?.settings.light.contrast == 33)
        // It goes on from what the library has now.
        await model.open(library: "one")
        #expect(!model.asksWhichEdits && model.settings.light.contrast == 33 && model.hasUnsavedEdits)
    }

    @Test func ourOwnSaveIsNoChangeElsewhere() async throws {
        await openedAndChanged()
        let visit = model.visit
        // Told before `save` returns, as the real library may.
        library.hooks.onSaved = { _ in try await Task.sleep(for: .milliseconds(150)) }
        await model.saveToPhotos()
        try await Task.sleep(for: .milliseconds(100))
        #expect(model.visit == visit && !model.asksWhichEdits && model.canUndo && !model.hasUnsavedEdits)
    }

    @Test func aChangeWhileRenderingAsks() async throws {
        await openedAndChanged()
        let library = library, theirs = try photo("theirs.png", gray: 0.8)
        library.hooks.onRendered = { id in
            library.hooks.onRendered = nil
            library.editElsewhere(id, picture: theirs)
        }
        await model.saveToPhotos()
        #expect(library.shown("one")?.edits == .foreign)
        #expect(await waits { model.asksWhichEdits })
        #expect(await store.peek(.photos("one"))?.settings.light.exposure == 1)
    }

    @Test func editsAreNeverAppliedTwice() async throws {
        await openedAndChanged()
        await model.saveToPhotos()
        let once = try await shown("one")
        // Edited in Photos on top of ours, while there are newer edits here.
        model.change { $0.light.contrast = 1 }
        library.editElsewhere("one", picture: try photo("theirs.png", gray: 0.9))
        #expect(await waits { model.asksWhichEdits })
        await model.keepMine()
        #expect(isClose(gray(model), 0.5) && model.settings.light.exposure == 1)
        #expect(model.saveWarning == .replaces)
        await model.saveToPhotos()
        #expect(abs(try await shown("one") - once) < 0.03 && stored("one")?.base == .taken)
        let again = Self.make(folder, library)
        await again.open(library: "one")
        #expect(isClose(gray(again), 0.5) && again.settings.light.exposure == 1 && !again.asksWhichEdits)
    }

    @Test func sayingNoChangesNothing() async throws {
        await openedAndChanged()
        library.hooks.onRendered = { _ in throw PhotoLibraryError.declined }
        await model.saveToPhotos()
        #expect(model.notice == nil && model.hasUnsavedEdits && model.canSaveToPhotos && library.shown("one")?.edits == OpenedPhoto.Edits.none)
        #expect(await store.peek(.photos("one"))?.settings.light.exposure == 1)
    }

    @Test(arguments: [PhotoLibraryError.noSpace, .offline, .failed("no reason")]) func aFailedSaveKeepsTheEdits(error: PhotoLibraryError) async throws {
        await openedAndChanged()
        library.hooks.onSave = { _ in throw error }
        await model.saveToPhotos()
        #expect(model.notice?.contains("wasn't saved") == true && model.hasUnsavedEdits && model.saveProgress == nil)
        #expect(await store.peek(.photos("one"))?.settings.light.exposure == 1)
        library.hooks.onSave = nil
        await model.saveToPhotos()
        #expect(!model.hasUnsavedEdits)
    }

    /// Given more than it takes, Photos would end the app.
    @Test func editsTooLargeForPhotosStayHere() async throws {
        await openedAndChanged()
        let size = PixelSize(width: 1536, height: 1152)
        var state: UInt32 = 7
        let noise = (0..<size.width * size.height).map { _ in state = state &* 1_664_525 &+ 1_013_904_223; return UInt8(state >> 24) }
        model.change { $0.masks.masks = [Mask(id: 1, shape: .found(FoundMask(kind: .subject, size: size, weights: noise)!))] }
        await model.saveToPhotos()
        #expect(model.notice?.contains("Apple Photos keeps up to 2 MB of edits") == true && model.noticeAction == .saveAsNewPhoto && model.hasUnsavedEdits)
        #expect(library.shown("one")?.edits == OpenedPhoto.Edits.none)
        #expect(await store.peek(.photos("one"))?.settings.masks.masks.count == 1)
    }

    @Test func aSaveCanBeCancelled() async throws {
        await openedAndChanged()
        library.hooks.onSave = { _ in try await Task.sleep(for: .seconds(20)) }
        let saving = Task { await model.saveToPhotos() }
        #expect(await waits { library.calls.contains("save") })
        model.cancelSave()
        await saving.value
        #expect(model.notice == nil && model.hasUnsavedEdits && library.shown("one")?.edits == OpenedPhoto.Edits.none)
    }

    @Test func readOnlyPhotosCannotBeSaved() async throws {
        library.put("locked", try photo("locked.png", gray: 0.5), canSave: false)
        await model.open(library: "locked")
        model.change { $0.light.exposure = 1 }
        #expect(!model.canSaveToPhotos && model.hasUnsavedEdits)
        await model.saveToPhotos()
        #expect(!library.calls.contains("save"))
    }

    @Test func aResetIsSavedOnlyOverOurs() async throws {
        await openedAndChanged()
        model.resetAll()
        #expect(!model.canSaveToPhotos)
        model.change { $0.light.exposure = 1 }
        await model.saveToPhotos()
        model.resetAll()
        #expect(model.canSaveToPhotos)
        await model.saveToPhotos()
        #expect(isClose(try await shown("one"), 0.5) && stored("one")?.document.settings.isIdentity == true)
        let again = Self.make(folder, library)
        await again.open(library: "one")
        #expect(again.settings.isIdentity && !again.hasUnsavedEdits && !again.isReadOnly)
    }

    @Test func savingOverAnotherAppsEditWarns() async throws {
        library.editElsewhere("one", picture: try photo("theirs.png", gray: 0.8))
        await model.open(library: "one")
        #expect(model.saveWarning == .joins)
        await model.startFromOriginal()
        #expect(model.saveWarning == .replaces)
        model.change { $0.light.exposure = 0.5 }
        await model.saveToPhotos()
        #expect(model.saveWarning == nil && stored("one")?.base == .taken)
    }

    // MARK: Live Photos

    private func putLive(_ id: String = "live") async throws {
        let video = folder.appending(path: "\(id).mov")
        try await FixtureFiles.liveVideo(at: video, size: PixelSize(width: 240, height: 160), frames: 10)
        library.put(id, try photo("\(id).png", gray: 0.5), isLive: true, video: video)
    }

    @Test func aLivePhotoStaysLive() async throws {
        try await putLive()
        await model.open(library: "live")
        model.change { $0.light.exposure = 1; $0.geometry.crop = CGRect(x: 0, y: 0, width: 0.5, height: 1) }
        #expect(model.canSaveToPhotos)
        await model.saveToPhotos()
        #expect(model.notice == nil && !model.hasUnsavedEdits && stored("live")?.document.settings.light.exposure == 1)
        // The video is as large as the finished still says, and no smaller.
        #expect(library.stillSize.withLock { $0 } == PixelSize(width: 150, height: 200) && library.frames.withLock { $0 } == Array(repeating: CGSize(width: 50, height: 67), count: 3))
        #expect(try await shown("live") > 0.6)
    }

    @Test func aFailedStillSavesNothing() async throws {
        try await putLive()
        await model.open(library: "live")
        model.change { $0.light.exposure = 1 }
        library.hooks.onRendered = { _ in throw PhotoLibraryError.failed("no still") }
        await model.saveToPhotos()
        #expect(library.shown("live")?.edits == OpenedPhoto.Edits.none && model.hasUnsavedEdits && model.noticeAction == .saveAsNewPhoto)
        #expect(await store.peek(.photos("live"))?.settings.light.exposure == 1)
        #expect(library.calls.filter { $0 == "add" }.isEmpty)
    }

    @Test func cancellingALiveSaveSavesNothing() async throws {
        try await putLive()
        await model.open(library: "live")
        model.change { $0.light.exposure = 1 }
        library.hooks.onFrame = { _ in try await Task.sleep(for: .seconds(20)) }
        let saving = Task { await model.saveToPhotos() }
        #expect(await waits { library.calls.contains("save") })
        model.cancelSave()
        await saving.value
        #expect(model.notice == nil && model.hasUnsavedEdits && library.shown("live")?.edits == OpenedPhoto.Edits.none)
    }

    @Test func aNewPhotoIsMadeOnlyWhenAsked() async throws {
        try await putLive()
        await model.open(library: "live")
        model.change { $0.light.exposure = 1 }
        await model.saveAsNewPhoto()
        #expect(library.calls.contains("add") && library.calls.contains("video current") && library.shown("live")?.edits == OpenedPhoto.Edits.none && model.hasUnsavedEdits)
        let new = try #require(library.added.withLock { $0 }.first), photo = try #require(await library.photo(new))
        #expect(photo.isLive && model.notice != nil && model.saveProgress == nil)
        #expect(try await shown(new) > 0.6)
        // Nothing is left of what it was made of.
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.appending(path: "Copies").path).filter { $0.hasPrefix("New-") }.isEmpty)
    }

    /// Or its two halves would show different edits.
    @Test func aNewPhotosVideoGoesWithItsStill() async throws {
        try await putLive()
        library.editElsewhere("live", picture: try photo("theirs.png", gray: 0.8))
        await model.open(library: "live")
        model.change { $0.light.exposure = 1 }
        await model.saveAsNewPhoto()
        #expect(library.calls.filter { $0.hasPrefix("video") } == ["video current"])
        await model.startFromOriginal()
        model.change { $0.light.exposure = 1 }
        await model.saveAsNewPhoto()
        #expect(library.calls.last { $0.hasPrefix("video") } == "video taken")
        // Once ours are in the library, it's what's under them.
        try await putLive("other")
        await model.open(library: "other")
        model.change { $0.light.exposure = 1 }
        await model.saveToPhotos()
        await model.saveAsNewPhoto()
        #expect(library.calls.last { $0.hasPrefix("video") } == "video underOurs")
    }
}
