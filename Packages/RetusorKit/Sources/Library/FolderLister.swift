import CryptoKit
import Edits
import Foundation
import os

public enum PhotoSort: String, CaseIterable, Codable, Sendable {
    /// The newest first.
    case taken
    /// As in Finder.
    case name
}

public struct FolderListing: Sendable {
    public var photos: [PhotoItem]
    /// By name.
    public var folders: [URL]
    let sort: PhotoSort
}

/// The photos of a folder on disk. What their headers say is remembered, so that they're read once.
public actor FolderLister {
    private let cache: URL
    private let queue = DispatchQueue(label: "local.retusor.headers", qos: .userInitiated, attributes: .concurrent)
    /// The headers of the folder used last, by the version of the file.
    private var known: (folder: URL, headers: [String: PhotoHeader])?
    /// For tests.
    private(set) var headersRead = 0

    /// `cache` is a folder of the app's.
    public init(cache: URL) { self.cache = cache }

    /// At once, with the dates known so far. For other photos the file's own date stands in.
    public func list(_ folder: URL, sort: PhotoSort) throws -> FolderListing {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isPackageKey, .contentModificationDateKey, .fileSizeKey, .fileIdentifierKey]
        let headers = headers(for: folder)
        var photos: [PhotoItem] = [], folders: [URL] = [], edited: [String: String] = [:]
        for url in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles) {
            // Gone since.
            guard let values = try? url.resourceValues(forKeys: keys) else { continue }
            let name = url.lastPathComponent
            if values.isDirectory == true {
                if values.isPackage != true { folders.append(folder.appending(path: name, directoryHint: .isDirectory)) }
                continue
            }
            guard values.isRegularFile == true else { continue }
            if name.hasSuffix(".retusor") { edited[String(name.dropLast(8))] = EditStore.version(size: values.fileSize ?? 0, date: values.contentModificationDate) }
            guard let kind = PhotoTypes.kind(name) else { continue }
            let changed = values.contentModificationDate ?? .distantPast
            let version = "\(values.fileIdentifier ?? 0)-\(values.fileSize ?? 0)-\(changed.timeIntervalSince1970)", header = headers[version]
            var item = PhotoItem(id: .file(folder.appending(path: name, directoryHint: .notDirectory)), name: name, size: header?.size, taken: header?.taken ?? changed, version: version)
            if kind == .raw { item.marks.insert(.raw) }
            if header?.isHDR == true { item.marks.insert(.hdr) }
            if Self.isInCloud(folder, name) { item.marks.insert(.inCloud) }
            photos.append(item)
        }
        photos = Self.paired(photos)
        for index in photos.indices {
            guard let edits = edited[photos[index].name!] else { continue }
            photos[index].marks.insert(.edited)
            photos[index].edits = edits
        }
        folders.sort { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        return FolderListing(photos: Self.sorted(photos, by: sort), folders: folders, sort: sort)
    }

    /// The same listing with what the headers say, in the order that gives.
    public func headers(of listing: FolderListing, in folder: URL) async -> FolderListing {
        var headers = headers(for: folder), result = listing
        let missing = listing.photos.filter { headers[$0.version]?.isOld ?? true && !$0.marks.contains(.inCloud) }
        var isNew = false
        if !missing.isEmpty {
            headersRead += missing.count
            let found = await read(missing)
            // Others may have been read meanwhile.
            headers = self.headers(for: folder).merging(found) { $1 }
            isNew = !found.isEmpty
        }
        let versions = Set(listing.photos.map(\.version))
        if isNew || headers.count > versions.count {
            headers = headers.filter { versions.contains($0.key) }
            known = (folder, headers)
            try? FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
            // It can always be made again.
            try? JSONEncoder().encode(headers).write(to: place(folder), options: .atomic)
        }
        for index in result.photos.indices {
            guard let header = headers[result.photos[index].version] else { continue }
            result.photos[index].size = header.size
            if let taken = header.taken { result.photos[index].taken = taken }
            if header.isHDR { result.photos[index].marks.insert(.hdr) }
        }
        result.photos = Self.sorted(result.photos, by: listing.sort)
        return result
    }

    /// Only the folders in a folder, for which no file is looked at.
    public static func folders(in folder: URL) async -> [URL] {
        guard let stream = opendir(folder.path(percentEncoded: false)) else { return [] }
        defer { closedir(stream) }
        var found: [URL] = []
        while let entry = readdir(stream)?.pointee {
            let name = withUnsafePointer(to: entry.d_name) { $0.withMemoryRebound(to: CChar.self, capacity: Int(entry.d_namlen) + 1) { String(cString: $0) } }
            guard entry.d_type == DT_DIR || entry.d_type == DT_UNKNOWN, !name.hasPrefix(".") else { continue }
            let url = folder.appending(path: name, directoryHint: .isDirectory), values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey, .isHiddenKey])
            if values?.isDirectory == true, values?.isPackage != true, values?.isHidden != true { found.append(url) }
        }
        return found.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    /// What the file system knows the folders by that lead from one to another inside it, to find that one when it's renamed.
    public static func trail(from root: URL, to folder: URL) async -> [UInt64] {
        var place = folder, trail: [UInt64] = []
        while place.pathComponents.count > root.pathComponents.count {
            guard let number = number(place) else { return [] }
            trail.insert(number, at: 0)
            place = place.deletingLastPathComponent()
        }
        return trail
    }

    /// Where such a trail leads now. Nil if a part of it isn't there anymore.
    public static func follow(_ trail: [UInt64], from root: URL) async -> URL? {
        var place = root
        for number in trail {
            guard let next = await folders(in: place).first(where: { Self.number($0) == number }) else { return nil }
            place = next
        }
        return place
    }

    private static func number(_ folder: URL) -> UInt64? {
        // A new URL, as one that was asked before remembers its answer.
        try? URL(filePath: folder.path(percentEncoded: false), directoryHint: .isDirectory).resourceValues(forKeys: [.fileIdentifierKey]).fileIdentifier
    }

    /// What to change in a list on screen. Without steps when that's as much work as showing it anew.
    public static func update(from old: [PhotoItem], to new: [PhotoItem]) -> ListUpdate {
        let list = ItemList(new), before = Dictionary(old.map { ($0.id, $0) }, uniquingKeysWith: { $1 }), now = Set(new.map(\.id))
        var steps = ListUpdate.Steps()
        for (index, item) in old.enumerated() where !now.contains(item.id) { steps.removed.insert(index) }
        for (index, item) in new.enumerated() {
            if let earlier = before[item.id] { if earlier != item { steps.changed.insert(index) } } else { steps.inserted.insert(index) }
        }
        let isReordered = !old.lazy.filter { now.contains($0.id) }.map(\.id).elementsEqual(new.lazy.filter { before[$0.id] != nil }.map(\.id))
        return ListUpdate(list: list, steps: isReordered || steps.removed.count + steps.inserted.count > 200 ? nil : steps)
    }

    // MARK: Items

    /// A RAW and the camera's own pictures of the same name become one, unless there are two such RAWs.
    private static func paired(_ photos: [PhotoItem]) -> [PhotoItem] {
        func base(_ item: PhotoItem) -> String { (item.name! as NSString).deletingPathExtension.lowercased().precomposedStringWithCanonicalMapping }
        let raws = Dictionary(grouping: photos.indices.filter { photos[$0].marks.contains(.raw) }) { base(photos[$0]) }.filter { $0.value.count == 1 }
        guard !raws.isEmpty else { return photos }
        var result = photos, partners = IndexSet()
        for index in photos.indices where PhotoTypes.kind(photos[index].name!) == .camera {
            guard let raw = raws[base(photos[index])]?.first, case .file(let url) = photos[index].id else { continue }
            result[raw].others.append(url)
            result[raw].marks.insert(.paired)
            partners.insert(index)
        }
        return result.indices.filter { !partners.contains($0) }.map { result[$0] }
    }

    private static func sorted(_ photos: [PhotoItem], by sort: PhotoSort) -> [PhotoItem] {
        photos.sorted { first, second in
            if sort == .taken, let one = first.taken, let other = second.taken, one != other { return one > other }
            return first.name!.localizedStandardCompare(second.name!) == .orderedAscending
        }
    }

    /// Whether iCloud has taken the file's contents off the disk. Asked this way it takes a tenth of the time.
    static func isInCloud(_ folder: URL, _ name: String) -> Bool {
        var status = stat()
        return lstat(folder.path(percentEncoded: false) + "/" + name, &status) == 0 && status.st_flags & UInt32(SF_DATALESS) != 0
    }

    // MARK: Headers

    private func read(_ photos: [PhotoItem]) async -> [String: PhotoHeader] {
        await withCheckedContinuation { done in
            queue.async {
                let next = OSAllocatedUnfairLock(initialState: 0), found = OSAllocatedUnfairLock(initialState: [String: PhotoHeader]())
                DispatchQueue.concurrentPerform(iterations: min(8, photos.count)) { _ in
                    // Reading must not make iCloud bring files back.
                    let policy = getiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD)
                    setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
                    defer { setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, policy) }
                    while true {
                        let index = next.withLock { index in defer { index += 1 }; return index }
                        guard index < photos.count else { return }
                        guard case .file(let url) = photos[index].id, let header = autoreleasepool(invoking: { PhotoHeader.read(url) }) else { continue }
                        found.withLock { $0[photos[index].version] = header }
                    }
                }
                done.resume(returning: found.withLock { $0 })
            }
        }
    }

    private func headers(for folder: URL) -> [String: PhotoHeader] {
        if let known, known.folder == folder { return known.headers }
        let headers = (try? Data(contentsOf: place(folder))).flatMap { try? JSONDecoder().decode([String: PhotoHeader].self, from: $0) } ?? [:]
        known = (folder, headers)
        return headers
    }

    private func place(_ folder: URL) -> URL {
        let name = SHA256.hash(data: Data(folder.standardizedFileURL.path(percentEncoded: false).utf8)).map { String(format: "%02x", $0) }.joined()
        return cache.appending(path: name + ".json", directoryHint: .notDirectory)
    }
}
