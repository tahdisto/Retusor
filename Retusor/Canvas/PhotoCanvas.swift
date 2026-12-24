import Editor
import Engine
import SwiftUI

/// The photo in the window.
struct PhotoCanvas: View {
    let state: AppState
    let model: EditorModel

    var body: some View {
        // Read here, so that SwiftUI updates the canvas when any of it changes.
        Canvas(state: state, model: model, frame: model.frame, viewport: model.viewport,
               hasPreview: model.preview != nil && model.frame == nil, picksWhite: state.picksWhite)
    }

    private struct Canvas: NSViewRepresentable {
        let state: AppState
        let model: EditorModel
        let frame: RenderedFrame?
        let viewport: Viewport
        let hasPreview: Bool
        let picksWhite: Bool

        func makeNSView(context: Context) -> CanvasView { CanvasView(state: state, model: model) }
        func updateNSView(_ view: CanvasView, context: Context) {
            view.needsDisplay = true
            view.window?.invalidateCursorRects(for: view)
        }
    }
}
