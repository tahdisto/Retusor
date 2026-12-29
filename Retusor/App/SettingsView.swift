import SwiftUI

/// ⌘, — the same two switches as in the export sheet, the window's theme, and whether tools are explained.
struct SettingsView: View {
    @Bindable var state: AppState
    @AppStorage(Appearance.defaultsKey) private var appearance = Appearance.dark
    @AppStorage(Hints.defaultsKey) private var showsHints = true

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
                Toggle(isOn: $showsHints) {
                    Text("Show Hints")
                    Text("An \(Image(systemName: "info.circle")) beside each tool says what it does when you point at it.")
                }
            }
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
        .fixedSize(horizontal: false, vertical: true)
        .frame(width: 440)
        .environment(\.showsHints, showsHints)
    }
}
