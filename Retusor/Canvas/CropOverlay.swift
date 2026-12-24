import Editor
import SwiftUI

/// Drawn over the whole photo while it's cropped: what's cut off fades into the canvas, and the crop has its frame and
/// handles.
struct CropOverlay: View {
    let tool: CropTool
    @Environment(\.displayScale) private var scale

    var body: some View {
        // Read here, so that SwiftUI draws again when any of it changes.
        let frame = tool.frame, guides = tool.guides + [tool.newGuide].compactMap(\.self), isDragging = tool.isDragging, drawsGuides = tool.drawsGuides
        Canvas { context, size in
            guard let frame else { return }
            let crop = CGRect(x: frame.minX / scale, y: frame.minY / scale, width: frame.width / scale, height: frame.height / scale)
            var outside = Path(CGRect(origin: .zero, size: size))
            outside.addRect(crop)
            context.fill(outside, with: .color(Color(nsColor: Appearance.canvas).opacity(isDragging ? 0.5 : 0.7)), style: FillStyle(eoFill: true))
            drawGrid(context, crop, opacity: isDragging ? 0.5 : 0.25)
            context.stroke(Path(crop.insetBy(dx: -0.5, dy: -0.5)), with: .color(.black.opacity(0.35)), lineWidth: 2)
            context.stroke(Path(crop), with: .color(.white.opacity(0.9)), lineWidth: 1)
            if !drawsGuides { drawHandles(context, crop) }
            for line in guides { draw(context, line) }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// Thirds.
    private func drawGrid(_ context: GraphicsContext, _ crop: CGRect, opacity: Double) {
        var lines = Path()
        for third in [1.0 / 3, 2.0 / 3] {
            lines.move(to: CGPoint(x: crop.minX + crop.width * third, y: crop.minY))
            lines.addLine(to: CGPoint(x: crop.minX + crop.width * third, y: crop.maxY))
            lines.move(to: CGPoint(x: crop.minX, y: crop.minY + crop.height * third))
            lines.addLine(to: CGPoint(x: crop.maxX, y: crop.minY + crop.height * third))
        }
        context.stroke(lines, with: .color(.white.opacity(opacity)), lineWidth: 0.5)
    }

    /// Angles around the corners and bars on the edges, just outside the frame.
    private func drawHandles(_ context: GraphicsContext, _ crop: CGRect) {
        let around = crop.insetBy(dx: -1.5, dy: -1.5), arm = min(20, crop.width / 3, crop.height / 3)
        var handles = Path()
        for (x, dx) in [(around.minX, arm), (around.maxX, -arm)] {
            for (y, dy) in [(around.minY, arm), (around.maxY, -arm)] {
                handles.move(to: CGPoint(x: x + dx, y: y))
                handles.addLine(to: CGPoint(x: x, y: y))
                handles.addLine(to: CGPoint(x: x, y: y + dy))
            }
            handles.move(to: CGPoint(x: x, y: around.midY - arm / 2))
            handles.addLine(to: CGPoint(x: x, y: around.midY + arm / 2))
        }
        for y in [around.minY, around.maxY] {
            handles.move(to: CGPoint(x: around.midX - arm / 2, y: y))
            handles.addLine(to: CGPoint(x: around.midX + arm / 2, y: y))
        }
        context.stroke(handles, with: .color(.black.opacity(0.35)), style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
        context.stroke(handles, with: .color(.white), style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
    }

    private func draw(_ context: GraphicsContext, _ line: CropTool.Line) {
        let start = CGPoint(x: line.start.x / scale, y: line.start.y / scale), end = CGPoint(x: line.end.x / scale, y: line.end.y / scale)
        var path = Path()
        path.move(to: start)
        path.addLine(to: end)
        // Dark under light, to be seen on any photo.
        context.stroke(path, with: .color(.black.opacity(0.5)), lineWidth: 3)
        context.stroke(path, with: .color(.accentColor), lineWidth: 1.5)
        for point in [start, end] {
            let dot = Path(ellipseIn: CGRect(x: point.x - 4, y: point.y - 4, width: 8, height: 8))
            context.fill(dot, with: .color(.white))
            context.stroke(dot, with: .color(.accentColor), lineWidth: 1.5)
        }
    }
}
