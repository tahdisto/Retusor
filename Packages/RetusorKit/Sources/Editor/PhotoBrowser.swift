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
    /// Until it's known what there is, it's being read.
    public private(set) var state = State.reading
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
            gone = nil
            if let current, let index = list.index(of: current), selection.contains(index) {
                // Of a range the end that was clicked. With photos on both sides, or all of them, nobody pointed at another one.
                guard let first = added.first, let last = added.last, first > index || last < index, selection.count < list.count else { return }
                let clicked = first > index ? last : first
                if clicked < list.count { self.current = list[clicked].id }
                return
            }
            current = (added.first ?? selection.first).flatMap { $0 < list.count ? list[$0].id : nil }
        }
    }
    /// Goes up when folders may have come or gone somewhere in the tree.
    public private(set) var treeVersion = 0
    /// The photo that's open, or the one selected last.
    public private(set) var current: PhotoID?
    /// The current photo that isn't in the list anymore, and whether the one that's current now came after it.
    @ObservationIgnored private var gone: (id: PhotoID, isBefore: Bool)?
    /// A folder is at another path now, with everything in it.
    @ObservationIgnored public var folderMoved: ((_ from: URL, _ to: URL) -> Void)?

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
    /// Goes up with every list shown, so that what was worked out from an earlier one isn't put on this one.
    @ObservationIgnored private var version = 0
    /// Readings of the folder on screen, counted as they begin, and the last one that was shown.
    @ObservationIgnored private var readings = (asked: 0, shown: 0)
    /// What was current when its folder went away, for when that's back.
    @ObservationIgnored private var away: PhotoID?
    /// The folders in the one on screen, and what leads to it from the sidebar's.
    @ObservationIgnored private var shownFolders: [URL] = []
    @ObservationIgnored private var trail: [UInt64] = []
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
        let moves = await lookAtFolders()
        watch()
        followAccess()
        guard source == nil else { return }
        let kept = Self.kept(storage)
        var last = kept.folder.map { URL(filePath: $0, directoryHint: .isDirectory) }
        for (old, new) in moves { last = last.map(FolderMove(from: old, to: new).moved) }
        if let name = kept.library, library != nil {
            await show(name == "recents" ? .recents : name == "favorites" ? .favorites : .album(name))
        } else if let last, savedFolders.contains(where: { FolderMove.isInside(last, $0.url) }) {
            await show(.folder(last))
        } else if let first = savedFolders.first {
            await show(.folder(first.url))
        } else {
            state = .nothingAdded
        }
    }

    /// Call with a folder the person has just chosen or dropped. Returns words for them if it can't be added.
    @discardableResult public func addFolder(_ url: URL) async -> String? {
        await choose(url) { try await folders.add(url) }
    }

    @discardableResult public func locateFolder(_ id: UUID, at url: URL) async -> String? {
        await choose(url) { try await folders.locate(id, at: url) }
    }

    private func choose(_ url: URL, _ remember: () async throws -> UUID) async -> String? {
        let id: UUID
        do { id = try await remember() } catch { return "The folder “\(url.lastPathComponent)” couldn't be added. \(EditorModel.words(error))" }
        await lookAtFolders()
        watch()
        if let folder = savedFolders.first(where: { $0.id == id }) { await show(.folder(folder.url)) }
        return nil
    }

    public func removeFolder(_ id: UUID) async {
        guard let folder = savedFolders.first(where: { $0.id == id }) else { return }
        try? await folders.forget(id)
        await lookAtFolders()
        guard case .folder(let shown) = source, FolderMove.isInside(shown, folder.url) else { return watch() }
        if let first = savedFolders.first { return await show(.folder(first.url)) }
        ticket += 1
        source = nil
        keep()
        watch()
        clear()
        state = .nothingAdded
    }

    /// The one in the sidebar that a folder that isn't there was in. Nil if it's that one itself.
    public func sidebarFolder(of folder: SavedFolder) -> SavedFolder? {
        savedFolders.contains { $0.id == folder.id } ? nil : savedFolders.first { FolderMove.isInside(folder.url, $0.url) }
    }

    /// For the tree in the sidebar.
    public func subfolders(of url: URL) async -> [URL] { await FolderLister.folders(in: url) }

    /// The sidebar's folders as they are now. What goes by their paths goes along with those that have moved. If the one on
    /// screen has, its photos stay on screen.
    @discardableResult private func lookAtFolders() async -> [(from: URL, to: URL)] {
        savedFolders = await folders.savedFolders()
        let moves = await folders.takeMoves()
        for (old, new) in moves { await moved(from: old, to: new) }
        return moves
    }

    private func moved(from old: URL, to new: URL) async {
        relocate(from: old, to: new)
        await store.move(in: old, to: new)
        folderMoved?(old, new)
    }

    // MARK: Photos

    public func show(_ source: BrowserSource) async {
        reading?.cancel()
        reading = nil
        guard case .folder(let url) = source else { return await showLibrary(source) }
        ticket += 1
        let ticket = ticket
        if source != self.source {
            self.source = source
            (away, trail) = (nil, [])
            keep()
            clear()
            state = .reading
        }
        watch()
        readings.asked += 1
        let reading = readings.asked
        do {
            let listing = try await lister.list(url, sort: sort)
            guard ticket == self.ticket else { return }
            shownFolders = listing.folders
            await publish(listing.photos, reading, ticket)
            await publish(await lister.headers(of: listing, in: url).photos, reading, ticket)
            await note(url, ticket)
        } catch {
            await fail(url, ticket)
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
        gone = nil
        selection = [index]
    }

    /// Selects the photo before or after `photo`, or the current one. Nil if there's none.
    public func step(by offset: Int, from photo: PhotoID? = nil) -> PhotoItem? {
        guard let from = photo ?? current, let item = neighbor(of: from, by: offset) else { return nil }
        select(item.id)
        return item
    }

    /// Whether there's a way on from a photo: it's in the list, or it was until it was deleted.
    public func hasPlace(_ photo: PhotoID) -> Bool { list.index(of: photo) != nil || (gone?.id == photo && list.count > 0) }

    public func neighbor(of photo: PhotoID, by offset: Int) -> PhotoItem? {
        let place: Int
        if let index = list.index(of: photo) {
            place = index + offset
        } else if let gone, gone.id == photo, let index = current.flatMap({ list.index(of: $0) }) {
            // Between two photos, where one of them is the current one now.
            place = (gone.isBefore ? index : index + 1) + (offset > 0 ? offset - 1 : offset)
        } else {
            return nil
        }
        return (0..<list.count).contains(place) ? list[place] : nil
    }

    /// For when something may have changed without a word: the app was in the background, or a disk came or went.
    public func refresh() async {
        treeVersion += 1
        let before = access
        followAccess()
        if access != before, let source, source.library != nil { return await show(source) }
        await lookAtFolders()
        watch()
        await relist()
    }

    /// After edits were saved or reset, in one change of the list.
    public func editsChanged(_ ids: [PhotoID]) async {
        if list is MarkedList {
            let names = await store.names()
            guard let library = list as? MarkedList else { return }
            // Looking for each would take longer than showing the list anew.
            let places = ids.count > Self.mostSearches ? nil : IndexSet(ids.compactMap { library.index(of: $0) })
            guard places?.isEmpty != true else { return }
            return adopt(ListUpdate(list: MarkedList(library.unmarked, names), steps: places.map { .init(changed: $0) }))
        }
        let edited = await Self.edited(ids, store)
        guard let list = list as? ItemList else { return }
        var photos = items, changed = IndexSet()
        for id in ids {
            guard let index = list.index(of: id), photos.indices.contains(index), photos[index].id == id, photos[index].marks.contains(.edited) != edited.contains(id) else { continue }
            photos[index].marks.formSymmetricDifference(.edited)
            changed.insert(index)
        }
        guard !changed.isEmpty else { return }
        items = photos
        // With one changed, where the others are needn't be worked out again.
        adopt(ListUpdate(list: changed.count == 1 ? ItemList(list, changing: changed.first!, to: photos[changed.first!]) : ItemList(photos), steps: .init(changed: changed)))
    }

    public func editsChanged(_ id: PhotoID) async { await editsChanged([id]) }

    private nonisolated static func edited(_ ids: [PhotoID], _ store: EditStore) async -> Set<PhotoID> {
        var found = Set<PhotoID>()
        for id in ids where await store.version(id) != nil { found.insert(id) }
        return found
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
        away = nil
        keep()
        access = library.access
        clear()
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

    /// Looking for a photo in the library's list takes a while, and after ⌘A there may be very many.
    private static let mostSearches = 100

    /// A new version of the list on screen, however long: only what's selected is looked for in it.
    private func adopt(_ update: ListUpdate) {
        version += 1
        state = update.list.count == 0 ? .empty : .photos
        let isLong = selection.count > Self.mostSearches, places = isLong ? update.places(of: selection) : nil
        let selected = isLong ? places == nil ? [current].compactMap(\.self) : [] : selection.filter { $0 < list.count }.map { list[$0].id }
        let place = current.flatMap { list.index(of: $0) }
        isUpdating = true
        defer { isUpdating = false }
        list = update.list
        selection = places ?? IndexSet(selected.compactMap { update.list.index(of: $0) })
        if current == nil, let away, let index = update.list.index(of: away) {
            (current, self.away) = (away, nil)
            if selection.isEmpty { selection = [index] }
        }
        if let place, let current, update.list.index(of: current) == nil {
            // Gone: the one that has its place now.
            gone = (gone?.id ?? current, place < update.list.count)
            self.current = update.list.count == 0 ? nil : update.list[min(place, update.list.count - 1)].id
            if selection.isEmpty, let index = self.current.flatMap({ update.list.index(of: $0) }) { selection = [index] }
        }
        for reader in readers.values { reader.yield(update) }
    }

    // MARK: Listing

    private func relist() async {
        guard case .folder(let url) = source else { return }
        let ticket = ticket
        readings.asked += 1
        let reading = readings.asked
        do {
            // The dates of new photos first, so that these don't jump to their places.
            let listing = try await lister.list(url, sort: sort), dated = await lister.headers(of: listing, in: url)
            guard ticket == self.ticket else { return }
            if shownFolders != listing.folders {
                shownFolders = listing.folders
                treeVersion += 1
            }
            await publish(dated.photos, reading, ticket)
            if trail.isEmpty { await note(url, ticket) }
        } catch {
            await fail(url, ticket)
        }
    }

    /// Remembers how to find the folder on screen again when it, or one it's in, is renamed.
    private func note(_ url: URL, _ ticket: Int) async {
        guard let root = savedFolders.first(where: { $0.state == .ready && FolderMove.isInside(url, $0.url) }) else { return }
        let found = await FolderLister.trail(from: root.url, to: url)
        if ticket == self.ticket { trail = found }
    }

    /// The folder on screen can't be read. It may only be called something else now.
    private func fail(_ url: URL, _ ticket: Int) async {
        guard ticket == self.ticket else { return }
        if !trail.isEmpty, let root = savedFolders.first(where: { $0.state == .ready && FolderMove.isInside(url, $0.url) }),
           let new = await FolderLister.follow(trail, from: root.url), ticket == self.ticket, source == .folder(url), FolderMove.path(new) != FolderMove.path(url) {
            await moved(from: url, to: new)
            return await relist()
        }
        guard ticket == self.ticket, source == .folder(url) else { return }
        await say(url)
    }

    /// With what the store knows and the folder doesn't say.
    private nonisolated static func marked(_ photos: [PhotoItem], _ store: EditStore) async -> [PhotoItem] {
        let ids = photos.map(\.id), (edited, reset) = await store.edited(among: ids), tokens = await store.tokens(of: ids)
        guard !edited.isEmpty || !reset.isEmpty || !tokens.isEmpty else { return photos }
        return photos.map { item in
            var item = item
            if edited.contains(item.id) { item.marks.insert(.edited) }
            if reset.contains(item.id) { item.marks.remove(.edited) }
            if !item.edits.isEmpty, let token = tokens[item.id] { item.edits = token }
            return item
        }
    }

    /// Why a folder can't be shown.
    private func say(_ url: URL) async {
        await lookAtFolders()
        // It was only somewhere else.
        guard source == .folder(url) else { return await relist() }
        let root = savedFolders.first { FolderMove.isInside(url, $0.url) }, left = current ?? away
        clear()
        away = left
        // The sidebar's own folder can be chosen again, or taken out of the sidebar. One inside it can't.
        let missing = SavedFolder(id: root.flatMap { FolderMove.path($0.url) == FolderMove.path(url) ? $0.id : nil } ?? UUID(), url: url, state: .missing)
        state = .unavailable(root.flatMap { $0.state == .ready ? nil : $0 } ?? missing)
    }

    /// Puts what was read on screen, unless something newer is there already. The two lists are compared off the main thread:
    /// with many photos that takes longer than a frame.
    private func publish(_ photos: [PhotoItem], _ reading: Int, _ ticket: Int) async {
        let photos = await Self.marked(photos, store)
        while ticket == self.ticket, reading >= readings.shown {
            let version = version, update = await Self.compared(items, photos)
            guard version == self.version, ticket == self.ticket, reading >= readings.shown else { continue }
            readings.shown = reading
            state = photos.isEmpty ? .empty : .photos
            guard update.steps != ListUpdate.Steps() else { return }
            items = photos
            return adopt(update)
        }
    }

    private nonisolated static func compared(_ old: [PhotoItem], _ new: [PhotoItem]) async -> ListUpdate { FolderLister.update(from: old, to: new) }

    private func clear() {
        items = []
        adopt(ListUpdate(list: ItemList([])))
    }

    // MARK: Following the disk

    private func watch() {
        var roots = savedFolders.filter { $0.state == .ready }.map(\.url)
        if case .folder(let url) = source, !roots.contains(where: { FolderMove.isInside(url, $0) }) { roots.append(url) }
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
        if changes.contains(where: { if case .root = $0 { true } else { false } }) {
            treeVersion += 1
            await lookAtFolders()
            watch()
            return await relist()
        }
        guard case .folder(let url) = source else { return treeVersion += 1 }
        let shown = FolderMove.path(url)
        // An autosave changes the folder on screen and nothing in the tree. Reading it tells whether something did.
        if changes.contains(where: { if case .contents(let folder) = $0 { FolderMove.path(folder) != shown } else { true } }) { treeVersion += 1 }
        let isAboutIt = changes.contains { change in
            switch change {
            // It's the folder around it that hears of a new name.
            case .contents(let folder): FolderMove.path(folder) == shown || FolderMove.isInside(url, folder) && !FileManager.default.fileExists(atPath: shown)
            case .everything(let folder): FolderMove.isInside(url, folder)
            case .root: true
            }
        }
        if isAboutIt { await relist() }
    }

    /// The same photos under other paths.
    private func relocate(from old: URL, to new: URL) {
        let move = FolderMove(from: old, to: new)
        guard case .folder(let shown) = source, let place = move.place(of: shown) else { return }
        func moved(_ id: PhotoID) -> PhotoID { if case .file(let url) = id { .file(move.moved(url)) } else { id } }
        source = .folder(place)
        keep()
        let photos = items.map { item in
            var item = item
            item.id = moved(item.id)
            item.others = item.others.map(move.moved)
            return item
        }
        let earlier = current, selected = selection
        version += 1
        isUpdating = true
        (items, list, shownFolders) = (photos, ItemList(photos), shownFolders.map(move.moved))
        (current, away) = (earlier.map(moved), away.map(moved))
        selection = selected
        isUpdating = false
        for reader in readers.values { reader.yield(ListUpdate(list: list)) }
    }

    // MARK: Storage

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
