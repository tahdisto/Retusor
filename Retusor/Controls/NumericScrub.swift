import SwiftUI

/// Makes a label a drag target for the value beside it.
private struct NumericScrub: ViewModifier {
    let value: Double
    /// How much a point of the drag adds. Dragged values are multiples of it.
    let step: Double
    let onBegin: () -> Void
    let onChange: (Double) -> Void
    let onEnd: () -> Void
    @State private var start: Double?

    func body(content: Content) -> some View {
        content
            .contentShape(Rectangle())
            .pointerStyle(.columnResize)
            .gesture(DragGesture(minimumDistance: 1)
                .onChanged { drag in
                    if start == nil {
                        start = value
                        onBegin()
                    }
                    guard let start else { return }
                    onChange(((start + drag.translation.width * step) / step).rounded() * step)
                }
                .onEnded { _ in
                    start = nil
                    onEnd()
                })
            .onDisappear {
                if start != nil { onEnd() }
                start = nil
            }
    }
}

extension View {
    func scrubbable(_ value: Double, step: Double, onBegin: @escaping () -> Void, onChange: @escaping (Double) -> Void, onEnd: @escaping () -> Void) -> some View {
        modifier(NumericScrub(value: value, step: step, onBegin: onBegin, onChange: onChange, onEnd: onEnd))
    }
}
