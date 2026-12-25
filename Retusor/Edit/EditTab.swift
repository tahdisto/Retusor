import Edits
import Editor
import SwiftUI

/// The sections with everything that changes light and color.
struct EditTab: View {
    let state: AppState
    let model: EditorModel
    @AppStorage("openSections") private var open = "Light,Color"

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(EditSection.allCases.filter { $0 != .geometry }) { section in
                Divider().padding(.horizontal, 14)
                // Without its controls when the photo can only be looked at, but open to look at them.
                SectionView(section: section, model: model, isOpen: isOpen(section)) { controls(section).disabled(model.isReadOnly) }
            }
        }
    }

    private func isOpen(_ section: EditSection) -> Binding<Bool> {
        let names = Set(open.split(separator: ",").map(String.init))
        return Binding(get: { names.contains(section.rawValue) },
                       set: { open = ($0 ? names.union([section.rawValue]) : names.subtracting([section.rawValue])).sorted().joined(separator: ",") })
    }

    @ViewBuilder private func controls(_ section: EditSection) -> some View {
        switch section {
        case .light:
            VStack(spacing: 4) {
                SwitchRow(title: "HDR", help: "Lets bright light shine brighter than white, where the screen can. HEIC and JPEG files keep it.",
                          isOn: Binding(get: { model.isHDR }, set: { model.setHDR($0) }))
                SettingSliders([\.light.exposure, \.light.contrast, \.light.highlights, \.light.shadows, \.light.whites, \.light.blacks], model: model)
            }
        case .color: ColorSection(state: state, model: model)
        case .curve: CurveEditor(model: model)
        case .mixer: MixerSection(model: model)
        case .grading: GradingSection(model: model)
        case .effects: EffectsSection(model: model)
        case .detail: DetailSection(model: model)
        case .optics: OpticsSection(model: model)
        case .geometry: EmptyView()
        }
    }
}

private struct EffectsSection: View {
    let model: EditorModel

    var body: some View {
        SettingSliders([\.effects.texture, \.effects.clarity, \.effects.dehaze], model: model)
        Subheading("Vignette")
        VStack(spacing: 4) {
            SettingSlider(\.effects.vignetteAmount, model: model)
            SettingSliders([\.effects.vignetteMidpoint, \.effects.vignetteRoundness, \.effects.vignetteFeather, \.effects.vignetteHighlights], model: model)
                .disabled(model.value(\.effects.vignetteAmount) == 0)
        }
    }
}

private struct DetailSection: View {
    let model: EditorModel

    var body: some View {
        Subheading("Sharpening")
        VStack(spacing: 4) {
            SettingSlider(\.detail.sharpenAmount, model: model)
            SettingSliders([\.detail.sharpenRadius, \.detail.sharpenMasking], model: model)
                .disabled(!model.value(\.detail.adjustsSharpening))
        }
        Subheading("Noise Reduction")
        SettingSliders([\.detail.noiseLuminance, \.detail.noiseColor], model: model)
    }
}

/// A title that opens and closes what's under it, with an eye that hides the section's work and a button that undoes it.
private struct SectionView<Controls: View>: View {
    let section: EditSection
    let model: EditorModel
    @Binding var isOpen: Bool
    @ViewBuilder let controls: Controls

    var body: some View {
        let isHidden = model.hiddenSections.contains(section)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Button { isOpen.toggle() } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .rotationEffect(.degrees(isOpen ? 90 : 0))
                            .frame(width: 12)
                        Text(section.title).font(.headline)
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityValue(isOpen ? "Open" : "Closed")
                if model.changedSections.contains(section) {
                    Button("Reset \(section.title)", systemImage: "arrow.counterclockwise") { model.reset(section) }
                        .disabled(model.isReadOnly)
                        .help("Reset \(section.title)")
                    Button(isHidden ? "Show \(section.title)" : "Hide \(section.title)", systemImage: isHidden ? "eye.slash" : "eye") {
                        model.hiddenSections.formSymmetricDifference([section])
                    }
                    .help(isHidden ? "Show what \(section.title) does" : "Look at the photo without \(section.title). Exported files keep it.")
                }
            }
            .iconButtons()
            .controlSize(.small)
            .frame(height: 24)
            if isOpen { controls }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }
}

