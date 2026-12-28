import CoreGraphics
import Foundation
import Testing
@testable import Edits

@Suite struct RetouchSettingsTests {
    private func stroke(_ id: Int, _ points: [CGPoint], diameter: Double = 40, hardness: Double = 75) -> RetouchStroke {
        RetouchStroke(id: id, points: points, diameter: diameter, hardness: hardness)
    }

    /// Reopened, the edits have to equal those in memory, or their undo steps would be dropped and patches made again.
    @Test func whatIsReadBackIsEqual() throws {
        var generator = SystemRandomNumberGenerator()
        for id in 1...200 {
            let points = (0..<Int.random(in: 1...80, using: &generator)).map { _ in CGPoint(x: Double.random(in: -50...8064, using: &generator), y: Double.random(in: -50...6048, using: &generator)) }
            var made = stroke(id, points, diameter: .random(in: 2...900, using: &generator), hardness: .random(in: 0...100, using: &generator))
            if id % 3 > 0 {
                made.sources = RetouchSources(side: id % 3 == 1 ? 0 : 128, pieces: (0..<id % 5).map { .init(index: $0, dx: .random(in: -900...900, using: &generator), dy: .random(in: -900...900, using: &generator)) })
            }
            let read = try JSONDecoder().decode(RetouchStroke.self, from: JSONEncoder().encode(made))
            // Two strokes are equal whatever is known of their sources.
            #expect(read == made && read.sources == made.sources)
        }
    }

