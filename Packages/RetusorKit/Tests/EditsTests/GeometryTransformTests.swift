import CoreGraphics
import Testing
import simd
@testable import Edits

private func distance(_ a: CGPoint, _ b: CGPoint) -> Double { hypot(a.x - b.x, a.y - b.y) }

@Suite struct GeometryTransformTests {
    private let photo = PixelSize(width: 4032, height: 3024)

    /// Points all over the crop, edges included.
    private func grid(_ size: PixelSize) -> [CGPoint] {
        (0..<25).map { CGPoint(x: Double($0 % 5) / 4 * Double(size.width), y: Double($0 / 5) / 4 * Double(size.height)) }
    }

    /// Every corner of the output shows a part of the photo.
    private func isFull(_ transform: GeometryTransform) -> Bool {
        let size = transform.outputSize
        return grid(size).allSatisfy { point in
            let source = transform.sourcePoint(point)
            return source.x >= -1 && source.y >= -1
                && source.x <= Double(photo.width) + 1 && source.y <= Double(photo.height) + 1
        }
    }

    @Test func identityMapsPointsToThemselves() {
        let transform = GeometryTransform(GeometrySettings(), distortion: 0, source: photo)
        #expect(transform.outputSize == photo)
        for point in grid(photo) { #expect(distance(transform.sourcePoint(point), point) < 1e-6) }
    }

    @Test func roundTrip() {
        var geometry = GeometrySettings()
        geometry.quarterTurns = 1
        geometry.flippedHorizontally = true
        geometry.angle = 7
        geometry.vertical = 30
        geometry.horizontal = -20
        let transform = GeometryTransform(geometry, distortion: 25, source: photo)
        for point in grid(transform.outputSize) {
            #expect(distance(transform.outputPoint(transform.sourcePoint(point)), point) < 0.01)
        }
    }

    @Test func quarterTurnIsClockwise() {
        var geometry = GeometrySettings()
        geometry.quarterTurns = 1
        let transform = GeometryTransform(geometry, distortion: 0, source: photo)
        #expect(transform.outputSize == PixelSize(width: 3024, height: 4032))
        #expect(distance(transform.outputPoint(.zero), CGPoint(x: 3024, y: 0)) < 1e-6)
        #expect(distance(transform.outputPoint(CGPoint(x: 4032, y: 0)), CGPoint(x: 3024, y: 4032)) < 1e-6)
    }

    @Test func positiveAngleTurnsClockwise() {
        var geometry = GeometrySettings()
        geometry.angle = 10
        let transform = GeometryTransform(geometry, distortion: 0, source: photo)
        let left = transform.outputPoint(CGPoint(x: 1000, y: 1512)), right = transform.outputPoint(CGPoint(x: 3000, y: 1512))
        #expect(right.y > left.y)
    }

    @Test func positiveVerticalWidensTheTop() {
        var geometry = GeometrySettings()
        geometry.vertical = 50
        let transform = GeometryTransform(geometry, distortion: 0, source: photo)
        func width(_ y: Double) -> Double {
            transform.outputPoint(CGPoint(x: 2500, y: y)).x - transform.outputPoint(CGPoint(x: 1500, y: y)).x
        }
        #expect(width(300) > width(2700) * 1.1)
    }

    @Test func positiveDistortionStraightensABarrel() {
        // A straight line near the top of a barrel photo bows up in the middle: its middle is farther from the center.
        let transform = GeometryTransform(GeometrySettings(), distortion: 60, source: photo)
        let middle = transform.sourcePoint(CGPoint(x: 2016, y: 200)).y
        let end = transform.sourcePoint(CGPoint(x: 100, y: 200)).y
        #expect(middle < end - 5)
    }

    @Test func straightenedCropHasNoEmptyCorners() {
        for angle in stride(from: -45.0, through: 45, by: 5) {
            for vertical in [-100.0, 0, 100] {
                for distortion in [-100.0, 0, 100] {
                    var geometry = GeometrySettings()
                    geometry.angle = angle
                    geometry.vertical = vertical
                    let transform = GeometryTransform(geometry, distortion: distortion, source: photo)
                    #expect(isFull(transform), "angle \(angle) vertical \(vertical) distortion \(distortion)")
                    #expect(transform.outputSize.width > 800)
                }
            }
        }
    }

    @Test func straighteningKeepsTheLargestCrop() {
        // 4:3 turned by 5 degrees: the largest 4:3 rectangle inside is 1 / (cos 5 + 4/3 sin 5) of it.
        var geometry = GeometrySettings()
        geometry.angle = 5
        let size = GeometryTransform(geometry, distortion: 0, source: photo).outputSize
        #expect(abs(Double(size.width) - 4032 * 0.8991) < 6)
        #expect(abs(Double(size.width) / Double(size.height) - 4.0 / 3) < 0.002)
    }

    /// Many places hold nearly the same crop. It has to stay near the middle rather than jump among them.
    @Test func theAutomaticCropMovesSmoothly() {
        for angle in [3.0, 5, -8] {
            var last: CGRect?
            for vertical in 0...100 {
                var geometry = GeometrySettings()
                geometry.angle = angle
                geometry.vertical = Double(vertical)
                let crop = GeometryTransform(geometry, distortion: 0, source: photo).crop
                if let last { #expect(hypot(crop.midX - last.midX, crop.midY - last.midY) < 14 && abs(crop.width - last.width) < 14, "\(angle), \(vertical): \(last) \(crop)") }
                last = crop
            }
        }
    }

    /// Perspective pushes some of the photo out of the frame, where the Crop tab doesn't show it.
    @Test func cropsStayInTheFrame() {
        let size = PixelSize(width: 4000, height: 3000), frame = CGRect(x: 0, y: 0, width: 4000, height: 3000).insetBy(dx: -0.02, dy: -0.02)
        for (vertical, horizontal, angle) in [(61.0, 0.0, -1.8), (-100, 40, 10), (0, 100, 0)] {
            var geometry = GeometrySettings()
            geometry.vertical = vertical
            geometry.horizontal = horizontal
            geometry.angle = angle
            let transform = GeometryTransform(geometry, distortion: 0, source: size)
            #expect(frame.contains(transform.crop) && transform.contains(transform.crop), "\(transform.crop)")
            for handle in CropHandle.allCases {
                let crop = CropInteraction(crop: transform.crop, handle: handle, start: .zero, aspect: nil, transform: transform)
                    .dragged(to: CGPoint(x: handle.pull.x * 9000, y: handle.pull.y < 0 ? -9000 : 9000), symmetric: false)
                #expect(frame.contains(crop), "\(handle) \(crop)")
            }
        }
    }

    @Test func savedCropOutsideTheFrameIsRepaired() {
        var geometry = GeometrySettings()
        geometry.crop = CGRect(x: 0.9, y: 0.9, width: 0.5, height: 0.5)
        var transform = GeometryTransform(geometry, distortion: 0, source: photo)
        #expect(isFull(transform) && transform.outputSize.width >= 1 && transform.outputSize.height >= 1)
        geometry.crop = CGRect(x: 3, y: 3, width: 0, height: 0)
        geometry.angle = 20
        transform = GeometryTransform(geometry, distortion: 0, source: photo)
        #expect(isFull(transform) && transform.outputSize.width >= 1 && transform.outputSize.height >= 1)
    }

    @Test func aCropThatFitsIsLeftAlone() {
        var geometry = GeometrySettings()
        geometry.crop = CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5)
        geometry.angle = 3
        let transform = GeometryTransform(geometry, distortion: 0, source: photo)
        #expect(transform.crop == CGRect(x: 1008, y: 756, width: 2016, height: 1512))
    }

    @Test func turningAndFlippingKeepTheCropOnTheSamePartOfThePhoto() {
        var geometry = GeometrySettings()
        geometry.crop = CGRect(x: 0.1, y: 0.2, width: 0.4, height: 0.3)
        geometry.angle = 4
        geometry.vertical = 25
        geometry.horizontal = -10
        func corners(_ geometry: GeometrySettings) -> [CGPoint] {
            let transform = GeometryTransform(geometry, distortion: 10, source: photo)
            let width = transform.crop.width, height = transform.crop.height
            return [CGPoint(x: 0, y: 0), CGPoint(x: width, y: 0), CGPoint(x: width, y: height), CGPoint(x: 0, y: height)]
                .map(transform.sourcePoint)
        }
        let before = corners(geometry)
        func sameCorners(_ after: [CGPoint]) -> Bool {
            before.allSatisfy { corner in after.contains { distance($0, corner) < 0.01 } }
        }
        for _ in 0..<4 {
            geometry.turn(clockwise: true)
            #expect(sameCorners(corners(geometry)))
            geometry.flip(horizontally: true)
            #expect(sameCorners(corners(geometry)))
        }
        geometry.flip(horizontally: false)
        #expect(sameCorners(corners(geometry)))
        geometry.turn(clockwise: false)
        #expect(sameCorners(corners(geometry)))
    }

    @Test func matrixMatchesThePointMap() {
        var geometry = GeometrySettings()
        geometry.quarterTurns = 3
        geometry.angle = -12
        geometry.horizontal = 40
        let transform = GeometryTransform(geometry, distortion: 0, source: photo)
        for point in grid(transform.outputSize) {
            let mapped = transform.matrix * SIMD3(Float(point.x), Float(point.y), 1)
            let result = CGPoint(x: Double(mapped.x / mapped.z), y: Double(mapped.y / mapped.z))
            #expect(distance(result, transform.sourcePoint(point)) < 0.05)
        }
    }

    @Test func tinyPhotosWork() {
        var geometry = GeometrySettings()
        geometry.angle = 30
        geometry.vertical = 100
        let transform = GeometryTransform(geometry, distortion: 100, source: PixelSize(width: 1, height: 1))
        #expect(transform.outputSize == PixelSize(width: 1, height: 1))
    }
}

@Suite struct GuidedUprightTests {
    private let frame = PixelSize(width: 3000, height: 4000)

