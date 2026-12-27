import CoreGraphics
import Decode
import Edits
import Engine
import Export
import Foundation
import Library
import Retouch
import TestSupport
import Testing
@testable import Editor

/// On a 600 × 400 photo shown pixel for pixel in the middle of a 640 × 400 canvas, 20 pixels from its left.
@MainActor @Suite struct CropToolTests {
    private static let renderer = try! Renderer(device: TestGPU.device)
    private let model: EditorModel
    private let tool: CropTool

    init() async throws {
        let folder = try FixtureFiles.folder(), url = folder.appending(path: "a.png")
        try FixtureFiles.flat(at: url, type: .png, size: PixelSize(width: 600, height: 400), color: CGColor(gray: 0.5, alpha: 1), space: CGColorSpace.sRGB)
        model = EditorModel(renderer: Self.renderer, decoder: PhotoDecoder(device: TestGPU.device), store: EditStore(appData: folder.appending(path: "App")),
                            exporter: PhotoExporter(renderer: Self.renderer, device: TestGPU.device, retoucher: try! Retoucher(device: TestGPU.device)), folders: FolderAccess(storage: folder.appending(path: "folders.plist")))
        model.canvasSize = PixelSize(width: 640, height: 400)
        tool = CropTool(model: model)
        await model.open(url, as: .file(url))
        tool.open()
    }

    private var geometry: GeometrySettings { model.settings.geometry }

