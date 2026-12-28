import Editor
import SwiftUI

/// Over the photo while a gradient is selected: where it's full and where it ends, and the handles that move that.
struct MaskOverlay: View {
    let tool: MaskTool
    @Environment(\.displayScale) private var scale

    var body: some View {
        // Read here, so that SwiftUI draws again when any of it changes.
        let handles = tool.handles, hovered = tool.hovered, isDragged = tool.draggedPart != nil
        Canvas { context, _ in
            guard let handles else { return }
            context.scaleBy(x: 1 / scale, y: 1 / scale)
            for line in handles.faint { draw(context, line, opacity: 0.6, dash: [6 * scale, 4 * scale]) }
            for line in handles.lines { draw(context, line, opacity: 1, dash: []) }
            for handle in handles.all { draw(context, handle, isHovered: handle.part == hovered, isDragged: isDragged && handle.part == hovered) }
        }
        .allowsHitTesting(false)
        .accessibilityChildren {
            ZStack {
                ForEach(handles?.all ?? []) { handle in
                    Rectangle().frame(width: 24, height: 24).position(x: handle.place.x / scale, y: handle.place.y / scale)
                        .accessibilityElement()
                        .accessibilityLabel(handle.part.name)
                        .accessibilityValue("\(Int((handle.place.x / scale).rounded())), \(Int((handle.place.y / scale).rounded()))")
                        .accessibilityAdjustableAction { tool.adjust(handle.part, up: $0 == .increment) }
                        .accessibilityAction(named: "Move Left") { tool.move(handle.part, by: CGSize(width: -10 * scale, height: 0)) }
                        .accessibilityAction(named: "Move Right") { tool.move(handle.part, by: CGSize(width: 10 * scale, height: 0)) }
                        .accessibilityAction(named: "Move Up") { tool.move(handle.part, by: CGSize(width: 0, height: -10 * scale)) }
                        .accessibilityAction(named: "Move Down") { tool.move(handle.part, by: CGSize(width: 0, height: 10 * scale)) }
                }
            }
        }
    }

    /// Light on dark, to be seen on any photo.
    private func draw(_ context: GraphicsContext, _ line: [CGPoint], opacity: Double, dash: [CGFloat]) {
        var path = Path()
        path.addLines(line)
        context.stroke(path, with: .color(.black.opacity(0.5 * opacity)), lineWidth: 3 * scale)
        context.stroke(path, with: .color(.white.opacity(opacity)), style: StrokeStyle(lineWidth: 1.5 * scale, dash: dash))
    }

    private func draw(_ context: GraphicsContext, _ handle: MaskHandles.Handle, isHovered: Bool, isDragged: Bool) {
        let radius = (isHovered ? 6 : 5) * scale
        let dot = Path(ellipseIn: CGRect(x: handle.place.x - radius, y: handle.place.y - radius, width: 2 * radius, height: 2 * radius))
        context.fill(dot, with: .color(isDragged ? .accentColor : .white))
        context.stroke(dot, with: .color(.black.opacity(0.6)), lineWidth: 1.5 * scale)
    }
}

private extension MaskHandles.Part {
    var name: String {
        switch self {
        case .full: "Where the mask is full"
        case .empty: "Where the mask ends"
        case .middle: "Gradient"
        case .center: "Ellipse"
        case .left: "Left edge"
        case .top: "Top edge"
        case .right: "Right edge"
        case .bottom: "Bottom edge"
        case .angle: "Angle"
        }
    }
}