struct SettingSliders: View {
    private let paths: [WritableKeyPath<EditSettings, Double>]
    private let model: EditorModel

    init(_ paths: [WritableKeyPath<EditSettings, Double>], model: EditorModel) {
        self.paths = paths
        self.model = model
    }

    var body: some View {
        VStack(spacing: 4) { ForEach(paths, id: \.self) { SettingSlider($0, model: model) } }
    }
}

struct Subheading: View {
    private let title: String

    init(_ title: String) { self.title = title }

    var body: some View {
        Text(title).font(.subheadline.weight(.medium)).foregroundStyle(.secondary).padding(.top, 6)
    }
}

private struct ColorSection: View {
    @Bindable var state: AppState
    let model: EditorModel

    var body: some View {
        let scale = WhiteBalanceScale(model.value(\.color.whiteBalance), asShot: model.photo?.source.asShot)
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("White Balance")
                Spacer()
                Button("Auto") { Task { await model.autoWhiteBalance() } }
                    .buttonStyle(.glass)
                    .buttonBorderShape(.capsule)
                    .help("Finds the light by what's nearly gray in the photo.")
                GlassToggle(title: "Pick Gray", systemImage: "eyedropper", isOn: $state.picksWhite)
                    .help("Click something in the photo that should be gray.")
            }
            .font(.callout)
            .controlSize(.small)
            SliderRow(title: "Temperature", help: "Shifts the photo from blue to yellow.", value: scale.temperature, range: scale.temperatureRange,
                      step: scale.isKelvin ? 50 : 1, scale: scale.isKelvin ? .mired : .linear, track: .temperature, model: model,
                      set: { value in model.change { $0.color.whiteBalance = scale.with(temperature: value) } }, reset: reset)
            SliderRow(title: "Tint", help: "Shifts the photo from green to magenta.", value: scale.tint, range: scale.tintRange, track: .tint, model: model,
                      set: { value in model.change { $0.color.whiteBalance = scale.with(tint: value) } }, reset: reset)
            SettingSliders([\.color.vibrance, \.color.saturation], model: model)
        }
    }

    private func reset() { model.change { $0.color.whiteBalance = .original } }
}

private struct OpticsSection: View {
    let model: EditorModel
    @State private var isDownloading = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if model.photo?.hasLensProfile == true {
                SwitchRow(title: "Lens Profile", help: "Uses the correction for the lens that the camera saved in the file.", isOn: binding(\.lensProfile))
            }
            SwitchRow(title: "Remove Chromatic Aberration", help: "Lines up the colors along edges near the corners.", isOn: binding(\.removeChromaticAberration))
            SettingSlider(\.optics.distortion, model: model)
            Subheading("Defringe")
            SettingSlider(\.optics.purpleAmount, model: model)
            SettingSliders([\.optics.purpleHueLow, \.optics.purpleHueHigh], model: model)
                .disabled(model.value(\.optics.purpleAmount) == 0)
            SettingSlider(\.optics.greenAmount, model: model)
            SettingSliders([\.optics.greenHueLow, \.optics.greenHueHigh], model: model)
                .disabled(model.value(\.optics.greenAmount) == 0)
            if model.photo?.newerDecoder != nil {
                Button("Download Apple RAW Model") {
                    isDownloading = true
                    Task {
                        await model.downloadNewerDecoder()
                        isDownloading = false
                    }
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
                .disabled(isDownloading)
                .help("Apple has a newer way to decode this RAW. It's downloaded from Apple once.")
                .padding(.top, 6)
            }
        }
        .font(.callout)
    }

    private func binding(_ path: WritableKeyPath<OpticsSettings, Bool>) -> Binding<Bool> {
        Binding(get: { model.value(\.optics)[keyPath: path] }, set: { value in model.change { $0.optics[keyPath: path] = value } })
    }
}
