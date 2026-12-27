import Edits
import Film
import Foundation
import Library
import TestSupport
import Testing

@Suite struct ExamplePresetTests {
    @Test func theyMakeSense() async throws {
        #expect(Set(Preset.examples.map(\.id)).count == 8 && Set(Preset.examples.map { $0.name.lowercased() }).count == 8)
        for preset in Preset.examples {
            let settings = preset.edits.settings, film = try #require(FilmCatalog.shared.film(settings.film.film))
            #expect(settings == settings.normalized() && preset.edits.groups == EditGroup.look && settings.differences(from: EditSettings()).isSubset(of: EditGroup.look))
            #expect(settings.film.paper == nil || FilmCatalog.shared.papers(for: film).contains { $0.id == settings.film.paper })
            #expect(settings.halation.baseThickness == settings.film.format.baseThickness)
        }
        // One after the other gives what the last gives alone.
        var mixed = EditSettings()
        for preset in Preset.examples { mixed = preset.edits.applied(to: mixed, isRaw: false) }
        #expect(mixed == Preset.examples[7].edits.applied(to: EditSettings(), isRaw: false) && Preset.examples[7].isApplied(to: mixed, isRaw: false) && !Preset.examples[0].isApplied(to: mixed, isRaw: false))
        let folder = try FixtureFiles.folder().appending(path: "Presets", directoryHint: .isDirectory), store = PresetStore(folder: folder)
        #expect(Set(try await store.load(examples: Preset.examples).presets) == Set(Preset.examples))
    }
}
