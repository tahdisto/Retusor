import Foundation
import Library
import Observation

public enum BrowserSource: Hashable, Sendable {
    case folder(URL)
    case recents, favorites
    /// By its identifier.
    case album(String)

    /// In Apple Photos.
    var library: LibrarySource? {
        switch self {
        case .folder: nil
        case .recents: .recents
        case .favorites: .favorites
        case .album(let id): .album(id)
        }
    }
}

/// What the sidebar, the grid and the filmstrip show: folders, the photos of one of them, and which are selected.
@MainActor @Observable public final class PhotoBrowser {
    public enum State: Equatable, Sendable {
        case nothingAdded, reading, photos, empty
        /// The folder, or the one it's in, isn't there or may not be looked at.
        case unavailable(SavedFolder)
        /// Apple Photos hasn't been asked for yet.
        case askAccess
        /// It was, and the person said no, or in Settings can't say yes.
        case noAccess(canChange: Bool)
    }

    /// The sidebar's.
    public private(set) var savedFolders: [SavedFolder] = []
    public private(set) var access = LibraryAccess.notAsked
    public private(set) var albums: [LibraryAlbum] = []
    public private(set) var source: BrowserSource?
    public private(set) var state = State.nothingAdded
    public private(set) var list: any PhotoList = ItemList([])
    /// For all folders, and kept.
    public var sort: PhotoSort {
        didSet {
            guard sort != oldValue else { return }
            keep()
            Task { await relist() }
        }
    }
    /// Places in the list.
    public var selection = IndexSet() {
        didSet {
            guard selection != oldValue, !isUpdating else { return }
            let added = selection.subtracting(oldValue)
            if let current, let index = list.index(of: current), selection.contains(index), added.isEmpty { return }
            current = (added.first ?? selection.first).flatMap { $0 < list.count ? list[$0].id : nil }
        }
    }
    /// Goes up when folders may have come or gone somewhere in the tree.
    public private(set) var treeVersion = 0
    /// The photo that's open, or the one selected last.
    public private(set) var current: PhotoID?
    /// The current photo is at another path now, as its folder was renamed.
    @ObservationIgnored public var photoMoved: ((_ from: URL, _ to: URL) -> Void)?

    /// `library` is an album's identifier, or the name of what isn't one.
    private struct Kept: Codable { var sort = PhotoSort.taken; var folder, library: String? }

    @ObservationIgnored private let folders: FolderAccess
    @ObservationIgnored private let lister: FolderLister
    @ObservationIgnored private let store: EditStore
    @ObservationIgnored private let storage: URL
    @ObservationIgnored private let library: (any PhotoLibrary)?
    @ObservationIgnored private var reading: Task<Void, Never>?
    @ObservationIgnored private var albumWatch: Task<Void, Never>?
    @ObservationIgnored private var items: [PhotoItem] = []
    /// Goes up with every folder asked for, so that a slow one knows it's late.
    @ObservationIgnored private var ticket = 0
    @ObservationIgnored private var isUpdating = false
    @ObservationIgnored private var readers: [UUID: AsyncStream<ListUpdate>.Continuation] = [:]
    @ObservationIgnored private var watcher: FolderWatcher?
    @ObservationIgnored private var watched: [URL] = []
    @ObservationIgnored private var changes: Set<FolderWatcher.Change> = []
    @ObservationIgnored private var following: Task<Void, Never>?

    /// `storage` is a file of the app's, for the order and the folder shown last.
    public init(folders: FolderAccess, lister: FolderLister, store: EditStore, storage: URL, library: (any PhotoLibrary)? = nil) {
        self.library = library
        (self.folders, self.lister, self.store, self.storage) = (folders, lister, store, storage)
        sort = Self.kept(storage).sort
    }

    /// Of the folder or album on screen.
    public var title: String? {
        switch source {
        case .folder(let url): url.lastPathComponent
        case .recents: "Recents"
        case .favorites: "Favorites"
        case .album(let id): Self.find(id, in: albums)?.title ?? "Album"
        case nil: nil
        }
    }

    /// The library's photos come in its own order.
    public var canSort: Bool { if case .folder = source { true } else { false } }

    private static func find(_ id: String, in albums: [LibraryAlbum]) -> LibraryAlbum? {
        for album in albums {
            if album.id == id { return album }
            if let found = album.children.flatMap({ find(id, in: $0) }) { return found }
        }
        return nil
    }

