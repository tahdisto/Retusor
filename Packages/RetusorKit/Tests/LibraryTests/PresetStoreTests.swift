import Edits
import Foundation
import TestSupport
import Testing
@testable import Library

@Suite struct PresetStoreTests {
    private let folder: URL, store: PresetStore
    init() throws { folder = try FixtureFiles.folder().appending(path: "Presets", directoryHint: .isDirectory); store = PresetStore(folder: folder) }

    private func preset(_ name: String) -> Preset { var s = EditSettings(); s.film.isOn = true; return Preset(name: name, edits: EditCopy(s, groups: EditGroup.look)) }

    @Test func eachIsAFileOfItsOwn() async throws {
        let example = preset("Example")
        #expect(try await store.load(examples: [example]).presets == [example])
        try await store.remove(example.id)
        #expect(try await store.load(examples: [example]).presets.isEmpty)
        let names = ["b", "a/b: \u{1F600}", "10", "9", String(repeating: "long ", count: 40)]
        for name in names { try await store.save(preset(name)) }
        #expect(try await store.load().presets.map(\.name) == ["9", "10", "a/b: \u{1F600}", "b", String(repeating: "long ", count: 20).trimmingCharacters(in: .whitespaces)])
        try Data("{".utf8).write(to: folder.appending(path: "x.retusorpreset"))
        let id = UUID()
        try Data(#"{"format":99,"preset":{"id":"\#(id)","name":"Later","what":1}}"#.utf8).write(to: folder.appending(path: "\(id).retusorpreset"))
        let all = try await store.load()
        #expect(all.presets.count == 5 && all.newer.map(\.name) == ["Later"] && all.damaged.map(\.lastPathComponent) == ["x.retusorpreset.bak"])
        #expect(try await store.load().damaged.isEmpty)
        // One that was set aside before stays.
        try Data("[".utf8).write(to: folder.appending(path: "x.retusorpreset"))
        #expect(try await store.load().damaged.map(\.lastPathComponent) == ["x.retusorpreset.2.bak"])
        #expect(try Data(contentsOf: folder.appending(path: "x.retusorpreset.bak")) == Data("{".utf8))
    }

    @Test func aDamagedPresetThatCannotBeMovedIsToldOfToo() async throws {
        _ = try await store.load()
        let damaged = folder.appending(path: "x.retusorpreset"), path = folder.path(percentEncoded: false)
        try Data("{".utf8).write(to: damaged)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path) }
        #expect(try await store.load().damaged.map(\.lastPathComponent) == ["x.retusorpreset"])
    }
}
