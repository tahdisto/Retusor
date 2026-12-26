import CoreGraphics
import Decode
import Edits
import Engine
import Export
import Foundation
import ImageIO
import Library
import os
import Testing
import TestSupport
import UniformTypeIdentifiers
@testable import Editor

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
                                exporter: PhotoExporter(renderer: renderer, device: TestGPU.device), folders: FolderAccess(storage: folder.appending(path: "folders.plist")), library: library,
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

    private func waits(for condition: @MainActor () -> Bool) async -> Bool {
        for _ in 0..<500 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return false
    }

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
        #expect(model.phase == .failed("This photo isn't in Apple Photos anymore."))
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
        #expect(library.calls.contains("add") && library.shown("live")?.edits == OpenedPhoto.Edits.none && model.hasUnsavedEdits)
        let new = try #require(library.added.withLock { $0 }.first), photo = try #require(await library.photo(new))
        #expect(photo.isLive && model.notice != nil && model.saveProgress == nil)
        #expect(try await shown(new) > 0.6)
        // Nothing is left of what it was made of.
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.appending(path: "Copies").path).filter { $0.hasPrefix("New-") }.isEmpty)
    }
}
