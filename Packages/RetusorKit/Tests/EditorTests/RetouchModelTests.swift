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
@testable import Retouch

/// Holds strokes back until it's opened.
actor Gate {
    private var isOpen = true
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private(set) var arrivals = 0
    func close() { isOpen = false }
    func open() { isOpen = true; waiting.forEach { $0.resume() }; waiting = [] }
    func pass() async { arrivals += 1; if !isOpen { await withCheckedContinuation { waiting.append($0) } } }
}

/// Dark gray with a white spot around 100, 100.
func spottedPhoto(at url: URL) {
    let context = CGContext(data: nil, width: 600, height: 400, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    context.setFillColor(CGColor(srgbRed: 0.2, green: 0.2, blue: 0.2, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: 600, height: 400))
    context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
    context.fillEllipse(in: CGRect(x: 90, y: 290, width: 20, height: 20))
    let file = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(file, context.makeImage()!, nil)
    CGImageDestinationFinalize(file)
}

@MainActor @Suite(.serialized) struct RetouchModelTests {
    private static let renderer = try! Renderer(device: TestGPU.device)
    private nonisolated static let proRAW = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../../../Samples/iphone12pro-proraw.dng").standardizedFileURL
    private let folder: URL
    private let store: EditStore
    private let retoucher: Retoucher
    private let model: EditorModel
    private let gate = Gate()
    private let spot = RetouchStroke(id: 1, points: [CGPoint(x: 100, y: 100)], diameter: 40, hardness: 100), other = RetouchStroke(id: 2, points: [CGPoint(x: 300, y: 200)], diameter: 40, hardness: 100)

    init() async throws {
        folder = try FixtureFiles.folder()
        store = EditStore(appData: folder.appending(path: "App"))
        retoucher = try Retoucher(device: TestGPU.device)
        model = EditorModel(renderer: Self.renderer, decoder: PhotoDecoder(device: TestGPU.device), store: store, exporter: PhotoExporter(renderer: Self.renderer, device: TestGPU.device, retoucher: retoucher),
                            folders: FolderAccess(storage: folder.appending(path: "folders.plist")))
        model.canvasSize = PixelSize(width: 600, height: 400)
        await retoucher.hold { [gate] _ in await gate.pass() }
    }

    private func open(_ name: String = "a.png") async -> URL {
        let url = folder.appending(path: name)
        if !FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) { spottedPhoto(at: url) }
        await model.open(url, as: .file(url))
        return url
    }

    private func paint(_ stroke: RetouchStroke) { model.change { $0.retouch.strokes.append(stroke) } }
    private func light(_ frame: RenderedFrame?) -> Float { frame.map { $0.read()[100, 100].x } ?? -1 }
    private var shown: Float { light(model.frame) }

    @Test func paintingUndoingAndLookingAtTheOriginal() async throws {
        _ = await open()
        await model.settle()
        #expect(shown > 0.9)
        paint(spot)
        #expect(model.strokesInWork == [1])
        await model.settle()
        #expect(shown < 0.1 && model.strokesInWork.isEmpty)
        model.showsOriginal = true
        await model.settle()
        #expect(shown > 0.9 && model.strokesInWork.isEmpty)
        model.showsOriginal = false
        await model.settle()
        #expect(shown < 0.1)
        model.hiddenSections = [.retouch]
        await model.settle()
        #expect(shown > 0.9)
        model.hiddenSections = []
        model.undo()
        await model.settle()
        #expect(shown > 0.9)
        model.redo()
        await model.settle()
        #expect(shown < 0.1 && model.strokesInWork.isEmpty)
        #expect(await model.decoder.decodes == 1)
        #expect(await retoucher.counts.healed == 1)
    }

    @Test func slidersGoOnWhileAStrokeIsWorkedOut() async throws {
        _ = await open()
        await model.settle()
        await gate.close()
        paint(spot)
        let before = model.renders
        for step in 1...5 {
            model.change { $0.light.exposure = Double(step) * 0.01 }
            try await Task.sleep(for: .milliseconds(30))
        }
        #expect(model.renders >= before + 3)
        #expect(model.strokesInWork == [1] && shown > 0.9)
        // Another stroke, and the first taken away before it's there.
        paint(other)
        model.change { $0.retouch.strokes.removeFirst() }
        await gate.open()
        await model.settle()
        #expect(shown > 0.9 && model.strokesInWork.isEmpty && model.settings.retouch.strokes == [other])
    }

    @Test func undoneBeforeItIsThere() async throws {
        _ = await open()
        // One that stays, as without any the photo itself is shown.
        paint(other)
        await model.settle()
        var lowest: Float = 1
        model.onFrame = { frame, _ in lowest = min(lowest, frame.read()[100, 100].x) }
        await gate.close()
        paint(spot)
        while await gate.arrivals < 2 { await Task.yield() }
        model.undo()
        await gate.open()
        await model.settle()
        #expect(lowest > 0.9)
        model.redo()
        await model.settle()
        #expect(shown < 0.1)
        #expect(await retoucher.counts.healed == 2)
    }

    @Test func aStrokeThatFailsIsToldOfOnce() async throws {
        _ = await open()
        await model.settle()
        let tries = OSAllocatedUnfairLock(initialState: 0)
        await retoucher.hold { _ in if tries.withLock({ $0 += 1; return $0 }) == 1 { throw EngineError.allocation } }
        paint(spot)
        await model.settle()
        #expect(model.notice?.hasPrefix("A spot couldn't be restored.") == true && model.strokesInWork.isEmpty && shown > 0.9)
        model.notice = nil
        model.change { $0.light.exposure = 0.01 }
        await model.settle()
        #expect(model.notice == nil && shown > 0.9)
        #expect(await retoucher.counts.searched == 1)
        paint(other)
        await model.settle()
        #expect(model.notice == nil && model.strokesInWork.isEmpty && shown < 0.1)
    }

    @Test func onToTheNextPhotoAndBack() async throws {
        let first = await open("a.png")
        await gate.close()
        paint(spot)
        paint(other)
        let next = folder.appending(path: "b.png")
        spottedPhoto(at: next)
        let opening = Task { await model.open(next, as: .file(next)) }
        await opening.value
        await gate.open()
        await model.settle()
        #expect(shown > 0.9 && model.settings.isIdentity && model.strokesInWork.isEmpty)
        var brightest: Float = 0
        model.onFrame = { frame, _ in brightest = max(brightest, frame.read()[100, 100].x) }
        await model.open(first, as: .file(first))
        await model.settle()
        // Never without its strokes.
        #expect(brightest < 0.1 && shown < 0.1 && model.settings.retouch.strokes == [spot, other])
    }

    @Test func aStrokeIsDoneOnceItIsOnScreen() async throws {
        _ = await open()
        await model.settle()
        var wasInWork: [Bool] = []
        model.onFrame = { [model] _, source in if source.untouched != nil { wasInWork.append(model.strokesInWork == [1]) } }
        paint(spot)
        await model.settle()
        #expect(wasInWork.first == true && model.strokesInWork.isEmpty)
    }

    /// Found once, they're in the file, also in the steps that can be brought back.
    @Test func sourcesAreSavedAndNotLookedForAgain() async throws {
        let url = await open()
        paint(spot)
        await model.settle()
        model.undo()
        model.redo()
        await model.settle()
        let sources = try #require(model.settings.retouch.strokes.first?.sources)
        #expect(await model.flush())
        #expect(await store.peek(.file(url))?.settings.retouch.strokes.first?.sources == sources)
        _ = await open("b.png")
        await model.open(url, as: .file(url))
        await model.settle()
        #expect(model.canUndo && model.settings.retouch.strokes.first?.sources == sources && shown < 0.1)
        #expect(await retoucher.counts.searched == 1)
    }

    @Test func aStrokeWithNothingAroundItSaysSo() async throws {
        let url = await open()
        await model.settle()
        paint(RetouchStroke(id: 1, points: [CGPoint(x: 300, y: 200)], diameter: 2000, hardness: 100))
        await model.settle()
        #expect(model.notice == "There's nothing left around this stroke to restore it from. Paint a smaller part at a time." && model.strokesInWork.isEmpty && shown > 0.9)
        _ = await open("b.png")
        await model.open(url, as: .file(url))
        await model.settle()
        #expect(model.notice == nil)
    }

    @Test func filesAndThumbnailsHaveTheStrokes() async throws {
        _ = await open()
        await gate.close()
        paint(spot)
        let exporting = Task { [model, folder] in
            try await model.export(ExportOptions(format: .png), to: folder.appending(path: "out.png"), replacing: true)
            try await model.export(ExportOptions(format: .png, longSide: 300), to: folder.appending(path: "small.png"), replacing: true)
        }
        // Asked for while the stroke is still being worked out.
        try await Task.sleep(for: .milliseconds(50))
        await gate.open()
        try await exporting.value
        let decoder = PhotoDecoder(device: TestGPU.device)
        #expect(try await decoder.decode(folder.appending(path: "out.png")).source.pixel(100, 100).x < 0.1)
        #expect(try await decoder.decode(folder.appending(path: "small.png")).source.pixel(50, 50).x < 0.1)
        await model.settle()
        let thumbnails = EditedThumbnails(renderer: try Renderer(device: TestGPU.device), decoder: decoder, retoucher: retoucher), changed = try #require(model.changedPicture())
        let photo = try #require(changed.photo)
        let picture = try #require(await thumbnails.picture(photo, changed.document)), surface = picture.surface
        surface.lock(options: .readOnly, seed: nil)
        let at = surface.height / 4 * surface.bytesPerRow + surface.width / 6 * 4, green = surface.baseAddress.assumingMemoryBound(to: UInt8.self)[at + 1]
        surface.unlock(options: .readOnly, seed: nil)
        #expect(green < 80)
        #expect(await retoucher.counts.healed == 1)
    }

    @Test(.enabled(if: FileManager.default.fileExists(atPath: proRAW.path(percentEncoded: false)), "Run scripts/fetch-samples.sh first."))
    func proRawKeepsItsSourcesOnFilm() async throws {
        let raw = folder.appending(path: "raw.dng")
        try FileManager.default.copyItem(at: Self.proRAW, to: raw)
        await model.open(raw, as: .file(raw))
        await model.settle()
        paint(RetouchStroke(id: 1, points: [CGPoint(x: 1950, y: 3260)], diameter: 124, hardness: 70))
        await model.settle()
        var without = 0
        model.onFrame = { _, source in if source.untouched == nil { without += 1 } }
        for isOn in [true, false, true] {
            model.change { $0.film.isOn = isOn }
            await model.settle()
        }
        #expect(without == 0)
        #expect(await retoucher.counts.searched == 1)
        #expect(await model.decoder.decodes == 2)
    }

    @Test func theEyedropperReadsWhatIsShown() async throws {
        let url = folder.appending(path: "tinted.png")
        // Reddish, with a bluish spot.
        let context = CGContext(data: nil, width: 600, height: 400, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(CGColor(srgbRed: 0.6, green: 0.5, blue: 0.4, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 600, height: 400))
        context.setFillColor(CGColor(srgbRed: 0.4, green: 0.5, blue: 0.6, alpha: 1))
        context.fillEllipse(in: CGRect(x: 90, y: 290, width: 20, height: 20))
        let file = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(file, context.makeImage()!, nil)
        CGImageDestinationFinalize(file)
        await model.open(url, as: .file(url))
        await model.pickWhite(at: CGPoint(x: 400, y: 300))
        let ofTheRest = model.settings.color.whiteBalance
        await model.pickWhite(at: CGPoint(x: 100, y: 100))
        let ofTheSpot = model.settings.color.whiteBalance
        #expect(ofTheSpot != ofTheRest)
        paint(spot)
        await model.settle()
        await model.pickWhite(at: CGPoint(x: 100, y: 100))
        let healed = WhiteBalanceScale(model.settings.color.whiteBalance, asShot: nil), rest = WhiteBalanceScale(ofTheRest, asShot: nil), bluish = WhiteBalanceScale(ofTheSpot, asShot: nil)
        #expect(abs(healed.temperature - rest.temperature) < 0.1 * abs(bluish.temperature - rest.temperature))
    }

    @Test func copiedStrokesAreWorkedOutAnew() async throws {
        _ = await open()
        paint(spot)
        await model.settle()
        let copy = try #require(model.copy([.light, .retouch]))
        _ = await open("b.png")
        model.change { $0.light.contrast = 30 }
        model.hiddenSections = [.light]
        model.apply(copy)
        #expect(model.settings.light.contrast == 0 && model.settings.retouch.strokes.count == 1 && model.hiddenSections.isEmpty)
        await model.settle()
        #expect(shown < 0.1)
        #expect(await retoucher.counts.searched == 2)
        model.undo()
        #expect(model.settings.light.contrast == 30 && model.settings.retouch.strokes.isEmpty)
    }

    // MARK: Strokes that take long

    @Test func aPhotoOpensThoughAStrokeTakesLong() async throws {
        let first = await open("a.png")
        await gate.close()
        model.change { $0.retouch.strokes = [spot] }
        _ = await open("b.png")
        let start = ContinuousClock.now
        await model.open(first, as: .file(first))
        #expect(model.phase == .ready && ContinuousClock.now - start < .seconds(1.5) && model.strokesInWork == [1])
        await gate.open()
        await model.settle()
        #expect(shown < 0.1 && model.strokesInWork.isEmpty)
    }

    @Test func anUndoneStrokeHoldsUpNothing() async throws {
        _ = await open()
        await retoucher.hold { [gate, spot] stroke in if stroke.points == spot.points { await gate.pass() } }
        await gate.close()
        paint(spot)
        while await gate.arrivals == 0 { try await Task.sleep(for: .milliseconds(5)) }
        model.undo()
        paint(other)
        for _ in 0..<200 where !model.strokesInWork.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.strokesInWork.isEmpty && model.settings.retouch.strokes == [other])
        await gate.open()
        await model.settle()
    }

    @Test func anExportCanBeCancelledWhileAStrokeIsWorkedOut() async throws {
        _ = await open()
        await gate.close()
        paint(spot)
        let exporting = Task { [model, folder] in try await model.export(ExportOptions(format: .png), to: folder.appending(path: "out.png"), replacing: true) }
        try await Task.sleep(for: .milliseconds(50))
        let start = ContinuousClock.now
        exporting.cancel()
        await #expect(throws: CancellationError.self) { try await exporting.value }
        #expect(ContinuousClock.now - start < .milliseconds(500) && model.exportProgress == nil)
        await gate.open()
        await model.settle()
    }

    /// Painting over it would need a number above the largest.
    @Test func aHostileNumberIsLeftOut() async throws {
        let url = folder.appending(path: "a.png")
        spottedPhoto(at: url)
        try Data(#"{"format": 5, "engine": 1, "seed": 1, "settings": {"retouch": {"strokes": [{"id": 9223372036854775807, "path": "1000 1000", "diameter": 40, "hardness": 75}, {"id": -9223372036854775808, "path": "1000 1000", "diameter": 40, "hardness": 75}]}}}"#.utf8)
            .write(to: URL(filePath: url.path(percentEncoded: false) + ".retusor"))
        await model.open(url, as: .file(url))
        #expect(model.phase == .ready && model.settings.retouch.strokes.isEmpty && model.settings.retouch.nextID == 1)
    }
}
