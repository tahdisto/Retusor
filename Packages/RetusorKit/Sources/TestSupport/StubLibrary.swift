import CoreGraphics
import CoreImage
import Edits
import Foundation
import Library
import UniformTypeIdentifiers
import os

/// A photo library in a temporary folder. Like the real one it keeps the file as it was taken, and for each edit the
/// finished picture and what was under it.
public final class StubLibrary: PhotoLibrary {
    struct Edit { var picture, under: URL; var mark: EditMark; var edits: OpenedPhoto.Edits }
    struct Photo { var name: String; var taken: URL; var edits: [Edit] = []; var canSave = true; var isLive = false; var isFavorite = false; var video: URL?; var date = Date(timeIntervalSince1970: 1_780_000_000) }
    struct State {
        var access = LibraryAccess.allowed
        var photos: [String: Photo] = [:], order: [String] = [], albums: [LibraryAlbum] = [], members: [String: [String]] = [:]
        var calls: [String] = [], clock = Date(timeIntervalSince1970: 1_790_000_000)
        var watchers: [UUID: (String, AsyncStream<LibraryPhoto?>.Continuation)] = [:]
        var readers: [UUID: (LibrarySource, AsyncStream<ListUpdate>.Continuation, [PhotoItem])] = [:]
    }

    /// What a test wants to happen on the way. Called without any lock held.
    public struct Hooks: Sendable {
        public var onOpen, onEdits: (@Sendable (String) async throws -> Void)?
        /// For a photo that's in iCloud: says how much of it has come.
        public var onDownload: (@Sendable (String, _ progress: @escaping @Sendable (Double) -> Void) async throws -> Void)?
        /// Before the picture is rendered, after it, and once the library has changed but `save` hasn't returned.
        public var onSave, onFrame, onRendered, onSaved: (@Sendable (String) async throws -> Void)?
        public init() {}
    }

    private let folder: URL
    private let state = OSAllocatedUnfairLock(uncheckedState: State())
    private let hook = OSAllocatedUnfairLock(initialState: Hooks())
    public let reads = OSAllocatedUnfairLock(initialState: 0)
    /// The identifiers of new photos.
    public let added = OSAllocatedUnfairLock(initialState: [String]())
    /// Of the last video.
    public let frames = OSAllocatedUnfairLock(initialState: [CGSize]()), stillSize = OSAllocatedUnfairLock(initialState: PixelSize(width: 0, height: 0))

    public init(folder: URL, access: LibraryAccess = .allowed) throws {
        self.folder = folder
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        state.withLockUnchecked { $0.access = access }
    }

    public var hooks: Hooks { get { hook.withLock { $0 } } set { hook.withLock { $0 = newValue } } }
    /// What was asked for, except `access`.
    public var calls: [String] { state.withLockUnchecked { $0.calls } }

    // MARK: Setting up

    public func put(_ id: String, _ file: URL, name: String = "IMG_0001.HEIC", canSave: Bool = true, isLive: Bool = false, video: URL? = nil) {
        change(id) { $0 = Photo(name: name, taken: file, canSave: canSave, isLive: isLive, video: video) }
    }

    public func setAlbums(_ albums: [LibraryAlbum], members: [String: [String]]) { state.withLockUnchecked { ($0.albums, $0.members) = (albums, members) } }

    /// An edit made in Photos or by another app, on top of what's there. Nil takes all edits away.
    public func editElsewhere(_ id: String, picture: URL?) {
        change(id) { photo in
            guard let picture else { photo?.edits = []; return }
            let under = photo!.edits.last?.picture ?? photo!.taken
            photo!.edits.append(Edit(picture: picture, under: under, mark: EditMark(date: self.tick(), format: "com.apple.photo"), edits: .foreign))
        }
    }

    /// One of this app's, made on another Mac, or by a later version of it.
    public func editElsewhere(_ id: String, picture: URL, edits: OpenedPhoto.Edits) {
        change(id) { photo in
            let last = photo!.edits.last, isOurs = last?.mark.format == StoredEdits.format
            photo!.edits.append(Edit(picture: picture, under: isOurs ? last!.under : last?.picture ?? photo!.taken, mark: EditMark(date: self.tick(), format: StoredEdits.format), edits: edits))
        }
    }

    public func setFavorite(_ id: String, _ isFavorite: Bool) { change(id) { $0?.isFavorite = isFavorite } }
    public func delete(_ id: String) { change(id) { $0 = nil } }
    public func setAccess(_ access: LibraryAccess) { state.withLockUnchecked { $0.access = access } }

    // MARK: Looking

