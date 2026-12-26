import AppKit
import Edits
import Editor
import Library

/// Copying edits from photo to photo. In a photo that's for this one, and in the grid for what's selected.
extension AppState {
    /// What was just done, with a button to take it back.
    struct Message: Identifiable {
        let id = UUID()
        var text: String
        var undo: (() -> Void)?
        /// That's for the photos in the grid, and in a photo there's its own undo.
        var isOfGrid = false
    }

    /// Which groups to copy is being asked.
    struct CopyRequest: Identifiable {
        let id = UUID()
        var item: PhotoItem
        var name: String?
        var settings: EditSettings
    }

    /// The photo that's open, as the browser has it if it does.
    private var openItem: PhotoItem? { model.openID.map { id in browser.list.index(of: id).map { browser.list[$0] } ?? PhotoItem(id: id, name: title) } }
    private var selectedItems: [PhotoItem] { browser.selection.filter { $0 < browser.list.count }.map { browser.list[$0] } }
    /// The one that was selected last.
    private var currentItem: PhotoItem? {
        guard let index = browser.current.flatMap({ browser.list.index(of: $0) }), browser.selection.contains(index) else { return selectedItems.first }
        return browser.list[index]
    }
    private var copiedFrom: PhotoItem? { mode == .photo ? (model.phase == .ready ? openItem : nil) : currentItem }
    private func name(of item: PhotoItem) -> String? { item.name ?? (item.id == model.openID ? model.libraryName : nil) }

    var canCopyEdits: Bool { !hasSheet && (mode == .photo ? model.phase == .ready : !browser.selection.isEmpty) }
    var canPasteEdits: Bool { !hasSheet && (mode == .photo ? model.phase == .ready || model.phase == .loading : !browser.selection.isEmpty) }

    /// The grid keeps the keyboard: after ⌘C come ⌘A and ⌘V.
    private func endTyping() { if NSApp.mainWindow?.firstResponder is NSText { finishTyping() } }

    // MARK: Copying

    func copyEdits() {
        guard canCopyEdits, let item = copiedFrom else { return }
        copyEdits(of: item)
    }

    func copyEdits(of item: PhotoItem, _ groups: Set<EditGroup> = EditGroup.usual, isChosen: Bool = false) {
        endTyping()
        Task { say(TransferWords.copied(await transfer.copy(from: item, groups, isChosen: isChosen), name: name(of: item))) }
    }

    func askWhatToCopy() {
        guard canCopyEdits, let item = copiedFrom else { return }
        endTyping()
        Task {
            guard let settings = await transfer.settings(of: item), !settings.isIdentity else { return say(TransferWords.copied(.nothing, name: nil)) }
            guard canCopyEdits else { return }
            copies = CopyRequest(item: item, name: name(of: item), settings: settings)
        }
    }

    // MARK: Pasting

    func pasteEdits() {
        guard canPasteEdits else { return }
        guard let copied = transfer.copied else { return say(TransferWords.nothingCopied) }
        applyToChosen(copied)
    }

    /// To the photo on screen, or to those selected in the grid.
    func applyToChosen(_ copy: EditCopy, preset: String? = nil) { apply(copy, preset: preset, to: mode == .photo ? [openItem].compactMap(\.self) : selectedItems) }

    func pasteEdits(onto items: [PhotoItem]) {
        guard let copied = transfer.copied else { return say(TransferWords.nothingCopied) }
        apply(copied, to: items)
    }

    /// `preset` is the name of one, if that's what this is.
    func apply(_ copy: EditCopy, preset: String? = nil, to items: [PhotoItem]) {
        endTyping()
        let source = browser.source, title = preset == nil ? "Paste Edits" : "Apply Preset"
        // On the one on screen it's a step like any other, and can be seen.
        if mode == .photo, let item = items.first, items.count == 1, item.id == model.openID {
            if model.phase == .ready {
                guard !model.isReadOnly else { return say(TransferWords.viewOnly) }
                if copy.leavesStrokesOut(on: model.photo?.source.size) { say(TransferWords.otherShape) }
                return model.apply(copy)
            }
            Task { if let outcome = await transfer.apply(copy, title: title, toOpen: item, in: source) { await show(outcome, TransferWords.pasted(outcome, preset: preset)) } }
            return
        }
        guard !items.isEmpty else { return }
        Task {
            let outcome = await transfer.apply(copy, title: title, to: items, in: source)
            await show(outcome, TransferWords.pasted(outcome, preset: preset))
        }
    }

    func undoInGrid() { Task { if let outcome = await transfer.undo(in: browser.source) { await show(outcome, TransferWords.takenBack(outcome), canUndo: false) } } }
    func redoInGrid() { Task { if let outcome = await transfer.redo(in: browser.source) { await show(outcome, TransferWords.takenBack(outcome, isAgain: true)) } } }

    private func show(_ outcome: EditTransfer.Outcome, _ words: String, canUndo: Bool = true) async {
        await browser.editsChanged(outcome.changed)
        for id in outcome.changed { loader.forget(id) }
        message = Message(text: words, undo: canUndo && !outcome.changed.isEmpty ? { [self] in undoInGrid() } : nil, isOfGrid: true)
    }

    func say(_ text: String, undo: (() -> Void)? = nil) { message = Message(text: text, undo: undo) }
}
