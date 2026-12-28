import Foundation

/// A folder kept in the sidebar.
public struct SavedFolder: Identifiable, Hashable, Sendable {
    public enum State: Hashable, Sendable {
        case ready
        /// Its disk isn't connected.
        case offline(volume: String)
        /// Deleted, in the Trash, or moved to where nothing leads.
        case missing
        /// It may be there, but the system doesn't let the app see it anymore.
        case needsAccess
    }

    public let id: UUID
    /// Where it is, or where it was last seen.
    public let url: URL
    public let state: State
    public var name: String { url.lastPathComponent }

    public init(id: UUID, url: URL, state: State) { (self.id, self.url, self.state) = (id, url, state) }
}

/// Folders the person opened to the app. The sandbox forgets them when the app quits; bookmarks don't.
public actor FolderAccess {
    private struct Saved: Codable {
        var bookmarks: [String: Data] = [:]
        var asked: Set<String> = []
        /// The sidebar's. Optional, or a list from before there was a sidebar couldn't be read and would be lost.
        var folders: [Folder]?

        struct Folder: Codable {
            var id: UUID
            var bookmark: Data
            var path: String
            /// What the file system knows it by, to tell it from another one that has its name now.
            var number: UInt64?
        }
    }

    /// Without the last, looking at a folder could mount its disk.
    private static let quietly: URL.BookmarkResolutionOptions = [.withSecurityScope, .withoutUI, .withoutMounting]

    private let storage: URL
    private var saved: Saved
    /// Folders in use since launch, by the path they were saved under.
    private var opened: [String: URL] = [:]
    private var moves: [(from: URL, to: URL)] = []

    public init(storage: URL) {
        self.storage = storage
        saved = (try? Data(contentsOf: storage)).flatMap { try? PropertyListDecoder().decode(Saved.self, from: $0) } ?? Saved()
    }

    /// Call with a folder the person has just chosen.
    public func remember(_ folder: URL) throws {
        saved.bookmarks[path(folder)] = try folder.bookmarkData(options: .withSecurityScope)
        try write()
    }

    /// Whether the folder, or one it's inside, was opened to the app before; if so it can be used from now on.
    public func open(_ folder: URL) -> Bool {
        let wanted = path(folder)
        for (place, bookmark) in saved.bookmarks where Self.path(wanted, isIn: place) {
            if opened[place] != nil { return true }
            var isStale = false
            guard let url = try? URL(resolvingBookmarkData: bookmark, options: Self.quietly, bookmarkDataIsStale: &isStale),
                  path(url) == place, url.startAccessingSecurityScopedResource() else { continue }
            opened[place] = url
            if isStale { try? remember(url) }
            return true
        }
        return savedFolders().contains { $0.state == .ready && Self.path(wanted, isIn: path($0.url)) }
    }

    /// True once for a folder, and never for one the app may use.
    public func shouldAsk(for folder: URL) -> Bool {
        guard !open(folder), saved.asked.insert(path(folder)).inserted else { return false }
        try? write()
        return true
    }

    // MARK: The sidebar

    /// Call with a folder the person has just chosen. One that's there already stays as it is.
    @discardableResult public func add(_ folder: URL) throws -> UUID {
        let place = path(folder)
        if let known = savedFolders().first(where: { path($0.url) == place }) {
            // Chosen anew, one that needed permission has it.
            if known.state != .ready, let index = saved.folders?.firstIndex(where: { $0.id == known.id }) {
                saved.folders?[index] = try entry(known.id, folder)
                try write()
            }
            return known.id
        }
        let entry = try entry(UUID(), folder)
        saved.folders = (saved.folders ?? []) + [entry]
        try write()
        return entry.id
    }

    /// In the order they were added. Looks at the disk, and follows folders that were moved.
    public func savedFolders() -> [SavedFolder] {
        var isChanged = false
        let all = (saved.folders ?? []).enumerated().map { index, folder in
            let (url, state, isStale) = resolve(folder)
            guard let url, state == .ready else { return SavedFolder(id: folder.id, url: URL(filePath: folder.path, directoryHint: .isDirectory), state: state) }
            let place = path(url)
            if opened[place] == nil, url.startAccessingSecurityScopedResource() { opened[place] = url }
            if isStale || place != folder.path, let renewed = try? entry(folder.id, url) {
                saved.folders?[index] = renewed
                isChanged = true
                noteMove(folder.path, place)
            }
            return SavedFolder(id: folder.id, url: URL(filePath: place, directoryHint: .isDirectory), state: .ready)
        }
        if isChanged { try? write() }
        return all
    }

    /// Call with the folder the person has chosen in place of one that couldn't be found. If that's in the sidebar already, it
    /// stays there once. Gives the one it is now.
    @discardableResult public func locate(_ id: UUID, at folder: URL) throws -> UUID {
        guard let index = saved.folders?.firstIndex(where: { $0.id == id }) else { return id }
        let before = saved.folders![index].path, place = path(folder), other = savedFolders().first { $0.id != id && path($0.url) == place }?.id
        let renewed = try entry(other ?? id, folder)
        saved.folders = saved.folders?.compactMap { $0.id == renewed.id ? renewed : $0.id == id ? nil : $0 }
        noteMove(before, place)
        try write()
        return renewed.id
    }

    /// The sidebar's folders that turned up in another place, each told once. What goes by their paths has to go along.
    public func takeMoves() -> [(from: URL, to: URL)] {
        defer { moves = [] }
        return moves
    }

    private func noteMove(_ from: String, _ to: String) {
        if from != to { moves.append((URL(filePath: from, directoryHint: .isDirectory), URL(filePath: to, directoryHint: .isDirectory))) }
    }

    /// The app may use it until it quits: the photo that's open may be in it.
    public func forget(_ id: UUID) throws {
        saved.folders?.removeAll { $0.id == id }
        try write()
    }

    private func entry(_ id: UUID, _ folder: URL) throws -> Saved.Folder {
        Saved.Folder(id: id, bookmark: try folder.bookmarkData(options: .withSecurityScope), path: path(folder), number: number(folder))
    }

    private func resolve(_ folder: Saved.Folder) -> (url: URL?, state: SavedFolder.State, isStale: Bool) {
        var isStale = false
        do {
            let url = try URL(resolvingBookmarkData: folder.bookmark, options: Self.quietly, relativeTo: nil, bookmarkDataIsStale: &isStale)
            // The bookmark goes by the path first, so it may lead to another folder of the same name.
            let isAnother = folder.number.flatMap { known in number(url).map { $0 != known } } ?? false
            return isAnother || url.pathComponents.contains { $0 == ".Trash" || $0 == ".Trashes" } ? (nil, .missing, false) : (url, .ready, isStale)
        } catch CocoaError.fileNoSuchFile {
            return (nil, whyGone(folder.bookmark), false)
        } catch {
            // The sandbox says the same of a folder that's gone and of one it won't open. Without asking for access, the
            // difference shows.
            do {
                _ = try URL(resolvingBookmarkData: folder.bookmark, options: [.withoutUI, .withoutMounting], relativeTo: nil, bookmarkDataIsStale: &isStale)
            } catch CocoaError.fileNoSuchFile {
                return (nil, whyGone(folder.bookmark), false)
            } catch {}
            return (nil, .needsAccess, false)
        }
    }

    private func whyGone(_ bookmark: Data) -> SavedFolder.State {
        let values = URL.resourceValues(forKeys: [.volumeNameKey, .volumeUUIDStringKey], fromBookmarkData: bookmark)
        let mounted = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: [.volumeUUIDStringKey], options: []) ?? []
        guard let volume = values?.volumeUUIDString, !mounted.contains(where: { (try? $0.resourceValues(forKeys: [.volumeUUIDStringKey]))?.volumeUUIDString == volume }) else { return .missing }
        return .offline(volume: values?.volumeName ?? "its disk")
    }

    /// Nil where the file system makes up new ones each time a disk is connected.
    private func number(_ folder: URL) -> UInt64? {
        let values = try? URL(filePath: path(folder)).resourceValues(forKeys: [.fileIdentifierKey, .volumeSupportsPersistentIDsKey])
        return values?.volumeSupportsPersistentIDs == true ? values?.fileIdentifier : nil
    }

    // MARK: Paths

    private static func path(_ path: String, isIn folder: String) -> Bool { path == folder || path.hasPrefix(folder == "/" ? folder : folder + "/") }

    private func path(_ folder: URL) -> String {
        let path = folder.standardizedFileURL.path(percentEncoded: false)
        return path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
    }

    private func write() throws {
        try FileManager.default.createDirectory(at: storage.deletingLastPathComponent(), withIntermediateDirectories: true)
        try PropertyListEncoder().encode(saved).write(to: storage, options: .atomic)
    }
}
