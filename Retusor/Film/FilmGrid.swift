import Editor
import Film
import SwiftUI

/// The open photo on each film, to choose one by.
struct FilmGrid: View {
    let model: EditorModel
    let thumbnails: FilmThumbnails
    @State private var group = FilmGroup.negative

    var body: some View {
        VStack(spacing: 8) {
            Picker("Kind of Film", selection: $group) {
                ForEach(FilmGroup.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .buttonSizing(.flexible)
            .labelsHidden()
            .controlSize(.small)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8, alignment: .top), count: 3), spacing: 8) {
                ForEach(FilmCatalog.shared.films.filter { $0.group == group }) { film in
                    FilmButton(film: film, picture: thumbnails[film.id], isChosen: model.isOnFilm && model.film?.id == film.id) { model.choose(film: film.id) }
                }
            }
            .background { ThumbnailWatch(model: model, thumbnails: thumbnails) }
        }
        .onAppear { showChosen() }
        .onChange(of: model.film?.id) { showChosen() }
    }

    private func showChosen() { if let film = model.film { group = film.group } }
}

private struct FilmButton: View {
    let film: FilmProfile
    let picture: CGImage?
    let isChosen: Bool
    let choose: () -> Void

    var body: some View {
        Button(action: choose) {
            VStack(spacing: 3) {
                Color.clear
                    .aspectRatio(4 / 3, contentMode: .fit)
                    .overlay {
                        if let picture { Image(decorative: picture, scale: 2).resizable().scaledToFill() } else { Rectangle().fill(.quaternary) }
                    }
                    .clipShape(.rect(cornerRadius: 6))
                    .overlay { if isChosen { RoundedRectangle(cornerRadius: 6).strokeBorder(Color.accentColor, lineWidth: 2) } }
                // Lines break between words, and not inside X-TRA.
                Text(film.name.replacingOccurrences(of: "-", with: "\u{2011}"))
                    .font(.caption2.weight(isChosen ? .semibold : .regular))
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("\(film.maker) \(film.name)" + (film.iso.map { ", ISO \($0)" } ?? ""))
        .accessibilityLabel("\(film.maker) \(film.name)")
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }
}

/// Has the films drawn again when the photo changes. On its own, so that a slider's steps don't rebuild the grid.
private struct ThumbnailWatch: View {
    let model: EditorModel
    let thumbnails: FilmThumbnails

    var body: some View {
        Color.clear
            .onAppear { thumbnails.update(from: model) }
            .onDisappear { thumbnails.stop() }
            .onChange(of: model.value(\.self)) { thumbnails.update(from: model) }
            .onChange(of: model.photo?.source.id) { thumbnails.update(from: model) }
    }
}

extension FilmGroup {
    var title: String {
        switch self { case .negative: "Negative"; case .slide: "Slide"; case .bw: "B&W" }
    }
}
