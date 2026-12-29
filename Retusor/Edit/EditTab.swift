import Editor
import Edits
import SwiftUI

/// The sections with everything that changes light and color.
struct EditTab: View {
    let state: AppState
    let model: EditorModel
    @AppStorage("openSections") private var open = "Light,Color"

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(EditSection.edit) { section in
                Divider().padding(.horizontal, 14)
                // Without its controls when the photo can only be looked at, but open to look at them.
                SectionView(section: section, model: model, isOpen: $open.contains(section)) { controls(section).disabled(model.isReadOnly) }
            }
        }
    }

    @ViewBuilder private func controls(_ section: EditSection) -> some View {
        switch section {
        case .light:
            VStack(spacing: 4) {
                SwitchRow(title: "HDR", help: model.isOnFilm ? "A print has a white of its own, so there's no HDR with film."
                              : "Lets bright light shine brighter than white, where the screen can. HEIC and JPEG files keep it.",
                          isOn: Binding(get: { model.isHDR }, set: { model.setHDR($0) }))
                    .disabled(model.isOnFilm)
                SettingSliders([\.light.exposure, \.light.contrast, \.light.highlights, \.light.shadows, \.light.whites, \.light.blacks], model: model)
            }
        case .color: ColorSection(state: state, model: model)
        case .curve: CurveEditor(model: model)
        case .mixer: MixerSection(model: model)
        case .grading: GradingSection(model: model)
        case .effects: EffectsSection(model: model)
        case .detail: DetailSection(model: model)
        case .optics: OpticsSection(model: model)
        case .geometry, .masks, .retouch, .film, .halation, .grain: EmptyView()
        }
    }
}

private struct EffectsSection: View {
    let model: EditorModel

    var body: some View {
        SettingSliders([\.effects.texture, \.effects.clarity, \.effects.dehaze], model: model)
        Subheading("Vignette", help: "Darkens or lightens the edges, to lead the eye to the middle.")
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
        Subheading("Sharpening", help: "Makes edges crisper by raising the contrast right beside them.")
        VStack(spacing: 4) {
            SettingSlider(\.detail.sharpenAmount, model: model)
            SettingSliders([\.detail.sharpenRadius, \.detail.sharpenMasking], model: model)
                .disabled(!model.value(\.detail.adjustsSharpening))
        }
        Subheading("Noise Reduction", help: "Smooths the speckles of photos taken in little light. Too much takes fine detail with it.")
        SettingSliders([\.detail.noiseLuminance, \.detail.noiseColor], model: model)
    }
}

private struct ColorSection: View {
    @Bindable var state: AppState
    let model: EditorModel

    var body: some View {
        let scale = WhiteBalanceScale(model.value(\.color.whiteBalance), asShot: model.photo?.source.asShot)
        let help = "Makes white look white in the light the photo was taken in. Auto finds that light by what's nearly gray; with the eyedropper you click something that should be gray."
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                HStack(spacing: 3) {
                    Text("White Balance").accessibilityHint(help)
                    InfoMark(help)
                }
                Spacer()
                Button("Auto") { Task { await model.autoWhiteBalance() } }
                    .buttonStyle(.glass)
                    .buttonBorderShape(.capsule)
                    .hint("Finds the light by what's nearly gray in the photo.")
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
            Subheading("Defringe", help: "Takes purple and green seams away from bright edges, such as branches against the sky.")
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
                .hint("Apple has a newer way to decode this RAW. It's downloaded from Apple once.")
                .padding(.top, 6)
            }
        }
        .font(.callout)
    }

    private func binding(_ path: WritableKeyPath<OpticsSettings, Bool>) -> Binding<Bool> {
        Binding(get: { model.value(\.optics)[keyPath: path] }, set: { value in model.change { $0.optics[keyPath: path] = value } })
    }
}