    /// The picture the library shows, and what it keeps of this app's edits.
    public func shown(_ id: String) -> (picture: URL, edits: OpenedPhoto.Edits)? {
        state.withLockUnchecked { state in state.photos[id].map { ($0.edits.last?.picture ?? $0.taken, $0.edits.last?.edits ?? .none) } }
    }

    // MARK: PhotoLibrary

    public var access: LibraryAccess { state.withLockUnchecked { $0.access } }

    public func requestAccess() async -> LibraryAccess {
        note("requestAccess")
        return state.withLockUnchecked { if $0.access == .notAsked { $0.access = .allowed }; return $0.access }
    }

    public func albums() -> AsyncStream<[LibraryAlbum]> {
        note("albums")
        let albums = state.withLockUnchecked { $0.albums }
        return AsyncStream { $0.yield(albums) }
    }

    public func photos(in source: LibrarySource) -> AsyncStream<ListUpdate> {
        note("photos")
        let (stream, reader) = AsyncStream.makeStream(of: ListUpdate.self), id = UUID()
        let items = state.withLockUnchecked { state in
            let items = Self.items(of: source, in: state)
            state.readers[id] = (source, reader, items)
            return items
        }
        reader.onTermination = { [state] _ in state.withLockUnchecked { _ = $0.readers.removeValue(forKey: id) } }
        reader.yield(ListUpdate(list: CountedList(items, reads)))
        return stream
    }

    public func changes(of id: String) -> AsyncStream<LibraryPhoto?> {
        note("changes")
        let (stream, watcher) = AsyncStream.makeStream(of: LibraryPhoto?.self), key = UUID()
        state.withLockUnchecked { $0.watchers[key] = (id, watcher) }
        watcher.onTermination = { [state] _ in state.withLockUnchecked { _ = $0.watchers.removeValue(forKey: key) } }
        return stream
    }

    public func thumbnail(of id: String, side: Int) -> AsyncStream<ThumbnailPicture> {
        note("thumbnail")
        let url = shown(id)?.picture
        return AsyncStream { stream in
            if let url, let picture = ThumbnailReader.decoded(url) { stream.yield(picture) }
            stream.finish()
        }
    }

    public func photo(_ id: String) async -> LibraryPhoto? { state.withLockUnchecked { state in state.photos[id].map { Self.look(id, $0) } } }

    public func name(of id: String) async -> String? { state.withLockUnchecked { $0.photos[id]?.name } }

    public func edits(of id: String) async throws -> (photo: LibraryPhoto, edits: OpenedPhoto.Edits) {
        note("edits")
        try await hooks.onEdits?(id)
        guard let photo = state.withLockUnchecked({ $0.photos[id] }) else { throw PhotoLibraryError.gone }
        return (Self.look(id, photo), photo.edits.last?.edits ?? .none)
    }