    // MARK: Folders

    /// Shows what was shown when the app was closed.
    public func start() async {
        savedFolders = await folders.savedFolders()
        watch()
        followAccess()
        guard source == nil else { return }
        let kept = Self.kept(storage), last = kept.folder.map { URL(filePath: $0, directoryHint: .isDirectory) }
        if let name = kept.library, library != nil {
            await show(name == "recents" ? .recents : name == "favorites" ? .favorites : .album(name))
        } else if let last, savedFolders.contains(where: { Self.isInside(last, $0.url) }) {
            await show(.folder(last))
        } else if let first = savedFolders.first {
            await show(.folder(first.url))
        }
    }

    /// Call with a folder the person has just chosen or dropped.
    public func addFolder(_ url: URL) async {
        guard let id = try? await folders.add(url) else { return }
        savedFolders = await folders.savedFolders()
        watch()
        if let folder = savedFolders.first(where: { $0.id == id }) { await show(.folder(folder.url)) }
    }

    public func locateFolder(_ id: UUID, at url: URL) async {
        guard (try? await folders.locate(id, at: url)) != nil else { return }
        savedFolders = await folders.savedFolders()
        watch()
        if let folder = savedFolders.first(where: { $0.id == id }) { await show(.folder(folder.url)) }
    }

    public func removeFolder(_ id: UUID) async {
        guard let folder = savedFolders.first(where: { $0.id == id }) else { return }
        try? await folders.forget(id)
        savedFolders = await folders.savedFolders()
        guard case .folder(let shown) = source, Self.isInside(shown, folder.url) else { return watch() }
        if let first = savedFolders.first { return await show(.folder(first.url)) }
        ticket += 1
        source = nil
        keep()
        watch()
        publish([])
        state = .nothingAdded
    }

    /// For the tree in the sidebar.
    public func subfolders(of url: URL) async -> [URL] { (try? await lister.list(url, sort: .name).folders) ?? [] }

    // MARK: Photos

    public func show(_ source: BrowserSource) async {
        reading?.cancel()
        reading = nil
        guard case .folder(let url) = source else { return await showLibrary(source) }
        ticket += 1
        let ticket = ticket
        if source != self.source {
            self.source = source
            keep()
            publish([])
            state = .reading
        }
        watch()
        do {
            let listing = try await lister.list(url, sort: sort), photos = await marked(listing.photos)
            guard ticket == self.ticket else { return }
            publish(photos)
            await complete(listing, of: url, ticket)
        } catch {
            guard ticket == self.ticket else { return }
            await say(url)
        }
    }

    /// A stream for each caller. It begins with the whole list.
    public func updates() -> AsyncStream<ListUpdate> {
        let (stream, reader) = AsyncStream.makeStream(of: ListUpdate.self), id = UUID()
        readers[id] = reader
        reader.onTermination = { _ in Task { @MainActor in self.readers[id] = nil } }
        reader.yield(ListUpdate(list: list))
        return stream
    }

    public func select(_ id: PhotoID) {
        guard let index = list.index(of: id) else { return }
        current = id
        selection = [index]
    }

    /// Selects the photo before or after the current one. Nil if there's none.
    public func step(by offset: Int) -> PhotoItem? {
        guard let current, let index = list.index(of: current), (0..<list.count).contains(index + offset) else { return nil }
        let item = list[index + offset]
        select(item.id)
        return item
    }

    /// For when something may have changed without a word: the app was in the background, or a disk came or went.
    public func refresh() async {
        treeVersion += 1
        let before = access
        followAccess()
        if access != before, let source, source.library != nil { return await show(source) }
        await followFolders()
        await relist()
    }

    /// After edits were saved or reset.
    public func editsChanged(_ id: PhotoID) async {
        if case .photos = id { return await markLibrary(id) }
        let isEdited = await store.version(id) != nil
        guard let index = list.index(of: id), items.indices.contains(index), items[index].marks.contains(.edited) != isEdited else { return }
        var photos = items
        if isEdited { photos[index].marks.insert(.edited) } else { photos[index].marks.remove(.edited) }
        publish(photos)
    }

    // MARK: Apple Photos

    /// The system asks the person. Only ever called from a button.
    public func allowAccess() async {
        guard let library else { return }
        access = await library.requestAccess()
        followAccess()
        if let source, source.library != nil { await show(source) }
    }

