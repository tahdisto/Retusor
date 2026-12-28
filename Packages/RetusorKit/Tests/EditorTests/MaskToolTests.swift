import CoreGraphics
import Decode
import Edits
import Engine
import Export
import Foundation
import Library
import Retouch
@testable import Subjects
import TestSupport
import Testing
@testable import Editor

/// On a 600 × 400 photo shown pixel for pixel in the middle of a 640 × 400 canvas, 20 pixels from its left.
@MainActor @Suite struct MaskToolTests {
    private static let renderer = try! Renderer(device: TestGPU.device)
    private static let unit = 10_000 / 600.0
    private let model: EditorModel
    private let tool: MaskTool
    private let url: URL

    init() async throws {
        let folder = try FixtureFiles.folder()
        url = folder.appending(path: "a.png")
        try FixtureFiles.flat(at: url, type: .png, size: PixelSize(width: 600, height: 400), color: CGColor(gray: 0.5, alpha: 1), space: CGColorSpace.sRGB)
        model = try EditorModel(renderer: Self.renderer, decoder: PhotoDecoder(device: TestGPU.device), store: EditStore(appData: folder.appending(path: "App")),
                            exporter: PhotoExporter(renderer: Self.renderer, device: TestGPU.device, retoucher: Retoucher(device: TestGPU.device)), folders: FolderAccess(storage: folder.appending(path: "folders.plist")))
        model.canvasSize = PixelSize(width: 640, height: 400)
        tool = MaskTool(model: model, finder: SubjectFinder())
        tool.pixelsPerPoint = 2
        tool.brush.size = 10
        await model.open(url, as: .file(url))
        tool.open()
    }

    private var strokes: [MaskStroke] { tool.masks.last?.strokes ?? [] }

    @discardableResult private func paint(_ places: [(Double, Double)], straight: Bool = false, option: Bool = false) -> Bool {
        guard tool.press(at: CGPoint(x: places[0].0, y: places[0].1), reach: 24, isStraight: straight, swapsBrush: option) else { return false }
        for place in places.dropFirst() { tool.drag(to: CGPoint(x: place.0, y: place.1), isStraight: straight) }
        tool.release()
        return true
    }

