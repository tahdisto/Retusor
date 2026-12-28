import CoreGraphics
import Edits
import Foundation
import Testing
@testable import Editor

/// On a 600 × 400 photo shown pixel for pixel in the middle of a 640 × 400 canvas, unless it's cropped or turned.
@MainActor @Suite struct MaskHandlesTests {
    private static let unit = 10_000 / 600.0

    private func places(_ body: (inout GeometrySettings) -> Void = { _ in }, distortion: Double = 0) -> PhotoPlaces {
        var geometry = GeometrySettings()
        body(&geometry)
        return PhotoPlaces(GeometryTransform(geometry, distortion: distortion, source: PixelSize(width: 600, height: 400)), viewport: Viewport(), canvas: PixelSize(width: 640, height: 400))
    }

    private func units(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: x * Self.unit, y: y * Self.unit) }
    private func place(_ shape: MaskShape, _ part: MaskHandles.Part, _ places: PhotoPlaces) throws -> CGPoint {
        try #require(MaskHandles(shape, places, pixelsPerPoint: 2)?.all.first { $0.part == part }?.place)
    }
    private func distance(_ a: CGPoint, _ b: CGPoint) -> Double { hypot(a.x - b.x, a.y - b.y) }
    private func ellipse(_ shape: MaskShape?) throws -> MaskEllipse {
        guard case .radial(let ellipse) = shape else { throw CancellationError() }
        return ellipse
    }

    private static let turns: [(String, @Sendable (inout GeometrySettings) -> Void, Double)] = [
        ("as taken", { _ in }, 0), ("cropped", { $0.crop = CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5) }, 0), ("turned", { $0.angle = 20 }, 0),
        ("mirrored", { $0.quarterTurns = 1; $0.flippedHorizontally = true }, 0), ("perspective", { $0.vertical = 40; $0.horizontal = -30 }, 0), ("bent", { _ in }, 60),
    ]

    /// Still on the same thing in the photo.
    @Test func handlesFollowTheCrop() throws {
        let line = MaskShape.linear(MaskLine(full: units(200, 150), none: units(350, 250)))
        for (name, body, distortion) in Self.turns {
            let places = places(body, distortion: distortion)
            // Where the engine draws that place of the photo.
            func seen(_ x: Double, _ y: Double) -> CGPoint {
                let point = places.transform.outputPoint(CGPoint(x: x, y: y)), picture = places.picture, size = places.transform.outputSize
                return CGPoint(x: picture.minX + point.x * picture.width / Double(size.width), y: picture.minY + point.y * picture.height / Double(size.height))
            }
            #expect(try distance(place(line, .full, places), seen(200, 150)) < 0.01 && distance(place(line, .empty, places), seen(350, 250)) < 0.01, "\(name)")
        }
        #expect(try distance(place(line, .full, places()), CGPoint(x: 220, y: 150)) < 0.01)
        #expect(MaskHandles(.none, places(), pixelsPerPoint: 2) == nil)
    }

    @Test func anEllipseKeepsItsShapeWhenDragged() throws {
        let start = MaskEllipse(center: units(300, 200), radii: CGSize(width: 90 * Self.unit, height: 50 * Self.unit), angle: 30, feather: 40), shape = MaskShape.radial(start)
        for (name, body, distortion) in Self.turns {
            let places = places(body, distortion: distortion), isExact = name != "perspective" && name != "bent"
            func dragged(_ part: MaskHandles.Part, to point: CGPoint, straight: Bool = false) throws -> MaskEllipse { try ellipse(MaskHandles.dragged(shape, part, to: point, isStraight: straight, places)) }
            // Let go of where it was, everything is as it was.
            for part in [MaskHandles.Part.center, .left, .right, .top, .bottom, .angle] {
                let same = try dragged(part, to: place(shape, part, places)), off = abs(same.radii.width - start.radii.width) + abs(same.radii.height - start.radii.height) + distance(same.center, start.center)
                #expect(off < 0.1 && abs(same.angle - 30) < 0.01 && same.feather == 40, "\(name), \(part): \(same)")
            }
            let center = try place(shape, .center, places), moved = try dragged(.center, to: CGPoint(x: center.x + 30, y: center.y - 20))
            #expect(moved.radii == start.radii && moved.angle == 30 && distance(places.onCanvas(units: moved.center), CGPoint(x: center.x + 30, y: center.y - 20)) < 0.01, "\(name)")
            for (part, isWide) in [(MaskHandles.Part.left, true), (.right, true), (.top, false), (.bottom, false)] {
                let side = try place(shape, part, places), further = CGPoint(x: center.x + (side.x - center.x) * 1.5, y: center.y + (side.y - center.y) * 1.5)
                let wide = try dragged(part, to: further), round = try dragged(part, to: further, straight: true)
                #expect(wide.center == start.center && wide.angle == 30 && (isWide ? wide.radii.height == start.radii.height : wide.radii.width == start.radii.width), "\(name), \(part)")
                let grown = isWide ? wide.radii.width / start.radii.width : wide.radii.height / start.radii.height
                #expect(abs(grown - 1.5) < (isExact ? 0.001 : 0.25), "\(name), \(part): \(grown)")
                #expect(round.radii.width == round.radii.height && round.radii.width == (isWide ? wide.radii.width : wide.radii.height), "\(name), \(part)")
            }
            for turn in [50.0, 137, 290] {
                let to = CGPoint(x: center.x + 100 * cos(turn * .pi / 180), y: center.y + 100 * sin(turn * .pi / 180))
                let turned = try dragged(.angle, to: to), stepped = try dragged(.angle, to: to, straight: true)
                #expect(turned.center == start.center && turned.radii == start.radii && turned.feather == 40, "\(name)")
                func seen(_ ellipse: MaskEllipse) throws -> Double {
                    let side = try place(.radial(ellipse), .right, places)
                    return (atan2(side.y - center.y, side.x - center.x) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)
                }
                #expect(try abs(seen(turned) - turn) < 0.5, "\(name): \(turn)")
                let step = try seen(stepped) / 15
                #expect(abs(step - step.rounded()) < 0.04 && abs(step * 15 - turn) < 8, "\(name): \(turn), \(step * 15)")
            }
        }
    }

    @Test func aGradientTurnsInSteps() throws {
        let shape = MaskShape.linear(MaskLine(full: units(300, 100), none: units(300, 300))), places = places { $0.angle = 7 }
        let full = try place(shape, .full, places), to = CGPoint(x: full.x + 100, y: full.y + 90)
        let free = try #require(MaskHandles.dragged(shape, .empty, to: to, isStraight: false, places)), stepped = try #require(MaskHandles.dragged(shape, .empty, to: to, isStraight: true, places))
        #expect(try distance(place(free, .empty, places), to) < 0.01 && distance(place(free, .full, places), full) < 0.01)
        let end = try place(stepped, .empty, places)
        #expect(abs(atan2(end.y - full.y, end.x - full.x) * 180 / .pi - 45) < 0.01 && abs(distance(end, full) - distance(to, full)) < 0.01)
        let middle = try place(shape, .middle, places), moved = try #require(MaskHandles.dragged(shape, .middle, to: CGPoint(x: middle.x + 40, y: middle.y), isStraight: false, places))
        #expect(try distance(place(moved, .full, places), CGPoint(x: full.x + 40, y: full.y)) < 0.01)
    }

    /// One without a length or a width would be thrown away as damaged.
    @Test func nothingIsDraggedAway() throws {
        let places = places(), line = MaskShape.linear(MaskLine(full: units(300, 100), none: units(300, 300)))
        #expect(MaskHandles.dragged(line, .empty, to: try place(line, .full, places), isStraight: false, places) == nil)
        let round = MaskShape.radial(MaskEllipse(center: units(300, 200), radii: CGSize(width: 2000, height: 1000)))
        let flat = try ellipse(MaskHandles.dragged(round, .right, to: try place(round, .center, places), isStraight: false, places))
        #expect(flat.radii.width >= 10 && flat.radii.height == 1000)
        #expect(MaskHandles.dragged(round, .angle, to: try place(round, .center, places), isStraight: false, places) == nil)
    }

    /// The outline goes through the handles, and the inner one is where the mask is whole.
    @Test func whatIsDrawnFits() throws {
        let shape = MaskShape.radial(MaskEllipse(center: units(300, 200), radii: CGSize(width: 90 * Self.unit, height: 50 * Self.unit), angle: 30, feather: 40))
        for (name, body, distortion) in Self.turns {
            let places = places(body, distortion: distortion), handles = try #require(MaskHandles(shape, places, pixelsPerPoint: 2))
            #expect(handles.lines.count == 1 && handles.faint.count == 2)
            for part in [MaskHandles.Part.left, .right, .top, .bottom] {
                let place = try place(shape, part, places)
                #expect(handles.lines[0].map { distance($0, place) }.min()! < 0.01, "\(name), \(part)")
            }
        }
        let inner = MaskHandles(shape, places(), pixelsPerPoint: 2)!.faint[0], center = CGPoint(x: 320, y: 200)
        #expect(abs(inner.map { distance($0, center) }.max()! - 54) < 0.1 && abs(inner.map { distance($0, center) }.min()! - 30) < 0.1)
        // Across the whole photo, no further.
        let line = try #require(MaskHandles(.linear(MaskLine(full: units(300, 100), none: units(300, 300))), places(), pixelsPerPoint: 2))
        #expect(line.lines.count == 2 && line.faint.count == 2)
        #expect(abs(line.lines[0].map(\.x).min()! - 20) < 0.1 && abs(line.lines[0].map(\.x).max()! - 620) < 0.1 && line.lines[0].allSatisfy { abs($0.y - 100) < 0.01 } && line.lines[1].allSatisfy { abs($0.y - 300) < 0.01 })
    }
}
