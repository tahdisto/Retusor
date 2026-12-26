import Edits
import Film
import Foundation
import Library
import Observation

/// The person's presets, as the sidebar and the menus show them.
@MainActor @Observable public final class PresetShelf {
    /// By name.
    public private(set) var presets: [Preset] = []
    /// Made with a later version of the app, to be shown and not used.
    public private(set) var newer: [PresetStore.Newer] = []

    @ObservationIgnored private let store: PresetStore

    public init(store: PresetStore) { self.store = store }

    /// Reads them all. Something the person should know, if there is anything.
    public func start(examples: [Preset] = Preset.examples) async -> String? {
        do {
            let contents = try await store.load(examples: examples)
            (presets, newer) = (contents.presets, contents.newer)
            guard let first = contents.damaged.first else { return nil }
            return contents.damaged.count == 1 ? "A preset was damaged and couldn't be read. Its file is kept as \(first.lastPathComponent)."
                : "\(contents.damaged.count.formatted()) presets were damaged and couldn't be read. Their files are kept as .bak files."
        } catch {
            return "The presets couldn't be read. \(error.localizedDescription)"
        }
    }

    public func preset(named name: String) -> Preset? { presets.first { $0.hasName(name) } }

    /// Takes the place of the one that has this name, if there is one.
    public func save(_ edits: EditCopy, as name: String) async throws {
        try await put(Preset(id: preset(named: name)?.id ?? UUID(), name: name, edits: edits))
    }

    /// False if the name is taken or empty.
    public func rename(_ id: UUID, to name: String) async throws -> Bool {
        guard var preset = presets.first(where: { $0.id == id }), !Preset.cleaned(name).isEmpty, self.preset(named: name).map({ $0.id == id }) ?? true else { return false }
        preset.rename(name)
        try await put(preset)
        return true
    }

    /// The preset, to bring it back with.
    public func remove(_ id: UUID) async throws -> Preset? {
        guard let preset = presets.first(where: { $0.id == id }) else { return nil }
        try await store.remove(id)
        presets.removeAll { $0.id == id }
        return preset
    }

    /// Under another name if its own was given to a new one meanwhile.
    public func bringBack(_ preset: Preset) async throws {
        var preset = preset, number = 2
        let name = preset.name
        while let other = self.preset(named: preset.name), other.id != preset.id {
            preset.rename("\(name.prefix(Preset.longestName - 4)) \(number)")
            number += 1
        }
        try await put(preset)
    }

    private func put(_ preset: Preset) async throws {
        try await store.save(preset)
        presets.removeAll { $0.id == preset.id }
        presets.append(preset)
        presets.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

extension Preset {
    /// Whether this version of the app has its film.
    public var isUsable: Bool { !edits.groups.contains(.film) || !edits.settings.film.isOn || FilmCatalog.shared.film(edits.settings.film.film) != nil }
}