    private func followAccess() {
        guard let library else { return }
        access = library.access
        guard access == .allowed else {
            albumWatch?.cancel()
            (albumWatch, albums) = (nil, [])
            return
        }
        guard albumWatch == nil else { return }
        let changes = library.albums()
        albumWatch = Task { [weak self] in for await albums in changes { self?.albums = albums } }
    }

    private func showLibrary(_ source: BrowserSource) async {
        guard let library, let wanted = source.library else { return }
        ticket += 1
        let ticket = ticket
        self.source = source
        keep()
        access = library.access
        publish([])
        guard access == .allowed || access == .limited else {
            state = access == .notAsked ? .askAccess : .noAccess(canChange: access == .denied)
            return
        }
        state = .reading
        let changes = library.photos(in: wanted)
        await withCheckedContinuation { (first: CheckedContinuation<Void, Never>) in
            var first = Optional(first)
            reading = Task { [weak self, store] in
                for await update in changes {
                    let names = await store.names()
                    guard let self, ticket == self.ticket, !Task.isCancelled else { break }
                    adopt(ListUpdate(list: MarkedList(update.list, names), steps: update.steps))
                    first?.resume()
                    first = nil
                }
                first?.resume()
            }
        }
    }

    /// Edits kept in the app came or went, which the library knows nothing of.
    private func markLibrary(_ id: PhotoID) async {
        guard let library = list as? MarkedList, let index = library.index(of: id) else { return }
        let marked = MarkedList(library.unmarked, await store.names())
        guard list.index(of: id) == index else { return }
        adopt(ListUpdate(list: marked, steps: .init(changed: [index])))
    }

    /// A new version of the list on screen, however long: only what's selected is looked for in it.
    private func adopt(_ update: ListUpdate) {
        state = update.list.count == 0 ? .empty : .photos
        let selected = selection.filter { $0 < list.count }.map { list[$0].id }, place = current.flatMap { list.index(of: $0) }
        isUpdating = true
        defer { isUpdating = false }
        list = update.list
        selection = IndexSet(selected.compactMap { update.list.index(of: $0) })
        if let place, let current, update.list.index(of: current) == nil {
            // Gone: the one that has its place now.
            self.current = update.list.count == 0 ? nil : update.list[min(place, update.list.count - 1)].id
            if selection.isEmpty, let index = self.current.flatMap({ update.list.index(of: $0) }) { selection = [index] }
        }
        for reader in readers.values { reader.yield(update) }
    }

    // MARK: Listing

    private func relist() async {
        guard case .folder(let url) = source else { return }
        let ticket = ticket
        do {
            // The dates of new photos first, so that these don't jump to their places.
            let listing = try await lister.list(url, sort: sort), dated = await lister.headers(of: listing, in: url), photos = await marked(dated.photos)
            guard ticket == self.ticket else { return }
            publish(photos)
        } catch {
            guard ticket == self.ticket else { return }
            await say(url)
        }
    }

    private func complete(_ listing: FolderListing, of url: URL, _ ticket: Int) async {
        let dated = await lister.headers(of: listing, in: url), photos = await marked(dated.photos)
        guard ticket == self.ticket else { return }
        publish(photos)
    }

    /// With those whose edits are in the app's own folder.
    private func marked(_ photos: [PhotoItem]) async -> [PhotoItem] {
        let edited = await store.edited(among: photos.map(\.id))
        guard !edited.isEmpty else { return photos }
        return photos.map { item in
            guard edited.contains(item.id) else { return item }
            var item = item
            item.marks.insert(.edited)
            return item
        }
    }

    /// Why a folder can't be shown.
    private func say(_ url: URL) async {
        savedFolders = await folders.savedFolders()
        let root = savedFolders.first { Self.isInside(url, $0.url) }
        publish([])
        state = .unavailable(root.flatMap { $0.state == .ready ? nil : $0 } ?? SavedFolder(id: root?.id ?? UUID(), url: url, state: .missing))
    }

    private func publish(_ photos: [PhotoItem]) {
        state = photos.isEmpty ? .empty : .photos
        var update = FolderLister.update(from: items, to: photos)
        // What's on screen is the library's.
        if list is MarkedList { update.steps = nil }
        guard update.steps != ListUpdate.Steps() else { return }
        items = photos
        adopt(update)
    }

