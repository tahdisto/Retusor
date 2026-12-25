import Film
import Testing

@Suite struct CatalogTests {
    private let catalog = FilmCatalog.shared

    @Test func theListIsTheSpecs() {
        #expect(FilmGroup.allCases.map { group in catalog.films.filter { $0.group == group }.count } == [15, 4, 1])
        #expect(FilmGroup.allCases.map { group in catalog.papers.filter { $0.group == group }.count } == [6, 1, 1])
        #expect(Set((catalog.films + catalog.papers).map(\.id)).count == 28)
        #expect(catalog.papers.first { $0.group == .bw }?.curves.map(\.at) == [-1, 0, 1, 2, 3, 4, 5])
        #expect(catalog.film("agfa-optima") == nil && catalog.film("kodak-portra-400")?.name == "Portra 400")
        for film in catalog.films {
            #expect(film.iso ?? 0 > 0 && film.sharpness.count == film.layers && film.curves.allSatisfy { $0.density.count == film.layers && $0.density[0].count == 256 }, "\(film.id)")
            #expect(film.origins != nil && film.curves[0].granularity != nil, "\(film.id)")
        }
    }

    @Test func papersFitTheFilm() throws {
        let negative = try #require(catalog.film("kodak-gold-200")), slide = try #require(catalog.film("fuji-velvia-50")), bw = try #require(catalog.film("kodak-tri-x-400"))
        #expect(catalog.papers(for: negative).count == 6 && catalog.defaultPaper(for: negative)?.id == "kodak-endura-premier")
        #expect(catalog.papers(for: slide).map(\.id) == ["kodak-ektachrome-radiance-iii"] && catalog.defaultPaper(for: slide) == nil)
        #expect(catalog.papers(for: bw).map(\.id) == ["kodak-polymax-fine-art"] && catalog.defaultPaper(for: bw)?.id == "kodak-polymax-fine-art")
    }

    @Test func onlyRealPushesAreCalledMeasured() throws {
        let portra = try #require(catalog.film("kodak-portra-800")), gold = try #require(catalog.film("kodak-gold-200")), triX = try #require(catalog.film("kodak-tri-x-400"))
        #expect([0, 0.5, 1, 2].allSatisfy { portra.isMeasured(push: $0) && triX.isMeasured(push: $0) })
        #expect(!portra.isMeasured(push: -0.5) && !portra.isMeasured(push: 2.5) && gold.isMeasured(push: 0) && !gold.isMeasured(push: 1))
    }
}
