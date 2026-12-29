import Editor
import Edits
import SwiftUI

/// The presets of the sidebar as pictures of the open photo. Pointed at, one is seen large; clicked, it's applied.
struct PresetSection: View {
    let state: AppState
    let model: EditorModel
    let shelf: PresetShelf
    @AppStorage("showsPresetsOnFilm") private var isOpen = true

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                SectionTitle(title: "Presets", help: "Finished looks, shown on your photo. Point at one to see it large, click to apply it, and change it with the tools below. Click + to save a look of your own.", isOpen: $isOpen)
                Button("Save as Preset…", systemImage: "plus") { state.askForPreset() }
                    .disabled(!state.canSavePreset)
                    .help("Save the look of this photo as a preset (⇧⌘P)")
            }
            .iconButtons()
            .controlSize(.small)
            .frame(height: 24)
            if isOpen {
                if shelf.presets.isEmpty {
                    Text("There are no presets. Click + to save the look of this photo as one.").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                } else {
                    LookGrid { ForEach(shelf.presets) { PresetTile(state: state, model: model, preset: $0) } }
                        .background { LookWatch(model: model, update: draw) { state.presetThumbnails.stop() }.onChange(of: shelf.presets, draw) }
                        .onDisappear { state.stopTrying() }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    private func draw() { state.presetThumbnails.update(from: model, presets: shelf.presets) }
}

/// On its own, as whether it's applied is looked at again at every step of a slider.
private struct PresetTile: View {
    let state: AppState
    let model: EditorModel
    let preset: Preset

    var body: some View {
        PresetButton(state: state, preset: preset, isApplied: model.phase == .ready && preset.isApplied(to: model.value(\.self), isRaw: model.photo?.source.asShot != nil))
    }
}

private struct PresetButton: View {
    let state: AppState
    let preset: Preset
    let isApplied: Bool

    var body: some View {
        LookButton(name: preset.name, picture: state.presetThumbnails[preset.id], isChosen: isApplied) { state.apply(preset) }
            .opacity(preset.isUsable ? 1 : 0.4)
            .disabled(!preset.isUsable || state.model.isReadOnly || !state.canPasteEdits)
            .onHover { state.point(at: preset, $0) }
            .presetHelp(preset)
            .contextMenu { PresetActions(state: state, preset: preset) }
    }
}