    public func open(_ id: String, base: EditBase, into folder: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> OpenedPhoto {
        note("open \(base.rawValue)")
        try await hooks.onOpen?(id)
        try await hooks.onDownload?(id, progress)
        try Task.checkCancellation()
        guard let photo = state.withLockUnchecked({ $0.photos[id] }) else { throw PhotoLibraryError.gone }
        let last = photo.edits.last, shown = last?.picture ?? photo.taken
        let source = switch base {
        case .current: shown
        case .underOurs: last?.mark.format == StoredEdits.format ? last!.under : shown
        case .taken: photo.taken
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let copy = folder.appending(path: "\(UUID().uuidString).\(source.pathExtension)")
        try FileManager.default.copyItem(at: source, to: copy)
        return OpenedPhoto(photo: Self.look(id, photo), file: copy, name: photo.name, edits: last?.edits ?? .none)
    }

    public func save(_ save: PhotoSave, to id: String, progress: @escaping @Sendable (Double) -> Void) async throws -> LibraryPhoto {
        note("save")
        func check() throws -> Photo {
            guard let photo = state.withLockUnchecked({ $0.photos[id] }) else { throw PhotoLibraryError.gone }
            guard photo.canSave else { throw PhotoLibraryError.readOnly }
            guard (photo.edits.last?.mark ?? EditMark()).isSame(as: save.expected) else { throw PhotoLibraryError.changedElsewhere }
            return photo
        }
        _ = (try check(), try save.edits.data())
        try await hooks.onSave?(id)
        let picture = folder.appending(path: "\(UUID().uuidString).heic")
        switch save.content {
        case .still(let write): try await write(picture, .heic)
        case .live(let size, let frame, let write):
            // On a queue of the system's, a third as large as the still.
            let image = CIImage(color: .gray).cropped(to: CGRect(x: 0, y: 0, width: 100, height: 66))
            for number in 0..<3 {
                try Task.checkCancellation()
                try await hooks.onFrame?(id)
                let result: CIImage = try await withCheckedThrowingContinuation { done in
                    DispatchQueue.global().async { done.resume(with: Result { try frame(.init(image: image, seconds: Double(number) / 30, scale: 1.0 / 3)) }) }
                }
                frames.withLock { $0.append(result.extent.size) }
            }
            stillSize.withLock { $0 = size }
            try await write(picture, .heic, UUID().uuidString)
        }
        progress(1)
        try await hooks.onRendered?(id)
        let photo = try check(), last = photo.edits.last, isOurs = last?.mark.format == StoredEdits.format
        // Like the real one: under an edit is what was there, except under another one of the same app.
        let edit = Edit(picture: picture, under: isOurs ? last!.under : last?.picture ?? photo.taken, mark: EditMark(date: tick(), format: StoredEdits.format), edits: .ours(save.edits))
        change(id) { $0?.edits.append(edit) }
        try await hooks.onSaved?(id)
        return state.withLockUnchecked { Self.look(id, $0.photos[id]!) }
    }

    public func video(of id: String, base: EditBase, into folder: URL) async throws -> URL {
        note("video \(base.rawValue)")
        guard let video = state.withLockUnchecked({ $0.photos[id]?.video }) else { throw PhotoLibraryError.gone }
        let copy = folder.appending(path: "\(UUID().uuidString).mov")
        try FileManager.default.copyItem(at: video, to: copy)
        return copy
    }

    public func add(photo: URL, video: URL?, like id: String?) async throws -> String {
        note("add")
        let new = UUID().uuidString, copy = folder.appending(path: "\(new).\(photo.pathExtension)")
        try FileManager.default.copyItem(at: photo, to: copy)
        let moving = try video.map { video in
            let copy = folder.appending(path: "\(new).mov")
            try FileManager.default.copyItem(at: video, to: copy)
            return copy
        }
        added.withLock { $0.append(new) }
        put(new, copy, name: photo.lastPathComponent, isLive: video != nil, video: moving)
        return new
    }

    // MARK: Inside

    private func note(_ call: String) { state.withLockUnchecked { $0.calls.append(call) } }
    private func tick() -> Date { state.withLockUnchecked { $0.clock += 60; return $0.clock } }

    /// Changes a photo and tells everyone.
    private func change(_ id: String, _ body: (inout Photo?) -> Void) {
        var photo = state.withLockUnchecked { $0.photos[id] }
        body(&photo)
        state.withLockUnchecked { state in
            if state.photos[id] == nil, photo != nil { state.order.append(id) }
            if photo == nil { state.order.removeAll { $0 == id } }
            state.photos[id] = photo
            for (watched, watcher) in state.watchers.values where watched == id { watcher.yield(photo.map { Self.look(id, $0) }) }
            for (key, (source, reader, before)) in state.readers {
                let now = Self.items(of: source, in: state), update = FolderLister.update(from: before, to: now)
                state.readers[key]?.2 = now
                if update.steps != ListUpdate.Steps() { reader.yield(ListUpdate(list: CountedList(now, reads), steps: update.steps)) }
            }
        }
    }

    private static func items(of source: LibrarySource, in state: State) -> [PhotoItem] {
        let ids = switch source {
        case .recents: state.order.reversed().filter { state.photos[$0] != nil }
        case .favorites: state.order.filter { state.photos[$0]?.isFavorite == true }
        case .album(let id): (state.members[id] ?? []).filter { state.photos[$0] != nil }
        }
        return ids.map { look($0, state.photos[$0]!).item }
    }

    private static func look(_ id: String, _ photo: Photo) -> LibraryPhoto {
        let mark = photo.edits.last?.mark ?? EditMark()
        var marks: PhotoMarks = photo.isLive ? .live : []
        if mark.format != nil { marks.insert(.edited) }
        let item = PhotoItem(id: .photos(id), taken: photo.date, marks: marks, version: "\(mark.date?.timeIntervalSince1970 ?? 0)")
        return LibraryPhoto(item: item, mark: mark, isEditedByPerson: mark.format != nil, canSave: photo.canSave, isLive: photo.isLive)
    }
}

/// Counts what's read, as reading a real library's list isn't free.
private final class CountedList: PhotoList {
    private let list: ItemList
    private let reads: OSAllocatedUnfairLock<Int>
    init(_ items: [PhotoItem], _ reads: OSAllocatedUnfairLock<Int>) { (list, self.reads) = (ItemList(items), reads) }
    var count: Int { list.count }
    subscript(index: Int) -> PhotoItem { reads.withLock { $0 += 1 }; return list[index] }
    func index(of id: PhotoID) -> Int? { list.index(of: id) }
}
