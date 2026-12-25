import CoreGraphics
import Decode
import Edits
import Engine
import Export
import Foundation
import Library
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
                    exporter: PhotoExporter(renderer: renderer, device: TestGPU.device), folders: FolderAccess(storage: folder.appending(path: "folders.plist")))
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
        while model.phase != .loading { await Task.yield() }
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
        let url = try photo("a.png"), newer = Data(#"{"format":3}"#.utf8)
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
}
