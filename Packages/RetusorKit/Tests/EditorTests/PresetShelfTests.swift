import Edits
import Foundation
import Library
import TestSupport
import Testing
@testable import Editor

@MainActor @Suite struct PresetShelfTests {
    private let folder: URL
    private let shelf: PresetShelf

    init() async throws {
        folder = try FixtureFiles.folder().appending(path: "Presets", directoryHint: .isDirectory)
        shelf = PresetShelf(store: PresetStore(folder: folder))
        _ = await shelf.start(examples: [])
    }

    private func edits(_ exposure: Double) -> EditCopy { var s = EditSettings(); s.light.exposure = exposure; return EditCopy(s, groups: [.light]) }
    private func read() async -> [Preset] { let again = PresetShelf(store: PresetStore(folder: folder)); _ = await again.start(examples: []); return again.presets }

    @Test func savingUnderATakenNameReplaces() async throws {
        try await shelf.save(edits(1), as: "Quiet Harbor [1]")
        try await shelf.save(edits(2), as: "b")
        #expect(shelf.presets.map(\.name) == ["b", "Quiet Harbor [1]"])
        let first = try #require(shelf.preset(named: " quiet harbor [1] "))
        try await shelf.save(edits(3), as: "QUIET HARBOR [1]")
        #expect(shelf.presets.count == 2 && shelf.presets[1].id == first.id && shelf.presets[1].edits.settings.light.exposure == 3 && shelf.presets[1].name == "QUIET HARBOR [1]")
        #expect(await read() == shelf.presets)
    }

    @Test func aNameIsNotGivenTwice() async throws {
        try await shelf.save(edits(1), as: "a")
        try await shelf.save(edits(2), as: "b")
        let a = shelf.presets[0]
        #expect(try await !shelf.rename(a.id, to: "B"))
        #expect(try await !shelf.rename(a.id, to: "  "))
        // Only another way of writing its own.
        #expect(try await shelf.rename(a.id, to: "A"))
        #expect(try await shelf.rename(a.id, to: "c"))
        #expect(shelf.presets.map(\.name) == ["b", "c"])
        #expect(await read() == shelf.presets)
    }

    @Test func aDeletedOneCanBeBroughtBack() async throws {
        try await shelf.save(edits(1), as: "a")
        let gone = try #require(try await shelf.remove(shelf.presets[0].id))
        #expect(shelf.presets.isEmpty)
        #expect(await read().isEmpty)
        try await shelf.bringBack(gone)
        #expect(shelf.presets == [gone])
        // Its name was given to another meanwhile.
        _ = try await shelf.remove(gone.id)
        try await shelf.save(edits(5), as: "A")
        try await shelf.bringBack(gone)
        #expect(shelf.presets.map(\.name) == ["A", "a 2"])
    }

    @Test func oneWithAnUnknownFilmCannotBeUsed() async throws {
        var settings = EditSettings()
        (settings.film.isOn, settings.film.film) = (true, "nobody-knows-100")
        try await shelf.save(EditCopy(settings, groups: EditGroup.look), as: "x")
        try await shelf.save(edits(1), as: "y")
        #expect(!shelf.presets[0].isUsable && shelf.presets[1].isUsable && Preset.examples.allSatisfy(\.isUsable))
    }

    @Test func damagedOnesAreToldOfOnce() async throws {
        try Data("{".utf8).write(to: folder.appending(path: "x.retusorpreset"))
        let again = PresetShelf(store: PresetStore(folder: folder))
        #expect(await again.start(examples: []) == "A preset was damaged and couldn't be read. Its file is kept as x.retusorpreset.bak.")
        #expect(await again.start(examples: []) == nil)
    }
}
