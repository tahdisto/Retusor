import AppKit
import Editor
import Edits
import Library

/// Copying edits from photo to photo. In a photo that's for this one, and in the grid for what's selected.
extension AppState {
    /// What was just done, with a button to take it back.
    struct Message: Identifiable {
        let id = UUID()
        var text: String
        var undo: (() -> Void)?
        /// Something else to go on with.
        var action: (title: String, perform: () -> Void)?
        /// That's for photos in the grid, and in a photo there's its own undo.
        var isOfGrid = false
        /// Where that was done. Elsewhere, undo would take back something else.
        var source: BrowserSource?
    }

    /// Which groups to copy is being asked.
    struct CopyRequest: Identifiable {
        let id = UUID()
        var item: PhotoItem
        var name: String?
        var settings: EditSettings
    }

    /// The photo that's open, as the browser has it if it does.
    /// The JPEG of a RAW pair is one of its own, though the list finds the RAW by it.
    /// Right after an arrow key that's the next one, while the last one's edits are still being written.
    private var openItem: PhotoItem? { (wanted ?? model.openID).map { id in browser.list.index(of: id).map { browser.list[$0] }.flatMap { $0.id == id ? $0 : nil } ?? PhotoItem(id: id, name: title) } }
    var selectedItems: [PhotoItem] { browser.selection.filter { $0 < browser.list.count }.map { browser.list[$0] } }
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
    private func endTyping() { if window?.firstResponder is NSText { finishTyping() } }

    // MARK: Copying

    func copyEdits() {
        guard canCopyEdits, let item = copiedFrom else { return }
        copyEdits(of: item)
    }

    func copyEdits(of item: PhotoItem, _ groups: Set<EditGroup> = EditGroup.usual, isChosen: Bool = false) {
        endTyping()
        let copying = transfer.beginCopying(from: item, groups, isChosen: isChosen)
        Task { say(TransferWords.copied(await copying.value, name: name(of: item))) }
    }

    func askWhatToCopy() {
        guard canCopyEdits, let item = copiedFrom else { return }
        endTyping()
        Task {
            let found: EditSettings?
            do throws(EditTransfer.Left) { found = try await transfer.settings(of: item) } catch { return say(TransferWords.copied(.unreadable(error.reason), name: nil)) }
            guard let settings = found, !settings.isIdentity else { return say(TransferWords.copied(.nothing, name: nil)) }
            guard canCopyEdits else { return }
            copies = CopyRequest(item: item, name: name(of: item), settings: settings)
        }
    }

    // MARK: Pasting

    func pasteEdits() {
        guard canPasteEdits else { return }
        pasteEdits(onto: chosen)
    }

    private var chosen: [PhotoItem] { mode == .photo ? [openItem].compactMap(\.self) : selectedItems }

    /// To the photo on screen, or to those selected in the grid.
    func applyToChosen(_ copy: EditCopy, preset: String? = nil) { apply(copy, preset: preset, to: chosen) }

    func pasteEdits(onto items: [PhotoItem]) {
        func paste(_ copied: EditCopy?) { if let copied { apply(copied, to: items) } else { say(TransferWords.nothingCopied) } }
        // ⌘C a moment ago may still be reading: these are the edits that are meant.
        if transfer.isCopying { Task { paste(await transfer.latestCopy()) } } else { paste(transfer.copied) }
    }

    /// `preset` is the name of one, if that's what this is.
    func apply(_ copy: EditCopy, preset: String? = nil, to items: [PhotoItem]) {
        endTyping()
        let source = browser.source, title = preset == nil ? "Paste Edits" : "Apply Preset"
        // On the one on screen it's a step like any other, and can be seen.
        if mode == .photo, let item = items.first, items.count == 1, item.id == wanted ?? model.openID {
            if item.id == model.openID, model.phase == .ready, model.isReadOnly { return say(TransferWords.viewOnly) }
            if item.id == model.openID, model.apply(copy) {
                if let words = TransferWords.leftOut(copy, on: model.photo?.source.size) { say(words) }
                return
            }
            Task { if let outcome = await transfer.apply(copy, title: title, toOpen: item, in: source) { await show(outcome, TransferWords.pasted(outcome, preset: preset), of: source) } }
            return
        }
        guard !items.isEmpty else { return }
        Task {
            let outcome = await transfer.apply(copy, title: title, to: items, in: source)
            await show(outcome, TransferWords.pasted(outcome, preset: preset), of: source)
        }
    }

    // MARK: HDR

    func setHDR(_ isOn: Bool) { setHDR(isOn, on: chosen) }

    func setHDR(_ isOn: Bool, on items: [PhotoItem]) {
        guard !hasSheet, !items.isEmpty else { return }
        endTyping()
        // On the one on screen it's a step like any other, and can be seen.
        if mode == .photo, items.count == 1, items[0].id == model.openID, model.phase == .ready {
            if model.isReadOnly { return say(TransferWords.viewOnly) }
            return model.isOnFilm ? say(TransferWords.hdr(isOn, .init(left: [items[0].id: .onFilm]))) : model.setHDR(isOn)
        }
        let source = browser.source
        Task {
            let outcome = await transfer.setHDR(isOn, on: items, in: source)
            await show(outcome, TransferWords.hdr(isOn, outcome), of: source)
        }
    }

    // MARK: Reverting

    /// Of the open photo the list only knows once it's written.
    private func isEdited(_ item: PhotoItem) -> Bool { item.marks.contains(.edited) || (item.id == model.openID && model.canReset) }
    func canRevert(_ items: [PhotoItem]) -> Bool { !hasSheet && items.contains(where: isEdited) }
    /// Looking through a whole library would hold up the menu.
    var canRevertSelected: Bool { mode == .grid && !hasSheet && (browser.selection.count > 500 || canRevert(selectedItems)) }

    func revertSelected() { revert(selectedItems) }

    func revert(_ items: [PhotoItem]) {
        guard !hasSheet else { return }
        let items = items.filter(isEdited)
        endTyping()
        // On the one on screen it's a step like any other, and can be seen.
        if mode == .photo, items.count == 1, items[0].id == model.openID, model.phase == .ready { return model.isReadOnly ? say(TransferWords.viewOnly) : model.resetAll() }
        let source = browser.source
        Task {
            let outcome = await transfer.revert(items, in: source)
            await show(outcome, TransferWords.reverted(outcome), of: source)
        }
    }

    func undoInGrid() {
        let source = browser.source
        Task { if let outcome = await transfer.undo(in: source) { await show(outcome, TransferWords.takenBack(outcome), of: source, canUndo: false) } }
    }
    func redoInGrid() {
        let source = browser.source
        Task { if let outcome = await transfer.redo(in: source) { await show(outcome, TransferWords.takenBack(outcome, isAgain: true), of: source) } }
    }

    private func show(_ outcome: EditTransfer.Outcome, _ words: String, of source: BrowserSource?, canUndo: Bool = true) async {
        await browser.editsChanged(outcome.changed)
        for id in outcome.changed { loader.forget(id) }
        message = Message(text: words, undo: canUndo && !outcome.changed.isEmpty ? { [self] in undoInGrid() } : nil, isOfGrid: true, source: source)
    }

    func say(_ text: String, undo: (() -> Void)? = nil) { message = Message(text: text, undo: undo) }
}
