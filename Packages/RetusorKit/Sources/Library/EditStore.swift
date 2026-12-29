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
    /// What the file beside a photo was like when it was last read or written here, by the photo. Another Mac may put its own in
    /// its place, through a synced folder.
    private var known: [PhotoID: String] = [:]
    /// Those whose edits were there and couldn't be read: nobody here knows what's in them.
    private var unread: Set<PhotoID> = []
    /// The same for every file written here, with what the list of the folder knew it as before that.
    private var written: [URL: (version: String, before: String)] = [:]
    /// Files that were in the way of a photo's edits, until somebody tells of them.
    private var inTheWay: [PhotoID: URL] = [:]

    public init(appData: URL) { self.appData = appData }

    /// `stamp` is of the photo that's there now.
    public func load(_ photo: PhotoID, stamp: PhotoStamp? = nil) throws -> LoadedEdits {
        var result = LoadedEdits.none
        if let stamp {
            bringBack(photo, stamp)
            // Whatever its date: it waits for its own photo.
            let own = ownCopy(of: photo)
            if case .edits(let document) = read(own), let made = document.photo, !made.isSamePhoto(as: stamp), let place = try? leave(own, for: made, of: photo) { result = .anotherPhoto(backup: place) }
        }
        defer { note(photo) }
        unread.remove(photo)
        for copy in copies(of: photo) {
            switch read(copy) {
            case .unreadable:
                unread.insert(photo)
                return .unreadable
            // The other one may be sound.
            case .damaged: result = .damaged(backup: (try? setAside(copy)) ?? copy)
            case .edits(let document):
                guard let stamp, let made = document.photo, !made.isSamePhoto(as: stamp) else { return .edits(document) }
                // The other copy may be the right one.
                result = .anotherPhoto(backup: (try? copy == ownCopy(of: photo) ? leave(copy, for: made, of: photo) : setAside(copy)) ?? copy)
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
            case .damaged: _ = try? setAside(copy)
            case .unreadable: throw EditStoreError.unreadable
            default: break
            }
        }
        defer { note(photo) }
        if !isGone, let beside = besideCopy(of: photo), exists(beside), let last = known[photo], unread.contains(photo) || last != version(of: beside) {
            // Someone else's by now. Theirs aren't lost, and the person is told.
            inTheWay[photo] = try? setAside(beside)
        }
        unread.remove(photo)
        // Read from an older file or not, it's written the way this version writes.
        var document = document
        document.format = EditDocument.currentFormat
        let own = ownCopy(of: photo), beside = isGone ? nil : besideCopy(of: photo)
        // Without a file, the library's edits would come back. This one says that they were taken away.
        let coversLibrary = document.origin?.mark.format == StoredEdits.format
        if document.settings.isIdentity, !coversLibrary {
            for copy in copies(of: photo) where copy != beside { try files.removeItem(at: copy) }
            if case .photos = photo { return .appData }
            if let beside, exists(beside.deletingLastPathComponent()) {
                guard exists(beside) else { return location(of: photo) }
                if (try? files.removeItem(at: beside)) != nil { return .besidePhoto(beside) }
            }
            // One that's there can't be removed, or comes back with its disk. So a newer copy has to say that there's nothing in it.
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let before = beside.map(token(of:))
        if let beside, isReadable(beside) || !exists(beside), (try? encoder.encode(document).write(to: beside, options: .atomic)) != nil {
            written[beside] = (version(of: beside), before ?? "")
            if exists(own) { try? files.removeItem(at: own) }
            return .besidePhoto(beside)
        }
        try files.createDirectory(at: appData, withIntermediateDirectories: true)
        try encoder.encode(OwnCopy(document: document, place: Self.place(of: photo))).write(to: own, options: .atomic)
        return .appData
    }

    /// Reads a photo's edits and writes what `body` makes of them, and nobody else writes in between. Nil leaves them as they are.
    public func change<Result: Sendable>(_ photo: PhotoID, stamp: PhotoStamp? = nil, _ body: @Sendable (LoadedEdits) throws -> (EditDocument?, Result)) throws -> Result {
        let (document, result) = try body(try load(photo, stamp: stamp))
        if var document {
            document.photo = stamp ?? document.photo
            try save(document, for: photo)
        }
        return result
    }

    /// Whether iCloud has taken the file with a photo's edits off the disk. Reading it would hold up everything else here.
    public nonisolated func isInCloud(_ photo: PhotoID) -> Bool {
        guard case .file(let url) = photo else { return false }
        return FolderLister.isInCloud(url.deletingLastPathComponent(), url.lastPathComponent + ".retusor")
    }

    /// Has iCloud put it on the disk again. Not in the store's turn, or everyone else would wait for the network too.
    public nonisolated func bringBack(_ photo: PhotoID) async {
        guard isInCloud(photo), case .file(let url) = photo else { return }
        _ = try? Data(contentsOf: URL(filePath: url.path(percentEncoded: false) + ".retusor", directoryHint: .notDirectory))
    }

    /// `document` with the revision it's about to be saved to Apple Photos with, for a photo that isn't open anymore. If other
    /// edits wait here by now, such as pasted ones, they stay, and only the revision is noted in them.
    public func keep(_ document: EditDocument, for photo: PhotoID) throws {
        guard var now = peek(photo), now.settings != document.settings else { return _ = try save(document, for: photo) }
        guard now.origin != nil else { return }
        now.origin?.revision = document.origin?.revision
        try save(now, for: photo)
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
        defer { note(photo) }
        let backup = backup(for: beside)
        if copies(of: photo).first == beside {
            guard (try? files.moveItem(at: own, to: backup)) != nil else { return .appData }
            inTheWay[photo] = backup
            return .besidePhoto(beside)
        }
        guard case .edits(let document) = read(own), files.isWritableFile(atPath: beside.deletingLastPathComponent().path(percentEncoded: false)) else { return .appData }
        if exists(beside) {
            let isOwn = version(of: beside) == known[photo] && !unread.contains(photo)
            guard (try? files.moveItem(at: beside, to: backup)) != nil else { return .appData }
            // An earlier state of the same edits, from before the disk was away, is nothing to tell of.
            if !isOwn, !document.settings.isIdentity { inTheWay[photo] = backup }
        }
        return try save(document, for: photo)
    }

    /// Other edits of this photo that had to make way since this was last asked, and where they are now.
    public func whatWasInTheWay(of photo: PhotoID) -> URL? { inTheWay.removeValue(forKey: photo) }

    /// Whether the file beside a photo isn't the one that was last read or written here.
    public func isChangedElsewhere(_ photo: PhotoID) -> Bool {
        guard let last = known[photo], let beside = besideCopy(of: photo), exists(beside) else { return false }
        return version(of: beside) != last
    }

    private func note(_ photo: PhotoID) {
        // While its disk is away, the last one is still the one to go by.
        guard let beside = besideCopy(of: photo), exists(beside.deletingLastPathComponent()) else { return }
        known[photo] = exists(beside) && !isReadable(beside) ? nil : version(of: beside)
    }

    /// Empty for one that isn't there.
    private func version(of file: URL) -> String {
        guard let values = try? files.attributesOfItem(atPath: file.path(percentEncoded: false)) else { return "" }
        return Self.version(size: values[.size] as? Int ?? 0, date: values[.modificationDate] as? Date)
    }

    /// To a thousandth of a second: the ways to ask for a date differ in what's beyond that.
    nonisolated static func version(size: Int, date: Date?) -> String { "\(size)-\(Int64(((date?.timeIntervalSince1970 ?? 0) * 1000).rounded()))" }

    private func token(of file: URL) -> String {
        let now = version(of: file)
        if let own = written[file], own.version == now { return own.before }
        return now
    }

    /// The same for every version of a file that was written here, one after the other: the grid has to look again only at
    /// those that came from elsewhere.
    public func tokens(of photos: [PhotoID]) -> [PhotoID: String] {
        guard !written.isEmpty else { return [:] }
        return photos.reduce(into: [:]) { result, photo in
            if let beside = besideCopy(of: photo), written[beside] != nil { result[photo] = token(of: beside) }
        }
    }

    /// Takes edits kept in the app's folder along when the photo's folder is somewhere else now. Those beside the photo have
    /// moved with it.
    public func move(_ photo: PhotoID, to new: PhotoID) {
        known[new] = known.removeValue(forKey: photo)
        if unread.remove(photo) != nil { unread.insert(new) }
        move(ownCopy(of: photo), to: ownCopy(of: new), new)
    }

    /// The same for every photo in a folder, on screen or not.
    public func move(in folder: URL, to new: URL) {
        guard let start = Self.place(of: .file(folder)).map({ $0.hasSuffix("/") ? $0 : $0 + "/" }) else { return }
        for name in names().names {
            let copy = appData.appending(path: name, directoryHint: .notDirectory)
            guard let header = (try? Data(contentsOf: copy)).flatMap({ try? JSONDecoder().decode(Header.self, from: $0) }), let place = header.place, place.hasPrefix(start) else { continue }
            let photo = PhotoID.file(new.appending(path: place.dropFirst(start.count), directoryHint: .notDirectory))
            if name == Self.ownName(of: .file(URL(filePath: place, directoryHint: .notDirectory))) {
                move(copy, to: ownCopy(of: photo), photo)
            } else if let made = header.photo {
                move(copy, to: ownCopy(of: photo, left: made), photo)
            }
        }
    }

    private func move(_ copy: URL, to new: URL, _ photo: PhotoID) {
        guard copy != new, exists(copy) else { return }
        if exists(new) { _ = try? setAside(new) }
        guard (try? files.moveItem(at: copy, to: new)) != nil else { return }
        // It says where its photo is. Whatever else it says stays as it is, and so does its date, which tells the newer of two.
        let date = try? files.attributesOfItem(atPath: new.path(percentEncoded: false))[.modificationDate]
        guard let data = try? Data(contentsOf: new), var contents = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        contents["place"] = Self.place(of: photo)
        guard let changed = try? JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) else { return }
        try? changed.write(to: new, options: .atomic)
        if let date { try? files.setAttributes([.modificationDate: date], ofItemAtPath: new.path(percentEncoded: false)) }
    }

    // MARK: Two photos by one name

    /// Edits kept in the app for a photo on a card that's pulled out, while another card has a photo by that name. They wait
    /// for theirs.
    private func leave(_ copy: URL, for made: PhotoStamp, of photo: PhotoID) throws -> URL {
        let place = ownCopy(of: photo, left: made)
        if exists(place) { _ = try setAside(place) }
        try files.moveItem(at: copy, to: place)
        return place
    }

    private func bringBack(_ photo: PhotoID, _ stamp: PhotoStamp) {
        let left = ownCopy(of: photo, left: stamp), own = ownCopy(of: photo)
        guard exists(left) else { return }
        if exists(own) {
            guard case .edits(let document) = read(own), let made = document.photo, !made.isSamePhoto(as: stamp), (try? leave(own, for: made, of: photo)) != nil else { return }
        }
        try? files.moveItem(at: left, to: own)
    }

    /// Where edits of this photo would go now.
    public func location(of photo: PhotoID) -> SaveLocation {
        guard let beside = besideCopy(of: photo), files.isWritableFile(atPath: beside.deletingLastPathComponent().path(percentEncoded: false)) else { return .appData }
        return .besidePhoto(beside)
    }

    // MARK: Looking

    /// The edits as they are, for a thumbnail or a mark. Unlike `load`, it leaves every file where it is.
    public func peek(_ photo: PhotoID, stamp: PhotoStamp? = nil) -> EditDocument? {
        if case .edits(let document) = look(at: photo, stamp: stamp) { document } else { nil }
    }

    /// The same, and why there are none.
    public func look(at photo: PhotoID, stamp: PhotoStamp? = nil) -> LoadedEdits {
        var result = LoadedEdits.none
        for copy in copies(of: photo) {
            let found = read(copy)
            if case .edits(let document) = found, let stamp, let made = document.photo, !made.isSamePhoto(as: stamp) { continue }
            guard case .damaged = found else { return found }
            result = found
        }
        return result
    }

    /// Another one whenever the edits may be others. Nil without any.
    public func version(_ photo: PhotoID) -> String? {
        guard let copy = copies(of: photo).first, !isReset(photo) else { return nil }
        return version(of: copy)
    }

    /// Whether all that's kept for a photo from a file is that its edits were taken back, as where nothing can be written beside it.
    private func isReset(_ photo: PhotoID) -> Bool {
        guard case .file = photo, copies(of: photo).first == ownCopy(of: photo), case .edits(let document) = read(ownCopy(of: photo)) else { return false }
        return document.settings.isIdentity
    }

    /// What's in the app's own folder now, to be asked about one photo after another without waiting.
    public struct Names: Sendable {
        fileprivate let names: Set<String>
        public func contains(_ photo: PhotoID) -> Bool { !names.isEmpty && names.contains(EditStore.ownName(of: photo)) }
    }

    public func names() -> Names { Names(names: Set(((try? files.contentsOfDirectory(atPath: appData.path(percentEncoded: false))) ?? []).filter { $0.hasSuffix(".retusor") })) }

    // MARK: Saved to Apple Photos

    private var savedList: URL { appData.appending(path: "Saved.json", directoryHint: .notDirectory) }

    /// What's known of a photo that was just saved there, for its mark: the library can't tell.
    public struct SavedHDR: Sendable {
        /// Of the library's item. With another one it has other edits by now.
        public var version: String
        public var isOn: Bool
        /// Without a choice in the edits.
        public var opensOn: Bool

        public init(version: String, isOn: Bool, opensOn: Bool) { (self.version, self.isOn, self.opensOn) = (version, isOn, opensOn) }
    }

    /// Until the app quits.
    private var savedHDR: [PhotoID: SavedHDR] = [:]
    public func noteHDR(_ hdr: SavedHDR, of photo: PhotoID) { savedHDR[photo] = hdr }
    public func savedHDR(of photo: PhotoID) -> SavedHDR? { savedHDR[photo] }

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

    /// Those with edits in the app's own folder, and those whose edits were taken back there. The folder is read once for all of
    /// them, and nobody else waits meanwhile.
    public nonisolated func edited(among photos: [PhotoID]) async -> (edited: Set<PhotoID>, reset: Set<PhotoID>) {
        let there = await names()
        guard !there.names.isEmpty else { return ([], []) }
        var result = (edited: Set<PhotoID>(), reset: Set<PhotoID>())
        for photo in photos where there.contains(photo) {
            if await isReset(photo) { result.reset.insert(photo) } else { result.edited.insert(photo) }
        }
        return result
    }

    // MARK: Files

    private func besideCopy(of photo: PhotoID) -> URL? {
        guard case .file(let url) = photo else { return nil }
        return url.deletingLastPathComponent().appending(path: url.lastPathComponent + ".retusor", directoryHint: .notDirectory)
    }

    private func ownCopy(of photo: PhotoID) -> URL { appData.appending(path: Self.ownName(of: photo), directoryHint: .notDirectory) }

    /// For edits that wait for the photo they were made on.
    private func ownCopy(of photo: PhotoID, left stamp: PhotoStamp) -> URL {
        // However it lies.
        let name = "\(min(stamp.width, stamp.height)) \(max(stamp.width, stamp.height)) \(stamp.date ?? "") " + Self.ownName(of: photo)
        return appData.appending(path: Self.name(name), directoryHint: .notDirectory)
    }

    private static func place(of photo: PhotoID) -> String? {
        if case .file(let url) = photo { url.standardizedFileURL.path(percentEncoded: false) } else { nil }
    }

    private static func ownName(of photo: PhotoID) -> String {
        switch photo {
        case .file(let url): name("file " + url.standardizedFileURL.path(percentEncoded: false))
        case .photos(let id): name("photos " + id)
        }
    }

    /// Asked for of every photo in a folder, so it's put together by hand.
    private static func name(_ identity: String) -> String {
        let digits = Array("0123456789abcdef".utf8)
        var name: [UInt8] = []
        name.reserveCapacity(72)
        for byte in SHA256.hash(data: Data(identity.utf8)) { name += [digits[Int(byte >> 4)], digits[Int(byte & 15)]] }
        return String(decoding: name, as: UTF8.self) + ".retusor"
    }

    /// What's kept in the app also says where its photo is, as its name can't be read back. Not so beside a photo, or in the
    /// library, where that's nobody's business.
    private struct OwnCopy: Encodable {
        let document: EditDocument
        let place: String?
        private enum Key: CodingKey { case place }
        func encode(to encoder: any Encoder) throws {
            try document.encode(to: encoder)
            var container = encoder.container(keyedBy: Key.self)
            try container.encodeIfPresent(place, forKey: .place)
        }
    }

    private struct Header: Decodable { var format: Int, photo: PhotoStamp?, place: String? }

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
        guard let document = try? decoder.decode(EditDocument.self, from: data) else { return .damaged(backup: url) }
        return .edits(document)
    }

    /// Renames a file so that a new one doesn't replace it.
    private func setAside(_ url: URL) throws -> URL {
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
