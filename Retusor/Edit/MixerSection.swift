import Edits
import Editor
import SwiftUI

struct MixerSection: View {
    private enum Page: String, CaseIterable {
        case hue = "Hue", saturation = "Saturation", luminance = "Luminance"

        var paths: [WritableKeyPath<EditSettings, Double>] {
            MixerSettings.names.indices.map { index in
                switch self {
                case .hue: \.mixer.hue[index]
                case .saturation: \.mixer.saturation[index]
                case .luminance: \.mixer.luminance[index]
                }
            }
        }
    }

    let model: EditorModel
    @State private var page = Page.hue

    var body: some View {
        Picker("Mixer", selection: $page) { ForEach(Page.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
            .pickerStyle(.segmented)
            .labelsHidden()
            .buttonSizing(.flexible)
            .controlSize(.small)
        SettingSliders(page.paths, model: model)
    }
}
