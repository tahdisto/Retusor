import Editor
import Export
import SwiftUI

/// How the finished photo is written, then how far that has come.
struct ExportSheet: View {
    @Bindable var state: AppState
    let model: EditorModel

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section("Export") {
                    FormatRows(options: $state.exportOptions)
                    if model.isClear {
                        LabeledContent("Background", value: state.exportOptions.format.keepsTransparency ? "Transparent" : "White")
                            .help("PNG and TIFF files can be transparent. In the other formats, what's clear in the photo is white.")
                    }
                    if model.isHDR {
                        LabeledContent("HDR", value: state.exportOptions.format.keepsHDR ? "Included" : "Not in this format")
                            .help("HEIC and JPEG files have both versions of the photo: one for HDR screens and one for the rest.")
                    }
                }
                Section {
                    LongSideField(options: $state.exportOptions)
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
            .disabled(state.isWriting)
            HStack(spacing: 12) {
                if let progress = model.exportProgress {
                    ProgressView(value: progress).accessibilityLabel("Exporting")
                } else if let problem = state.exportProblem {
                    Label(problem, systemImage: "exclamationmark.triangle").font(.callout).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Button("Cancel", role: .cancel) {
                    if state.isWriting { state.cancelExport() } else { state.exports = false }
                }
                .keyboardShortcut(.cancelAction)
                Button("Export…") { state.export() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.glassProminent)
                    .disabled(state.isWriting || model.exportProgress != nil || model.phase != .ready)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            .padding(EdgeInsets(top: 4, leading: 20, bottom: 20, trailing: 20))
        }
        .frame(width: 440)
        .interactiveDismissDisabled(state.isWriting)
        .onAppear { if !state.isWriting { state.exportProblem = nil } }
        .onChange(of: state.exportProblem) { _, problem in if let problem { AccessibilityNotification.Announcement(problem).post() } }
    }
}

struct FormatRows: View {
    @Binding var options: ExportOptions

    var body: some View {
        Picker("Format", selection: $options.format) {
            ForEach(ExportOptions.Format.allCases, id: \.self) { Text($0.title).tag($0) }
        }
        if options.format.hasQuality {
            LabeledContent("Quality") {
                HStack {
                    Slider(value: $options.quality, in: 0.1...1).labelsHidden()
                    Text(options.quality, format: .percent.precision(.fractionLength(0))).monospacedDigit().frame(width: 44, alignment: .trailing)
                }
            }
        }
        Picker("Color Profile", selection: $options.profile) {
            ForEach(ExportOptions.Profile.allCases, id: \.self) { Text($0.title).tag($0) }
        }
    }
}

struct LongSideField: View {
    @Binding var options: ExportOptions

    var body: some View {
        TextField("Long Side", value: $options.longSide, format: .number.grouping(.never), prompt: Text("Full size"))
            .help("In pixels. Left empty, the photo keeps its size.")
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
