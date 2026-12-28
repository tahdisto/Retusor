import CoreGraphics
import Decode
import Edits
import Engine
import Export
import Foundation
import Library
import Subjects
import TestSupport
import Testing
@testable import Editor
@testable import Retouch

/// A photo of soft dots is really drawn by the engine; the tool is pressed where they appear, and has to find them.
@MainActor @Suite(.serialized) struct PaintedPlaceTests {
    private static let renderer = try! Renderer(device: TestGPU.device)
    private static let size = PixelSize(width: 1500, height: 1000)
    private static let dots = (0..<6).flatMap { x in (0..<4).map { y in CGPoint(x: 126.3 + 249.5 * Double(x), y: 128.7 + 247.25 * Double(y)) } }
    private static let sigma = 4.0

    private static func photo(_ url: URL) throws {
        var pixels = [UInt8](repeating: 0, count: size.width * size.height)
        for dot in dots {
            for y in Int(dot.y) - 20...Int(dot.y) + 20 {
                for x in Int(dot.x) - 20...Int(dot.x) + 20 {
                    let d = pow(Double(x) + 0.5 - dot.x, 2) + pow(Double(y) + 0.5 - dot.y, 2)
                    pixels[y * size.width + x] = UInt8((240 * exp(-d / 2 / sigma / sigma)).rounded())
                }
            }
        }
        let image = pixels.withUnsafeMutableBytes {
            CGContext(data: $0.baseAddress, width: size.width, height: size.height, bitsPerComponent: 8, bytesPerRow: size.width, space: CGColorSpace(name: CGColorSpace.linearGray)!, bitmapInfo: 0)!.makeImage()!
        }
        try FixtureFiles.write(image, to: url, type: .png)
    }

    private static func geometry(_ body: (inout GeometrySettings) -> Void) -> GeometrySettings { var g = GeometrySettings(); body(&g); return g }
    nonisolated private static let cases = ["as taken", "cropped", "cropped between pixels", "turned 7.3", "perspective 60 -40", "perspective 100 100", "barrel 100", "pincushion -100", "quarter turn, mirrored, cropped", "everything"]

    private static func settings(_ name: String) -> (GeometrySettings, Double) {
        switch name {
        case "cropped": (geometry { $0.crop = CGRect(x: 0.1, y: 0.1, width: 0.6, height: 0.7) }, 0)
        case "cropped between pixels": (geometry { $0.crop = CGRect(x: 150.5 / 1500, y: 100.75 / 1000, width: 0.6, height: 0.7) }, 0)
        case "turned 7.3": (geometry { $0.angle = 7.3 }, 0)
        case "perspective 60 -40": (geometry { $0.vertical = 60; $0.horizontal = -40 }, 0)
        case "perspective 100 100": (geometry { $0.vertical = 100; $0.horizontal = 100 }, 0)
        case "barrel 100": (GeometrySettings(), 100)
        case "pincushion -100": (GeometrySettings(), -100)
        case "quarter turn, mirrored, cropped": (geometry { $0.quarterTurns = 1; $0.flippedHorizontally = true; $0.crop = CGRect(x: 0.2, y: 0.1, width: 0.7, height: 0.6) }, 0)
        case "everything": (geometry { $0.quarterTurns = 3; $0.flippedVertically = true; $0.angle = -12; $0.vertical = 70; $0.horizontal = 50; $0.crop = CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5) }, 60)
        default: (GeometrySettings(), 0)
        }
    }

    @Test(arguments: cases) func aStrokeLandsWhereItWasSeen(_ name: String) async throws {
        let folder = try FixtureFiles.folder(), url = folder.appending(path: "dots.png")
        try Self.photo(url)
        let retoucher = try Retoucher(device: TestGPU.device)
        // Where they lie is all that matters here.
        await retoucher.hold { _ in throw CancellationError() }
        let model = EditorModel(renderer: Self.renderer, decoder: PhotoDecoder(device: TestGPU.device), store: EditStore(appData: folder.appending(path: "App")),
                                exporter: PhotoExporter(renderer: Self.renderer, device: TestGPU.device, retoucher: retoucher), folders: FolderAccess(storage: folder.appending(path: "folders.plist")))
        model.canvasSize = PixelSize(width: 650, height: 450)
        await model.open(url, as: .file(url))
        let (geometry, distortion) = Self.settings(name)
        model.change { $0.geometry = geometry; $0.optics.distortion = distortion }
        let tool = RetouchTool(model: model), masks = MaskTool(model: model, finder: SubjectFinder())
        masks.open()
        masks.addBrush()
        tool.open()
        #expect(tool.isOpen)
        for zoom in ["fit", "50%", "100%", "300%"] {
            var errors: [Double] = [], back: [Double] = [], number = 0
            let output = model.pictureSize
            let centers = zoom == "fit" ? [CGPoint(x: 0.5, y: 0.5)] : [CGPoint(x: 0.3, y: 0.3), CGPoint(x: 0.7, y: 0.3), CGPoint(x: 0.3, y: 0.7), CGPoint(x: 0.7, y: 0.7), CGPoint(x: 0.5, y: 0.5)]
            for center in centers {
                switch zoom { case "50%": model.viewport.zoom = .scale(0.5); case "100%": model.viewport.zoom = .scale(1); case "300%": model.viewport.zoom = .scale(3); default: model.viewport.showAll() }
                if zoom != "fit" { model.viewport.center = center }
                await model.settle()
                let frame = try #require(model.frame), picture = frame.read(), place = model.viewport.place(frame.region, canvas: model.canvasSize, output: output)
                for spot in picture.spots(radius: max(3, Int(14 * frame.scale))) {
                    // Exactly as the canvas draws it.
                    let seen = CGPoint(x: place.minX + spot.x / Double(picture.size.width) * place.width, y: place.minY + spot.y / Double(picture.size.height) * place.height)
                    guard tool.press(at: seen, reach: 0) else { Issue.record("\(name), \(zoom): nothing can be painted at \(seen)"); continue }
                    tool.release()
                    let stroke = try #require(model.settings.retouch.strokes.last), point = stroke.points[0]
                    let dot = Self.dots.min { hypot($0.x - point.x, $0.y - point.y) < hypot($1.x - point.x, $1.y - point.y) }!
                    errors.append(hypot(dot.x - point.x, dot.y - point.y))
                    // The stroke's mark, drawn back.
                    tool.hover(at: CGPoint(x: -5000, y: -5000), reach: 0)
                    let mark = try #require(tool.marks.last { $0.id == stroke.id }, "\(name), \(zoom): no mark at \(seen)")
                    back.append(hypot(mark.place.x - seen.x, mark.place.y - seen.y))
                    model.undo()
                    // With the brush of a mask, in units.
                    guard masks.press(at: seen, reach: 0) else { Issue.record("\(name), \(zoom): no mask can be painted at \(seen)"); continue }
                    masks.release()
                    let painted = try #require(masks.masks.first?.strokes.last?.points.first), pixel = Double(Self.size.longSide) / MaskSettings.longSide
                    errors.append(hypot(dot.x - painted.x * pixel, dot.y - painted.y * pixel))
                    model.undo()
                    number += 1
                }
            }
            // Zoomed in on a corner there may be none.
            #expect(errors.allSatisfy { $0 <= 0.2 } && back.allSatisfy { $0 <= 0.5 } && (number > 0 || zoom == "300%"), "\(name), \(zoom): \(errors.max() ?? 0) of the photo's pixels, \(back.max() ?? 0) of the screen's")
        }
    }
}
