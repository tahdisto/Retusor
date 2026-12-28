import CoreGraphics
import Decode
import Edits
import Engine
import Export
import Foundation
import Library
import TestSupport
import Testing
@testable import Editor
@testable import Retouch

/// On a 600 × 400 photo shown pixel for pixel in the middle of a 640 × 400 canvas, 20 pixels from its left.
@MainActor @Suite struct RetouchToolTests {
    private static let renderer = try! Renderer(device: TestGPU.device)
    private let model: EditorModel
    private let tool: RetouchTool
    private let url: URL

    init() async throws {
        let folder = try FixtureFiles.folder()
        url = folder.appending(path: "a.png")
        try FixtureFiles.flat(at: url, type: .png, size: PixelSize(width: 600, height: 400), color: CGColor(gray: 0.5, alpha: 1), space: CGColorSpace.sRGB)
        model = try EditorModel(renderer: Self.renderer, decoder: PhotoDecoder(device: TestGPU.device), store: EditStore(appData: folder.appending(path: "App")),
                            exporter: PhotoExporter(renderer: Self.renderer, device: TestGPU.device, retoucher: Retoucher(device: TestGPU.device)), folders: FolderAccess(storage: folder.appending(path: "folders.plist")))
        model.canvasSize = PixelSize(width: 640, height: 400)
        tool = RetouchTool(model: model)
        tool.pixelsPerPoint = 2
        tool.brush.size = 10
        await model.open(url, as: .file(url))
        tool.open()
    }

    private var strokes: [RetouchStroke] { model.settings.retouch.strokes }

    private func click(_ x: Double, _ y: Double, shift: Bool = false) {
        guard tool.press(at: CGPoint(x: x, y: y), reach: 24, isStraight: shift) else { return }
        tool.release()
        tool.hover(at: CGPoint(x: -999, y: -999), reach: 24)
    }

    private func paint(_ places: [(Double, Double)], shift: Bool = false) {
        guard tool.press(at: CGPoint(x: places[0].0, y: places[0].1), reach: 24, isStraight: shift) else { return }
        for place in places.dropFirst() { tool.drag(to: CGPoint(x: place.0, y: place.1), isStraight: shift) }
        tool.release()
        tool.hover(at: CGPoint(x: -999, y: -999), reach: 24)
    }

    @Test func aClickIsOnePointAndOneStepBack() {
        click(120, 100)
        #expect(strokes == [RetouchStroke(id: 1, points: [CGPoint(x: 100, y: 100)], diameter: 20, hardness: 75)])
        model.undo()
        #expect(strokes.isEmpty && !model.canUndo && tool.marks.isEmpty)
        model.redo()
        #expect(strokes.count == 1)
    }

    /// Whatever was done before, every stroke in the picture has its mark, and views are told when marks change.
    @Test func marksAreNeverLost() async throws {
        final class Told: @unchecked Sendable { var isTrue = false }
        // The same numbers every time.
        var dice: UInt64 = 7
        func number(_ range: ClosedRange<Double>) -> Double {
            dice = dice &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return range.lowerBound + Double(dice >> 33) / Double(1 << 31) * (range.upperBound - range.lowerBound)
        }
        func spot() -> CGPoint { CGPoint(x: number(0...640), y: number(0...400)) }
        for step in 0..<150 {
            let before = tool.marks, told = Told()
            withObservationTracking { _ = tool.marks } onChange: { told.isTrue = true }
            switch Int(number(0...14.99)) {
            case 0...4:
                if tool.press(at: spot(), reach: 24) { tool.drag(to: spot()) }
                tool.release()
            case 5: if tool.press(at: spot(), reach: 24) { tool.drag(to: spot()) }
            case 6: tool.cancelStroke()
            case 7: tool.hover(at: spot(), reach: 24)
            case 8: model.undo()
            case 9: model.redo()
            case 10: tool.showsMarks.toggle()
            case 11: model.showsOriginal.toggle()
            case 12: model.viewport.magnify(by: number(0.5...2), at: spot(), canvas: model.canvasSize, output: model.pictureSize)
            case 13: await model.open(url, as: .file(url))
            default:
                tool.close()
                tool.open()
            }
            #expect(tool.marks == before || told.isTrue, "step \(step)")
            guard step % 10 == 9 else { continue }
            tool.release()
            tool.hover(at: nil, reach: 0)
            (tool.showsMarks, model.showsOriginal) = (true, false)
            #expect(tool.marks.count == strokes.count - tool.outside, "step \(step)")
        }
        #expect(strokes.count > 5)
    }