    // MARK: Following the disk

    private func watch() {
        var roots = savedFolders.filter { $0.state == .ready }.map(\.url)
        if case .folder(let url) = source, !roots.contains(where: { Self.isInside(url, $0) }) { roots.append(url) }
        guard roots != watched else { return }
        let next = watcher.map { FolderWatcher(roots, since: $0.lastEvent) } ?? FolderWatcher(roots)
        (watcher, watched) = (next, roots)
        let stream = next.changes
        Task { [weak self] in
            for await changes in stream { self?.follow(changes) }
        }
    }

    /// Collects changes for a moment, and looks at the disk at most twice a second.
    private func follow(_ new: Set<FolderWatcher.Change>) {
        changes.formUnion(new)
        guard following == nil else { return }
        following = Task {
            while !changes.isEmpty {
                try? await Task.sleep(for: .milliseconds(100))
                let now = changes
                changes = []
                await look(at: now)
                try? await Task.sleep(for: .milliseconds(400))
            }
            following = nil
        }
    }

    private func look(at changes: Set<FolderWatcher.Change>) async {
        treeVersion += 1
        if changes.contains(where: { if case .root = $0 { true } else { false } }) {
            await followFolders()
            return await relist()
        }
        guard case .folder(let url) = source else { return }
        let shown = Self.path(url)
        let isAboutIt = changes.contains { change in
            switch change {
            case .contents(let folder): Self.path(folder) == shown
            case .everything(let folder): Self.isInside(url, folder)
            case .root: true
            }
        }
        if isAboutIt { await relist() }
    }

    /// Finds the sidebar's folders again. If the one on screen is somewhere else now, its photos stay on screen.
    private func followFolders() async {
        let before = savedFolders, now = await folders.savedFolders()
        savedFolders = now
        defer { watch() }
        guard case .folder(let shown) = source else { return }
        for old in before {
            guard let new = now.first(where: { $0.id == old.id }), new.state == .ready, new.url != old.url, Self.isInside(shown, old.url) else { continue }
            func moved(_ url: URL, isFolder: Bool) -> URL {
                let rest = Self.path(url).dropFirst(Self.path(old.url).count).drop { $0 == "/" }
                return rest.isEmpty ? new.url : new.url.appending(path: rest, directoryHint: isFolder ? .isDirectory : .notDirectory)
            }
            func moved(_ id: PhotoID) -> PhotoID { if case .file(let url) = id { .file(moved(url, isFolder: false)) } else { id } }
            source = .folder(moved(shown, isFolder: true))
            keep()
            let photos = items.map { item in
                var item = item
                item.id = moved(item.id)
                item.others = item.others.map { moved($0, isFolder: false) }
                return item
            }
            for id in await store.edited(among: items.map(\.id)) { await store.move(id, to: moved(id)) }
            let earlier = current, selected = selection
            isUpdating = true
            (items, list) = (photos, ItemList(photos))
            current = earlier.map(moved)
            selection = selected
            isUpdating = false
            for reader in readers.values { reader.yield(ListUpdate(list: list)) }
            if case .file(let from) = earlier, case .file(let to) = current { photoMoved?(from, to) }
            return
        }
    }

    // MARK: Paths and storage

    private static func path(_ url: URL) -> String {
        let path = url.resolvingSymlinksInPath().standardizedFileURL.path(percentEncoded: false)
        return path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
    }

    private static func isInside(_ url: URL, _ folder: URL) -> Bool {
        let url = path(url), folder = path(folder)
        return url == folder || url.hasPrefix(folder == "/" ? folder : folder + "/")
    }

    private static func kept(_ storage: URL) -> Kept { (try? Data(contentsOf: storage)).flatMap { try? JSONDecoder().decode(Kept.self, from: $0) } ?? Kept() }

    private func keep() {
        let folder: String? = if case .folder(let url) = source { url.path(percentEncoded: false) } else { nil }
        let library: String? = switch source {
        case .recents: "recents"
        case .favorites: "favorites"
        case .album(let id): id
        case .folder, nil: nil
        }
        try? FileManager.default.createDirectory(at: storage.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Only a convenience.
        try? JSONEncoder().encode(Kept(sort: sort, folder: folder, library: library)).write(to: storage, options: .atomic)
    }
}
