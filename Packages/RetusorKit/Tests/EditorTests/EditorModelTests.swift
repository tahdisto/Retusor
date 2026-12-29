import CoreGraphics
import CoreImage
import Decode
import Edits
import Engine
import Export
import Foundation
import Library
import Observation
import Retouch
import TestSupport
import Testing
import UniformTypeIdentifiers
@testable import Editor

@MainActor @Suite struct EditorModelTests {
    private static let renderer = try! Renderer(device: TestGPU.device)
    private let folder: URL
    private let model: EditorModel

    init() throws {
        folder = try FixtureFiles.folder()
        model = Self.make(folder)
        model.canvasSize = PixelSize(width: 640, height: 400)
    }

    private static func make(_ folder: URL) -> EditorModel {
        EditorModel(renderer: renderer, decoder: PhotoDecoder(device: TestGPU.device), store: EditStore(appData: folder.appending(path: "App")),
                    exporter: PhotoExporter(renderer: renderer, device: TestGPU.device, retoucher: try! Retoucher(device: TestGPU.device)), folders: FolderAccess(storage: folder.appending(path: "folders.plist")))
    }

    private func photo(_ name: String, gray: CGFloat = 0.5, size: PixelSize = PixelSize(width: 600, height: 400)) throws -> URL {
        let url = folder.appending(path: name)
        try FixtureFiles.flat(at: url, type: .png, size: size, color: CGColor(colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!, components: [gray, gray, gray, 1])!, space: CGColorSpace.sRGB)
        return url
    }

