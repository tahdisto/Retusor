import Editor
import SwiftUI

/// Over the photo while it's retouched: what's painted and not restored yet, a mark for each stroke, and what's around the
/// selected one.
struct RetouchOverlay: View {
    let tool: RetouchTool
    @Environment(\.displayScale) private var scale

    var body: some View {
        // Read here, so that SwiftUI draws again when any of it changes.
        let marks = tool.marks, washes = tool.washes, outlined = tool.outlined, selected = tool.selected, hovered = tool.hovered
        Canvas { context, _ in
            context.scaleBy(x: 1 / scale, y: 1 / scale)
            for wash in washes { draw(context, Path(wash), fill: 0.3) }
            if let outlined { draw(context, Path(outlined), fill: 0) }
            for mark in marks { draw(context, mark, isSelected: mark.id == selected, isHovered: mark.id == hovered) }
        }
        .allowsHitTesting(false)
        .accessibilityChildren {
            ZStack {
                ForEach(marks) { mark in
                    Rectangle().frame(width: 24, height: 24).position(x: mark.place.x / scale, y: mark.place.y / scale)
                        .accessibilityElement()
                        .accessibilityLabel("Stroke \(mark.number)")
                        .accessibilityAddTraits(mark.id == selected ? [.isButton, .isSelected] : .isButton)
                        .accessibilityAction { tool.select(mark.id) }
                        .accessibilityAction(named: "Delete") { tool.delete(mark.id) }
                }
            }
        }
    }

    /// A light line on a dark one, to be seen on any photo, around the whole of it: where a stroke crosses itself, the lines
    /// inside are wiped away.
    private func draw(_ context: GraphicsContext, _ shape: Path, fill: Double) {
        context.drawLayer { layer in
            layer.stroke(shape, with: .color(.black.opacity(0.6)), lineWidth: 4 * scale)
            layer.stroke(shape, with: .color(.white), lineWidth: 2 * scale)
            layer.blendMode = .clear
            layer.fill(shape, with: .color(.black))
            layer.blendMode = .normal
            if fill > 0 { layer.fill(shape, with: .color(.white.opacity(fill))) }
        }
    }

    /// Hollow, so that what's restored can be seen in it.
    private func draw(_ context: GraphicsContext, _ mark: RetouchTool.Mark, isSelected: Bool, isHovered: Bool) {
        let radius = (isSelected || isHovered ? 6 : 5) * scale
        let ring = Path(ellipseIn: CGRect(x: mark.place.x - radius, y: mark.place.y - radius, width: 2 * radius, height: 2 * radius))
        if isSelected { context.fill(ring, with: .color(.accentColor)) } else if isHovered { context.fill(ring, with: .color(.white.opacity(0.35))) }
        context.stroke(ring, with: .color(.black.opacity(0.6)), lineWidth: 3.5 * scale)
        context.stroke(ring, with: .color(.white), lineWidth: 1.5 * scale)
    }
}