    @Test func aHandThatClicksMovesALittle() {
        paint([(120, 100), (122, 101), (123, 103)])
        #expect(strokes[0].points == [CGPoint(x: 100, y: 100)])
    }

    @Test func aDragIsOneStrokeAndOneStepBack() {
        paint([(120, 100), (160, 100), (200, 100), (200, 200)])
        #expect(strokes.map(\.points) == [[CGPoint(x: 100, y: 100), CGPoint(x: 180, y: 100), CGPoint(x: 180, y: 200)]])
        model.undo()
        #expect(strokes.isEmpty)
    }

    @Test func shiftDrawsAStraightLineAtAnyAngle() {
        paint([(120, 100), (130, 190), (320, 140)], shift: true)
        #expect(strokes[0].points == [CGPoint(x: 100, y: 100), CGPoint(x: 300, y: 140)])
    }

    @Test func shiftClickGoesOnFromTheLastStroke() {
        click(120, 100)
        click(320, 140, shift: true)
        #expect(strokes.map(\.points.count) == [1, 2] && strokes[1].points == [CGPoint(x: 100, y: 100), CGPoint(x: 300, y: 140)])
        // Nothing to go on from once that's undone.
        model.undo(); model.undo()
        click(400, 300, shift: true)
        #expect(strokes.map(\.points) == [[CGPoint(x: 380, y: 300)]])
    }

    /// Twice as large on the screen, the brush covers half as much of the photo.
    @Test func theBrushKeepsItsSizeOnTheScreen() {
        model.viewport.magnify(by: 2, at: CGPoint(x: 320, y: 200), canvas: model.canvasSize, output: model.pictureSize)
        click(320, 200)
        #expect(strokes[0].diameter == 10 && strokes[0].points == [CGPoint(x: 300, y: 200)])
    }

    @Test func aMarkIsSelectedByAClickAndPaintedOverByADrag() {
        click(120, 100)
        click(121, 102)
        #expect(strokes.count == 1 && tool.selected == 1)
        paint([(120, 100), (180, 100)])
        #expect(strokes.count == 2 && tool.selected == nil)
    }

    /// The result can be looked at, and done again, before a mark lies on it.
    @Test func aFreshStrokeHasNoMarkUntilThePointerLeaves() {
        for _ in 1...2 {
            #expect(tool.press(at: CGPoint(x: 120, y: 100), reach: 24))
            tool.release()
            tool.hover(at: CGPoint(x: 125, y: 100), reach: 24)
        }
        #expect(strokes.count == 2 && tool.marks.map(\.id) == [1])
        tool.hover(at: CGPoint(x: 160, y: 100), reach: 24)
        #expect(tool.marks.map(\.id) == [1, 2])
    }

    @Test func deleteTakesAwayTheSelectedOneInOneStep() {
        click(120, 100); click(220, 100); click(320, 100)
        click(220, 100)
        #expect(tool.selected == 2 && tool.deleteSelected() && strokes.map(\.id) == [1, 3] && tool.selected == nil)
        #expect(!tool.deleteSelected())
        model.undo()
        #expect(strokes.map(\.id) == [1, 2, 3])
        #expect(tool.marks.map(\.number) == [1, 2, 3])
    }

    @Test func clicksInOnePlaceGoThroughTheMarksThere() {
        tool.showsMarks = false
        click(120, 100); click(124, 100); click(121, 104)
        tool.showsMarks = true
        var seen: [Int?] = []
        for _ in 1...4 { click(120, 100); seen.append(tool.selected) }
        #expect(seen == [1, 2, 3, 1], "\(seen)")
        // Elsewhere it begins with the nearest again.
        click(300, 300)
        #expect(tool.selected == nil)
        click(124, 100)
        #expect(tool.selected == 2)
    }

