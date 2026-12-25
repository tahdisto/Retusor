import Editor
import SwiftUI

struct AppCommands: Commands {
    let state: AppState
    let model: EditorModel

    var body: some Commands {
        CommandGroup(replacing: .appInfo) { Button("About Retușor", systemImage: "info.circle") { About.show() } }
        CommandGroup(replacing: .newItem) { FileItems(state: state, model: model) }
        CommandGroup(replacing: .undoRedo) { EditItems(state: state, model: model) }
        CommandGroup(before: .toolbar) { ViewItems(state: state, model: model) }
        CommandMenu("Image") { ImageItems(state: state, model: model) }
        // The system's own items there have nothing to open.
        CommandGroup(replacing: .help) {}
        CommandGroup(replacing: .sidebar) {}
    }
}

private struct FileItems: View {
    let state: AppState
    let model: EditorModel

    var body: some View {
        Button("Open…", systemImage: "folder") { state.openPanel() }
            .keyboardShortcut("o")
        Button("Open from Photos…", systemImage: "photo.on.rectangle") { state.picksFromPhotos = true }
            .keyboardShortcut("o", modifiers: [.command, .shift])
        Divider()
        Button("Export…", systemImage: "square.and.arrow.up") { state.exports = true }
            .keyboardShortcut("e", modifiers: [.command, .shift])
            .disabled(model.phase != .ready || state.hasSheet)
    }
}

private struct EditItems: View {
    let state: AppState
    let model: EditorModel

    var body: some View {
        // Never disabled: they also undo typing, which the model knows nothing about.
        Button("Undo", systemImage: "arrow.uturn.backward") { if !typing(#selector(UndoManager.undo)), !state.hasSheet { model.undo() } }
            .keyboardShortcut("z")
        Button("Redo", systemImage: "arrow.uturn.forward") { if !typing(#selector(UndoManager.redo)), !state.hasSheet { model.redo() } }
            .keyboardShortcut("z", modifiers: [.command, .shift])
        Divider()
        Button("Reset All Edits", systemImage: "arrow.counterclockwise") { model.resetAll() }
            .disabled(!model.canReset || state.hasSheet)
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

private struct ImageItems: View {
    let state: AppState
    let model: EditorModel

    var body: some View {
        Group {
            Button("Crop", systemImage: "crop") { state.tab = .crop }
                .keyboardShortcut("r", modifiers: [])
                .disabled(state.tab == .crop)
            Toggle("HDR", systemImage: "sun.max", isOn: Binding(get: { model.isHDR }, set: { model.setHDR($0) }))
                .disabled(model.isOnFilm)
            Divider()
            Button("Rotate Left", systemImage: "rotate.left") { state.crop.turn(clockwise: false) }
                .keyboardShortcut("[")
            Button("Rotate Right", systemImage: "rotate.right") { state.crop.turn(clockwise: true) }
                .keyboardShortcut("]")
            Button("Flip Horizontally", systemImage: "arrow.left.and.right.righttriangle.left.righttriangle.right") { state.crop.flip(horizontally: true) }
            Button("Flip Vertically", systemImage: "arrow.up.and.down.righttriangle.up.righttriangle.down") { state.crop.flip(horizontally: false) }
        }
        .disabled(model.phase != .ready || model.isReadOnly || state.hasSheet)
    }
}

private struct ViewItems: View {
    @Bindable var state: AppState
    let model: EditorModel

    var body: some View {
        Group {
            Button("Zoom to Fit", systemImage: "arrow.up.left.and.down.right.and.arrow.up.right.and.down.left") { model.viewport.showAll() }
                .keyboardShortcut("0")
            Button("Zoom to 100%", systemImage: "1.magnifyingglass") { model.viewport.zoom = .scale(1) }
                .keyboardShortcut("1")
            Button("Zoom In", systemImage: "plus.magnifyingglass") { state.zoom(by: 1.5) }
                .keyboardShortcut("+")
            Button("Zoom Out", systemImage: "minus.magnifyingglass") { state.zoom(by: 1 / 1.5) }
                .keyboardShortcut("-")
            Divider()
            // These keys do more than a menu can, held or in the Crop tab, so AppDelegate takes them first.
            Toggle("Show Original", systemImage: "square.split.2x1", isOn: Bindable(model).showsOriginal)
                .keyboardShortcut("\\", modifiers: [])
            Toggle("Photo Only", systemImage: "photo", isOn: $state.photoOnly)
                .keyboardShortcut("f", modifiers: [])
        }
        .disabled(model.phase != .ready || state.hasSheet)
        Divider()
        // ⌘1 is for 100%.
        Picker("Tools", selection: Binding(get: { state.tab }, set: { (state.tab, state.showsPanel) = ($0, true) })) {
            ForEach(Array(PanelTab.allCases.enumerated()), id: \.element) { index, tab in
                Text(tab.rawValue).tag(tab).keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: [.command, .option])
            }
        }
        .pickerStyle(.inline)
        .labelsHidden()
        .disabled(model.phase != .ready || state.hasSheet)
        Button(state.showsPanel ? "Hide Panel" : "Show Panel", systemImage: "sidebar.right") { state.showsPanel.toggle() }
            .keyboardShortcut("i", modifiers: [.command, .option])
            .disabled(model.phase != .ready || state.photoOnly)
        Divider()
    }
}
