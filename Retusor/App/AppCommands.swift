import Editor
import SwiftUI

struct AppCommands: Commands {
    let state: AppState
    let model: EditorModel

    var body: some Commands {
        CommandGroup(replacing: .appInfo) { Button("About Retușor", systemImage: "info.circle") { About.show() } }
        CommandGroup(replacing: .newItem) { FileItems(state: state, model: model) }
        CommandGroup(replacing: .undoRedo) { EditItems(state: state, model: model) }
        // Copy and Paste themselves are the system's, and reach the app's delegate when they aren't about text.
        CommandGroup(after: .pasteboard) {
            Button("Copy Edits…") { state.askWhatToCopy() }
                .keyboardShortcut("c", modifiers: [.command, .shift])
                .disabled(!state.canCopyEdits)
            Button("Deselect All") { NSApp.sendAction(#selector(NSCollectionView.deselectAll(_:)), to: nil, from: nil) }
                .keyboardShortcut("a", modifiers: [.command, .shift])
        }
        CommandGroup(before: .toolbar) { ViewItems(state: state, model: model) }
        CommandMenu("Image") { ImageItems(state: state, model: model) }
        // The system's own item there has nothing to open.
        CommandGroup(replacing: .help) { Button("Retușor Help", systemImage: "questionmark.circle") { NSWorkspace.shared.open(About.page) } }
        CommandGroup(replacing: .sidebar) {}
    }
}

private struct FileItems: View {
    let state: AppState
    let model: EditorModel

    var body: some View {
        Group {
            Button("Open…", systemImage: "folder") { state.openPanel() }
                .keyboardShortcut("o")
            RecentItems(state: state)
            Button("Open from Photos…", systemImage: "photo.on.rectangle") { state.picksFromPhotos = true }
                .keyboardShortcut("o", modifiers: [.command, .shift])
            Divider()
            Button("Add Folder…", systemImage: "folder.badge.plus") { state.addFolderPanel() }
        }
        .disabled(state.hasSheet)
        Button("Show in Finder", systemImage: "finder") { NSWorkspace.shared.activateFileViewerSelecting(state.shownFiles) }
            .disabled(state.shownFiles.isEmpty)
        Divider()
        // In the grid for all that are selected.
        Button(BatchWords.save(state.isInLibrary ? selected : 0), systemImage: "photo.badge.checkmark") { state.saveEdits() }
            .keyboardShortcut("s")
            .disabled(state.mode == .grid ? !state.canBatch || !state.isInLibrary : !state.canEdit || !(model.canSaveToPhotos || model.needsAccessToSave))
        Button(BatchWords.export(selected), systemImage: "square.and.arrow.up") { state.askHowToExport() }
            .keyboardShortcut("e", modifiers: [.command, .shift])
            .disabled(state.mode == .grid ? !state.canBatch : !state.canEdit)
        // The toolbar has it as well, but isn't always there.
        if state.isBatching { Button("Cancel \(state.batch?.isSaving == true ? "Saving" : "Exporting")", systemImage: "xmark") { state.batch?.cancel() } }
    }

    private var selected: Int { state.mode == .grid ? state.browser.selection.count : 0 }
}

/// Photos opened one by one. The system makes this menu only for apps with documents.
private struct RecentItems: View {
    let state: AppState

    var body: some View {
        Menu("Open Recent", systemImage: "clock") {
            ForEach(state.recents, id: \.self) { url in Button(url.lastPathComponent) { state.open([url]) } }
            Divider()
            Button("Clear Menu") { state.clearRecents() }.disabled(state.recents.isEmpty)
        }
    }
}

private struct EditItems: View {
    let state: AppState
    let model: EditorModel

    var body: some View {
        Button(title("Undo", state.transfer.undoTitle(in: state.browser.source), model.undoStep), systemImage: "arrow.uturn.backward") {
            if !typing(#selector(UndoManager.undo)) { if state.canEdit { model.undo() } else if isInGrid { state.undoInGrid() } }
        }
            .keyboardShortcut("z")
            // What can be undone of typing, only the text knows.
            .disabled(!state.isTyping && !(state.canEdit ? model.canUndo : isInGrid && state.transfer.undoTitle(in: state.browser.source) != nil))
        Button(title("Redo", state.transfer.redoTitle(in: state.browser.source), model.redoStep), systemImage: "arrow.uturn.forward") {
            if !typing(#selector(UndoManager.redo)) { if state.canEdit { model.redo() } else if isInGrid { state.redoInGrid() } }
        }
            .keyboardShortcut("z", modifiers: [.command, .shift])
            .disabled(!state.isTyping && !(state.canEdit ? model.canRedo : isInGrid && state.transfer.redoTitle(in: state.browser.source) != nil))
        Divider()
        // Of the photo, or of those that are selected in the grid.
        Button(isInGrid ? EditTransfer.revertTitle : "Reset All Edits", systemImage: "arrow.counterclockwise") { if isInGrid { state.revertSelected() } else { model.resetAll() } }
            .disabled(isInGrid ? !state.canRevertSelected : !model.canReset || !state.canEdit)
    }

    private var isInGrid: Bool { state.mode == .grid && !state.hasSheet }
    private func title(_ word: String, _ inGrid: String?, _ inPhoto: String?) -> String {
        // While typing it's about that.
        guard !state.isTyping, let step = isInGrid ? inGrid : state.canEdit ? inPhoto : nil else { return word }
        return "\(word) \(step)"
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
            Button("Retouch", systemImage: "bandage") { state.tab = .retouch }
                .keyboardShortcut("q", modifiers: [])
                .disabled(state.tab == .retouch)
            RetouchItems(tool: state.retouch)
                .disabled(state.tab != .retouch)
            Button("Masks", systemImage: "circle.dashed") { state.tab = .masks }
                .keyboardShortcut("m", modifiers: [])
                .disabled(state.tab == .masks)
            MaskItems(state: state, tool: state.masks)
            BrushItems(state: state, tool: state.masks)
                .disabled(state.heldBrush == nil)
            Divider()
            BackgroundItem(tool: state.background)
            if state.mode == .photo {
                Toggle("HDR", systemImage: "sun.max", isOn: model.hdrSwitch)
                    .disabled(model.isOnFilm)
            }
            Button("Start from Original", systemImage: "arrow.counterclockwise.circle") { state.startFromOriginal() }
                .disabled(!model.canStartFromOriginal)
            Divider()
            Button("Rotate Left", systemImage: "rotate.left") { state.crop.turn(clockwise: false) }
                .keyboardShortcut("[")
            Button("Rotate Right", systemImage: "rotate.right") { state.crop.turn(clockwise: true) }
                .keyboardShortcut("]")
            Button("Flip Horizontally", systemImage: "arrow.left.and.right.righttriangle.left.righttriangle.right") { state.crop.flip(horizontally: true) }
            Button("Flip Vertically", systemImage: "arrow.up.and.down.righttriangle.up.righttriangle.down") { state.crop.flip(horizontally: false) }
        }
        .disabled(!state.canEdit || model.isReadOnly)
        Divider()
        // In the grid for all that are selected.
        if state.mode == .grid {
            Menu("HDR", systemImage: "sun.max") {
                Button("Turn On") { state.setHDR(true) }
                Button("Turn Off") { state.setHDR(false) }
            }
            .disabled(!state.canPasteEdits)
        }
        Menu("Apply Preset", systemImage: "camera.filters") { PresetItems(state: state, shelf: state.presets) }
            .disabled(!state.canPasteEdits || state.presets.presets.isEmpty)
        Button("Save as Preset…", systemImage: "plus.square.on.square") { state.askForPreset() }
            .keyboardShortcut("p", modifiers: [.command, .shift])
            .disabled(!state.canSavePreset)
    }
}

private struct BackgroundItem: View {
    let tool: BackgroundTool

    var body: some View {
        // The keys it has in Preview.
        Button(tool.title, systemImage: tool.symbol) { tool.toggle() }
            .keyboardShortcut("k", modifiers: [.command, .shift])
            .disabled(tool.isSearching)
    }
}

/// Of the tab that has one in hand.
private struct BrushItems: View {
    let state: AppState
    @Bindable var tool: MaskTool

    var body: some View {
        Menu("Brush", systemImage: "paintbrush.pointed") {
            Button("Smaller") { state.changeBrush(.smaller) }.keyboardShortcut("[", modifiers: [])
            Button("Larger") { state.changeBrush(.larger) }.keyboardShortcut("]", modifiers: [])
            Button("Softer") { state.changeBrush(.softer) }.keyboardShortcut("[", modifiers: .shift)
            Button("Harder") { state.changeBrush(.harder) }.keyboardShortcut("]", modifiers: .shift)
            Divider()
            Toggle("Eraser", isOn: $tool.brush.isErasing).keyboardShortcut("x", modifiers: []).disabled(state.tab != .masks)
        }
    }
}

private struct MaskItems: View {
    let state: AppState
    @Bindable var tool: MaskTool

    var body: some View {
        // Also from another tab: the mask is then dragged and painted on this one.
        Menu("Add Mask", systemImage: "plus") { AddMaskItems(tool: tool, before: { state.showMasks() }) }
            .disabled(!tool.canAdd)
        Menu("Selected Mask", systemImage: "square.dashed") {
            Button("Invert") { if let id = tool.selected { tool.invert(id) } }
            Toggle("Show Mask", isOn: $tool.showsMask).keyboardShortcut("o", modifiers: [])
            Divider()
            Button("Duplicate") { if let id = tool.selected { tool.duplicate(id) } }.disabled(!tool.canAdd)
            // Delete does it too. Told to a menu, it would be taken from text fields.
            Button("Delete") { tool.deleteSelected() }
        }
        .disabled(state.tab != .masks || tool.selected == nil)
    }
}

private struct RetouchItems: View {
    @Bindable var tool: RetouchTool

    var body: some View {
        Menu("Retouching Strokes", systemImage: "scribble") {
            // ⌥ with an arrow and Delete do it too. Told to a menu, they'd be taken from text fields.
            Group {
                Button("Previous Stroke") { tool.step(by: -1) }
                Button("Next Stroke") { tool.step(by: 1) }
            }
            .disabled(tool.strokes.isEmpty)
            Button("Delete Stroke") { tool.deleteSelected() }.disabled(tool.selected == nil)
            Divider()
            Toggle("Show Marks", isOn: $tool.showsMarks).keyboardShortcut("h", modifiers: [])
        }
    }
}

private struct ViewItems: View {
    @Bindable var state: AppState
    let model: EditorModel

    var body: some View {
        Group {
            Button("Zoom to Fit", systemImage: "arrow.up.left.and.down.right.and.arrow.up.right.and.down.left") { model.viewport.showAll() }
                .keyboardShortcut("0")
                .disabled(model.viewport.zoom == .fit)
            Button("Zoom to 100%", systemImage: "1.magnifyingglass") { model.viewport.zoom = .scale(1) }
                .keyboardShortcut("1")
            Button("Zoom In", systemImage: "plus.magnifyingglass") { state.zoom(by: 1.5) }
                .keyboardShortcut("+")
                .disabled(state.isLargest)
            Button("Zoom Out", systemImage: "minus.magnifyingglass") { state.zoom(by: 1 / 1.5) }
                .keyboardShortcut("-")
                .disabled(model.viewport.zoom == .fit)
            Divider()
            // These keys do more than a menu can, held or in the Crop tab, so AppDelegate takes them first.
            Toggle("Show Original", systemImage: "square.split.2x1", isOn: Bindable(model).showsOriginal)
                .keyboardShortcut("\\", modifiers: [])
            Toggle("Photo Only", systemImage: "photo", isOn: $state.photoOnly)
                .keyboardShortcut("f", modifiers: [])
        }
        .disabled(!state.canEdit)
        Divider()
        // ⌘1 is for 100%.
        Picker("Tools", selection: Binding(get: { state.tab }, set: { (state.tab, state.showsPanel) = ($0, true) })) {
            ForEach(Array(PanelTab.allCases.enumerated()), id: \.element) { index, tab in
                Text(tab.rawValue).tag(tab).keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: [.command, .option])
            }
        }
        .pickerStyle(.inline)
        .labelsHidden()
        .disabled(!state.canEdit)
        Button(state.showsPanel ? "Hide Panel" : "Show Panel", systemImage: "sidebar.right") { state.showsPanel.toggle() }
            .keyboardShortcut("i", modifiers: [.command, .option])
            .disabled(!state.canEdit || state.photoOnly)
        Button(state.showsSidebar ? "Hide Sidebar" : "Show Sidebar", systemImage: "sidebar.left") { state.showsSidebar.toggle() }
            .keyboardShortcut("s", modifiers: [.command, .control])
            .disabled(state.photoOnly)
        Button(state.showsFilmstrip ? "Hide Filmstrip" : "Show Filmstrip", systemImage: "rectangle.split.3x1") { state.showsFilmstrip.toggle() }
            .keyboardShortcut("s", modifiers: .option)
            .disabled(state.mode != .photo || state.photoOnly || !state.hasNeighbors || state.hasSheet)
        Divider()
        // Esc and the arrows do it too. Told to a menu, those keys would be taken from everything else.
        Button("Back to Grid", systemImage: "square.grid.2x2") { state.goBack() }
            .disabled(state.mode != .photo || state.hasSheet)
        Group {
            Button("Previous Photo", systemImage: "chevron.left") { state.step(by: -1) }.disabled(!state.hasNeighbor(-1))
            Button("Next Photo", systemImage: "chevron.right") { state.step(by: 1) }.disabled(!state.hasNeighbor(1))
        }
        .disabled(state.mode != .photo || state.hasSheet || state.tab == .crop)
        SortPicker(browser: state.browser)
            .disabled(state.mode != .grid || !state.browser.canSort)
        Divider()
    }
}
