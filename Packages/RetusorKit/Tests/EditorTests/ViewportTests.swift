import CoreGraphics
import Edits
import Testing
@testable import Editor

@Suite struct ViewportTests {
    private let canvas = PixelSize(width: 1512, height: 982), photo = PixelSize(width: 4032, height: 3024)

    @Test func fitAndHundredPercent() {
        var view = Viewport()
        let fit = view.layout(canvas: canvas, output: photo)
        #expect(fit.region == CGRect(origin: .zero, size: photo.cgSize) && abs(fit.scale - 982.0 / 3024) < 1e-9)
        #expect(abs(fit.frame.midX - 756) <= 0.5 && abs(fit.frame.midY - 491) <= 0.5 && abs(fit.frame.height - 982) < 1)

        view.zoom = .scale(1)
        let full = view.layout(canvas: canvas, output: photo)
        #expect(full.region.size == canvas.cgSize && full.scale == 1 && full.frame == CGRect(origin: .zero, size: canvas.cgSize))
        view.center = CGPoint(x: 0, y: 1)
        #expect(view.layout(canvas: canvas, output: photo).region == CGRect(x: 0, y: 3024 - 982, width: 1512, height: 982))
    }

    @Test func aSmallPhotoIsNotMadeLarger() {
        let small = PixelSize(width: 300, height: 200), fit = Viewport().layout(canvas: canvas, output: small)
        #expect(fit.scale == 1 && fit.region == CGRect(x: 0, y: 0, width: 300, height: 200) && fit.frame == CGRect(x: 606, y: 391, width: 300, height: 200))
    }

    @Test func onlyWhatIsVisibleIsAskedFor() {
        var view = Viewport()
        view.zoom = .scale(4)
        let close = view.layout(canvas: canvas, output: photo)
        #expect(close.region.width <= 1512 / 4 + 2 && close.region.height <= 982 / 4 + 2 && close.scale == 4)
        #expect(close.region == close.region.integral)
        #expect(close.frame.minX <= 0 && close.frame.maxX >= 1512 && close.frame.width == close.region.width * 4)
    }

    @Test func magnifyKeepsThePointUnderTheCursor() {
        var view = Viewport()
        view.zoom = .scale(0.6)
        let cursor = CGPoint(x: 900, y: 300)
        // Exactly; the picture itself is drawn on whole pixels, half a pixel off at most each way.
        let start = CGPoint(x: 2016 + (900 - 756) / 0.6, y: 1512 + (300 - 491) / 0.6)
        for step in 0..<20 {
            view.magnify(by: step < 14 ? 1.12 : 0.95, at: cursor, canvas: canvas, output: photo)
            let now = view.outputPoint(cursor, canvas: canvas, output: photo), scale = view.scale(canvas: canvas, output: photo)
            #expect(abs(now.x - start.x) * scale < 0.501 && abs(now.y - start.y) * scale < 0.501)
        }
    }

    @Test func zoomStopsAtFitAndAtEight() {
        var view = Viewport()
        view.magnify(by: 100, at: CGPoint(x: 700, y: 500), canvas: canvas, output: photo)
        #expect(view.zoom == .scale(8))
        view.magnify(by: 0.001, at: CGPoint(x: 100, y: 100), canvas: canvas, output: photo)
        #expect(view.zoom == .fit)
    }

    @Test func panStopsAtTheEdges() {
        var view = Viewport()
        view.zoom = .scale(1)
        view.pan(by: CGSize(width: -100, height: 40), canvas: canvas, output: photo)
        #expect(view.layout(canvas: canvas, output: photo).region.origin == CGPoint(x: (4032 - 1512) / 2 + 100, y: (3024 - 982) / 2 - 40))
        view.pan(by: CGSize(width: 99_999, height: 99_999), canvas: canvas, output: photo)
        #expect(view.layout(canvas: canvas, output: photo).region.origin == .zero)
        // And comes back at once, without first using up what went past the edge.
        view.pan(by: CGSize(width: -10, height: -10), canvas: canvas, output: photo)
        #expect(view.layout(canvas: canvas, output: photo).region.origin == CGPoint(x: 10, y: 10))
        // A photo that fits has nowhere to go.
        view = Viewport()
        view.pan(by: CGSize(width: 50, height: 50), canvas: canvas, output: photo)
        #expect(view == Viewport())
    }

    @Test func anOldFrameIsDrawnWhereItsPixelsAreNow() {
        var view = Viewport()
        view.zoom = .scale(1)
        let region = view.layout(canvas: canvas, output: photo).region
        view.pan(by: CGSize(width: 30, height: -20), canvas: canvas, output: photo)
        #expect(view.place(region, canvas: canvas, output: photo) == CGRect(x: 30, y: -20, width: 1512, height: 982))
    }

    @Test func nothingToShowIn() {
        let empty = Viewport().layout(canvas: PixelSize(width: 0, height: 0), output: photo)
        #expect(empty.region.isEmpty)
    }
}
