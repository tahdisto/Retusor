import Foundation

/// A folder that's somewhere else now, and where that leaves what's in it.
struct FolderMove {
    private let new: URL
    /// The folder as it was, written as it was given and with links resolved. That asks the disk, so it's done only once.
    private let plain, resolved: String

    init(from old: URL, to new: URL) { (self.new, plain, resolved) = (new, Self.trimmed(old), Self.path(old)) }

    /// Itself if it wasn't in the folder.
    func moved(_ url: URL) -> URL { place(of: url) ?? url }

    /// Nil if it wasn't in the folder.
    func place(of url: URL) -> URL? {
        guard let rest = Self.rest(of: Self.trimmed(url), in: plain) ?? Self.rest(of: Self.path(url), in: resolved) else { return nil }
        return rest.isEmpty ? new : new.appending(path: rest, directoryHint: url.hasDirectoryPath ? .isDirectory : .notDirectory)
    }

    static func isInside(_ url: URL, _ folder: URL) -> Bool { rest(of: path(url), in: path(folder)) != nil }

    /// With links resolved, and never a slash at the end.
    static func path(_ url: URL) -> String {
        // The system resolves nothing in the path of something that isn't there, and after a move that's most of what's asked about.
        var there = url.standardizedFileURL, gone: [String] = []
        while there.pathComponents.count > 1, !FileManager.default.fileExists(atPath: there.path(percentEncoded: false)) {
            gone.append(there.lastPathComponent)
            there.deleteLastPathComponent()
        }
        let found = trimmed(there.resolvingSymlinksInPath().standardizedFileURL)
        return gone.isEmpty ? found : ([found == "/" ? "" : found] + gone.reversed()).joined(separator: "/")
    }

    private static func trimmed(_ url: URL) -> String {
        let path = url.path(percentEncoded: false)
        return path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
    }

    /// Empty for the folder itself.
    private static func rest(of path: String, in folder: String) -> String? {
        if path == folder { return "" }
        let start = folder == "/" ? folder : folder + "/"
        return path.hasPrefix(start) ? String(path.dropFirst(start.count)) : nil
    }
}
