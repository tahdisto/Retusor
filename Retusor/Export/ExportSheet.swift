import Editor
import Export
import SwiftUI

/// How the finished photo is written, then how far that has come.
struct ExportSheet: View {
    @Bindable var state: AppState
    let model: EditorModel
    @State private var writing: Task<Void, Never>?
    @State private var problem: String?

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section("Export") {
                    Picker("Format", selection: $state.exportOptions.format) {
                        ForEach(ExportOptions.Format.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    if state.exportOptions.format.hasQuality {
                        LabeledContent("Quality") {
                            HStack {
                                Slider(value: $state.exportOptions.quality, in: 0.1...1).labelsHidden()
                                Text(state.exportOptions.quality, format: .percent.precision(.fractionLength(0))).monospacedDigit().frame(width: 44, alignment: .trailing)
                            }
                        }
                    }
                    Picker("Color Profile", selection: $state.exportOptions.profile) {
                        ForEach(ExportOptions.Profile.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    if model.isHDR {
                        LabeledContent("HDR", value: state.exportOptions.format.keepsHDR ? "Included" : "Not in this format")
                            .help("HEIC and JPEG files have both versions of the photo: one for HDR screens and one for the rest.")
                    }
                }
                Section {
                    TextField("Long Side", value: $state.exportOptions.longSide, format: .number.grouping(.never), prompt: Text("Full size"))
                        .help("In pixels. Left empty, the photo keeps its size.")
                    LabeledContent("Size") {
                        let size = state.exportOptions.size(of: model.finishedSize)
                        Text(verbatim: "\(size.width) × \(size.height)").monospacedDigit()
                    }
                }
                Section {
                    MetadataToggles(options: $state.exportOptions)
                } footer: {
                    if !model.hiddenSections.isEmpty {
                        Text("Sections hidden with the eye are only hidden on screen. The file will have them.").frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)
            .fixedSize(horizontal: false, vertical: true)
            .disabled(writing != nil)
            HStack(spacing: 12) {
                if let progress = model.exportProgress {
                    ProgressView(value: progress).accessibilityLabel("Exporting")
                } else if let problem {
                    Label(problem, systemImage: "exclamationmark.triangle").font(.callout).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Button("Cancel", role: .cancel) {
                    if let writing { writing.cancel() } else { state.exports = false }
                }
                .keyboardShortcut(.cancelAction)
                Button("Export…") { write() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.glassProminent)
                    .disabled(writing != nil || model.exportProgress != nil)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            .padding(EdgeInsets(top: 4, leading: 20, bottom: 20, trailing: 20))
        }
        .frame(width: 440)
        .interactiveDismissDisabled(writing != nil)
    }

    private func write() {
        problem = nil
        let visit = model.visit
        writing = Task {
            defer { writing = nil }
            // The name was for the photo that was open then.
            guard let destination = await state.askWhereToExport(), visit == model.visit else { return }
            do {
                // The system has already asked about replacing a file.
                try await model.export(state.exportOptions, to: destination, replacing: true)
                // The sheet may be another photo's by now.
                if visit == model.visit { state.exports = false }
            } catch is CancellationError {
                // Back to the choices, with nothing written.
            } catch {
                // Closed by another photo, the sheet can't say it.
                if visit == model.visit, state.exports { problem = EditorModel.words(error) } else { state.say("The photo couldn't be exported. \(EditorModel.words(error))") }
            }
        }
    }
}

struct MetadataToggles: View {
    @Binding var options: ExportOptions

    var body: some View {
        Toggle("Keep Metadata", isOn: $options.keepsMetadata)
            .help("Camera, lens, date, keywords and the rest of what the photo's file says about it.")
        Toggle("Include Location", isOn: $options.keepsLocation)
            .disabled(!options.keepsMetadata)
            .help("Where the photo was taken. It's part of the metadata.")
    }
}

private extension ExportOptions.Format {
    var title: String {
        switch self {
        case .jpeg: "JPEG"
        case .heic: "HEIC (10-bit)"
        case .tiff: "TIFF (16-bit)"
        case .png: "PNG"
        }
    }
}

private extension ExportOptions.Profile {
    var title: String {
        switch self {
        case .sRGB: "sRGB"
        case .displayP3: "Display P3"
        case .adobeRGB: "Adobe RGB (1998)"
        }
    }
}
