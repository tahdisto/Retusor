import AppKit
import Decode
import Editor
import Engine
import Export
import Library
import Retouch

/// Exporting and saving what's selected in the grid.
extension AppState {
    /// How to export these is being asked.
    struct BatchRequest: Identifiable {
        let id = UUID()
        var items: [PhotoItem]
    }

    static let batchCopies = URL.cachesDirectory.appending(path: "BatchPhotos", directoryHint: .isDirectory)

    var canBatch: Bool { mode == .grid && !hasSheet && !isBatching && !browser.selection.isEmpty }
    /// Whether the grid shows photos of Apple Photos.
    var isInLibrary: Bool { if case .folder = browser.source { false } else { browser.source != nil } }

    /// All of these are its own: what the open photo needs stays worked out.
    private func readyBatch() throws -> Batch {
        if let batch { return batch }
        guard let device = MTLCreateSystemDefaultDevice() else { throw CocoaError(.featureUnsupported) }
        let exporter = PhotoExporter(renderer: try Renderer(device: device), device: device, retoucher: try Retoucher(device: device))
        let batch = Batch(model: model, exporter: exporter, decoder: PhotoDecoder(device: device), copies: Self.batchCopies)
        self.batch = batch
        return batch
    }

    // MARK: To a folder

    /// Of the photo on screen, or of those selected in the grid.
    func askHowToExport() { if mode == .photo { exports = true } else { askHowToExport(selectedItems) } }

    func askHowToExport(_ items: [PhotoItem]) {
        guard canBatch, !items.isEmpty else { return }
        Task {
            await findExportFolder()
            if canBatch { batchRequest = BatchRequest(items: items) }
        }
    }

    private static let exportFolderKey = "exportFolder"

    private func findExportFolder() async {
        guard let path = UserDefaults.standard.string(forKey: Self.exportFolderKey) else { return exportFolder = nil }
        let folder = URL(filePath: path, directoryHint: .isDirectory)
        exportFolder = await folders.open(folder) && (try? folder.checkResourceIsReachable()) == true ? folder : nil
    }

    func chooseExportFolder() async {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = exportFolder
        panel.message = "Choose a folder for the exported photos."
        panel.prompt = "Choose"
        let answer = await whileAsking { if let window = NSApp.keyWindow { await panel.beginSheetModal(for: window) } else { await panel.begin() } }
        guard answer == .OK, let folder = panel.url else { return }
        exportFolder = folder
        // If it can't be remembered it's still good for now.
        try? await folders.remember(folder)
        UserDefaults.standard.set(folder.path(percentEncoded: false), forKey: Self.exportFolderKey)
    }

    func exportBatch() {
        guard let request = batchRequest else { return }
        Task {
            if exportFolder == nil { await chooseExportFolder() }
            // Closed in the meantime, it's no longer wanted.
            guard let folder = exportFolder, batchRequest?.id == request.id else { return }
            batchRequest = nil
            run(.folder(folder, exportOptions), request.items)
        }
    }

    // MARK: To Apple Photos

    func saveEdits() { if mode == .photo { saveToPhotos() } else { saveEdits(of: selectedItems) } }

    func saveEdits(of items: [PhotoItem]) {
        guard canBatch else { return }
        Task {
            do {
                let unsaved = try await readyBatch().unsaved(among: items)
                guard canBatch else { return }
                guard !unsaved.isEmpty else { return say("There was nothing new to save.") }
                let isOne = unsaved.count == 1
                guard await confirm(BatchWords.question(unsaved.count), isOne ? "Photos keeps the original, and the photo can be reverted there." : "Photos keeps the originals, and each can be reverted there.", "Save"), !isBatching else { return }
                run(.photos, unsaved)
            } catch { say(EditorModel.words(error)) }
        }
    }

    // MARK: Both

    private func run(_ job: Batch.Job, _ items: [PhotoItem]) {
        guard !isBatching else { return }
        do {
            let batch = try readyBatch()
            isBatching = true
            batchWork = Task {
                let outcome = await batch.run(job, items)
                (isBatching, batchWork) = (false, nil)
                if job == .photos {
                    await browser.editsChanged(outcome.done)
                    for id in outcome.done { loader.forget(id) }
                }
                batchMessage = Message(text: BatchWords.said(outcome), action: showing(outcome))
                return outcome
            }
        } catch { say(EditorModel.words(error)) }
    }

    private func showing(_ outcome: Batch.Outcome) -> (String, () -> Void)? {
        guard case .folder(let folder, _) = outcome.job, !outcome.done.isEmpty, (try? folder.checkResourceIsReachable()) == true else { return nil }
        return ("Show in Finder", { NSWorkspace.shared.open(folder) })
    }

    /// Before quitting. False if the person would rather wait.
    func endBatch() async -> Bool {
        guard isBatching, let batch, let batchWork else { return true }
        let waiting = batch.waiting, isSaving = batch.isSaving
        if waiting > 0 {
            guard wantsToQuit(BatchWords.waiting(waiting, isSaving: isSaving),
                              isSaving ? "The one being saved is finished first. The edits of the others stay in Retușor." : "The one being exported is finished first.") else { return false }
        }
        batch.finish()
        window?.makeKeyAndOrderFront(nil)
        // What's said of them in the window would go with it.
        let outcome = await batchWork.value
        return BatchWords.quitting(outcome).map { wantsToQuit($0, BatchWords.said(outcome)) } ?? true
    }

    func wantsToQuit(_ question: String, _ reason: String) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = question
        alert.informativeText = reason
        alert.addButton(withTitle: "Quit")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }
}
