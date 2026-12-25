import Foundation

/// The films and papers there are.
public struct FilmCatalog: Sendable {
    public static let shared = load()

    public let films: [FilmProfile]
    public let papers: [FilmProfile]

    public func film(_ id: String) -> FilmProfile? { films.first { $0.id == id } }
    public func paper(_ id: String) -> FilmProfile? { papers.first { $0.id == id } }

    /// The ones made for such a film. On the others it would come out inverted or without color.
    public func papers(for film: FilmProfile) -> [FilmProfile] { papers.filter { $0.group == film.group } }

    /// Nil for a slide, which is looked at against the light.
    public func defaultPaper(for film: FilmProfile) -> FilmProfile? { film.group == .slide ? nil : papers(for: film).first }

    private struct Contents: Decodable { var films, papers: [FilmProfile] }

    /// Part of the app, so it's always there and always makes sense.
    private static func load() -> FilmCatalog {
        do {
            let data = try Data(contentsOf: Bundle.module.url(forResource: "profiles", withExtension: "json")!)
            let contents = try JSONDecoder().decode(Contents.self, from: data)
            return FilmCatalog(films: contents.films, papers: contents.papers)
        } catch {
            fatalError("The film profiles can't be read: \(error)")
        }
    }
}
