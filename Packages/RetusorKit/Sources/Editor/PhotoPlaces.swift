import CoreGraphics
import Edits

/// Where places of the photo are on the canvas now, for tools that paint and draw on it. The photo's are in its own pixels,
/// from the top left of the upright photo before any crop, and the canvas's in the screen's.
struct PhotoPlaces {
    let transform: GeometryTransform
    private let viewport: Viewport
    private let canvas: PixelSize
    /// Of the photo that's drawn from where the engine takes its pixels as they are.
    private let shift: CGSize
    /// Pixels of the canvas for one of the finished picture's.
    private let zoom: Double

    init(_ transform: GeometryTransform, viewport: Viewport, canvas: PixelSize) {
        (self.transform, self.viewport, self.canvas) = (transform, viewport, canvas)
        zoom = viewport.scale(canvas: canvas, output: transform.outputSize)
        shift = zoom >= 1 ? transform.alignment : .zero
    }

    /// The finished picture on the canvas, visible or not.
    var picture: CGRect { viewport.place(transform.outputRect, canvas: canvas, output: transform.outputSize) }
    /// The part of it that's on screen.
    var visible: CGRect {
        let picture = picture, visible = picture.intersection(viewport.free(of: canvas))
        return visible.isEmpty ? picture : visible
    }

    func inPhoto(_ point: CGPoint) -> CGPoint {
        let source = transform.sourcePoint(viewport.outputPoint(point, canvas: canvas, output: transform.outputSize))
        return CGPoint(x: source.x - shift.width, y: source.y - shift.height)
    }

    func onCanvas(_ point: CGPoint) -> CGPoint {
        let point = transform.outputPoint(CGPoint(x: point.x + shift.width, y: point.y + shift.height))
        return viewport.place(CGRect(origin: point, size: .zero), canvas: canvas, output: transform.outputSize).origin
    }

    /// Pixels of the canvas for one of the photo's, there.
    func scale(at source: CGPoint) -> Double { zoom / max(1e-6, transform.photoPixels(at: transform.outputPoint(source))) }

    /// How much of the photo a length on the canvas covers, there.
    func length(_ length: Double, at point: CGPoint) -> Double {
        length / zoom * transform.photoPixels(at: viewport.outputPoint(point, canvas: canvas, output: transform.outputSize))
    }

    /// Past the horizon of a strong perspective there's nothing of the photo's plane, and just before it places are farther away
    /// than a stroke can hold.
    static func reached(_ points: [CGPoint]) -> [CGPoint] { points.filter { abs($0.x) < 1e6 && abs($0.y) < 1e6 } }

    /// What's straight on the canvas may be bent on the photo, by the lens.
    func straight(from start: CGPoint, to end: CGPoint) -> [CGPoint] {
        let steps = transform.distortionK == 0 ? 1 : max(1, Int((hypot(end.x - start.x, end.y - start.y) / 16).rounded(.up)))
        return (1...steps).map { step in
            let t = Double(step) / Double(steps)
            return inPhoto(CGPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t))
        }
    }

    /// The edge of a brush around a place in the photo: round there, it may be an oval here.
    func ring(_ center: CGPoint, _ radius: Double) -> [CGPoint] {
        (0..<48).map { step in
            let angle = Double(step) / 48 * 2 * .pi
            return onCanvas(CGPoint(x: center.x + radius * cos(angle), y: center.y + radius * sin(angle)))
        }
    }
}

extension EditorModel {
    /// Nil without a photo.
    var places: PhotoPlaces? { geometry.map { PhotoPlaces($0, viewport: viewport, canvas: canvasSize) } }
}

extension GeometryTransform {
    var outputRect: CGRect { CGRect(origin: .zero, size: outputSize.cgSize) }
}
