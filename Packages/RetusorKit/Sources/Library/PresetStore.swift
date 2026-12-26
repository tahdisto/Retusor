import Edits
import Foundation

/// Keeps each preset in a file of its own, so that one that can't be read takes no other with it.
public actor PresetStore {
    public struct Contents: Equatable, Sendable {
        /// By name, as Finder sorts.
        public var presets: [Preset] = []
        /// Made with a later version of the app. They're left alone.
        public var newer: [Newer] = []
        /// Files that made no sense, and are kept under these names.
        public var damaged: [URL] = []
    }
    public struct Newer: Equatable, Identifiable, Sendable { public var id: UUID; public var name: String }

    private struct File: Codable { var format: Int, preset: Preset }
    /// What can be told of any version.
    private struct Header: Decodable {
        var format: Int, preset: Name
        struct Name: Decodable { var id: UUID, name: String }
    }

    private let folder: URL
    private let files = FileManager.default

    public init(folder: URL) { self.folder = folder }

    /// The first time there are the examples.
    public func load(examples: [Preset] = []) throws -> Contents {
        if !files.fileExists(atPath: folder.path(percentEncoded: false)) {
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
            for preset in examples { try save(preset) }
        }
        var result = Contents()
        for url in try files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) where url.pathExtension == "retusorpreset" {
            guard let data = try? Data(contentsOf: url) else { continue }
            let decoder = JSONDecoder()
            if let header = try? decoder.decode(Header.self, from: data), header.format > EditDocument.currentFormat {
                result.newer.append(Newer(id: header.preset.id, name: header.preset.name))
            } else if var preset = try? decoder.decode(File.self, from: data).preset, !preset.name.isEmpty, !preset.edits.groups.isEmpty {
                preset.edits = EditCopy(preset.edits.settings, groups: preset.edits.groups.intersection(EditGroup.inPresets), shift: preset.edits.shift)
                result.presets.append(preset)
            } else {
                let kept = backup(for: url)
                guard (try? files.moveItem(at: url, to: kept)) != nil else { continue }
                result.damaged.append(kept)
            }
        }
        result.presets.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return result
    }

    public func save(_ preset: Preset) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        try encoder.encode(File(format: EditDocument.currentFormat, preset: preset)).write(to: place(preset.id), options: .atomic)
    }

    public func remove(_ id: UUID) throws { try files.removeItem(at: place(id)) }

    private func backup(for url: URL) -> URL {
        var kept = url.appendingPathExtension("bak"), number = 2
        while files.fileExists(atPath: kept.path(percentEncoded: false)) { (kept, number) = (url.appendingPathExtension("\(number).bak"), number + 1) }
        return kept
    }

    /// By its identifier: a name may have a slash in it, or be too long for a file.
    private func place(_ id: UUID) -> URL { folder.appending(path: id.uuidString + ".retusorpreset", directoryHint: .notDirectory) }
}