    /// Straight from painting to the panel, or out of the window.
    @Test func theMarkOfANewStrokeComesWhenThePointerIsGone() {
        #expect(tool.press(at: CGPoint(x: 200, y: 150), reach: 24))
        tool.release()
        tool.hover(at: CGPoint(x: 201, y: 150), reach: 24)
        #expect(tool.marks.isEmpty)
        tool.hover(at: nil, reach: 24)
        #expect(tool.marks.map(\.id) == [1])
    }

    /// With strong perspective, a part of the canvas shows nothing of the photo's plane at all.
    @Test func aStrokeBeyondTheHorizonStaysInReach() throws {
        model.change { $0.geometry.vertical = 100; $0.geometry.horizontal = 100; $0.optics.distortion = 60 }
        model.viewport.zoom = .scale(0.25)
        let transform = try #require(model.geometry), middle = CGPoint(x: 320, y: 200)
        #expect(tool.press(at: middle, reach: 0))
        var places: [CGPoint] = []
        for step in 1...40 { places.append(CGPoint(x: 320 + 40 * Double(step), y: 200 + 40 * Double(step))) }
        for step in 1...40 { places.append(CGPoint(x: 320 - 40 * Double(step), y: 200 - 40 * Double(step))) }
        let isBeyond = places.contains { tool.inPhoto($0, transform).x < -1e8 }
        #expect(isBeyond)
        for place in places { tool.drag(to: place) }
        for place in [places[39], places[79]] { tool.drag(to: place, isStraight: true) }
        let clock = ContinuousClock(), drawing = clock.measure { _ = tool.washes }
        #expect(drawing < .milliseconds(500), "\(drawing)")
        tool.release()
        let points = try #require(strokes.last).points
        #expect(points.allSatisfy { abs($0.x) < 1e6 && abs($0.y) < 1e6 } && model.settings.retouch.strokes.count == 1)
    }

    @Test func stepsGoThroughAllOfThemAndBringThemOnScreen() {
        click(60, 50); click(600, 350)
        tool.step(by: 1)
        #expect(tool.selected == 1)
        model.viewport.magnify(by: 8, at: CGPoint(x: 60, y: 50), canvas: model.canvasSize, output: model.pictureSize)
        tool.step(by: 1)
        #expect(tool.selected == 2)
        let mark = tool.marks.first { $0.id == 2 }!
        #expect(CGRect(x: 0, y: 0, width: 640, height: 400).contains(mark.place), "\(mark)")
        tool.step(by: 1)
        #expect(tool.selected == 1)
        tool.step(by: -1)
        #expect(tool.selected == 2)
    }

    @Test func hiddenMarksLetThroughEveryClick() {
        click(120, 100)
        tool.showsMarks = false
        click(120, 100)
        #expect(strokes.count == 2 && tool.marks.isEmpty && tool.selected == nil)
    }

    @Test func aCropHidesMarksAndKeepsStrokes() {
        click(120, 100)
        paint([(500, 100), (600, 100)])
        model.change { $0.geometry.crop = CGRect(x: 0, y: 0, width: 0.5, height: 0.5) }
        #expect(strokes.count == 2 && tool.marks.map(\.id) == [1] && tool.outside == 1)
        // A part of the second is in this one: its mark goes there.
        model.change { $0.geometry.crop = CGRect(x: 0.6, y: 0, width: 0.25, height: 0.5) }
        #expect(tool.marks.map(\.id) == [2] && tool.outside == 1)
        model.change { $0.geometry.crop = nil }
        #expect(tool.marks.count == 2 && tool.outside == 0)
    }

    @Test func pressesBesideThePhotoMoveIt() {
        #expect(!tool.press(at: CGPoint(x: 5, y: 200), reach: 24))
        #expect(tool.press(at: CGPoint(x: 15, y: 200), reach: 24))
        tool.release()
        #expect(strokes.count == 1)
    }

    @Test func aStrokeCanBeTakenBackWhileItIsPainted() {
        #expect(tool.press(at: CGPoint(x: 120, y: 100), reach: 24))
        tool.drag(to: CGPoint(x: 220, y: 100))
        #expect(tool.isPainting && tool.washes.count == 1 && tool.cancelStroke())
        tool.release()
        #expect(strokes.isEmpty && !model.canUndo && !tool.cancelStroke())
    }