    private func sidecar(_ url: URL) -> URL { url.appendingPathExtension("retusor") }
    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) }

    @Test func opensAndRenders() async throws {
        let url = try photo("a.png")
        await model.open(url, as: .file(url))
        await model.settle()
        #expect(model.phase == .ready && model.settings.isIdentity && !model.isReadOnly && model.notice == nil)
        #expect(model.frame?.region == CGRect(x: 0, y: 0, width: 600, height: 400))
        let histogram = try #require(model.histogram)
        #expect(histogram.luminance[127] + histogram.luminance[128] >= 1 && histogram.luminance[60] == 0)
    }

    @Test func editsAreSavedAndComeBack() async throws {
        let url = try photo("a.png")
        await model.open(url, as: .file(url))
        model.change { $0.light.exposure = 1 }
        await model.flush()
        #expect(exists(sidecar(url)) && model.saveLocation == .besidePhoto(sidecar(url)))
        let again = Self.make(folder)
        await again.open(url, as: .file(url))
        #expect(again.settings == model.settings && again.settings.light.exposure == 1)
        #expect(!again.canUndo)
    }

    @Test func autosaveWritesWithoutBeingAsked() async throws {
        let url = try photo("a.png")
        await model.open(url, as: .file(url))
        model.change { $0.light.exposure = 1 }
        #expect(!exists(sidecar(url)))
        for _ in 0..<40 where !exists(sidecar(url)) { try await Task.sleep(for: .milliseconds(50)) }
        #expect(exists(sidecar(url)))
    }

    @Test func lookingLeavesNoFile() async throws {
        let url = try photo("a.png")
        await model.open(url, as: .file(url))
        model.viewport.zoom = .scale(1)
        await model.flush()
        #expect(!exists(sidecar(url)))
        model.change { $0.light.exposure = 1 }
        await model.flush()
        model.undo()
        await model.flush()
        #expect(!exists(sidecar(url)))
    }

    @Test func switchingPhotosBeforeAutosave() async throws {
        let a = try photo("a.png"), b = try photo("b.png")
        await model.open(a, as: .file(a))
        model.change { $0.light.exposure = 1 }
        await model.open(b, as: .file(b))
        #expect(exists(sidecar(a)) && !exists(sidecar(b)) && model.settings.isIdentity && !model.canUndo)
        await model.flush()
        #expect(!exists(sidecar(b)))
        await model.open(a, as: .file(a))
        #expect(model.settings.light.exposure == 1)
    }

    @Test func theLastPhotoAskedForIsTheOneShown() async throws {
        let a = try photo("a.png", size: PixelSize(width: 4000, height: 3000)), b = try photo("b.png", size: PixelSize(width: 300, height: 200))
        let first = Task { await model.open(a, as: .file(a)) }
        try #require(await waits { model.phase == .loading })
        await model.open(b, as: .file(b))
        await first.value
        await model.settle()
        #expect(model.phase == .ready && model.photo?.source.size == PixelSize(width: 300, height: 200) && model.frame?.region.width == 300)
    }

    /// However far the first photo has got when the second is asked for.
    @Test func editsOfADroppedPhotoStayWithIt() async throws {
        let a = try photo("a.png"), b = try photo("b.png")
        await model.open(a, as: .file(a))
        model.change { $0.light.exposure = 1 }
        await model.flush()
        for pause in 0..<60 {
            let first = Task { await model.open(a, as: .file(a)) }
            for _ in 0..<pause { await Task.yield() }
            await Task.yield()
            await model.open(b, as: .file(b))
            await first.value
            try #require(model.url == b && model.settings.isIdentity, "\(pause)")
        }
    }

    @Test func newestSettingsWin() async throws {
        let url = try photo("a.png")
        await model.open(url, as: .file(url))
        await model.settle()
        let before = model.renders
        model.beginDrag()
        for step in 1...50 { model.change { $0.light.exposure = -Double(step) / 25 } }
        model.endDrag()
        await model.settle()
        #expect(model.settings.light.exposure == -2 && model.renders - before < 50)
        let shown = try #require(model.frame).read(), expected = try await Self.renderer.whole(#require(model.photo).source, model.settings)
        #expect(shown.size == expected.size && shown.difference(from: expected) < 0.002)
        model.undo()
        #expect(model.settings.isIdentity && !model.canUndo && model.canRedo)
    }

    @Test func readOnlyForNewerFormat() async throws {
        let url = try photo("a.png"), newer = Data(#"{"format":\#(EditDocument.currentFormat + 1)}"#.utf8)
        try newer.write(to: sidecar(url))
        await model.open(url, as: .file(url))
        #expect(model.isReadOnly && model.notice != nil && model.phase == .ready)
        model.change { $0.light.exposure = 1 }
        model.resetAll()
        await model.flush()
        #expect(model.settings.isIdentity)
        #expect(try Data(contentsOf: sidecar(url)) == newer)
    }

    @Test func damagedSidecarOpensClean() async throws {
        let url = try photo("a.png")
        try Data("{".utf8).write(to: sidecar(url))
        await model.open(url, as: .file(url))
        #expect(model.settings.isIdentity && !model.isReadOnly && model.notice?.contains("a.png.retusor.bak") == true)
        #expect(exists(sidecar(url).appendingPathExtension("bak")))
    }

    @Test func undoAfterResetRestoresEverything() async throws {
        let url = try photo("a.png")
        await model.open(url, as: .file(url))
        model.change { $0.light.exposure = 1; $0.effects.clarity = 20 }
        model.change { $0.geometry.angle = 4 }
        let edited = model.settings
        model.reset(.light)
        #expect(model.settings.light == LightSettings() && model.settings.effects.clarity == 20)
        model.undo()
        model.resetAll()
        #expect(model.settings.isIdentity)
        model.undo()
        #expect(model.settings == edited)
        model.redo()
        #expect(model.settings.isIdentity)
    }

    @Test func showsOriginalKeepsCrop() async throws {
        let url = try photo("a.png")
        await model.open(url, as: .file(url))
        model.change { $0.light.exposure = -2; $0.geometry.crop = CGRect(x: 0, y: 0, width: 0.5, height: 0.5) }
        await model.settle()
        let edited = try #require(model.frame).read()
        model.showsOriginal = true
        await model.settle()
        let original = try #require(model.frame).read()
        #expect(original.size == edited.size && original.size == PixelSize(width: 300, height: 200))
        #expect(original[100, 100].y > 0.2 && edited[100, 100].y < 0.1)
        #expect(model.settings.light.exposure == -2)
    }

    @Test func aHiddenSectionIsOnlyHidden() async throws {
        let url = try photo("a.png")
        await model.open(url, as: .file(url))
        model.change { $0.light.exposure = -2 }
        model.hiddenSections = [.light]
        await model.settle()
        #expect(try #require(model.frame).read()[100, 100].y > 0.2)
        await model.flush()
        #expect(try JSONDecoder().decode(EditDocument.self, from: Data(contentsOf: sidecar(url))).settings.light.exposure == -2)
        await model.open(try photo("b.png"), as: .file(folder.appending(path: "b.png")))
        #expect(model.hiddenSections.isEmpty)
    }

    @Test func peekingTakesOverTheClippingMarks() async throws {
        #expect(model.overlay == nil)
        model.showsClippedShadows = true
        #expect(model.overlay == .clipping(highlights: false, shadows: true))
        model.showsClippedHighlights = true
        model.peek = .sharpenMask
        #expect(model.overlay == .sharpenMask)
        model.peek = nil
        #expect(model.overlay == .clipping(highlights: true, shadows: true))
        let white = try photo("white.png", gray: 1)
        await model.open(white, as: .file(white))
        await model.settle()
        let marked = try #require(model.frame).read()[100, 100]
        #expect(model.overlay == .clipping(highlights: true, shadows: true) && marked.x > marked.z + 0.3)
    }

    @Test func failuresAreSaidInWords() async throws {
        let text = folder.appending(path: "text.heic"), good = try photo("a.png")
        try Data("text".utf8).write(to: text)
        await model.open(text, as: .file(text))
        guard case .failed(let reason) = model.phase else { Issue.record("\(model.phase)"); return }
        #expect(!reason.isEmpty && model.photo == nil && model.frame == nil)
        model.change { $0.light.exposure = 1 }
        await model.flush()
        #expect(!exists(sidecar(text)))
        await model.open(good, as: .file(good))
        #expect(model.phase == .ready)
    }

    @Test func pickingAGrayMakesItGray() async throws {
        let url = folder.appending(path: "warm.png")
        try FixtureFiles.flat(at: url, type: .png, size: PixelSize(width: 600, height: 400), color: CGColor(colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!, components: [0.54, 0.5, 0.46, 1])!, space: CGColorSpace.sRGB)
        await model.open(url, as: .file(url))
        await model.pickWhite(at: CGPoint(x: 300, y: 200))
        await model.settle()
        let pixel = try #require(model.frame).read()[300, 200]
        #expect(max(pixel.x, pixel.y, pixel.z) - min(pixel.x, pixel.y, pixel.z) < 0.01 && model.settings.color.whiteBalance != .original)
        model.resetAll()
        await model.autoWhiteBalance()
        #expect(model.settings.color.whiteBalance != .original && model.canUndo)
    }

    /// The left half is 0.5; the right one is white, and 4 in HDR.
    @Test func hdrFollowsThePhotoUntilItIsSwitched() async throws {
        let url = folder.appending(path: "hdr.heic")
        try FixtureFiles.gainMapPhoto(at: url, type: .heic)
        model.displayPeak = 4
        await model.open(url, as: .file(url))
        await model.settle()
        #expect(model.isHDR && model.settings.isIdentity)
        let bright = try #require(model.frame)
        #expect(bright.peak == 4 && bright.read()[bright.texture.width * 3 / 4, bright.texture.height / 2].y > 3.5)

        model.setHDR(false)
        await model.settle()
        let ordinary = try #require(model.frame)
        #expect(!model.isHDR && model.settings.hdr == false && ordinary.peak == 1)
        #expect(ordinary.read()[ordinary.texture.width * 3 / 4, ordinary.texture.height / 2].y <= 1.001)

        // Back to how the photo is by itself, there's nothing to save.
        model.setHDR(true)
        #expect(model.isHDR && model.settings.isIdentity)
        model.undo()
        #expect(!model.isHDR)
    }

    @Test func theScreensHeadroomIsFollowed() async throws {
        let url = folder.appending(path: "hdr.heic")
        try FixtureFiles.gainMapPhoto(at: url, type: .heic)
        await model.open(url, as: .file(url))
        await model.settle()
        #expect(model.frame?.peak == 1)
        model.displayPeak = 2
        await model.settle()
        #expect(model.frame?.peak == 2)
    }

    @Test func exportProblemsAreToldInWords() {
        #expect(EditorModel.words(ExportError.isOriginal) == "That's the photo itself, which Retușor never changes. Choose another name or folder.")
        #expect(EditorModel.words(ExportError.exists) == "There's already a file by that name.")
        #expect(EditorModel.words(ExportError.cannotWrite("The disk is full.")) == "The file couldn't be written. The disk is full.")
        #expect(EditorModel.words(EngineError.allocation) == "There isn't enough memory for this. Close other apps and try again.")
    }

    /// Only what Photos says is said to be from Photos.
    @Test func ourOwnReasonsAreOurs() {
        #expect(EditorModel.words(PhotoLibraryError.refused("It isn't a Live Photo.")) == "It isn't a Live Photo.")
        #expect(EditorModel.words(PhotoLibraryError.failed("The library is busy")) == "Apple Photos says: The library is busy.")
    }

    /// The system's own words for an error it doesn't know are its number.
    @Test(arguments: [EngineError.noQueue, EngineError.missingFunction("light"), EngineError.tooLarge(width: 20_000, height: 10), EngineError.emptyRegion, EngineError.failed("Out of time."),
                      EditStoreError.newerFormat(9), EditStoreError.unreadable] as [any Error]) func noErrorIsANumber(error: any Error) {
        let words = EditorModel.words(error)
        #expect(words != error.localizedDescription && !words.contains("Error") && words.hasSuffix("."), "\(words)")
        if case EngineError.failed(let reason) = error { #expect(words.contains(reason)) }
    }

    @Test func theFinishedSizeIsKnownWhileCropping() async throws {
        let url = try photo("a.png")
        await model.open(url, as: .file(url))
        model.change { $0.geometry.crop = CGRect(x: 0, y: 0, width: 0.5, height: 0.5) }
        model.showsWholeFrame = true
        #expect(model.pictureSize == PixelSize(width: 600, height: 400) && model.finishedSize == PixelSize(width: 300, height: 200))
    }

    @Test func exportsWhatIsSetAndNeverOverTheOriginal() async throws {
        let url = try photo("a.png"), result = folder.appending(path: "out.png"), bytes = try Data(contentsOf: url)
        await model.open(url, as: .file(url))
        model.change { $0.light.exposure = -2 }
        model.hiddenSections = [.light]
        try await model.export(ExportOptions(format: .png), to: result, replacing: false)
        #expect(try await PhotoDecoder(device: TestGPU.device).decode(result).source.pixel(100, 100).y < 0.1)
        for path in ["a.png", "./a.png", "A.PNG"] {
            await #expect(throws: ExportError.isOriginal) { try await model.export(ExportOptions(format: .png), to: folder.appending(path: path), replacing: true) }
        }
        #expect(try Data(contentsOf: url) == bytes && model.exportProgress == nil)
    }

    @Test func aRawKeepsItsDecoderAndItsEditsWhenTheLensProfileChanges() async throws {
        let url = folder.appending(path: "ramp.dng")
        try FixtureFiles.bayerDNG(at: url)
        await model.open(url, as: .file(url))
        let first = try #require(model.photo)
        model.change { $0.light.exposure = 0.5; $0.optics.lensProfile = false }
        await model.settle()
        #expect(model.photo?.source.id != first.source.id && model.settings.light.exposure == 0.5 && model.phase == .ready)
        await model.flush()
        #expect(try JSONDecoder().decode(EditDocument.self, from: Data(contentsOf: sidecar(url))).decoder == first.decoderVersion)
    }

    @Test func openingTheFolderMovesTheEditsBesideThePhoto() async throws {
        let place = folder.appending(path: "Locked", directoryHint: .isDirectory), url = place.appending(path: "a.png"), files = FileManager.default
        try files.createDirectory(at: place, withIntermediateDirectories: true)
        try files.moveItem(at: photo("a.png"), to: url)
        try files.setAttributes([.posixPermissions: 0o555], ofItemAtPath: place.path(percentEncoded: false))
        defer { try? files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: place.path(percentEncoded: false)) }
        await model.open(url, as: .file(url))
        let asks = await model.folderToAskFor(), asksAgain = await model.folderToAskFor()
        #expect(asks?.standardizedFileURL.path() == place.standardizedFileURL.path() && asksAgain == nil)
        model.change { $0.light.exposure = 1 }
        await model.flush()
        #expect(model.saveLocation == .appData && !exists(sidecar(url)))
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: place.path(percentEncoded: false))
        await model.folderWasOpened(place)
        #expect(model.saveLocation == .besidePhoto(sidecar(url)) && exists(sidecar(url)) && model.settings.light.exposure == 1)
    }

    // MARK: Nothing gets lost

    @Test func editsOutOfReachMakeThePhotoReadOnly() async throws {
        let url = try photo("a.png")
        try FileManager.default.createDirectory(at: sidecar(url), withIntermediateDirectories: false)
        await model.open(url, as: .file(url))
        #expect(model.phase == .ready && model.isReadOnly && model.notice?.contains("can't be read") == true)
        model.change { $0.light.exposure = 1 }
        await model.flush()
        #expect(model.settings.isIdentity && exists(sidecar(url)))
    }

    @Test func anotherPhotoByTheSameNameStartsClean() async throws {
        let url = try photo("a.png")
        await model.open(url, as: .file(url))
        model.change { $0.light.exposure = 1 }
        await model.flush()
        _ = try photo("a.png", size: PixelSize(width: 300, height: 300))
        await model.open(url, as: .file(url))
        #expect(model.settings.isIdentity && !model.isReadOnly && model.notice?.contains("another photo") == true)
        #expect(exists(sidecar(url).appendingPathExtension("bak")))
    }

    @Test func aPhotoCutShortSaysSo() async throws {
        let url = try photo("a.png"), data = try Data(contentsOf: url)
        try data.prefix(data.count - 8).write(to: url)
        await model.open(url, as: .file(url))
        #expect(model.phase == .ready && model.notice?.contains("cut short") == true)
    }

    /// The folder was opened while another photo was on screen.
    @Test func editsMoveBesideThePhotoWhenItIsOpened() async throws {
        let url = try photo("a.png"), path = folder.path(percentEncoded: false), app = folder.deletingLastPathComponent().appending(path: "App-\(UUID().uuidString)")
        func make() -> EditorModel {
            EditorModel(renderer: Self.renderer, decoder: PhotoDecoder(device: TestGPU.device), store: EditStore(appData: app), exporter: PhotoExporter(renderer: Self.renderer, device: TestGPU.device, retoucher: try! Retoucher(device: TestGPU.device)),
                        folders: FolderAccess(storage: app.appending(path: "folders.plist")))
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path) }
        let first = make()
        await first.open(url, as: .file(url))
        first.change { $0.light.exposure = 1 }
        await first.flush()
        #expect(first.saveLocation == .appData && !exists(sidecar(url)))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
        let second = make()
        await second.open(url, as: .file(url))
        #expect(second.settings.light.exposure == 1 && second.saveLocation == .besidePhoto(sidecar(url)) && exists(sidecar(url)))
    }

    @Test func editsMadeWhileLeavingAPhotoAreKept() async throws {
        let a = try photo("a.png"), b = try photo("b.png")
        await model.open(a, as: .file(a))
        model.change { $0.light.contrast = 1 }
        let opening = Task { await model.open(b, as: .file(b)) }
        var last = 1.0
        while model.url == a {
            model.change { $0.light.contrast += 1 }
            if model.url == a { last = model.settings.light.contrast }
            await Task.yield()
        }
        await opening.value
        await model.open(a, as: .file(a))
        #expect(model.settings.light.contrast == last)
    }

    @Test func leavingWithEditsThatCannotBeSavedIsKnown() async throws {
        let url = try photo("a.png")
        await model.open(url, as: .file(url))
        model.change { $0.light.exposure = 1 }
        #expect(await model.flush())
        model.change { $0.light.exposure = 2 }
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path(percentEncoded: false))
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path(percentEncoded: false)) }
        #expect(await !model.flush() && model.notice != nil)
    }

    @Test func theOriginalIsKnownAfterARenameAndThroughALink() async throws {
        let url = try photo("a.png"), renamed = folder.appending(path: "b.png"), link = folder.appending(path: "link.png")
        await model.open(url, as: .file(url))
        try FileManager.default.moveItem(at: url, to: renamed)
        let bytes = try Data(contentsOf: renamed)
        await #expect(throws: ExportError.isOriginal) { try await model.export(ExportOptions(format: .png), to: renamed, replacing: true) }
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: renamed)
        await model.open(link, as: .file(link))
        for place in [renamed, link] { await #expect(throws: ExportError.isOriginal) { try await model.export(ExportOptions(format: .png), to: place, replacing: true) } }
        #expect(try Data(contentsOf: renamed) == bytes)
        // A new file by the old name isn't the photo.
        try await model.export(ExportOptions(format: .png), to: url, replacing: false)
    }

    @Test func aSecondExportIsRefusedInWords() async throws {
        let url = try photo("a.png", size: PixelSize(width: 3000, height: 2500)), other = folder.appending(path: "two.jpg")
        await model.open(url, as: .file(url))
        let first = Task { try await model.export(ExportOptions(), to: folder.appending(path: "one.jpg"), replacing: false) }
        try #require(await waits { model.exportProgress != nil })
        await #expect(throws: ExportError.busy) { try await model.export(ExportOptions(), to: other, replacing: false) }
        try await first.value
        #expect(!exists(other) && EditorModel.words(ExportError.busy) == "Another photo is still being exported. Try again when it's done.")
    }

    // MARK: Steps back

    @Test func undoInTheMiddleOfADragLeavesOneStep() async throws {
        let url = try photo("a.png")
        await model.open(url, as: .file(url))
        model.change { $0.light.exposure = 1 }
        model.beginDrag()
        for step in 1...5 { model.change { $0.light.contrast = Double(step) } }
        model.undo()
        for step in 6...20 { model.change { $0.light.contrast = Double(step) } }
        model.endDrag()
        #expect(model.settings.light.contrast == 20)
        model.undo()
        #expect(model.settings.light.contrast == 0 && model.settings.light.exposure == 1)
        model.undo()
        #expect(model.settings.isIdentity && !model.canUndo)
    }

    @Test func redoInTheMiddleOfADragLeavesOneStep() async throws {
        let url = try photo("a.png")
        await model.open(url, as: .file(url))
        model.beginDrag()
        for step in 1...5 { model.change { $0.light.contrast = Double(step) } }
        model.redo()
        for step in 6...20 { model.change { $0.light.contrast = Double(step) } }
        model.endDrag()
        model.undo()
        #expect(model.settings.isIdentity && !model.canUndo)
    }

    @Test func aDragDoesNotCarryOverToTheNextPhoto() async throws {
        let a = try photo("a.png"), b = try photo("b.png")
        await model.open(a, as: .file(a))
        model.beginDrag()
        model.change { $0.light.contrast = 10 }
        await model.open(b, as: .file(b))
        model.change { $0.light.contrast = 30 }
        #expect(model.settings.isIdentity)
        model.endDrag()
        model.change { $0.light.contrast = 5 }
        #expect(model.settings.light.contrast == 5)
    }

    @Test func resettingAHiddenSectionShowsIt() async throws {
        let url = try photo("a.png")
        await model.open(url, as: .file(url))
        model.change { $0.light.exposure = 1; $0.effects.clarity = 10 }
        model.hiddenSections = [.light, .effects]
        model.reset(.light)
        #expect(model.hiddenSections == [.effects])
        // Also when its last change is taken back in another way.
        model.undo()
        model.hiddenSections = [.light, .effects]
        model.change { $0.effects.clarity = 0 }
        #expect(model.hiddenSections == [.light])
        model.resetAll()
        #expect(model.hiddenSections.isEmpty)
    }

    // MARK: Small things

    @Test func grayIsPickedWhereThePointerIs() async throws {
        let url = folder.appending(path: "halves.png"), size = PixelSize(width: 400, height: 400)
        let context = CGContext(data: nil, width: size.width, height: size.height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(red: 0.5, green: 0.5, blue: 0.5, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 400, height: 400))
        // A warm edge. With the distortion hidden it's 20 pixels wide on screen.
        context.setFillColor(red: 0.6, green: 0.5, blue: 0.4, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 20, height: 400))
        try FixtureFiles.write(context.makeImage()!, to: url, type: .png)
        await model.open(url, as: .file(url))
        model.change { $0.optics.distortion = -100 }
        model.hiddenSections = [.optics]
        await model.pickWhite(at: CGPoint(x: 15, y: 200))
        guard case .relative(let temperature, _) = model.settings.color.whiteBalance else { Issue.record("nothing picked"); return }
        #expect(temperature < -5, "\(temperature)")
    }

    @Test func aRawIsNotDecodedAgainAfterItsFirstSave() async throws {
        let url = folder.appending(path: "a.dng")
        try FixtureFiles.bayerDNG(at: url)
        await model.open(url, as: .file(url))
        let decoded = try #require(model.photo?.source.id)
        model.change { $0.light.exposure = 1 }
        await model.flush()
        model.change { $0.light.exposure = 1.5 }
        await model.settle()
        #expect(model.photo?.source.id == decoded)
    }

    @Test func zeroHasNoMinus() async throws {
        let url = try photo("a.png")
        await model.open(url, as: .file(url))
        model.change { $0.light.exposure = 1 }
        model.change { $0.light.exposure = -0.0 }
        #expect(model.settings.light.exposure.sign == .plus && model.settings.isIdentity)
    }

    // MARK: Speed

    /// The first frame after a pause is often slow and says nothing about the rest.
    @Test func onlySeveralSlowFramesMakeTheDragCoarse() async throws {
        let url = try photo("a.png")
        await model.open(url, as: .file(url))
        await model.settle()
        func scales(_ budgets: [Double]) async -> [Double] {
            model.beginDrag()
            var scales: [Double] = []
            for (index, budget) in budgets.enumerated() {
                model.frameBudget = budget
                model.change { $0.light.exposure = Double(index + 1) / 10 + $0.light.exposure }
                await model.settle()
                scales.append(model.frame?.scale ?? 0)
            }
            model.endDrag()
            await model.settle()
            return scales
        }
        #expect(await scales([-1, 1000, -1, -1, 1000, 1000]) == [1, 1, 1, 1, 1, 1])
        #expect(await scales([-1, -1, -1, -1, -1]) == [1, 1, 1, 0.5, 0.5])
        #expect(model.frame?.scale == 1)
    }

    /// The control was still held when the next photo was opened.
    @Test func theNextPhotoIsNotDrawnCoarsely() async throws {
        let url = try photo("a.png"), next = try photo("b.png")
        await model.open(url, as: .file(url))
        await model.settle()
        model.beginDrag()
        model.frameBudget = -1
        for step in 1...4 {
            model.change { $0.light.exposure = Double(step) / 10 }
            await model.settle()
        }
        #expect(model.frame?.scale == 0.5)
        await model.open(next, as: .file(next))
        await model.settle()
        model.endDrag()
        model.change { $0.light.exposure = 1 }
        await model.settle()
        #expect(model.frame?.scale == 1)
    }

    /// Asked for with a button, on a photo that was edited before.
    @Test func anotherRawDecoderIsKept() async throws {
        let url = folder.appending(path: "raw.dng")
        try FixtureFiles.bayerDNG(at: url)
        let versions = CIRAWFilter(imageURL: url)?.supportedDecoderVersions.map(\.rawValue) ?? []
        await model.open(url, as: .file(url))
        let usual = try #require(model.photo?.decoderVersion), other = try #require(versions.last { $0 != usual && $0.hasSuffix("dng") == usual.hasSuffix("dng") })
        model.change { $0.light.exposure = 1 }
        await model.flush()
        model.use(decoder: other)
        await model.settle()
        #expect(model.photo?.decoderVersion == other)
        await model.flush()
        #expect(await model.store.peek(.file(url))?.decoder == other)
    }

    @Test func aFolderThatCannotBeRememberedIsToldOf() async throws {
        let url = try photo("a.png"), place = folder.appending(path: "folders.plist"), files = FileManager.default
        await model.open(url, as: .file(url))
        // A folder where the list should be: nothing can be written there.
        try files.createDirectory(at: place.appending(path: "x"), withIntermediateDirectories: true)
        await model.folderWasOpened(folder)
        #expect(model.notice?.contains("remember") == true, "\(model.notice ?? "nothing")")
    }

    /// A slider's step redraws the views that show something of it, not the whole window.
    @Test func viewsAreToldOnlyOfWhatTheyShow() async throws {
        let url = try photo("a.png")
        await model.open(url, as: .file(url))
        model.change { $0.light.exposure = 0.5 }
        await model.settle()
        func isTold(_ read: @escaping () -> Void, by change: () -> Void) -> Bool {
            nonisolated(unsafe) var told = false
            withObservationTracking(read) { told = true }
            change()
            return told
        }
        let model = model
        let step = { model.change { $0.light.exposure += 0.1 } }
        #expect(isTold({ _ = model.value(\.light.exposure) }, by: step))
        #expect(!isTold({ _ = model.value(\.light.contrast) }, by: step))
        #expect(!isTold({ _ = model.value(\.curve) }, by: step) && !isTold({ _ = model.isHDR }, by: step))
        #expect(!isTold({ _ = (model.canUndo, model.canRedo, model.pictureSize, model.changedSections, model.canReset) }, by: step))
        #expect(isTold({ _ = model.changedSections }, by: { model.change { $0.curve.lights = 10 } }) && model.changedSections == [.light, .curve])
        #expect(isTold({ _ = model.pictureSize }, by: { model.change { $0.geometry.quarterTurns = 1 } }) && model.pictureSize == PixelSize(width: 400, height: 600))
        #expect(isTold({ _ = model.value(\.light) }, by: { model.undo(); model.undo(); model.undo() }) && model.canRedo)
        model.resetAll()
        #expect(!model.canReset && model.changedSections.isEmpty)
    }

    // MARK: Coming back

    @Test func eachPhotoKeepsItsHistoryWhileTheAppIsOpen() async throws {
        let a = try photo("a.png"), b = try photo("b.png")
        await model.open(a, as: .file(a))
        model.change { $0.light.exposure = 1 }
        model.change { $0.light.contrast = 50 }
        model.undo()
        await model.open(b, as: .file(b))
        #expect(!model.canUndo && !model.canRedo)
        await model.open(a, as: .file(a))
        #expect(model.settings.light.exposure == 1 && model.canUndo && model.canRedo)
        model.redo()
        #expect(model.settings.light.contrast == 50)
        model.undo()
        model.undo()
        #expect(model.settings.isIdentity && !model.canUndo)
        // Changed elsewhere meanwhile, the photo has no use for the old steps.
        model.redo()
        await model.flush()
        await model.open(b, as: .file(b))
        var other = EditDocument(seed: 1)
        other.settings.light.exposure = 3
        try JSONEncoder().encode(other).write(to: sidecar(a))
        await model.open(a, as: .file(a))
        #expect(model.settings.light.exposure == 3 && !model.canUndo)
    }

    /// The disk is gone, and the switch asks for the file again.
    @Test func aRawThatIsGoneSaysSoOnce() async throws {
        let url = folder.appending(path: "a.dng")
        try FixtureFiles.bayerDNG(at: url)
        await model.open(url, as: .file(url))
        try FileManager.default.removeItem(at: url)
        for _ in 0..<500 where !model.isFileGone { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.notice != nil)
        model.notice = nil
        // Plain RAW has all of its light already.
        model.setHDR(true)
        await model.settle()
        #expect(model.notice == nil && model.isHDR)
        model.change { $0.optics.lensProfile = false }
        await model.settle()
        #expect(model.notice != nil)
        model.notice = nil
        for step in 1...3 {
            model.change { $0.light.exposure = Double(step) / 10 }
            await model.settle()
        }
        #expect(model.notice == nil)
    }


    /// Film is exposed by the light that was there, so the file is read again without what Apple does to it. Sliders moved in
    /// the meantime stay, and the last choice is the one that counts.
    @Test(.enabled(if: Sample.hasProRAW, "Run scripts/fetch-samples.sh first."))
    func aProRAWIsReadAgainForFilm() async throws {
        let url = folder.appending(path: "a.dng")
        try FileManager.default.copyItem(at: Sample.proRAW, to: url)
        await model.open(url, as: .file(url))
        #expect(model.photo?.source.encoding == .sceneApple)
        model.change { $0.film.isOn = true }
        model.change { $0.light.exposure = 0.5 }
        await model.settle()
        #expect(model.photo?.source.encoding == .sceneNeutral && model.settings.light.exposure == 0.5 && model.notice == nil)
        for isOn in [false, true, false] { model.change { $0.film.isOn = isOn } }
        await model.settle()
        #expect(model.photo?.source.encoding == .sceneApple && !model.settings.film.isOn && model.settings.light.exposure == 0.5)
    }

    /// The crystals belong to the photo: they're the same on screen, in the file, and when it's opened another day.
    @Test func theGrainIsThePhotosOwn() async throws {
        let url = try photo("a.png"), result = folder.appending(path: "result.png")
        await model.open(url, as: .file(url))
        model.change { $0.grain.isOn = true; $0.film.isOn = true }
        await model.settle()
        let shown = try #require(model.frame).read()
        try await model.export(ExportOptions(format: .png, profile: .sRGB), to: result, replacing: false)
        await model.flush()
        let again = Self.make(folder)
        again.canvasSize = PixelSize(width: 640, height: 400)
        await again.open(url, as: .file(url))
        await again.settle()
        #expect(try #require(again.frame).read().difference(from: shown) == 0)
        let file = try await Self.renderer.whole(PhotoDecoder(device: TestGPU.device).decode(result).source, EditSettings())
        #expect(file.size == shown.size && file.difference(from: shown) < 0.012)
        let other = try photo("b.png")
        await again.open(other, as: .file(other))
        again.change { $0.grain.isOn = true; $0.film.isOn = true }
        await again.settle()
        #expect(try #require(again.frame).read().difference(from: shown) > 0.02)
    }

    @Test func theHistogramSeesTheFilm() async throws {
        let url = try photo("a.png")
        await model.open(url, as: .file(url))
        await model.settle()
        let before = try #require(model.histogram)
        model.change { $0.film.isOn = true; $0.film.film = "fuji-velvia-50" }
        await model.settle()
        #expect(try #require(model.histogram) != before)
    }

    @Test func lightHoldsTheHDRSwitch() async throws {
        let url = folder.appending(path: "hdr.heic")
        try FixtureFiles.gainMapPhoto(at: url, type: .heic)
        await model.open(url, as: .file(url))
        model.setHDR(false)
        #expect(model.changedSections == [.light])
        model.reset(.light)
        #expect(model.isHDR && model.changedSections.isEmpty)
    }

    // MARK: Extremes

    /// Every slider at one end or the other, over black, sixteen times white and pure colors.
    @Test(arguments: [SourceImage.Encoding.display, .sceneNeutral, .sceneApple]) func slidersAtTheirEndsGiveColorsThatExist(encoding: SourceImage.Encoding) async throws {
        let patches: [SIMD4<Float>] = [SIMD4(0, 0, 0, 1), SIMD4(16, 16, 16, 1), SIMD4(1, 0, 0, 1), SIMD4(0, 16, 0, 1), SIMD4(0, 0, 0.001, 1), SIMD4(0.18, 0.18, 0.18, 1)]
        let photo = TestImages.source(PixelSize(width: 96, height: 32), encoding: encoding, headroom: 16, asShot: encoding == .display ? nil : WhitePoint(temperature: 5000, tint: 0),
                                      gain: encoding == .display ? { x, _ in x % 32 < 16 ? 3 : 0 } : nil) { x, _ in patches[x / 16] }
        for pattern in 0..<6 {
            var settings = EditSettings()
            for (index, item) in SliderList.all.enumerated() {
                let isHigh = [true, false, index % 2 == 0, index % 2 == 1, index % 3 == 0, index % 5 < 2][pattern]
                settings[keyPath: item.path] = isHigh ? item.range.upperBound : item.range.lowerBound
            }
            settings.color.whiteBalance = encoding == .display ? .relative(temperature: pattern % 2 == 0 ? 100 : -100, tint: pattern % 3 == 0 ? 100 : -100)
                : .kelvin(temperature: pattern % 2 == 0 ? 50000 : 2000, tint: pattern % 3 == 0 ? 150 : -150)
            for hdr in [true, false] {
                settings.hdr = hdr
                let whole = settings.normalized()
                var request = RenderRequest(settings: whole, region: CGRect(origin: .zero, size: Self.renderer.outputSize(whole, source: photo).cgSize), scale: 1)
                request.peak = 4
                let picture = try await Self.renderer.render(request, source: photo).read()
                #expect(picture.values.allSatisfy { $0.x.isFinite && $0.y.isFinite && $0.z.isFinite && $0.min() >= 0 && max($0.x, $0.y, $0.z) <= (hdr ? 4.01 : 1.001) }, "\(pattern), HDR \(hdr)")
            }
        }
    }

    // MARK: Between photos

    @Test func aSliderGrabbedBeforeThePhotoIsThereDoesNothing() async throws {
        let a = try photo("a.png"), b = try photo("b.png")
        await model.open(a, as: .file(a))
        let opening = Task { await model.open(b, as: .file(b)) }
        try #require(await waits { model.phase == .loading })
        model.beginDrag()
        await opening.value
        for step in 1...20 { model.change { $0.light.contrast = Double(step) } }
        model.endDrag()
        #expect(model.settings.isIdentity && !model.canUndo)
        model.beginDrag()
        for step in 1...20 { model.change { $0.light.contrast = Double(step) } }
        model.endDrag()
        model.undo()
        #expect(model.settings.isIdentity && !model.canUndo)
    }

    /// The screen gets brighter over a second or two after an HDR photo appears. The photo stays as it is, and so does its
    /// file.
    @Test func theHistogramIsOfThePhotoWhateverTheScreenCanShow() async throws {
        let url = folder.appending(path: "hdr.heic")
        try FixtureFiles.gainMapPhoto(at: url, type: .heic)
        await model.open(url, as: .file(url))
        await model.settle()
        let first = try #require(model.histogram)
        #expect(first.clippedHighlights == 0)
        for peak in [1.5, 2, 4, 8, 1] {
            model.displayPeak = peak
            await model.settle()
            #expect(model.frame?.peak == peak && model.histogram == first, "\(peak)")
        }
        // Zoomed in too.
        model.viewport.zoom = .scale(1)
        await model.settle()
        #expect(model.histogram == first)
        model.change { $0.light.exposure = -2 }
        await model.settle()
        let edited = try #require(model.histogram)
        #expect(edited != first)
        model.showsOriginal = true
        await model.settle()
        model.showsOriginal = false
        await model.settle()
        #expect(model.histogram == edited)
        model.undo()
        // As an ordinary photo its white is all there is.
        model.setHDR(false)
        await model.settle()
        #expect(try #require(model.histogram).clippedHighlights > 0.4)
    }

    /// Back with its disk, the photo takes what it couldn't before.
    @Test func whatFailedIsTriedAgainOnceItIsAskedForAgain() async throws {
        let url = folder.appending(path: "a.dng"), away = folder.appending(path: "away.dng")
        try FixtureFiles.bayerDNG(at: url)
        await model.open(url, as: .file(url))
        try FileManager.default.moveItem(at: url, to: away)
        model.change { $0.optics.lensProfile = false }
        await model.settle()
        #expect(model.notice != nil)
        try FileManager.default.moveItem(at: away, to: url)
        model.change { $0.optics.lensProfile = true }
        await model.settle()
        let before = try #require(model.photo?.source.id)
        model.change { $0.optics.lensProfile = false }
        await model.settle()
        #expect(model.photo?.source.id != before)
    }

    /// The eye of Light hides its HDR switch too.
    @Test func whatIsShownDecidesOnHDR() async throws {
        let url = folder.appending(path: "hdr.heic")
        try FixtureFiles.gainMapPhoto(at: url, type: .heic)
        model.displayPeak = 4
        await model.open(url, as: .file(url))
        model.setHDR(false)
        #expect(!model.isHDR && !model.isShownInHDR)
        model.hiddenSections = [.light]
        #expect(!model.isHDR && model.isShownInHDR)
        await model.settle()
        #expect(model.frame?.peak == 4)
        model.hiddenSections = []
        model.showsOriginal = true
        #expect(model.isShownInHDR)
    }

    /// The button is seen from every tab, and the eye of Light isn't.
    @Test func switchingHDRShowsLightAgain() async throws {
        let url = folder.appending(path: "hdr.heic")
        try FixtureFiles.gainMapPhoto(at: url, type: .heic)
        await model.open(url, as: .file(url))
        model.change { ($0.light.exposure, $0.color.vibrance) = (1, 20) }
        model.hiddenSections = [.light, .color]
        model.setHDR(false)
        #expect(!model.isShownInHDR && model.hiddenSections == [.color])
    }

    @Test func editsFollowTheFolder() async throws {
        let old = folder.appending(path: "Old", directoryHint: .isDirectory), new = folder.appending(path: "New", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        let url = try photo("Old/a.png"), moved = new.appending(path: "a.png", directoryHint: .notDirectory)
        await model.open(url, as: .file(url))
        model.change { $0.light.exposure = 1 }
        try FileManager.default.moveItem(at: old, to: new)
        await model.moved(to: moved)
        #expect(model.url == moved && model.canUndo)
        model.change { $0.light.contrast = 20 }
        #expect(await model.flush())
        #expect(!FileManager.default.fileExists(atPath: old.path) && FileManager.default.fileExists(atPath: moved.path + ".retusor"))
        let again = Self.make(folder)
        await again.open(moved, as: .file(moved))
        #expect(again.settings.light.exposure == 1 && again.settings.light.contrast == 20)
        // Another photo there isn't this one.
        let other = try photo("New/b.png", gray: 0.2)
        await model.moved(to: other)
        #expect(model.url == moved)
    }

    @Test func editsInsideTheAppFollowToo() async throws {
        let old = folder.appending(path: "Old", directoryHint: .isDirectory), new = folder.appending(path: "New", directoryHint: .isDirectory), files = FileManager.default
        try files.createDirectory(at: old, withIntermediateDirectories: true)
        let url = try photo("Old/a.png"), moved = new.appending(path: "a.png", directoryHint: .notDirectory)
        try files.setAttributes([.posixPermissions: 0o555], ofItemAtPath: old.path)
        defer { try? files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: new.path) }
        await model.open(url, as: .file(url))
        model.change { $0.light.exposure = 1 }
        #expect(await model.flush() && model.saveLocation == .appData)
        try files.moveItem(at: old, to: new)
        await model.moved(to: moved)
        let again = Self.make(folder)
        await again.open(moved, as: .file(moved))
        #expect(again.settings.light.exposure == 1)
    }

    // MARK: Going from photo to photo

    @Test func theThumbnailIsShownFirst() async throws {
        let url = try photo("a.png"), first = try #require(ThumbnailReader.decoded(url))
        let opening = Task { await model.open(url, as: .file(url), first: first) }
        try #require(await waits { model.phase == .loading })
        #expect(model.thumbnail?.surface === first.surface)
        await opening.value
        // The preview in the file would only have held things up.
        #expect(model.phase == .ready && model.preview == nil)
        await model.settle()
        #expect(model.frame != nil)
    }

    @Test func aLateThumbnailIsStillOfUse() async throws {
        let a = try photo("a.png"), b = try photo("b.png"), picture = try #require(ThumbnailReader.decoded(a))
        let opening = Task { await model.open(a, as: .file(a), after: .milliseconds(100)) }
        try #require(await waits { model.phase == .loading })
        model.show(picture, of: .file(b))
        #expect(model.thumbnail == nil)
        model.show(picture, of: .file(a))
        #expect(model.thumbnail?.surface === picture.surface)
        await opening.value
    }

    @Test func photosPassedByAreNotDecoded() async throws {
        let urls = try (0..<5).map { try photo("\($0).png", size: PixelSize(width: 2000, height: 1500)) }
        var opened: [Task<Void, Never>] = []
        for url in urls {
            opened.append(Task { await model.open(url, as: .file(url), first: ThumbnailReader.decoded(url), after: .milliseconds(150)) })
            try await Task.sleep(for: .milliseconds(50))
        }
        for task in opened { await task.value }
        #expect(model.phase == .ready && model.url == urls[4])
        #expect(await model.decoder.decodes == 1)
        // Also when they come so close that they're waiting for the decoder already.
        let again = urls.map { url in Task { await model.open(url, as: .file(url)) } }
        for task in again { await task.value }
        #expect(await model.decoder.decodes <= 4 && model.phase == .ready)
    }

    @Test func editsAreSavedWhileStepping() async throws {
        let a = try photo("a.png"), b = try photo("b.png")
        await model.open(a, as: .file(a))
        model.change { $0.light.exposure = 1 }
        await model.open(b, as: .file(b), after: .milliseconds(150))
        #expect(exists(sidecar(a)))
    }

    @Test func aDeletedPhotoStaysOnScreen() async throws {
        let url = try photo("a.png"), data = try Data(contentsOf: url)
        await model.open(url, as: .file(url))
        model.change { $0.light.exposure = 1 }
        await model.flush()
        try FileManager.default.removeItem(at: url)
        try FileManager.default.removeItem(at: sidecar(url))
        for _ in 0..<200 where !model.isFileGone { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.isFileGone && model.phase == .ready && model.notice != nil)
        model.change { $0.light.contrast = 30 }
        #expect(await model.flush() && model.saveLocation == .appData && !exists(sidecar(url)))
        let out = folder.appending(path: "out.jpg")
        try await model.export(ExportOptions(), to: out, replacing: false)
        #expect(exists(out))
        // Back again, as after a disk was connected.
        try data.write(to: url)
        await model.lookForFile()
        #expect(!model.isFileGone && model.settings.light.contrast == 30 && model.saveLocation == .besidePhoto(sidecar(url)) && exists(sidecar(url)))
    }

    /// With a film a ProRAW is read another way, which takes the file. Without it, what's on screen is written.
    @Test(.enabled(if: Sample.hasProRAW)) func aProRAWThatIsGoneIsStillExported() async throws {
        let url = folder.appending(path: "a.dng"), out = folder.appending(path: "out.jpg")
        try FileManager.default.copyItem(at: Sample.proRAW, to: url)
        await model.open(url, as: .file(url))
        await model.settle()
        try FileManager.default.removeItem(at: url)
        await model.lookForFile()
        model.choose(film: "kodak-portra-400")
        await model.settle()
        try await model.export(ExportOptions(longSide: 500), to: out, replacing: true)
        #expect(exists(out))
    }

    /// The file is written with the decoder that's chosen, not with the one that's still on screen.
    @Test(.enabled(if: Sample.hasRAW)) func aRAWIsReadAgainForItsFile() async throws {
        let url = folder.appending(path: "a.dng")
        try FileManager.default.copyItem(at: Sample.raw, to: url)
        await model.open(url, as: .file(url))
        await model.settle()
        let shown = try #require(model.photo).source.id
        model.use(decoder: "7")
        let read = try #require(model.photoForFile(model.settings)), written = try await read()
        #expect(written.source.id != shown)
    }

    @Test func stepsHaveNames() async throws {
        let url = try photo("a.png")
        await model.open(url, as: .file(url))
        #expect(model.undoStep == nil && model.redoStep == nil)
        model.change { $0.light.exposure = 1 }
        #expect(model.undoStep == "Light" && model.redoStep == nil)
        model.change { $0.film.isOn = true; $0.effects.texture = 10 }
        #expect(model.undoStep == "Edits")
        model.undo()
        #expect(model.undoStep == "Light" && model.redoStep == "Edits")
        // In the middle of a drag, that's what would be taken back.
        model.beginDrag()
        model.change { $0.detail.sharpenAmount = 30 }
        #expect(model.undoStep == "Detail" && model.redoStep == nil)
        model.endDrag()
        #expect(model.undoStep == "Detail")
    }

    /// Chosen in the menu it stays, and a slider that seems to do nothing would be a riddle.
    @Test func aChangeEndsLookingAtTheOriginal() async throws {
        let url = try photo("a.png")
        await model.open(url, as: .file(url))
        model.showsOriginal = true
        model.change { $0.light.exposure = 2 }
        #expect(!model.showsOriginal && model.shownSettings.light.exposure == 2)
    }

    /// The system's picker gives a photo without the library behind it.
    @Test func aPickedPhotoAsksForAccessToBeSaved() async throws {
        let url = try photo("a.png")
        await model.open(url, as: .photos("one"))
        #expect(!model.needsAccessToSave)
        model.change { $0.light.exposure = 1 }
        #expect(model.needsAccessToSave && !model.canSaveToPhotos)
        model.askForAccessToSave()
        #expect(model.noticeAction == .allowAccess && model.notice != nil)
        await model.open(url, as: .photos("unnamed a.png"))
        model.change { $0.light.exposure = 1 }
        #expect(!model.needsAccessToSave)
    }

    /// Reopened under its sheet, it may be missing just then.
    @Test func exportWithNoPhotoSaysSo() async throws {
        await #expect(throws: (any Error).self) { try await model.export(ExportOptions(), to: folder.appending(path: "none.jpg"), replacing: true) }
    }

    /// A disk that was pulled out is connected again, under another name.
    @Test func aPhotoBackInAnotherPlaceIsFollowed() async throws {
        let old = folder.appending(path: "Card", directoryHint: .isDirectory), new = folder.appending(path: "Card 1", directoryHint: .isDirectory), away = folder.appending(path: "Away")
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        let url = try photo("Card/a.png"), there = new.appending(path: "a.png", directoryHint: .notDirectory)
        await model.open(url, as: .file(url))
        model.change { $0.light.exposure = 1 }
        await model.flush()
        try FileManager.default.moveItem(at: old, to: away)
        await model.lookForFile()
        #expect(model.isFileGone)
        model.change { $0.light.contrast = 30 }
        #expect(await model.flush() && model.saveLocation == .appData)
        try FileManager.default.moveItem(at: away, to: new)
        await model.folderMoved(from: old, to: new)
        #expect(!model.isFileGone && model.notice == nil && model.url == there && model.saveLocation == .besidePhoto(sidecar(there)))
        let again = Self.make(folder)
        await again.open(there, as: .file(there))
        #expect(again.settings.light.exposure == 1 && again.settings.light.contrast == 30)
        // What's in no folder that moved stays.
        await model.folderMoved(from: folder.appending(path: "Card"), to: old)
        #expect(model.url == there)
    }

    /// Two cards, and a photo on each by the same name.
    @Test func editsOfAnotherCardAreLeftForIt() async throws {
        let files = FileManager.default, dcim = folder.appending(path: "Card", directoryHint: .isDirectory), first = folder.appending(path: "First"), second = folder.appending(path: "Second")
        try files.createDirectory(at: dcim, withIntermediateDirectories: true)
        let url = try photo("Card/IMG_0001.png", gray: 0.2, size: PixelSize(width: 400, height: 300))
        await model.open(url, as: .file(url))
        model.change { $0.light.contrast = 40 }
        await model.flush()
        try files.moveItem(at: dcim, to: second)
        // The other one is edited while it's pulled out.
        try files.createDirectory(at: dcim, withIntermediateDirectories: true)
        _ = try photo("Card/IMG_0001.png", gray: 0.7)
        let one = Self.make(folder)
        await one.open(url, as: .file(url))
        try files.moveItem(at: dcim, to: first)
        await one.lookForFile()
        one.change { $0.light.exposure = 1 }
        await one.flush()
        try files.moveItem(at: second, to: dcim)
        let two = Self.make(folder)
        await two.open(url, as: .file(url))
        #expect(two.settings.light.contrast == 40 && two.settings.light.exposure == 0 && two.notice == nil)
        #expect(try files.contentsOfDirectory(atPath: dcim.path).sorted() == ["IMG_0001.png", "IMG_0001.png.retusor"])
        two.change { $0.light.shadows = 10 }
        await two.flush()
        // And the first one again.
        try files.moveItem(at: dcim, to: second)
        try files.moveItem(at: first, to: dcim)
        let last = Self.make(folder)
        await last.open(url, as: .file(url))
        #expect(last.settings.light.exposure == 1 && last.settings.light.contrast == 0 && last.saveLocation == .besidePhoto(sidecar(url)))
    }

    @Test func theSameFileBackIsNotReadAgain() async throws {
        let url = try photo("a.png"), away = folder.appending(path: "away.png")
        await model.open(url, as: .file(url))
        let before = try #require(model.photo).source.id
        try FileManager.default.moveItem(at: url, to: away)
        for _ in 0..<500 where !model.isFileGone { try await Task.sleep(for: .milliseconds(10)) }
        model.change { $0.light.exposure = 1 }
        await model.flush()
        #expect(model.saveLocation == .appData)
        try FileManager.default.moveItem(at: away, to: url)
        await model.lookForFile()
        #expect(!model.isFileGone && model.notice == nil && model.photo?.source.id == before && model.canUndo)
        #expect(model.saveLocation == .besidePhoto(sidecar(url)) && exists(sidecar(url)))
    }

    @Test func aReplacedPhotoIsReadAgain() async throws {
        let url = try photo("a.png", gray: 0.2)
        await model.open(url, as: .file(url))
        model.change { $0.light.contrast = 10 }
        let before = try #require(model.photo).source.id
        let brighter = try photo("b.png", gray: 0.8)
        _ = try FileManager.default.replaceItemAt(url, withItemAt: brighter)
        for _ in 0..<300 where model.photo?.source.id == before || model.phase != .ready { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.photo?.source.id != before && !model.isFileGone && model.settings.light.contrast == 10)
        #expect(try #require(model.photo).source.average(around: CGPoint(x: 100, y: 100), radius: 2)!.x > 0.3)
        // Ours is to write beside it, never into it.
        #expect(await model.flush() && exists(sidecar(url)))
    }

    @Test func whatWasChangedIsKnownOnLeaving() async throws {
        let url = try photo("a.png")
        await model.open(url, as: .file(url))
        #expect(model.changedPicture() == nil)
        model.change { $0.light.exposure = 1 }
        let changed = try #require(model.changedPicture())
        #expect(changed.id == .file(url) && changed.document.settings.light.exposure == 1 && changed.photo?.source.id == model.photo?.source.id)
        // Told once.
        #expect(model.changedPicture() == nil)
        model.resetAll()
        #expect(model.changedPicture()?.document.settings.isIdentity == true)
    }
}
