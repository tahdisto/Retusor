import Editor
import Engine
import IOSurface
import SwiftUI

/// The photo in the window, going on under the toolbar and the panel.
struct PhotoCanvas: View {
    let state: AppState
    let model: EditorModel

    var body: some View {
        GeometryReader { room in
            // Read here, so that SwiftUI updates the canvas when any of it changes.
            Canvas(state: state, model: model, isShown: state.mode == .photo, frame: model.frame, viewport: model.viewport,
                   hasPreview: model.preview != nil && model.frame == nil, thumbnail: model.thumbnail?.surface, picksWhite: state.picksWhite, isHandHeld: state.isHandHeld, cropFrame: state.tab == .crop ? state.crop.frame : nil,
                   drawsGuides: state.crop.drawsGuides, brush: brush, isHDR: model.isShownInHDR, covered: covered(room.safeAreaInsets))
                .ignoresSafeArea()
        }
        .overlay { if state.mode == .photo, state.tab == .retouch, model.phase == .ready { RetouchOverlay(tool: state.retouch).ignoresSafeArea() } }
        .overlay { if state.mode == .photo, state.tab == .crop, model.phase == .ready { CropOverlay(tool: state.crop).ignoresSafeArea() } }
    }

    /// Nil while there's nothing to paint with.
    private var brush: RetouchTool.Brush? { state.tab == .retouch && state.mode == .photo && !model.isReadOnly && model.phase == .ready ? state.retouch.brush : nil }

    /// The crop's handles need room around the photo.
    private func covered(_ insets: EdgeInsets) -> EdgeInsets {
        // Nothing lies over it then, whatever the hidden title bar takes.
        let insets = state.photoOnly ? EdgeInsets() : insets
        guard state.tab == .crop else { return insets }
        let room = 24.0
        return EdgeInsets(top: insets.top + room, leading: insets.leading + room, bottom: insets.bottom + room, trailing: insets.trailing + room)
    }

    private struct Canvas: NSViewRepresentable {
        let state: AppState
        let model: EditorModel
        let isShown: Bool
        let frame: RenderedFrame?
        let viewport: Viewport
        let hasPreview: Bool
        let thumbnail: IOSurface?
        let picksWhite: Bool
        let isHandHeld: Bool
        let cropFrame: CGRect?
        let drawsGuides: Bool
        let brush: RetouchTool.Brush?
        let isHDR: Bool
        /// By the toolbar and the panel.
        let covered: EdgeInsets

        func makeNSView(context: Context) -> CanvasView { CanvasView(state: state, model: model) }
        func updateNSView(_ view: CanvasView, context: Context) {
            view.covered = covered
            view.isShown = isShown
            view.cropFrame = cropFrame
            view.tool = drawsGuides || picksWhite
            view.isHandHeld = isHandHeld
            view.brush = brush
            view.followPointer()
            view.isHDR = isHDR
            view.needsDisplay = true
        }
    }
}
