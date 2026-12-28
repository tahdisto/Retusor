import Editor
import Export
import SwiftUI

/// How the selected photos are written, and to which folder. After that the window is free again.
struct BatchSheet: View {
    @Bindable var state: AppState
    let request: AppState.BatchRequest

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    FormatRows(options: $state.exportOptions)
                } header: {
                    Text(request.items.count == 1 ? "Export" : "Export \(request.items.count.formatted()) Photos")
                } footer: {
                    // Which of them that concerns isn't known before each has been read.
                    Text(state.exportOptions.format.keepsTransparency ? "HDR photos are exported without HDR in this format." : "Photos without a background get a white one in this format.")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                Section { LongSideField(options: $state.exportOptions) }
                Section { MetadataToggles(options: $state.exportOptions) }
                Section {
                    LabeledContent("Folder") {
                        HStack {
                            if let folder = state.exportFolder {
                                Label { Text(folder.lastPathComponent).lineLimit(1).truncationMode(.middle) } icon: { Image(systemName: "folder") }
                                    .help(folder.path(percentEncoded: false))
                            } else {
                                Text("Not chosen")
                            }
                            Button("Choose…") { Task { await state.chooseExportFolder() } }
                        }
                    }
                } footer: {
                    Text("Files already in the folder are never replaced.").frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)
            .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 12) {
                Spacer(minLength: 0)
                Button("Cancel", role: .cancel) { state.batchRequest = nil }
                    .keyboardShortcut(.cancelAction)
                Button(state.exportFolder == nil ? "Export…" : "Export") { state.exportBatch() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.glassProminent)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            .padding(EdgeInsets(top: 4, leading: 20, bottom: 20, trailing: 20))
        }
        .frame(width: 440)
    }
}
