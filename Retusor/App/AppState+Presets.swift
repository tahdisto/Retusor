import Edits
import Editor
import Foundation

extension AppState {
    /// A look is saved from the photo it can be seen on.
    var canSavePreset: Bool { canEdit && !model.isReadOnly }

    // MARK: Trying

    /// The pointer rests on a preset's name, or has left it.
    func point(at preset: Preset, _ isThere: Bool) {
        if isThere {
            pointedAt = preset.id
            guard canEdit, !model.isReadOnly, preset.isUsable else { return }
            pointing?.cancel()
            pointing = Task {
                // From one to the next there's no waiting.
                if model.tried == nil { try? await Task.sleep(for: .milliseconds(150)) }
                guard !Task.isCancelled, pointedAt == preset.id, canEdit else { return }
                model.tried = preset.edits
            }
        } else if pointedAt == preset.id {
            pointedAt = nil
            pointing?.cancel()
            // It may be on its way to the next one.
            pointing = Task {
                try? await Task.sleep(for: .milliseconds(60))
                if !Task.isCancelled { model.tried = nil }
            }
        }
    }

    func stopTrying() {
        pointing?.cancel()
        (pointing, pointedAt, model.tried) = (nil, nil, nil)
    }

    // MARK: Applying

    func apply(_ preset: Preset) {
        guard canPasteEdits, preset.isUsable else { return }
        pointing?.cancel()
        applyToChosen(preset.edits, preset: preset.name)
    }

    // MARK: Keeping

    func askForPreset() {
        guard canSavePreset else { return }
        finishTyping()
        stopTrying()
        presetSheet = .save(model.settings)
    }

    func savePreset(_ name: String, _ groups: Set<EditGroup>) {
        guard let edits = model.copy(groups) else { return }
        keep("saved") { try await self.presets.save(edits, as: name) }
    }

    func rename(_ preset: Preset, to name: String) { keep("renamed") { _ = try await self.presets.rename(preset.id, to: name) } }

    func delete(_ preset: Preset) {
        stopTrying()
        keep("deleted") { [self] in
            guard await confirm("Delete the preset “\(preset.name)”?", "Photos it was applied to stay as they are.", "Delete", isDestructive: true) else { return }
            guard let gone = try await presets.remove(preset.id) else { return }
            say("“\(gone.name)” deleted.") { [self] in keep("brought back") { try await self.presets.bringBack(gone) } }
        }
    }

    private func keep(_ verb: String, _ body: @escaping () async throws -> Void) {
        Task { do { try await body() } catch { say("The preset couldn't be \(verb). \(error.localizedDescription)") } }
    }
}
