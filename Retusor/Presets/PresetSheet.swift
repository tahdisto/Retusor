import Editor
import Edits
import SwiftUI

/// A name for a new preset and what goes into it, or a new name for one there is.
struct PresetSheet: View {
    enum Purpose: Identifiable {
        case save(EditSettings)
        case rename(Preset)
        var id: String { switch self { case .save: "save"; case .rename(let preset): preset.id.uuidString } }
    }

    let state: AppState
    let purpose: Purpose
    @State private var name: String
    @State private var groups: Set<EditGroup>
    @FocusState private var isNaming: Bool
    @Environment(\.dismiss) private var dismiss

    init(state: AppState, purpose: Purpose) {
        (self.state, self.purpose) = (state, purpose)
        switch purpose {
        case .save(let settings):
            _name = State(initialValue: "")
            // The whole look, changed or not: one preset after another then gives what the last gives alone. White balance
            // belongs to one photo's light.
            _groups = State(initialValue: EditGroup.look.union([.light, .detail].filter { $0.isChanged(in: settings) }))
        case .rename(let preset):
            _name = State(initialValue: preset.name)
            _groups = State(initialValue: preset.edits.groups)
        }
    }

    private var isNew: Bool { if case .save = purpose { true } else { false } }
    /// The other preset that has this name.
    private var taken: Preset? {
        guard let found = state.presets.preset(named: name) else { return nil }
        if case .rename(let preset) = purpose, preset.id == found.id { return nil }
        return found
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(isNew ? "Save as Preset" : "Rename Preset").font(.headline)
            VStack(alignment: .leading, spacing: 4) {
                TextField("Name", text: $name, prompt: Text("Name")).textFieldStyle(.roundedBorder).labelsHidden().accessibilityLabel("Name").focused($isNaming)
                if let taken {
                    Text(isNew ? "There's already a preset called “\(taken.name)”. This one takes its place." : "There's already a preset called “\(taken.name)”.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            if case .save(let settings) = purpose {
                Text("The chosen groups replace those of a photo the preset is applied to. A group with nothing changed resets it there.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                GroupPicker(groups: $groups, all: EditGroup.inPresets, settings: settings)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(.glass)
                Button(isNew ? (taken == nil ? "Save" : "Replace") : "Rename") { finish() }
                    .keyboardShortcut(.defaultAction).buttonStyle(.glassProminent)
                    .disabled(Preset.cleaned(name).isEmpty || (isNew ? groups.isEmpty : taken != nil))
            }
            .buttonBorderShape(.capsule)
        }
        .padding(20)
        .frame(width: 360)
        .onAppear { isNaming = true }
    }

    private func finish() {
        switch purpose {
        case .save: state.savePreset(name, groups)
        case .rename(let preset): state.rename(preset, to: name)
        }
        dismiss()
    }
}
