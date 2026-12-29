import Editor
import Edits
import SwiftUI

/// The film the photo is on, the light that comes back through it, and its crystals.
struct FilmTab: View {
    let state: AppState
    let model: EditorModel
    @AppStorage("openFilmSections") private var open = "Film"

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Divider().padding(.horizontal, 14)
            PresetSection(state: state, model: model, shelf: state.presets)
            ForEach(EditSection.onFilm) { section in
                Divider().padding(.horizontal, 14)
                SectionView(section: section, model: model, hasSwitch: true, isOpen: $open.contains(section)) { controls(section).disabled(model.isReadOnly) }
            }
        }
        // The names here are longer than on the Edit tab.
        .environment(\.labelWidth, 116)
    }

    @ViewBuilder private func controls(_ section: EditSection) -> some View {
        switch section {
        case .film: FilmSection(model: model, thumbnails: state.thumbnails)
        case .halation:
            VStack(spacing: 4) {
                FormatRow(model: model)
                SettingSlider(\.halation.antiHalation, model: model)
                SettingSlider(\.halation.baseThickness, initial: model.value(\.film.format).baseThickness, model: model)
                SettingSliders([\.halation.scatter, \.halation.penetration, \.halation.highlightRecovery], model: model)
            }
            .disabled(!model.isOn(.halation))
        case .grain:
            VStack(spacing: 4) {
                FormatRow(model: model)
                SettingSliders([\.grain.crystalSize, \.grain.sizeVariation, \.grain.dyeCloud], model: model)
            }
            .disabled(!model.isOn(.grain))
        default: EmptyView()
        }
    }
}

/// The size of the film, which all three sections go by.
struct FormatRow: View {
    let model: EditorModel

    var body: some View {
        ChoiceRow(title: "Format", help: "The size of the film the photo is taken on. A small one is enlarged more, so its grain is coarser, its halos are usually wider and, with Film on, the photo is softer. Colors stay as they are.",
                  choices: FilmFormat.allCases.map { ($0, $0.title) }, choice: Binding(get: { model.value(\.film.format) }, set: { model.choose(format: $0) }))
    }
}

extension FilmFormat {
    var title: String {
        switch self { case .half: "Half Frame"; case .small: "35mm"; case .medium645: "6 × 4.5"; case .medium67: "6 × 7"; case .sheet: "4 × 5 in" }
    }
}

private struct FilmSection: View {
    let model: EditorModel
    let thumbnails: FilmThumbnails

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            FilmGrid(model: model, thumbnails: thumbnails)
            VStack(alignment: .leading, spacing: 4) {
                FormatRow(model: model)
                if !model.isOn(.halation), !model.isOn(.grain) {
                    Text("The format also shows in halation and grain, which are both off.").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                SettingSlider(\.film.exposure, model: model)
                SwitchRow(title: "Compensate in Print", help: "The print makes up for the exposure, so it's as light as usual and only the film's own response changes.",
                          isOn: Binding(get: { model.value(\.film.compensates) }, set: { value in model.change { $0.film.compensates = value } }))
                    .disabled(isOnLightTable)
                SettingSlider(\.film.push, range: model.pushRange, model: model)
                if let note = model.filmNote { Text(note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                if model.film?.group != .bw { SettingSlider(\.film.separation, model: model) }
                Subheading("Print", help: "A negative becomes a photo when it's printed, and the paper adds its own contrast and, in color, its own tint. A slide is a photo already, and can be looked at on a light table.")
                PrintControls(model: model)
            }
            .disabled(!model.isOnFilm)
        }
    }

    private var isOnLightTable: Bool { model.film?.group == .slide && model.paper == nil }
}

private struct PrintControls: View {
    let model: EditorModel

    var body: some View {
        let film = model.film, paper = model.paper
        let papers = (film?.group == .slide ? [("", "Light Table")] : []) + model.papers.map { ($0.id, "\($0.maker) \($0.name)") }
        VStack(spacing: 4) {
            ChoiceRow(title: "Paper", help: film?.group == .slide ? "A slide is looked at against the light, or printed on reversal paper." : "What the film is printed on.",
                      choices: papers, choice: Binding(get: { paper?.id ?? "" }, set: { value in model.change { $0.film.paper = value.isEmpty ? nil : value } }))
            SettingSlider(\.film.printExposure, model: model)
            if film?.group == .bw {
                SettingSlider(\.film.grade, model: model)
            } else if paper != nil {
                SettingSliders([\.film.cyan, \.film.magenta, \.film.yellow], model: model)
            }
        }
    }
}