    @Test func aClickIsOneShortLine() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        #expect(String(decoding: try encoder.encode(stroke(1, [CGPoint(x: 2310.52, y: 1145)])), as: UTF8.self) == #"{"diameter":40,"hardness":75,"id":1,"path":"23105 11450"}"#)
        #expect(String(decoding: try encoder.encode(stroke(2, [CGPoint(x: 10, y: 20), CGPoint(x: 14.5, y: 18)])), as: UTF8.self).contains(#""path":"100 200 45 -20""#))
    }

    @Test(arguments: ["", "12", "1 2 3", "a b", "1.5 2", "99999999 1"]) func whatIsNotAPathIsRefused(_ path: String) {
        let text = #"{"diameter":40,"hardness":75,"id":1,"path":"\#(path)"}"#
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(RetouchStroke.self, from: Data(text.utf8)) }
    }

    @Test func sourcesAreOneShortLine() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var made = stroke(1, [CGPoint(x: 10, y: 20)])
        made.sources = RetouchSources(side: 0, pieces: [.init(index: 0, dx: 132, dy: -40)])
        #expect(String(decoding: try encoder.encode(made), as: UTF8.self) == #"{"diameter":40,"from":"0 0 132 -40","hardness":75,"id":1,"path":"100 200"}"#)
        // Looked for, and there was nothing.
        made.sources = RetouchSources(side: 0, pieces: [])
        #expect(String(decoding: try encoder.encode(made), as: UTF8.self).contains(#""from":"0""#))
    }

    @Test(arguments: ["", "7 0 1 1", "0 -1 5 5", "0 0 1000000 0", "0 0 5", "128 a 1 1"]) func nonsenseSourcesAreLookedForAgain(_ from: String) throws {
        let read = try JSONDecoder().decode(RetouchStroke.self, from: Data(#"{"diameter":40,"from":"\#(from)","hardness":75,"id":1,"path":"100 200"}"#.utf8))
        #expect(read.sources == nil && read == stroke(1, [CGPoint(x: 10, y: 20)]))
    }

    @Test func sourcesMakeNoOtherStroke() {
        let plain = stroke(1, [CGPoint(x: 10, y: 20)]), sources = RetouchSources(side: 0, pieces: [.init(index: 0, dx: 5, dy: 6)])
        var known = plain
        known.sources = sources
        #expect(known == plain && known.hashValue == plain.hashValue)
        var one = EditSettings(), two = EditSettings()
        one.retouch.strokes = [plain]
        two.retouch.strokes = [plain, stroke(2, [.zero])]
        var history = EditHistory(EditSettings())
        history.update(one)
        history.update(two)
        history.undo()
        history.note(sources, of: plain)
        #expect(history.current.retouch.strokes[0].sources == sources && history.canUndo && history.canRedo)
        history.redo()
        #expect(history.current.retouch.strokes.map(\.sources) == [sources, nil])
        history.undo(); history.undo()
        #expect(history.current.isIdentity && !history.canUndo)
        history.redo()
        #expect(history.current.retouch.strokes[0].sources == sources)
    }

    @Test func badStrokesAndDoublesAreDropped() {
        var settings = EditSettings()
        let good = stroke(3, [CGPoint(x: 1, y: 1)])
        settings.retouch.strokes = [good, stroke(3, [CGPoint(x: 9, y: 9)]), stroke(4, []), stroke(5, [CGPoint(x: Double.nan, y: 0)]), stroke(6, [.zero], diameter: 0), stroke(7, [.zero], hardness: 200)]
        #expect(settings.normalized().retouch.strokes == [good])
        #expect(settings.retouch.nextID == 8)
    }

    @Test func aVideoIsNotRetouched() {
        var settings = EditSettings()
        settings.retouch.strokes = [stroke(1, [.zero])]
        #expect(!settings.isIdentity && settings.forVideo.retouch.strokes.isEmpty)
    }

    /// Off the photo and under strong perspective two points may lie as far apart as they can be.
    @Test func farApartPointsAreReadBack() throws {
        let far = stroke(1, [CGPoint(x: -999_999, y: 100), CGPoint(x: 999_999, y: -999_999)])
        let read = try JSONDecoder().decode(RetouchStroke.self, from: JSONEncoder().encode(far))
        #expect(far.isUsable && read == far)
    }

    @Test func fewerPointsStayWithinTheTolerance() {
        let circle = (0...720).map { CGPoint(x: 500 + 300 * cos(Double($0) / 360 * .pi), y: 500 + 300 * sin(Double($0) / 360 * .pi)) }
        let fewer = RetouchStroke.simplified(circle, tolerance: 1)
        #expect(fewer.count < 80 && fewer.first == circle.first && fewer.last == circle.last)
        for point in circle { #expect(zip(fewer, fewer.dropFirst()).map { RetouchStroke.distance(point, $0, $1) }.min()! <= 1.0001) }
        #expect(RetouchStroke.simplified([.zero, .zero], tolerance: 1) == [.zero])
        // Forth and back along one line: the far end stays.
        #expect(RetouchStroke.simplified([.zero, CGPoint(x: 50, y: 0), CGPoint(x: 100, y: 0), CGPoint(x: 50, y: 0), CGPoint(x: 10, y: 0)], tolerance: 1) == [.zero, CGPoint(x: 100, y: 0), CGPoint(x: 10, y: 0)])
    }

    @Test func alignmentIsLessThanAPixelAndOnlyForRightAngles() {
        var geometry = GeometrySettings()
        geometry.crop = CGRect(x: 0.1005, y: 0.25, width: 0.5, height: 0.5)
        let size = PixelSize(width: 1000, height: 1000)
        #expect(abs(GeometryTransform(geometry, distortion: 0, source: size).alignment.width - 0.5) < 1e-6)
        geometry.angle = 1
        #expect(GeometryTransform(geometry, distortion: 0, source: size).alignment == .zero)
    }

    /// A damaged file: they're looked for again.
    @Test(arguments: ["64 0 \(Int.min) 0", "64 0 0 \(Int.min)"])
    func sourcesFarBeyondThePhotoAreNone(from: String) throws {
        let text = #"{"id":1,"path":"10 10","diameter":40,"hardness":50,"from":"\#(from)"}"#
        #expect(try JSONDecoder().decode(RetouchStroke.self, from: Data(text.utf8)).sources == nil)
    }
}
