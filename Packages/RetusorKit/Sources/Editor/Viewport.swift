import CoreGraphics
import Edits

/// How far the toolbar and the panel reach over the canvas from each side, in the screen's own pixels.
public struct CanvasInsets: Equatable, Sendable {
    public var top, left, bottom, right: Double

    public init(top: Double = 0, left: Double = 0, bottom: Double = 0, right: Double = 0) {
        (self.top, self.left, self.bottom, self.right) = (top, left, bottom, right)
    }
}

/// Which part of the picture the canvas shows, and how large. Canvas sizes are in the screen's own pixels, from the top left.
public struct Viewport: Equatable, Sendable {
    public enum Zoom: Equatable, Sendable {
        case fit
        /// 1 is one pixel of the photo on one pixel of the screen.
        case scale(Double)
    }

    public static let largest = 8.0

    public var zoom = Zoom.fit
    /// The point of the picture in the middle of the canvas's free part, 0…1.
    public var center = CGPoint(x: 0.5, y: 0.5)
    /// Fit and the edges keep to what's left free; an enlarged picture goes on underneath.
    public var covered = CanvasInsets()

    public init() {}

    /// Back to the whole picture.
    public mutating func showAll() {
        zoom = .fit
        center = CGPoint(x: 0.5, y: 0.5)
    }

    /// What to render and where it goes: `region` in whole pixels of the picture, `scale` as shown, `frame` on the canvas.
    public func layout(canvas: PixelSize, output: PixelSize) -> (region: CGRect, scale: Double, frame: CGRect) {
        guard canvas.width > 0, canvas.height > 0, output.width > 0, output.height > 0 else { return (.zero, 1, .zero) }
        let scale = scale(canvas: canvas, output: output), origin = roundedOrigin(canvas: canvas, output: output)
        let visible = CGRect(x: -origin.x / scale, y: -origin.y / scale, width: Double(canvas.width) / scale, height: Double(canvas.height) / scale)
        let region = visible.integral.intersection(CGRect(origin: .zero, size: output.cgSize))
        return (region, scale, place(region, canvas: canvas, output: output))
    }

    /// Where a part of the picture is on the canvas now, visible or not.
    public func place(_ region: CGRect, canvas: PixelSize, output: PixelSize) -> CGRect {
        let scale = scale(canvas: canvas, output: output), origin = roundedOrigin(canvas: canvas, output: output)
        return CGRect(x: origin.x + region.minX * scale, y: origin.y + region.minY * scale, width: region.width * scale, height: region.height * scale)
    }

    /// The point of the picture at a point of the canvas, in the picture's pixels.
    public func outputPoint(_ point: CGPoint, canvas: PixelSize, output: PixelSize) -> CGPoint {
        let scale = scale(canvas: canvas, output: output), origin = roundedOrigin(canvas: canvas, output: output)
        return CGPoint(x: (point.x - origin.x) / scale, y: (point.y - origin.y) / scale)
    }

    public func scale(canvas: PixelSize, output: PixelSize) -> Double {
        switch zoom {
        case .fit: fit(canvas: canvas, output: output)
        case .scale(let scale): scale
        }
    }

    /// Zooms, keeping the point of the picture under `point` where it is.
    public mutating func magnify(by factor: Double, at point: CGPoint, canvas: PixelSize, output: PixelSize) {
        guard canvas.width > 0, canvas.height > 0, output.width > 0, output.height > 0 else { return }
        let before = scale(canvas: canvas, output: output), least = fit(canvas: canvas, output: output)
        let after = min(Self.largest, before * factor)
        guard after > least * 1.0001 else {
            showAll()
            return
        }
        let origin = origin(canvas: canvas, output: output)
        let kept = CGPoint(x: (point.x - origin.x) / before, y: (point.y - origin.y) / before)
        zoom = .scale(after)
        let middle = middle(of: canvas)
        center = CGPoint(x: (middle.x - point.x + kept.x * after) / (Double(output.width) * after),
                         y: (middle.y - point.y + kept.y * after) / (Double(output.height) * after))
        settle(canvas: canvas, output: output)
    }

    /// Moves the picture with the pointer.
    public mutating func pan(by distance: CGSize, canvas: PixelSize, output: PixelSize) {
        guard zoom != .fit, canvas.width > 0, canvas.height > 0, output.width > 0, output.height > 0 else { return }
        let scale = scale(canvas: canvas, output: output)
        center.x -= distance.width / (Double(output.width) * scale)
        center.y -= distance.height / (Double(output.height) * scale)
        settle(canvas: canvas, output: output)
    }

    /// Moves the picture so that a point of it, in its pixels, is in the free part, unless it is already.
    public mutating func reveal(_ point: CGPoint, canvas: PixelSize, output: PixelSize) {
        guard zoom != .fit, output.width > 0, output.height > 0 else { return }
        let there = place(CGRect(origin: point, size: .zero), canvas: canvas, output: output).origin
        guard !free(of: canvas).contains(there) else { return }
        center = CGPoint(x: point.x / Double(output.width), y: point.y / Double(output.height))
        settle(canvas: canvas, output: output)
    }

    /// Fit never enlarges: a small photo is shown pixel for pixel.
    private func fit(canvas: PixelSize, output: PixelSize) -> Double {
        let free = free(of: canvas)
        return min(1, free.width / Double(max(1, output.width)), free.height / Double(max(1, output.height)))
    }

    /// The part of the canvas nothing lies over.
    private func free(of canvas: PixelSize) -> CGRect {
        CGRect(x: covered.left, y: covered.top, width: max(1, Double(canvas.width) - covered.left - covered.right),
               height: max(1, Double(canvas.height) - covered.top - covered.bottom))
    }

    private func middle(of canvas: PixelSize) -> CGPoint {
        let free = free(of: canvas)
        return CGPoint(x: free.midX, y: free.midY)
    }

    /// Where the picture's top left corner is on the canvas. A side that fits is centered in the free part, a longer one covers it.
    private func origin(canvas: PixelSize, output: PixelSize) -> CGPoint {
        let scale = scale(canvas: canvas, output: output), free = free(of: canvas)
        func place(_ start: Double, _ room: Double, _ pixels: Int, _ center: Double) -> Double {
            let length = Double(pixels) * scale
            return start + (length <= room ? (room - length) / 2 : min(0, max(room - length, room / 2 - center * length)))
        }
        return CGPoint(x: place(free.minX, free.width, output.width, center.x), y: place(free.minY, free.height, output.height, center.y))
    }

    /// On whole pixels, so that at 100% nothing is resampled.
    private func roundedOrigin(canvas: PixelSize, output: PixelSize) -> CGPoint {
        let origin = origin(canvas: canvas, output: output)
        return CGPoint(x: origin.x.rounded(), y: origin.y.rounded())
    }

    /// Takes the center back to where the edges let it be.
    private mutating func settle(canvas: PixelSize, output: PixelSize) {
        let scale = scale(canvas: canvas, output: output), origin = origin(canvas: canvas, output: output), middle = middle(of: canvas)
        center = CGPoint(x: (middle.x - origin.x) / (Double(output.width) * scale), y: (middle.y - origin.y) / (Double(output.height) * scale))
    }
}