    private func drag(_ start: CGPoint, _ end: CGPoint, symmetric: Bool = false, keepsShape: Bool = false) -> Bool {
        guard tool.press(at: start, reach: 10) else { return false }
        tool.drag(to: CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2), symmetric: symmetric, keepsShape: keepsShape)
        tool.drag(to: end, symmetric: symmetric, keepsShape: keepsShape)
        tool.release()
        return true
    }

    private func expect(_ crop: CGRect?, _ expected: CGRect, _ tolerance: Double = 1e-6, at place: SourceLocation = #_sourceLocation) throws {
        let crop = try #require(crop, sourceLocation: place)
        #expect(abs(crop.minX - expected.minX) < tolerance && abs(crop.minY - expected.minY) < tolerance
            && abs(crop.maxX - expected.maxX) < tolerance && abs(crop.maxY - expected.maxY) < tolerance, "\(crop)", sourceLocation: place)
    }

    @Test func openShowsTheWholePhotoAndCloseTheCrop() throws {
        #expect(drag(CGPoint(x: 620, y: 400), CGPoint(x: 320, y: 200)))
        #expect(model.pictureSize == PixelSize(width: 600, height: 400))
        #expect(tool.frame == CGRect(x: 20, y: 0, width: 300, height: 200))
        tool.close()
        #expect(model.pictureSize == PixelSize(width: 300, height: 200) && !tool.isOpen)
        try expect(geometry.crop, CGRect(x: 0, y: 0, width: 0.5, height: 0.5))
    }

    @Test func oneDragIsOneStepBack() throws {
        #expect(drag(CGPoint(x: 20, y: 200), CGPoint(x: 170, y: 200)))
        try expect(geometry.crop, CGRect(x: 0.25, y: 0, width: 0.75, height: 1))
        model.undo()
        #expect(geometry.crop == nil && !model.canUndo)
    }

    @Test func pressesOutsideTheFrameAreNotForTheTool() {
        #expect(drag(CGPoint(x: 620, y: 400), CGPoint(x: 320, y: 200)))
        #expect(!tool.press(at: CGPoint(x: 500, y: 300), reach: 10))
        #expect(tool.handle(at: CGPoint(x: 326, y: 205), reach: 10) == .bottomRight)
        #expect(tool.handle(at: CGPoint(x: 170, y: 100), reach: 10) == .inside)
        #expect(tool.handle(at: CGPoint(x: 323, y: 100), reach: 10) == .right)
    }

    @Test func aPressWithoutADragChangesNothing() {
        #expect(tool.press(at: CGPoint(x: 300, y: 200), reach: 10))
        tool.release()
        #expect(geometry.crop == nil && !model.canUndo)
    }

    @Test func draggingWhatCannotMoveChangesNothing() {
        #expect(drag(CGPoint(x: 300, y: 200), CGPoint(x: 340, y: 240)))
        #expect(geometry.crop == nil && !model.canUndo)
    }

    @Test func turningLeavesNoMinusZero() {
        tool.turn(clockwise: true)
        tool.flip(horizontally: true)
        #expect([geometry.angle, geometry.vertical, geometry.horizontal].allSatisfy { $0.sign == .plus })
    }

    @Test func shiftKeepsTheShapeAndOptionTheCenter() throws {
        #expect(drag(CGPoint(x: 620, y: 400), CGPoint(x: 320, y: 390), keepsShape: true))
        try expect(geometry.crop, CGRect(x: 0, y: 0, width: 0.975, height: 0.975))
        model.undo()
        #expect(drag(CGPoint(x: 620, y: 200), CGPoint(x: 470, y: 200), symmetric: true))
        try expect(geometry.crop, CGRect(x: 0.25, y: 0, width: 0.5, height: 1))
    }

    @Test func aChosenShapeIsAsLargeAsItGetsAndHoldsWhileDragging() throws {
        tool.choose(.ratio(width: 1, height: 1))
        try expect(tool.frame, CGRect(x: 120, y: 0, width: 400, height: 400), 0.05)
        #expect(geometry.crop == nil)
        #expect(drag(CGPoint(x: 520, y: 400), CGPoint(x: 420, y: 300)))
        try expect(geometry.crop, CGRect(x: 1.0 / 6, y: 0, width: 0.5, height: 0.75), 1e-3)
    }

    @Test func anotherShapeKeepsThePlaceAndTheArea() throws {
        #expect(drag(CGPoint(x: 620, y: 400), CGPoint(x: 220, y: 200)))
        tool.choose(.ratio(width: 1, height: 4))
        try expect(geometry.crop, CGRect(x: 50.0 / 600, y: 0, width: 100.0 / 600, height: 1))
        // As large as it was, not smaller with every change of mind.
        tool.choose(.ratio(width: 1, height: 1))
        try expect(geometry.crop, CGRect(x: 0, y: 100.0 / 400, width: 200.0 / 600, height: 0.5))
        let before = geometry.crop
        tool.choose(.free)
        #expect(geometry.crop == before && geometry.aspect == .free)
    }

    @Test func turnedAndMirroredShapesTurnToo() {
        tool.choose(.ratio(width: 3, height: 2))
        tool.turn(clockwise: true)
        #expect(geometry.quarterTurns == 1 && geometry.aspect == .ratio(width: 2, height: 3) && model.pictureSize == PixelSize(width: 400, height: 600))
        tool.flip(horizontally: true)
        #expect(geometry.flippedHorizontally)
        tool.swapSides()
        #expect(geometry.aspect == .ratio(width: 3, height: 2))
    }

    @Test func cancelTakesBackTheGeometryAndNothingElse() {
        #expect(drag(CGPoint(x: 620, y: 400), CGPoint(x: 320, y: 200)))
        model.change { $0.light.exposure = 1 }
        tool.turn(clockwise: false)
        tool.cancel()
        #expect(geometry == GeometrySettings() && model.settings.light.exposure == 1 && !tool.isOpen && !model.showsWholeFrame)
        model.undo()
        #expect(geometry.quarterTurns == 3)
    }

    @Test func twoGuidesAlongLeaningWallsStandThemUpright() throws {
        tool.drawsGuides = true
        #expect(drag(CGPoint(x: 160, y: 380), CGPoint(x: 200, y: 20)) && drag(CGPoint(x: 480, y: 380), CGPoint(x: 440, y: 20)))
        #expect(geometry.guides.count == 2 && geometry.vertical != 0 && geometry.crop == nil)
        for line in tool.guides { #expect(abs(line.start.x - line.end.x) < 1) }
        // One step back for each line.
        model.undo()
        #expect(geometry.guides.count == 1)
        tool.removeGuides()
        #expect(geometry.guides.isEmpty && geometry.vertical == 0 && geometry.angle == 0)
    }

    @Test func aFifthGuideAndATinyOneAreNotTaken() {
        tool.drawsGuides = true
        #expect(drag(CGPoint(x: 100, y: 100), CGPoint(x: 101, y: 101)))
        #expect(geometry.guides.isEmpty && !model.canUndo)
        for x in stride(from: 100.0, through: 500, by: 80) { _ = drag(CGPoint(x: x, y: 300), CGPoint(x: x, y: 100)) }
        #expect(geometry.guides.count == GeometrySettings.maximumGuides)
    }

    @Test func shapesHaveNames() {
        #expect(CropAspect.free.title == "Free" && CropAspect.original.title == "Original")
        #expect(CropAspect.ratio(width: 16, height: 9).title == "16:9" && CropAspect.ratio(width: 2.39, height: 1).title == "2.39:1")
        #expect(CropAspect.presets.count == 8)
    }

    /// Before the photo is there, there's no crop to go back to, and another photo's is of no use.
    @Test func cancelNeverBringsAnotherPhotosCrop() async throws {
        let folder = try FixtureFiles.folder(), url = folder.appending(path: "b.png")
        try FixtureFiles.flat(at: url, type: .png, size: PixelSize(width: 600, height: 400), color: CGColor(gray: 0.5, alpha: 1), space: CGColorSpace.sRGB)
        #expect(drag(CGPoint(x: 620, y: 400), CGPoint(x: 320, y: 200)))
        await model.open(url, as: .file(url))
        tool.cancel()
        #expect(geometry == GeometrySettings() && !tool.isOpen)

        tool.open()
        model.change { $0.geometry.angle = 3 }
        tool.close()
        await model.flush()
        let opening = Task { await model.open(url, as: .file(url)) }
        try #require(await waits { model.phase == .loading })
        tool.open()
        await opening.value
        tool.cancel()
        #expect(geometry.angle == 3)
    }

    @Test func aFreeShapeStartsFromTheOneThatIsThere() throws {
        tool.choose(.ratio(width: 1, height: 1))
        tool.choose(.free)
        try expect(tool.frame, CGRect(x: 120, y: 0, width: 400, height: 400), 0.05)
        tool.choose(.original)
        tool.choose(.free)
        #expect(tool.frame.map { abs($0.width / $0.height - 1.5) < 0.01 } == true)
        // With nothing but a tilt, the crop goes on following the angle.
        model.change { $0.geometry = GeometrySettings(); $0.geometry.angle = 5 }
        tool.choose(.free)
        #expect(geometry.crop == nil)
    }
}
