import SwiftUI

/// ⌘, — the same two switches as in the export sheet, and the window's theme.
struct SettingsView: View {
    @Bindable var state: AppState
    @AppStorage(Appearance.defaultsKey) private var appearance = Appearance.dark

    var body: some View {
        Form {
            Section("Export") {
                MetadataToggles(options: $state.exportOptions)
            }
            Section("Window") {
                Picker("Appearance", selection: $appearance) {
                    ForEach(Appearance.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .onChange(of: appearance) { appearance.apply() }
            }
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
        .fixedSize(horizontal: false, vertical: true)
        .frame(width: 440)
    }
}
