import Editor
import SwiftUI

/// The photo in the window.
struct PhotoCanvas: View {
    let state: AppState
    let model: EditorModel

    var body: some View {
        // Read here, so that SwiftUI updates the canvas when any of it changes.
        Canvas(state: state, model: model, changes: [model.frame?.milliseconds ?? 0, model.viewport.center.x, model.viewport.center.y,
                                                     model.viewport.scale(canvas: model.canvasSize, output: model.pictureSize)],
               hasPreview: model.preview != nil && model.frame == nil)
    }

    private struct Canvas: NSViewRepresentable {
        let state: AppState
        let model: EditorModel
        let changes: [Double]
        let hasPreview: Bool

        func makeNSView(context: Context) -> CanvasView { CanvasView(state: state, model: model) }
        func updateNSView(_ view: CanvasView, context: Context) { view.needsDisplay = true }
    }
}