    /// On the canvas, of a point in units.
    private func seen(_ point: CGPoint) -> CGPoint { CGPoint(x: point.x / Self.unit + 20, y: point.y / Self.unit) }
    private func isNear(_ a: CGPoint, _ b: CGPoint, _ tolerance: Double = 0.05) -> Bool { hypot(a.x - b.x, a.y - b.y) <= tolerance }
    private func place(_ part: MaskHandles.Part) throws -> CGPoint { try #require(tool.handles?.all.first { $0.part == part }?.place) }

    private func other(_ name: String = "b.png") throws -> URL {
        let other = url.deletingLastPathComponent().appending(path: name)
        try FixtureFiles.flat(at: other, type: .png, size: PixelSize(width: 600, height: 400), color: CGColor(gray: 0.5, alpha: 1), space: CGColorSpace.sRGB)
        return other
    }

    /// The left or the right half of a photo.
    private nonisolated static func half(_ kind: FoundMask.Kind, id: Int, isLeft: Bool = true) -> Found {
        let weights = (0..<60 * 40).map { ($0 % 60 < 30) == isLeft ? UInt8(255) : 0 }
        return Found(id: id, mask: FoundMask(kind: kind, size: PixelSize(width: 60, height: 40), weights: weights)!, bounds: CGRect(x: isLeft ? 0 : 5000, y: 0, width: 5000, height: 6667))
    }

    /// In the middle of a picture's height.
    private func alpha(_ picture: CGImage, _ across: Double) -> UInt8 {
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(picture.cropping(to: CGRect(x: Int(Double(picture.width) * across), y: picture.height / 2, width: 1, height: 1))!, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return pixel[3]
    }

    // MARK: Adding

    @Test func eachKindIsAdded() throws {
        #expect(tool.masks.isEmpty && tool.canAdd && tool.selected == nil && tool.handles == nil)
        tool.addBrush()
        #expect(tool.masks.count == 1 && tool.masks[0].shape == .none && tool.selected == 1 && tool.handles == nil && tool.rows[0].name == "Brush 1")
        tool.addLinear()
        #expect(tool.selected == 2 && tool.rows[1].name == "Linear 2")
        #expect(try isNear(place(.full), CGPoint(x: 320, y: 400.0 / 6)) && isNear(place(.empty), CGPoint(x: 320, y: 200)) && isNear(place(.middle), CGPoint(x: 320, y: 400.0 / 3)))
        tool.addRadial()
        #expect(tool.selected == 3 && tool.rows[2].name == "Radial 3")
        #expect(try isNear(place(.center), CGPoint(x: 320, y: 200)) && isNear(place(.right), CGPoint(x: 470, y: 200)) && isNear(place(.bottom), CGPoint(x: 320, y: 300)))
        model.undo()
        #expect(tool.masks.count == 2 && tool.selected == nil)
        for _ in 0..<6 { tool.addBrush() }
        #expect(tool.masks.count == 8 && !tool.canAdd)
        tool.addBrush(); tool.addLinear(); tool.addRadial(); tool.duplicate(1); tool.addSubject()
        #expect(tool.masks.count == 8 && tool.finding == .idle)
    }

    @Test func whatTheListDoes() {
        tool.addLinear()
        tool.change { $0.exposure = 1 }
        tool.duplicate(1)
        #expect(tool.masks.map(\.id) == [1, 2] && tool.selected == 2 && tool.masks[1].shape == tool.masks[0].shape && tool.masks[1].changes.exposure == 1)
        tool.invert(2)
        tool.setOn(1, false)
        #expect(tool.masks[1].isInverted && !tool.masks[0].isInverted && !tool.masks[0].isOn && tool.masks[1].isOn)
        tool.delete(2)
        #expect(tool.masks.map(\.id) == [1] && tool.selected == nil && !tool.deleteSelected())
        tool.selected = 1
        #expect(tool.deleteSelected() && tool.masks.isEmpty)
        // Each of them was a step, and selecting none.
        for _ in 0..<6 { model.undo() }
        #expect(tool.masks.map(\.id) == [1] && tool.masks[0].changes.exposure == 0)
        model.undo()
        #expect(tool.masks.isEmpty && !model.canUndo)
    }

    /// Zoomed in, a new gradient is where one looks.
    @Test func gradientsBeginInWhatIsOnScreen() throws {
        model.viewport.magnify(by: 4, at: CGPoint(x: 600, y: 380), canvas: model.canvasSize, output: model.pictureSize)
        tool.addRadial()
        for part in [MaskHandles.Part.center, .left, .right, .top, .bottom] {
            let place = try place(part)
            #expect(CGRect(x: 0, y: 0, width: 640, height: 400).contains(place), "\(part): \(place)")
        }
    }

    /// A view of the list isn't drawn again at every step of a stroke or a slider.
    @Test func theListIsToldOnlyOfItself() throws {
        final class Told: @unchecked Sendable { var isTrue = false }
        func told(_ body: () -> Void) -> Bool {
            let told = Told()
            withObservationTracking { _ = (tool.rows, tool.selected, tool.canAdd, tool.feather) } onChange: { told.isTrue = true }
            body()
            return told.isTrue
        }
        tool.addRadial()
        #expect(tool.rows == [MaskTool.Row(id: 1, name: "Radial 1", kind: .radial, isOn: true, isInverted: false)] && tool.feather == 50)
        _ = tool.press(at: CGPoint(x: 60, y: 60), reach: 24)
        #expect(!told { tool.drag(to: CGPoint(x: 100, y: 60)); tool.drag(to: CGPoint(x: 150, y: 60)) })
        tool.release()
        #expect(!told { tool.change { $0.exposure = 1 } })
        #expect(told { tool.setFeather(80) } && tool.feather == 80)
        #expect(told { tool.invert(1) } && tool.rows[0].isInverted)
        #expect(told { tool.setOn(1, false) } && !tool.rows[0].isOn)
        #expect(told { tool.addBrush() } && tool.rows.map(\.kind) == [.radial, .brush] && tool.feather == nil)
        #expect(told { tool.selected = 1 } && tool.value(\.exposure) == 1)
        tool.selected = nil
        #expect(tool.value(\.exposure) == 0)
    }

    /// By VoiceOver, for one.
    @Test func handlesCanBeMovedWithoutTheMouse() throws {
        tool.addRadial()
        tool.move(.center, by: CGSize(width: 40, height: -20))
        #expect(try isNear(place(.center), CGPoint(x: 360, y: 180)) && isNear(place(.right), CGPoint(x: 510, y: 180)))
        tool.adjust(.right, up: true)
        #expect(try isNear(place(.right), CGPoint(x: 530, y: 180)) && isNear(place(.left), CGPoint(x: 190, y: 180)))
        tool.adjust(.top, up: false)
        #expect(try isNear(place(.top), CGPoint(x: 360, y: 100)))
        tool.adjust(.angle, up: true)
        guard case .radial(let ellipse) = tool.masks[0].shape else { Issue.record("Not an ellipse"); return }
        #expect(abs(ellipse.angle - 5) < 0.01)
        for _ in 0..<4 { model.undo() }
        #expect(try isNear(place(.center), CGPoint(x: 320, y: 200)))
        tool.addLinear()
        tool.adjust(.empty, up: true)
        #expect(try isNear(place(.empty), CGPoint(x: 320, y: 220)) && isNear(place(.full), CGPoint(x: 320, y: 400.0 / 6)))
        tool.adjust(.middle, up: false)
        #expect(try isNear(place(.empty), CGPoint(x: 320, y: 200)) && isNear(place(.full), CGPoint(x: 320, y: 400.0 / 6 - 20)))
    }

    @Test func theHandleUnderThePointerIsKnown() throws {
        tool.addRadial()
        tool.hover(at: CGPoint(x: 330, y: 205), reach: 24)
        #expect(tool.hovered == .center)
        tool.hover(at: CGPoint(x: 100, y: 50), reach: 24)
        #expect(tool.hovered == nil && tool.outline(at: CGPoint(x: 100, y: 50)) != nil)
        tool.hover(at: CGPoint(x: 330, y: 205), reach: 24)
        tool.hover(at: nil, reach: 24)
        #expect(tool.hovered == nil)
        // The one that's dragged is it wherever the pointer is.
        _ = tool.press(at: try place(.right), reach: 24)
        tool.drag(to: CGPoint(x: 500, y: 300))
        #expect(tool.hovered == .right)
        tool.release()
        tool.selected = nil
        #expect(tool.hovered == nil && tool.outline(at: CGPoint(x: 100, y: 50)) == nil)
    }

    // MARK: Painting

    @Test func theEraserIsKnownBeforeItsPressedAndStaysTheSameUntilItsLetGoOf() {
        tool.addBrush()
        #expect(!tool.erases(swapsBrush: false) && tool.erases(swapsBrush: true))
        tool.brush.isErasing = true
        #expect(tool.erases(swapsBrush: false) && !tool.erases(swapsBrush: true))
        _ = tool.press(at: CGPoint(x: 300, y: 200), reach: 24, swapsBrush: true)
        #expect(!tool.erases(swapsBrush: false) && !tool.erases(swapsBrush: true))
        tool.release()
        #expect(tool.erases(swapsBrush: false))
    }

    @Test func aStrokeIsOneStep() throws {
        #expect(!paint([(120, 100)]))
        tool.addBrush()
        #expect(tool.press(at: CGPoint(x: 120, y: 100), reach: 24))
        // Seen while it's painted.
        #expect(strokes.count == 1 && tool.isPainting)
        tool.drag(to: CGPoint(x: 220, y: 100)); tool.drag(to: CGPoint(x: 220, y: 200))
        #expect(strokes.count == 1 && strokes[0].points.count > 2)
        tool.release()
        let stroke = try #require(strokes.first)
        #expect(strokes.count == 1 && !tool.isPainting && !stroke.isErasing && stroke.hardness == tool.brush.hardness && abs(stroke.diameter - 20 * Self.unit) < 0.1)
        #expect(stroke.points.count == 3 && zip(stroke.points, [(120.0, 100.0), (220, 100), (220, 200)]).allSatisfy { isNear(seen($0), CGPoint(x: $1.0, y: $1.1)) }, "\(stroke.points)")
        model.undo()
        #expect(tool.masks.count == 1 && strokes.isEmpty)
        model.redo()
        #expect(strokes == [stroke])
        // A drag of a handle and of a slider too.
        tool.addLinear()
        let before = tool.masks[1]
        #expect(tool.press(at: try place(.empty), reach: 24))
        for y in stride(from: 210.0, through: 300, by: 10) { tool.drag(to: CGPoint(x: 320, y: y)) }
        tool.release()
        #expect(tool.masks[1] != before && tool.masks[1].strokes.isEmpty)
        model.undo()
        #expect(tool.masks[1] == before)
        model.beginDrag()
        for value in 1...5 { tool.change { $0.contrast = Double(value) } }
        model.endDrag()
        #expect(tool.masks[1].changes.contrast == 5)
        model.undo()
        #expect(tool.masks[1] == before)
    }

    @Test func theEraserAndOption() {
        tool.addBrush()
        paint([(100, 100), (200, 100)])
        paint([(100, 100), (200, 100)], option: true)
        tool.brush.isErasing = true
        paint([(100, 100), (200, 100)])
        paint([(100, 100), (200, 100)], option: true)
        #expect(strokes.map(\.isErasing) == [false, true, true, false])
    }

    @Test func shiftDrawsAStraightLine() {
        tool.addBrush()
        paint([(100, 100), (160, 130), (120, 180), (300, 250)], straight: true)
        #expect(strokes[0].points.count == 2 && isNear(seen(strokes[0].points[1]), CGPoint(x: 300, y: 250)))
        // And a click with Shift goes on from there.
        paint([(300, 100)], straight: true)
        #expect(strokes[1].points.count == 2 && isNear(seen(strokes[1].points[0]), CGPoint(x: 300, y: 250)) && isNear(seen(strokes[1].points[1]), CGPoint(x: 300, y: 100)))
    }

    @Test func pressesGoToTheHandleFirst() throws {
        tool.addLinear()
        let end = try place(.empty)
        #expect(paint([(end.x + 20, end.y), (end.x + 20, end.y + 50)]) && strokes.isEmpty)
        // The handle doesn't jump to the pointer.
        #expect(try isNear(place(.empty), CGPoint(x: end.x, y: end.y + 50)))
        #expect(paint([(end.x + 60, end.y), (end.x + 90, end.y)]) && strokes.count == 1)
        #expect(try isNear(place(.empty), CGPoint(x: end.x, y: end.y + 50)))
        // Beside the photo, the photo itself is what's moved.
        #expect(!tool.press(at: CGPoint(x: 5, y: 390), reach: 24))
    }

    @Test func aStrokeAndADragCanBeTakenBack() throws {
        #expect(!tool.cancel())
        tool.addRadial()
        let before = tool.masks
        #expect(tool.press(at: CGPoint(x: 100, y: 50), reach: 24))
        tool.drag(to: CGPoint(x: 200, y: 50))
        #expect(tool.cancel() && tool.masks == before && !tool.isPainting)
        #expect(tool.press(at: try place(.right), reach: 24))
        tool.drag(to: CGPoint(x: 500, y: 200))
        #expect(tool.masks != before && tool.cancel() && tool.masks == before && !tool.cancel())
        tool.drag(to: CGPoint(x: 300, y: 50))
        tool.release()
        model.undo()
        #expect(tool.masks.isEmpty && !model.canUndo)
    }

    /// With ⌘Z in the middle of one.
    @Test func aStepBackEndsAStroke() {
        tool.addBrush()
        paint([(100, 100), (200, 100)])
        _ = tool.press(at: CGPoint(x: 100, y: 200), reach: 24)
        tool.drag(to: CGPoint(x: 200, y: 200))
        model.undo()
        #expect(strokes.count == 1)
        tool.drag(to: CGPoint(x: 250, y: 200))
        #expect(strokes.count == 1 && !tool.isPainting)
        tool.release()
        tool.change { $0.exposure = 1 }
        tool.change { $0.exposure = 2 }
        model.undo()
        #expect(tool.masks[0].changes.exposure == 1 && strokes.count == 1)
    }

    @Test func leavingKeepsWhatWasPainted() async throws {
        tool.addBrush()
        _ = tool.press(at: CGPoint(x: 100, y: 100), reach: 24)
        tool.drag(to: CGPoint(x: 200, y: 100))
        tool.close()
        #expect(strokes.count == 1 && !tool.isPainting)
        tool.open()
        // As one left it, after cropping for one.
        #expect(tool.selected == 1)
        _ = tool.press(at: CGPoint(x: 100, y: 200), reach: 24)
        tool.drag(to: CGPoint(x: 200, y: 200))
        #expect(model.changedPicture()?.document.settings.masks.masks.first?.strokes.count == 2)
        let other = try other()
        await model.open(other, as: .file(other))
        #expect(!tool.isPainting && tool.masks.isEmpty && tool.selected == nil && tool.isOpen)
        tool.drag(to: CGPoint(x: 300, y: 200))
        tool.release()
        #expect(tool.masks.isEmpty)
        await model.open(url, as: .file(url))
        #expect(strokes.count == 2 && tool.selected == nil && model.canUndo)
        model.undo()
        #expect(strokes.count == 1)
    }

    @Test func undoTakesTheSelectionAlong() {
        tool.addBrush()
        paint([(100, 100), (200, 100)])
        model.undo(); model.undo()
        #expect(tool.masks.isEmpty && tool.selected == nil && !model.canUndo)
        tool.change { $0.exposure = 1 }
        #expect(!paint([(100, 100)]) && !tool.deleteSelected() && !model.canUndo && model.canRedo)
        model.redo()
        #expect(tool.masks.count == 1 && paint([(100, 100)]))
    }

    @Test func aPhotoThatIsViewOnlyIsLeftAlone() {
        tool.addRadial()
        model.isReadOnly = true
        #expect(!tool.canAdd && !tool.press(at: CGPoint(x: 320, y: 200), reach: 24) && !tool.deleteSelected())
        tool.addBrush(); tool.duplicate(1); tool.invert(1); tool.delete(1)
        #expect(tool.masks.count == 1 && !tool.masks[0].isInverted)
    }

    // MARK: The wash

    @Test func theOriginalHasNoWash() {
        #expect(model.overlay == nil)
        tool.addRadial()
        #expect(model.overlay == .mask(1))
        model.showsOriginal = true
        #expect(model.overlay == nil && tool.handles == nil && !tool.press(at: CGPoint(x: 320, y: 200), reach: 24))
        model.showsOriginal = false
        tool.change { $0.exposure = 1 }
        #expect(model.overlay == nil)
        // Painted or dragged, it's seen where it is.
        _ = tool.press(at: CGPoint(x: 100, y: 50), reach: 24)
        #expect(model.overlay == .mask(1) && tool.handles == nil)
        tool.release()
        _ = tool.press(at: CGPoint(x: 320, y: 200), reach: 24)
        #expect(model.overlay == .mask(1) && tool.handles != nil)
        tool.release()
        #expect(model.overlay == nil)
        tool.showsMask = true
        model.showsClippedHighlights = true
        #expect(model.overlay == .mask(1))
        model.peek = .sharpenMask
        #expect(model.overlay == .sharpenMask)
        model.peek = nil
        tool.selected = nil
        #expect(model.overlay == .clipping(highlights: true, shadows: false))
        tool.selected = 1
        tool.close()
        #expect(model.overlay == .clipping(highlights: true, shadows: false) && tool.handles == nil)
    }

    /// Of a change of the tool alone too.
    @Test func thePictureFollows() async throws {
        func red() async throws -> Float {
            await model.settle()
            let picture = try #require(model.frame).read()
            return picture[picture.size.width / 2, picture.size.height / 2].x
        }
        tool.addRadial()
        tool.change { $0.contrast = 1 }
        let plain = try await red()
        tool.showsMask = true
        let washed = try await red()
        #expect(washed > plain + 0.05)
        tool.selected = nil
        let deselected = try await red()
        #expect(abs(deselected - plain) < 0.001)
        tool.selected = 1
        #expect(try await red() == washed)
        tool.close()
        #expect(try await red() == plain)
    }

    // MARK: Finding

    @Test func aLateAnswerIsDropped() async throws {
        let gate = Gate()
        await gate.close()
        tool.find = { kind, _ in await gate.pass(); return [Self.half(kind, id: 0)] }
        tool.addSubject()
        #expect(tool.finding == .searching)
        #expect(await waits { await gate.arrivals == 1 })
        let other = try other()
        await model.open(other, as: .file(other))
        #expect(tool.finding == .idle)
        // One asked for here is another matter.
        tool.find = { kind, _ in [Self.half(kind, id: 0, isLeft: false)] }
        tool.addSubject()
        #expect(await waits { tool.finding == .idle })
        #expect(tool.masks.count == 1)
        await gate.open()
        for _ in 0..<50 { await Task.yield() }
        try await Task.sleep(for: .milliseconds(50))
        #expect(tool.masks.count == 1 && tool.masks[0].shape == .found(Self.half(.subject, id: 0, isLeft: false).mask))
        await model.open(url, as: .file(url))
        #expect(tool.masks.isEmpty && !model.canUndo)
        // Nor does one arrive once the tab was left.
        await gate.close()
        tool.find = { kind, _ in await gate.pass(); return [Self.half(kind, id: 0)] }
        tool.addSubject()
        #expect(await waits { await gate.arrivals == 2 })
        tool.close()
        await gate.open()
        try await Task.sleep(for: .milliseconds(50))
        #expect(tool.masks.isEmpty && tool.finding == .idle)
    }

    @Test func whatIsFoundInOnePhotoStaysOutOfTheNext() async throws {
        let gate = Gate()
        await gate.close()
        tool.find = { kind, _ in await gate.pass(); return [Self.half(kind, id: 0)] }
        tool.addSubject()
        #expect(await waits { await gate.arrivals == 1 })
        let other = try other()
        await model.open(other, as: .file(other))
        await gate.open()
        try await Task.sleep(for: .milliseconds(100))
        #expect(tool.masks.isEmpty && tool.finding == .idle && !model.canUndo)
    }

    /// By the arrow keys, with the button still down.
    @Test func aPressLeftOverFromTheLastPhotoHoldsUpNothing() async throws {
        tool.addBrush()
        #expect(tool.press(at: CGPoint(x: 100, y: 100), reach: 24))
        tool.drag(to: CGPoint(x: 150, y: 100))
        let other = try other()
        await model.open(other, as: .file(other))
        tool.drag(to: CGPoint(x: 200, y: 100))
        tool.release()
        #expect(tool.masks.isEmpty)
        model.change { $0.light.exposure = 1 }
        #expect(model.settings.light.exposure == 1)
        tool.addBrush()
        #expect(tool.masks.count == 1)
    }

    /// It comes once the hand is lifted, as a step of its own.
    @Test func whatIsFoundWaitsForTheStrokeToEnd() async throws {
        let gate = Gate()
        await gate.close()
        tool.find = { kind, _ in await gate.pass(); return kind == .subject ? [Self.half(kind, id: 0)] : [Self.half(kind, id: 0), Self.half(kind, id: 1, isLeft: false)] }
        tool.addBrush()
        for (count, look) in [(1, tool.addSubject), (2, tool.addPeople)] {
            look()
            #expect(await waits { await gate.arrivals == count })
            tool.selected = 1
            #expect(tool.press(at: CGPoint(x: 100, y: 100), reach: 24))
            tool.drag(to: CGPoint(x: 150, y: 100))
            await gate.open()
            try await Task.sleep(for: .milliseconds(150))
            #expect(tool.isPainting && tool.finding == .searching && tool.masks.count == count)
            for x in stride(from: 200.0, through: 500, by: 50) { tool.drag(to: CGPoint(x: x, y: 100)) }
            tool.release()
            #expect(try #require(tool.masks[0].strokes.last?.points.last).x > 470 * Self.unit)
            #expect(await waits { tool.finding != .searching })
            await gate.close()
        }
        #expect(tool.masks.count == 2 && tool.masks[0].strokes.count == 2 && tool.masks[1].strokes.isEmpty)
        guard case .choosing(let found) = tool.finding else { return #expect(Bool(false), "Nobody to choose") }
        #expect(found.count == 2)
    }

    @Test func nothingFoundIsSaid() async throws {
        tool.find = { _, _ in [] }
        tool.addSubject()
        #expect(await waits { tool.finding == .nothing(.subject) })
        #expect(tool.masks.isEmpty && !model.canUndo)
        tool.addPeople()
        #expect(tool.finding == .searching)
        #expect(await waits { tool.finding == .nothing(.people) })
        tool.addBrush()
        #expect(tool.finding == .idle)
        struct Broken: Error {}
        tool.find = { _, _ in throw Broken() }
        tool.addSubject()
        #expect(await waits { tool.finding == .idle })
        #expect(model.notice?.hasPrefix("The photo couldn't be searched.") == true && tool.masks.count == 1)
    }

    @Test func oneAloneIsTakenAtOnce() async throws {
        tool.find = { _, _ in [Self.half(.person(0), id: 0)] }
        tool.addPeople()
        #expect(await waits { !tool.masks.isEmpty })
        #expect(tool.finding == .idle && tool.selected == 1 && tool.rows[0].name == "Person 1")
        model.undo()
        #expect(tool.masks.isEmpty && !model.canUndo)
        let three = [Self.half(.person(0), id: 0), Self.half(.person(1), id: 1, isLeft: false), Found(id: 2, mask: Self.half(.people, id: 2).mask, bounds: CGRect(x: 0, y: 0, width: 10_000, height: 6667))]
        tool.find = { _, _ in three }
        tool.addPeople()
        #expect(await waits { tool.finding == .choosing(three) })
        #expect(tool.masks.isEmpty)
        // Each to be recognized by: the photo where it is, and nothing around it.
        #expect(Set(tool.cutouts.keys) == [0, 1, 2] && tool.cutouts.values.allSatisfy { max($0.width, $0.height) <= 256 })
        #expect(try #require(tool.cutouts[2]).width > 0 && alpha(tool.cutouts[2]!, 0.25) == 255 && alpha(tool.cutouts[2]!, 0.95) == 0)
        tool.choose([])
        #expect(tool.finding == .idle && tool.masks.isEmpty)
        tool.addPeople()
        #expect(await waits { tool.finding == .choosing(three) })
        tool.choose([0, 1])
        #expect(await waits { !tool.masks.isEmpty })
        guard case .found(let mask) = tool.masks[0].shape else { Issue.record("Not a found one"); return }
        #expect(mask.kind == .people && mask.weights()?.allSatisfy { $0 == 255 } == true && tool.finding == .idle && tool.rows[0].name == "People 1" && tool.masks.count == 1)
        tool.addPeople()
        #expect(await waits { tool.finding == .choosing(three) })
        tool.choose([1])
        #expect(await waits { tool.masks.count == 2 })
        #expect(tool.masks[1].shape == .found(three[1].mask))
    }

    /// Whatever was done to it, but without the spots that were taken away.
    @Test func thePhotoItselfIsSearched() async throws {
        let seen = Seen(), spotted = url.deletingLastPathComponent().appending(path: "spot.png")
        spottedPhoto(at: spotted)
        await model.open(spotted, as: .file(spotted))
        tool.find = { _, picture in await seen.note(picture); return [] }
        tool.addSubject()
        #expect(await waits { tool.finding == .nothing(.subject) })
        var last = await seen.last
        #expect(last.size == PixelSize(width: 600, height: 400) && last.spot > 250 && abs(last.beside - 51) < 2, "\(last)")
        model.change {
            $0.light.exposure = -5
            $0.geometry.crop = CGRect(x: 0.5, y: 0.5, width: 0.25, height: 0.25)
            $0.geometry.quarterTurns = 1
            $0.retouch.strokes = [RetouchStroke(id: 1, points: [CGPoint(x: 100, y: 100)], diameter: 40, hardness: 100)]
        }
        await model.settle()
        tool.addPeople()
        #expect(await waits { tool.finding == .nothing(.people) })
        last = await seen.last
        #expect(last.size == PixelSize(width: 600, height: 400) && abs(last.spot - 51) < 3 && abs(last.beside - 51) < 2, "\(last)")
        let large = url.deletingLastPathComponent().appending(path: "large.png")
        try FixtureFiles.flat(at: large, type: .png, size: PixelSize(width: 3000, height: 4000), color: CGColor(gray: 0.5, alpha: 1), space: CGColorSpace.sRGB)
        await model.open(large, as: .file(large))
        tool.addSubject()
        #expect(await waits { tool.finding == .nothing(.subject) })
        #expect(await seen.last.size == PixelSize(width: 1536, height: 2048))
    }

    private actor Seen {
        var last = (size: PixelSize(width: 0, height: 0), spot: 0.0, beside: 0.0)
        func note(_ picture: CGImage) { last = (PixelSize(width: picture.width, height: picture.height), gray(picture, 100, 100), gray(picture, 300, 200)) }

        private func gray(_ picture: CGImage, _ x: Int, _ y: Int) -> Double {
            var pixel = [UInt8](repeating: 0, count: 4)
            let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            context.draw(picture.cropping(to: CGRect(x: x, y: y, width: 1, height: 1))!, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return Double(pixel[0])
        }
    }

    // MARK: All of it

    @Test func aThousandRandomSteps() async throws {
        // The same numbers every time.
        var dice: UInt64 = 11
        func number(_ range: ClosedRange<Double>) -> Double {
            dice = dice &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return range.lowerBound + Double(dice >> 33) / Double(1 << 31) * (range.upperBound - range.lowerBound)
        }
        func spot() -> CGPoint { CGPoint(x: number(-20...660), y: number(-20...420)) }
        func any() -> Int { tool.masks.isEmpty ? 1 : tool.masks[Int(number(0...Double(tool.masks.count) - 0.01))].id }
        let first = model.settings
        var most = 0
        for step in 0..<1000 {
            switch Int(number(0...19.99)) {
            case 0: tool.addBrush()
            case 1: tool.addLinear()
            case 2: tool.addRadial()
            case 3, 4, 5:
                // On a handle, when there is one.
                let handle = tool.handles.map { $0.all[Int(number(0...Double($0.all.count) - 0.01))].place }
                if tool.press(at: number(0...1) < 0.5 ? handle ?? spot() : spot(), reach: 24, isStraight: number(0...1) < 0.3) {
                    for _ in 0..<3 { tool.drag(to: spot(), isStraight: number(0...1) < 0.3) }
                }
                if number(0...1) < 0.9 { tool.release() }
            case 6: tool.cancel()
            case 7, 8: model.undo()
            case 9: model.redo()
            case 10: tool.delete(any())
            case 11: tool.invert(any())
            case 12: tool.duplicate(any())
            case 13: tool.setOn(any(), number(0...1) < 0.5)
            case 14: tool.change { $0.exposure = number(-5...5) }
            case 15:
                let corner = CGPoint(x: number(0...0.5), y: number(0...0.5))
                model.change { $0.geometry.crop = CGRect(x: corner.x, y: corner.y, width: 0.4, height: 0.4); $0.geometry.angle = number(-10...10); $0.geometry.vertical = number(-100...100); $0.optics.distortion = number(-100...100) }
            case 16: model.viewport.magnify(by: number(0.5...2), at: spot(), canvas: model.canvasSize, output: model.pictureSize)
            case 17: tool.selected = any()
            case 18: tool.showsMask.toggle()
            default:
                tool.close()
                tool.open()
            }
            most = max(most, tool.masks.count)
            let settings = model.settings, ids = tool.masks.map(\.id)
            #expect(settings == settings.normalized() && Set(ids).count == ids.count && ids.count <= 8, "step \(step)")
            #expect(tool.selected.map(ids.contains) ?? true, "step \(step)")
            if let handles = tool.handles { #expect(handles.all.allSatisfy { $0.place.x.isFinite && $0.place.y.isFinite }, "step \(step)") }
        }
        tool.release()
        #expect(most > 4)
        while model.canUndo { model.undo() }
        #expect(model.settings == first)
    }

    /// The eraser is for the mask at hand. A new one, or a new day, begins with painting.
    @Test func theEraserIsPutDown() throws {
        tool.brush.size = 80
        tool.brush.isErasing = true
        #expect(try JSONDecoder().decode(MaskTool.Brush.self, from: JSONEncoder().encode(tool.brush)).isErasing == false)
        #expect(try JSONDecoder().decode(MaskTool.Brush.self, from: JSONEncoder().encode(tool.brush)).size == 80)
        tool.addBrush()
        #expect(!tool.brush.isErasing && tool.brush.size == 80)
    }
}
