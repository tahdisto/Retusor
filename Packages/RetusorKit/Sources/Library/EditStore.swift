import CryptoKit
import Edits
import Foundation

public enum PhotoID: Hashable, Sendable {
    case file(URL)
    /// The identifier Apple Photos knows it by.
    case photos(String)
}

public enum LoadedEdits: Equatable, Sendable {
    case none
    case edits(EditDocument)
    /// Written by a later version of the app: the photo can be looked at, not edited.
    case newerFormat(Int)
    /// Makes no sense; kept at `backup`.
    case damaged(backup: URL)
    /// There, but out of reach for now, such as a file iCloud has taken off the disk while there's no network.
    case unreadable
    /// Made for a photo that had this name before; kept at `backup`.
    case anotherPhoto(backup: URL)
}

public enum SaveLocation: Equatable, Sendable {
    case besidePhoto(URL)
    /// The photo's folder can't be written to, or it has none.
    case appData
}

public enum EditStoreError: Error, Equatable {
    case newerFormat(Int)
    /// Writing would lose edits that can't be read at the moment.
    case unreadable
}

/// Keeps edits in a file beside each photo, or in the app's own folder where that isn't possible. The photo itself is
/// never touched.
public actor EditStore {
    private let appData: URL
    private let files = FileManager.default

    public init(appData: URL) { self.appData = appData }

    /// `stamp` is of the photo that's there now.
    public func load(_ photo: PhotoID, stamp: PhotoStamp? = nil) throws -> LoadedEdits {
        var result = LoadedEdits.none
        for copy in copies(of: photo) {
            switch read(copy) {
            case .damaged: return .damaged(backup: (try? setAside(copy, for: photo)) ?? copy)
            case .edits(let document):
                guard let stamp, let made = document.photo, !made.isSamePhoto(as: stamp) else { return .edits(document) }
                // The other copy may be the right one.
                result = .anotherPhoto(backup: (try? setAside(copy, for: photo)) ?? copy)
            case let other: return other
            }
        }
        return result
    }

    /// Settings that change nothing remove the file. With the photo gone from its place, they're kept in the app's folder.
    @discardableResult public func save(_ document: EditDocument, for photo: PhotoID, isGone: Bool = false) throws -> SaveLocation {
        for copy in copies(of: photo) {
            switch read(copy) {
            case .newerFormat(let format): throw EditStoreError.newerFormat(format)
            case .damaged: _ = try? setAside(copy, for: photo)
            case .unreadable: throw EditStoreError.unreadable
            default: break
            }
        }
        // Read from an older file or not, it's written the way this version writes.
        var document = document
        document.format = EditDocument.currentFormat
        let own = ownCopy(of: photo), beside = isGone ? nil : besideCopy(of: photo)
        // Without a file, the library's edits would come back. This one says that they were taken away.
        let coversLibrary = document.origin?.mark.format == StoredEdits.format
        if document.settings.isIdentity, !coversLibrary {
            for copy in copies(of: photo) where copy != beside { try files.removeItem(at: copy) }
            guard let beside else { return .appData }
            guard exists(beside) else { return .besidePhoto(beside) }
            if (try? files.removeItem(at: beside)) != nil { return .besidePhoto(beside) }
            // It can't be removed, so a newer copy has to say that there's nothing in it.
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(document)
        if let beside, isReadable(beside) || !exists(beside), (try? data.write(to: beside, options: .atomic)) != nil {
            if exists(own) { try? files.removeItem(at: own) }
            return .besidePhoto(beside)
        }
        try files.createDirectory(at: appData, withIntermediateDirectories: true)
        try data.write(to: own, options: .atomic)
        return .appData
    }

    /// Removes a photo's edits, unless they've changed. Whether they're gone.
    @discardableResult public func remove(_ photo: PhotoID, ifStill document: EditDocument? = nil) throws -> Bool {
        if let document {
            guard let now = peek(photo) else { return copies(of: photo).isEmpty }
            guard now.settings == document.settings, now.origin == document.origin else { return false }
        }
        for copy in copies(of: photo) { try files.removeItem(at: copy) }
        return true
    }

    /// Edits made while others were being saved to Apple Photos go on from what's there now.
    public func rebase(_ photo: PhotoID, on mark: EditMark) throws {
        guard var document = peek(photo), document.origin != nil else { return }
        document.origin?.mark = mark
        try save(document, for: photo)
    }

    /// Moves edits kept in the app's folder to the photo's, once that may be written to. Of two copies the newer one
    /// stays; the other is set aside.
    @discardableResult public func moveBesidePhoto(_ photo: PhotoID) throws -> SaveLocation {
        guard let beside = besideCopy(of: photo) else { return .appData }
        let own = ownCopy(of: photo)
        guard exists(own) else { return .besidePhoto(beside) }
        if copies(of: photo).first == beside {
            guard (try? files.moveItem(at: own, to: backup(for: beside))) != nil else { return .appData }
            return .besidePhoto(beside)
        }
        guard let data = try? Data(contentsOf: own), files.isWritableFile(atPath: beside.deletingLastPathComponent().path(percentEncoded: false)) else { return .appData }
        if exists(beside), (try? files.moveItem(at: beside, to: backup(for: beside))) == nil { return .appData }
        guard (try? data.write(to: beside, options: .atomic)) != nil else { return .appData }
        try files.removeItem(at: own)
        return .besidePhoto(beside)
    }

    /// Takes edits kept in the app's folder along when the photo's folder is somewhere else now. Those beside the photo have
    /// moved with it.
    public func move(_ photo: PhotoID, to new: PhotoID) {
        let from = ownCopy(of: photo), to = ownCopy(of: new)
        guard from != to, exists(from) else { return }
        if exists(to) { _ = try? setAside(to, for: new) }
        try? files.moveItem(at: from, to: to)
    }

    /// Where edits of this photo would go now.
    public func location(of photo: PhotoID) -> SaveLocation {
        guard let beside = besideCopy(of: photo), files.isWritableFile(atPath: beside.deletingLastPathComponent().path(percentEncoded: false)) else { return .appData }
        return .besidePhoto(beside)
    }

    // MARK: Looking

    /// The edits as they are, for a thumbnail or a mark. Unlike `load`, it leaves every file where it is.
    public func peek(_ photo: PhotoID) -> EditDocument? {
        guard let copy = copies(of: photo).first, case .edits(let document) = read(copy) else { return nil }
        return document
    }

    /// Another one whenever the edits may be others. Nil without any.
    public func version(_ photo: PhotoID) -> String? {
        guard let copy = copies(of: photo).first, let values = try? files.attributesOfItem(atPath: copy.path(percentEncoded: false)) else { return nil }
        return "\(values[.size] as? Int ?? 0)-\((values[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)"
    }

    /// What's in the app's own folder now, to be asked about one photo after another without waiting.
    public struct Names: Sendable {
        fileprivate let names: Set<String>
        public static let none = Self(names: [])
        public func contains(_ photo: PhotoID) -> Bool { !names.isEmpty && names.contains(EditStore.ownName(of: photo)) }
    }

    public func names() -> Names { Names(names: Set((try? files.contentsOfDirectory(atPath: appData.path(percentEncoded: false))) ?? [])) }

    // MARK: Saved to Apple Photos

    private var savedList: URL { appData.appending(path: "Saved.json", directoryHint: .notDirectory) }

    /// Remembers that the library has edits of ours in this photo, for when it can't be asked.
    public func noteSaved(_ photo: PhotoID) throws {
        var all = Set((try? JSONDecoder().decode([String].self, from: Data(contentsOf: savedList))) ?? [])
        guard all.insert(Self.ownName(of: photo)).inserted else { return }
        try files.createDirectory(at: appData, withIntermediateDirectories: true)
        try JSONEncoder().encode(all.sorted()).write(to: savedList, options: .atomic)
    }

    public func wasSaved(_ photo: PhotoID) -> Bool {
        ((try? JSONDecoder().decode([String].self, from: Data(contentsOf: savedList))) ?? []).contains(Self.ownName(of: photo))
    }

    /// Those with edits in the app's own folder. The folder is read once for all of them.
    public func edited(among photos: [PhotoID]) -> Set<PhotoID> {
        let there = names()
        return Set(photos.filter(there.contains))
    }

    // MARK: Files

    private func besideCopy(of photo: PhotoID) -> URL? {
        guard case .file(let url) = photo else { return nil }
        return url.deletingLastPathComponent().appending(path: url.lastPathComponent + ".retusor", directoryHint: .notDirectory)
    }

    private func ownCopy(of photo: PhotoID) -> URL { appData.appending(path: Self.ownName(of: photo), directoryHint: .notDirectory) }

    private static func ownName(of photo: PhotoID) -> String {
        let identity = switch photo {
        case .file(let url): "file " + url.standardizedFileURL.path(percentEncoded: false)
        case .photos(let id): "photos " + id
        }
        return SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined() + ".retusor"
    }

    /// Those that can be read, the newest first.
    private func copies(of photo: PhotoID) -> [URL] {
        func date(_ url: URL) -> Date {
            (try? files.attributesOfItem(atPath: url.path(percentEncoded: false))[.modificationDate] as? Date) ?? .distantPast
        }
        return [besideCopy(of: photo), ownCopy(of: photo)].compactMap(\.self).filter(isReadable).sorted { date($0) > date($1) }
    }

    private func exists(_ url: URL) -> Bool { files.fileExists(atPath: url.path(percentEncoded: false)) }

    /// A file in a folder that isn't open to the app is as good as absent.
    private func isReadable(_ url: URL) -> Bool { files.isReadableFile(atPath: url.path(percentEncoded: false)) }

    private func read(_ url: URL) -> LoadedEdits {
        struct Header: Decodable { var format: Int }
        guard let data = try? Data(contentsOf: url) else { return exists(url) ? .unreadable : .none }
        let decoder = JSONDecoder()
        guard let header = try? decoder.decode(Header.self, from: data) else { return .damaged(backup: url) }
        guard header.format <= EditDocument.currentFormat else { return .newerFormat(header.format) }
        guard var document = try? decoder.decode(EditDocument.self, from: data) else { return .damaged(backup: url) }
        document.settings = document.settings.normalized()
        return .edits(document)
    }

    /// Renames a file so that a new one doesn't replace it.
    private func setAside(_ url: URL, for photo: PhotoID) throws -> URL {
        let place = backup(for: url)
        try files.moveItem(at: url, to: place)
        return place
    }

    private func backup(for url: URL) -> URL {
        let first = url.appendingPathExtension("bak")
        guard exists(first) else { return first }
        var number = 2
        while exists(url.appendingPathExtension("\(number).bak")) { number += 1 }
        return url.appendingPathExtension("\(number).bak")
    }
}
