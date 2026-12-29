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
            LookGrid {
                ForEach(FilmCatalog.shared.films.filter { $0.group == group }) { film in
                    let isChosen = model.isOnFilm && model.film?.id == film.id
                    LookButton(name: film.name, picture: thumbnails[film.id], isChosen: isChosen) { model.choose(film: film.id) }
                        .help("\(film.maker) \(film.name)" + (film.iso.map { ", ISO \($0)" } ?? ""))
                        .accessibilityLabel("\(film.maker) \(film.name)")
                }
            }
            .background { LookWatch(model: model) { thumbnails.update(from: model) } stop: { thumbnails.stop() } }
        }
        .onAppear { showChosen() }
        .onChange(of: model.film?.id) { showChosen() }
    }

    private func showChosen() { if let film = model.film { group = film.group } }
}

extension FilmGroup {
    var title: String {
        switch self { case .negative: "Negative"; case .slide: "Slide"; case .bw: "B&W" }
    }
}