    private func lean(_ guide: PerspectiveGuide, _ solved: (vertical: Double, horizontal: Double, angle: Double)) -> Double {
        var geometry = GeometrySettings()
        geometry.vertical = solved.vertical
        geometry.horizontal = solved.horizontal
        geometry.angle = solved.angle
        let transform = GeometryTransform(geometry, distortion: 0, source: frame)
        func map(_ point: CGPoint) -> CGPoint { transform.outputPoint(CGPoint(x: point.x * 3000, y: point.y * 4000)) }
        let start = map(guide.start), end = map(guide.end)
        return atan2(end.x - start.x, end.y - start.y) * 180 / .pi
    }

    /// A line through the middle of the photo's height at `x`, leaning by `degrees` from vertical.
    private func upright(x: Double, degrees: Double) -> PerspectiveGuide {
        let shift = tan(degrees * .pi / 180) * 1200
        return PerspectiveGuide(start: CGPoint(x: (x * 3000 - shift) / 3000, y: 0.2), end: CGPoint(x: (x * 3000 + shift) / 3000, y: 0.8))
    }

    @Test func twoLeaningLinesBecomeVertical() {
        let guides = [upright(x: 0.2, degrees: -4), upright(x: 0.8, degrees: 3)]
        let solved = GuidedUpright.solve(guides, frame: frame)
        #expect(solved.horizontal == 0)
        for guide in guides { #expect(abs(lean(guide, solved)) < 0.1) }
    }

    @Test func oneLineOnlyTurnsThePhoto() {
        let guide = upright(x: 0.5, degrees: 3)
        let solved = GuidedUpright.solve([guide], frame: frame)
        #expect(solved.vertical == 0 && solved.horizontal == 0)
        #expect(abs(abs(solved.angle) - 3) < 0.05)
        #expect(abs(lean(guide, solved)) < 0.05)
    }

    @Test func noLinesChangeNothing() {
        let solved = GuidedUpright.solve([], frame: frame)
        #expect(solved.vertical == 0 && solved.horizontal == 0 && solved.angle == 0)
    }

    /// Two lines leave one of the three numbers open, and the smallest correction is the one to take.
    @Test func aWallAndAHorizonNeedOnlyASmallCorrection() {
        var truth = GeometrySettings()
        (truth.angle, truth.vertical, truth.horizontal) = (-1.4967, 20.6745, 5.1260)
        let size = PixelSize(width: 4032, height: 3024), transform = GeometryTransform(uncropped: truth, source: size)
        for a in stride(from: 0.05, through: 0.95, by: 0.1) {
            for b in stride(from: 0.05, through: 0.95, by: 0.1) {
                let guides = [PerspectiveGuide(start: transform.guidePoint(CGPoint(x: a * 4032, y: 500)), end: transform.guidePoint(CGPoint(x: a * 4032, y: 2500))),
                              PerspectiveGuide(start: transform.guidePoint(CGPoint(x: 500, y: b * 3024)), end: transform.guidePoint(CGPoint(x: 3500, y: b * 3024)))]
                let solved = GuidedUpright.solve(guides, frame: size)
                #expect(abs(solved.vertical) < 60 && abs(solved.horizontal) < 60, "\(a) \(b): \(solved)")
                var found = GeometrySettings()
                (found.vertical, found.horizontal, found.angle) = solved
                let after = GeometryTransform(uncropped: found, source: size)
                for (guide, isUpright) in zip(guides, [true, false]) {
                    let start = after.outputPoint(ofGuide: guide.start), end = after.outputPoint(ofGuide: guide.end)
                    #expect(abs(isUpright ? atan((end.x - start.x) / (end.y - start.y)) : atan((end.y - start.y) / (end.x - start.x))) * 180 / .pi < 0.2, "\(a) \(b)")
                }
            }
        }
    }

    @Test func impossibleLinesStayInRange() {
        let guides = [upright(x: 0.1, degrees: -44), upright(x: 0.9, degrees: 44)]
        let solved = GuidedUpright.solve(guides, frame: frame)
        #expect((-100...100).contains(solved.vertical) && (-45...45).contains(solved.angle))
    }

    /// The lens bends the photo's edges, and the best place for a crop is somewhere else than without it.
    @Test(arguments: [(100.0, 60.0, 40.0, 0.0), (-100, 60, 40, 0), (100, 100, -100, 5), (-100, -80, 60, -12), (60, 100, 0, 20), (-60, 0, 100, 30)])
    func theLargestCropMindsTheLens(distortion: Double, vertical: Double, horizontal: Double, angle: Double) {
        var geometry = GeometrySettings()
        (geometry.vertical, geometry.horizontal, geometry.angle) = (vertical, horizontal, angle)
        let transform = GeometryTransform(geometry, distortion: distortion, source: PixelSize(width: 4000, height: 3000)), found = transform.crop.width / 4000
        // The same with a preference for the middle, looked for everywhere.
        var best = 0.0
        for x in 5...20 {
            for y in 5...20 {
                let center = CGPoint(x: 4000 * Double(x) / 25, y: 3000 * Double(y) / 25)
                best = max(best, transform.largestScale(CGSize(width: 4000, height: 3000), at: center, steps: 8) - 0.3 * (pow(center.x / 4000 - 0.5, 2) + pow(center.y / 3000 - 0.5, 2)))
            }
        }
        #expect(found > best * 0.985, "\(found) of \(best)")
        #expect(transform.contains(transform.crop))
    }
}
