import Foundation

/// Folders the person opened to the app. The sandbox forgets them when the app quits; bookmarks don't.
public actor FolderAccess {
    private struct Saved: Codable {
        var bookmarks: [String: Data] = [:]
        var asked: Set<String> = []
    }

    private let storage: URL
    private var saved: Saved
    /// Folders in use since launch, by the path they were saved under.
    private var opened: [String: URL] = [:]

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
        for (place, bookmark) in saved.bookmarks where wanted == place || wanted.hasPrefix(place == "/" ? place : place + "/") {
            if opened[place] != nil { return true }
            var isStale = false
            guard let url = try? URL(resolvingBookmarkData: bookmark, options: .withSecurityScope, bookmarkDataIsStale: &isStale),
                  path(url) == place, url.startAccessingSecurityScopedResource() else { continue }
            opened[place] = url
            if isStale { try? remember(url) }
            return true
        }
        return false
    }

    /// True once for a folder, and never for one the app may use.
    public func shouldAsk(for folder: URL) -> Bool {
        guard !open(folder), saved.asked.insert(path(folder)).inserted else { return false }
        try? write()
        return true
    }

    private func path(_ folder: URL) -> String {
        let path = folder.standardizedFileURL.path(percentEncoded: false)
        return path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
    }

    private func write() throws {
        try FileManager.default.createDirectory(at: storage.deletingLastPathComponent(), withIntermediateDirectories: true)
        try PropertyListEncoder().encode(saved).write(to: storage, options: .atomic)
    }
}
