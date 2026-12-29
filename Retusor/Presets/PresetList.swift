import Editor
import Edits
import SwiftUI

/// The person's presets, under the folders. Pointed at, one is seen on the open photo; clicked, it's applied.
struct PresetList: View {
    let state: AppState
    let shelf: PresetShelf

    var body: some View {
        Section {
            ForEach(shelf.presets) { PresetRow(state: state, preset: $0) }
            ForEach(shelf.newer) { preset in
                Label(preset.name, systemImage: "camera.filters").foregroundStyle(.tertiary).help("Made with a newer version of Retușor.")
            }
        } header: {
            HStack {
                Text("Presets")
                Spacer()
                Button("Save as Preset…", systemImage: "plus") { state.askForPreset() }
                    .labelStyle(.iconOnly).buttonStyle(.plain).disabled(!state.canSavePreset)
                    .help("Save the look of the open photo as a preset (⇧⌘P)")
            }
        }
        .onDisappear { state.stopTrying() }
    }
}

private struct PresetRow: View {
    let state: AppState
    let preset: Preset

    var body: some View {
        Button { state.apply(preset) } label: {
            HStack(spacing: 6) {
                Label(preset.name, systemImage: "camera.filters").lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                AppliedMark(state: state, model: state.model, preset: preset)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .foregroundStyle(preset.isUsable ? .primary : .tertiary)
        .disabled(!preset.isUsable || !state.canPasteEdits)
        .onHover { state.point(at: preset, $0) }
        .presetHelp(preset)
        .contextMenu { PresetActions(state: state, preset: preset) }
    }
}

extension View {
    /// What it's for, or why it can't be used.
    func presetHelp(_ preset: Preset) -> some View {
        help(preset.isUsable ? [preset.name, preset.note].compactMap(\.self).joined(separator: "\n") : "This version of Retușor doesn't have its film.")
            .accessibilityHint(preset.note ?? "")
    }
}

/// In the menu a right click on a preset opens.
struct PresetActions: View {
    let state: AppState
    let preset: Preset

    var body: some View {
        Button("Rename…", systemImage: "pencil") { state.presetSheet = .rename(preset) }
        Button("Delete", systemImage: "trash", role: .destructive) { state.delete(preset) }
    }
}

/// On its own, as it's looked at again at every step of a slider.
private struct AppliedMark: View {
    let state: AppState
    let model: EditorModel
    let preset: Preset

    var body: some View {
        if state.mode == .photo, model.phase == .ready, preset.isApplied(to: model.value(\.self), isRaw: model.photo?.source.asShot != nil) {
            Image(systemName: "checkmark").font(.caption.weight(.semibold)).foregroundStyle(.secondary).accessibilityLabel("Applied")
        }
    }
}

/// In the menu bar and in the grid's own.
struct PresetItems: View {
    let state: AppState
    let shelf: PresetShelf

    var body: some View {
        ForEach(shelf.presets) { preset in
            Button(preset.name) { state.apply(preset) }.disabled(!preset.isUsable)
        }
    }
}
