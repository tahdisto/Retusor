import Foundation
import Testing
@testable import Edits

@Suite struct FilmSettingsTests {
    /// What stage 1 wrote knows nothing of film, and has to look as it did.
    @Test func oldEditsHaveNoFilm() throws {
        let settings = try JSONDecoder().decode(EditSettings.self, from: Data(#"{"light":{"exposure":1,"contrast":0,"highlights":0,"shadows":0,"whites":0,"blacks":0}}"#.utf8))
        #expect(settings.film == FilmSettings() && settings.halation == HalationSettings() && settings.grain == GrainSettings())
        #expect(!settings.film.adjusts && !settings.halation.adjusts && !settings.grain.adjusts)
        #expect(try JSONDecoder().decode(EditSettings.self, from: Data("{}".utf8)).isIdentity)
    }

    @Test func formatsHoldTheirSizes() {
        #expect(FilmFormat.allCases.map(\.longSide) == [24, 36, 56, 70, 120])
        #expect(FilmFormat.allCases.map(\.baseThickness) == [100, 100, 100, 100, 190])
    }

    @Test func normalizedRoundsTheGradeAndClamps() {
        var film = FilmSettings()
        film.grade = 2.4
        #expect(film.normalized().grade == 2)
        film.grade = 9
        film.push = -4
        film.exposure = .nan
        #expect(film.normalized().grade == 5 && film.normalized().push == -1 && film.normalized().exposure == 0)
        film.grade = .nan
        #expect(film.normalized().grade == 2)
    }

    @Test func anUnknownFilmIsKept() throws {
        var settings = EditSettings()
        settings.film.film = "agfa-optima"
        settings.film.paper = "ilford"
        let back = try JSONDecoder().decode(EditSettings.self, from: JSONEncoder().encode(settings.normalized()))
        #expect(back.film.film == "agfa-optima" && back.film.paper == "ilford")
    }

    /// Settings chosen while a section is off are kept, but change nothing.
    @Test func theSwitchDecides() {
        var settings = EditSettings()
        settings.film.exposure = 2
        settings.halation.scatter = 30
        settings.grain.crystalSize = 3
        #expect(!settings.isIdentity && !settings.film.adjusts && !settings.halation.adjusts && !settings.grain.adjusts)
        settings.film.isOn = true
        settings.halation.isOn = true
        settings.grain.isOn = true
        #expect(settings.film.adjusts && settings.halation.adjusts && settings.grain.adjusts)
    }
}
