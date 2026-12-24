import Editor
import SwiftUI

struct AppCommands: Commands {
    let state: AppState
    let model: EditorModel

    var body: some Commands {
        CommandGroup(replacing: .appInfo) { Button("About Retușor", systemImage: "info.circle") { About.show() } }
        CommandGroup(replacing: .newItem) { FileItems(state: state) }
        CommandGroup(replacing: .undoRedo) { EditItems(model: model) }
        CommandGroup(before: .toolbar) { ViewItems(state: state, model: model) }
    }
}

private struct FileItems: View {
    let state: AppState

    var body: some View {
        Button("Open…") { state.openPanel() }
            .keyboardShortcut("o")
        Button("Open from Photos…") { state.picksFromPhotos = true }
            .keyboardShortcut("o", modifiers: [.command, .shift])
    }
}

private struct EditItems: View {
    let model: EditorModel

    var body: some View {
        // Never disabled: they also undo typing, which the model knows nothing about.
        Button("Undo") { if !typing(#selector(UndoManager.undo)) { model.undo() } }
            .keyboardShortcut("z")
        Button("Redo") { if !typing(#selector(UndoManager.redo)) { model.redo() } }
            .keyboardShortcut("z", modifiers: [.command, .shift])
        Divider()
        Button("Reset All Edits") { model.resetAll() }
            .disabled(model.phase != .ready || model.isReadOnly || model.settings.isIdentity)
    }

    /// While a number is being typed, undo is about the typing.
    private func typing(_ action: Selector) -> Bool {
        guard let text = NSApp.keyWindow?.firstResponder as? NSText, let undo = text.undoManager else { return false }
        if action == #selector(UndoManager.undo) {
            guard undo.canUndo else { return false }
            undo.undo()
        } else {
            guard undo.canRedo else { return false }
            undo.redo()
        }
        return true
    }
}

private struct ViewItems: View {
    @Bindable var state: AppState
    let model: EditorModel

    var body: some View {
        Group {
            Button("Zoom to Fit") { model.viewport = Viewport() }
                .keyboardShortcut("0")
            Button("Zoom to 100%") { model.viewport.zoom = .scale(1) }
                .keyboardShortcut("1")
            Button("Zoom In") { state.zoom(by: 1.5) }
                .keyboardShortcut("+")
            Button("Zoom Out") { state.zoom(by: 1 / 1.5) }
                .keyboardShortcut("-")
            Divider()
            Toggle("Photo Only", isOn: $state.photoOnly)
        }
        .disabled(model.phase != .ready)
        Button(state.showsPanel ? "Hide Panel" : "Show Panel") { state.showsPanel.toggle() }
            .keyboardShortcut("i", modifiers: [.command, .option])
        Divider()
    }
}