    @Test func aPhotoThatIsViewOnlyIsNotPainted() {
        model.isReadOnly = true
        #expect(!tool.press(at: CGPoint(x: 120, y: 100), reach: 24) && tool.outline(at: CGPoint(x: 120, y: 100)) == nil)
    }

    /// The canvas shows the photo without what's hidden, and the brush paints where it's pointed at.
    @Test func theBrushIsWhereItIsSeenWhileOpticsAreHidden() {
        model.change { $0.optics.distortion = 100 }
        model.hiddenSections = [.optics]
        click(80, 60)
        #expect(strokes.first.map { hypot($0.points[0].x - 60, $0.points[0].y - 60) } ?? 99 < 1, "\(strokes)")
        #expect(tool.marks.first.map { hypot($0.place.x - 80, $0.place.y - 60) } ?? 99 < 1)
        model.hiddenSections = []
        #expect(tool.marks.first.map { hypot($0.place.x - 80, $0.place.y - 60) } ?? 0 > 5)
    }

    @Test func paintingShowsHiddenRetouchingAgain() {
        click(120, 100)
        model.hiddenSections = [.retouch]
        click(300, 100)
        #expect(model.hiddenSections.isEmpty)
    }

    /// Strokes are numbered from 1 on every photo.
    @Test func nothingIsTakenAlongToAnotherPhoto() async throws {
        click(120, 100); click(120, 100)
        #expect(tool.selected == 1 && tool.press(at: CGPoint(x: 300, y: 100), reach: 24))
        tool.drag(to: CGPoint(x: 400, y: 100))
        let other = url.deletingLastPathComponent().appending(path: "b.png")
        try FixtureFiles.flat(at: other, type: .png, size: PixelSize(width: 600, height: 400), color: CGColor(gray: 0.5, alpha: 1), space: CGColorSpace.sRGB)
        await model.open(other, as: .file(other))
        #expect(!tool.isPainting && tool.isOpen)
        tool.drag(to: CGPoint(x: 500, y: 100))
        tool.release()
        #expect(strokes.isEmpty)
        click(200, 200)
        #expect(strokes.map(\.id) == [1] && tool.selected == nil && !tool.deleteSelected())
        // And back, with what was painted and its steps.
        await model.open(url, as: .file(url))
        #expect(strokes.map(\.id) == [1] && strokes[0].points == [CGPoint(x: 100, y: 100)] && model.canUndo && tool.selected == nil)
    }

    @Test func resetIsOneStep() {
        click(120, 100); click(220, 100)
        model.reset(.retouch)
        #expect(strokes.isEmpty && !model.changedSections.contains(.retouch))
        model.undo()
        #expect(strokes.count == 2)
    }

    /// Steps over the brush's whole range take as many presses of a key as they do slider steps.
    @Test func theSizeStepsByAPartOfItself() {
        var size = RetouchTool.Brush.sizes.lowerBound, sizes = [size]
        while size < RetouchTool.Brush.sizes.upperBound {
            size = SliderScale.logarithmic.stepped(size, up: true, in: RetouchTool.Brush.sizes, step: 1)
            sizes.append(size)
        }
        #expect(sizes.count < 26 && zip(sizes, sizes.dropFirst()).allSatisfy { $1 > $0 && ($1 / $0 < 1.3) }, "\(sizes)")
    }

    @Test func theBrushIsAnOvalUnderPerspective() throws {
        let plain = try #require(tool.outline(at: CGPoint(x: 320, y: 200)))
        let xs = plain.edge.map(\.x), ys = plain.edge.map(\.y)
        #expect(abs(xs.max()! - xs.min()! - 20) < 0.1 && abs(ys.max()! - ys.min()! - 20) < 0.1 && abs(plain.core.map(\.x).max()! - 320 - 7.5) < 0.1)
        model.change { $0.geometry.vertical = 100 }
        let tilted = try #require(tool.outline(at: CGPoint(x: 320, y: 60)))
        #expect(tilted.edge.map(\.x).max()! - tilted.edge.map(\.x).min()! != tilted.edge.map(\.y).max()! - tilted.edge.map(\.y).min()!)
    }
}
