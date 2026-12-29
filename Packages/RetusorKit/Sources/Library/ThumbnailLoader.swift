import Edits
import Foundation
import os

/// Thumbnails for what's on screen: from memory at once, from disk within a frame, and otherwise as fast as they can be
/// made without holding up the open photo.
@MainActor public final class ThumbnailLoader {
    /// One photo asked for by one view.
    @MainActor public final class Request {
        fileprivate let item: PhotoItem
        fileprivate let show: @MainActor (ThumbnailPicture) -> Void
        /// Called when there's nothing to show.
        fileprivate let failed: (@MainActor () -> Void)?
        fileprivate var hasShown = false
        fileprivate var operation: Operation?
        fileprivate var task: Task<Void, Never>?
        fileprivate var key = ""
        /// Of the photo without its edits, shown until those are drawn.
        fileprivate var unedited: ThumbnailPicture?
        fileprivate weak var loader: ThumbnailLoader?

        fileprivate init(_ item: PhotoItem, _ loader: ThumbnailLoader, _ show: @escaping @MainActor (ThumbnailPicture) -> Void, _ failed: (@MainActor () -> Void)?) { (self.item, self.loader, self.show, self.failed) = (item, loader, show, failed) }

        /// Nothing more will be shown. What has begun to be decoded is kept for the next time.
        public func cancel() {
            operation?.cancel()
            task?.cancel()
            loader?.finish(self, isCancelled: true)
        }
    }

    private final class Kept {
        let picture: ThumbnailPicture, version: String, edits: String, isEdited: Bool
        init(_ picture: ThumbnailPicture, _ item: PhotoItem) { (self.picture, version, edits, isEdited) = (picture, item.version, item.edits, item.marks.contains(.edited)) }
        func isOf(_ item: PhotoItem) -> Bool { version == item.version && edits == item.edits && isEdited == item.marks.contains(.edited) }
    }

    private final class Key: NSObject {
        let id: PhotoID
        init(_ id: PhotoID) { self.id = id }
        override var hash: Int { id.hashValue }
        override func isEqual(_ object: Any?) -> Bool { (object as? Key)?.id == id }
    }

    /// Called with every photo whose thumbnail has to be looked at again.
    private var watchers: [UUID: @MainActor (PhotoID) -> Void] = [:]
    /// Draws a photo with its edits. Nil if there are none that can be read.
    public var edited: (@Sendable (PhotoItem) async -> ThumbnailPicture?)?
    /// Draws a photo's edits on a small picture of it, to look at until the real one is there. Nil if they're in it already.
    public var draft: (@Sendable (PhotoItem, ThumbnailPicture) async -> ThumbnailPicture?)?
    /// Whether a photo is in HDR with its edits. Nil if there are none that can be read.
    public var isHDR: (@Sendable (PhotoItem) async -> Bool?)?
    private var inHDR: [PhotoID: Bool] = [:]
    /// Holds back what would slow down a photo that's being opened.
    public var isOpeningPhoto = false {
        didSet {
            slow.isSuspended = isOpeningPhoto
            if !isOpeningPhoto { drawEdited() }
        }
    }

    private let cache: ThumbnailCache
    private let store: EditStore
    private let library: (any PhotoLibrary)?
    private let memory = NSCache<Key, Kept>()
    private let quick = OperationQueue()
    /// HEIC goes through one decoder in the Mac, so more at a time would only wait for each other.
    private let slow = OperationQueue()
    private var active: Set<ObjectIdentifier> = []
    private var waitingForEdits: [Request] = []
    private var isDrawingEdited = false
    private let decodes = OSAllocatedUnfairLock(initialState: 0)
    /// Photos decoded so far, for tests.
    var decoded: Int { decodes.withLock { $0 } }

    public init(cache: ThumbnailCache, store: EditStore, library: (any PhotoLibrary)? = nil) {
        (self.cache, self.store, self.library) = (cache, store, library)
        memory.totalCostLimit = 256_000_000
        quick.maxConcurrentOperationCount = 4
        quick.qualityOfService = .userInitiated
        slow.maxConcurrentOperationCount = 2
        slow.qualityOfService = .utility
    }

    /// What's in memory. A draft if the photo or its edits have changed since.
    public func picture(_ item: PhotoItem) -> ThumbnailPicture? {
        guard let kept = memory.object(forKey: Key(item.id)) else { return nil }
        return kept.picture.with(isDraft: kept.picture.isDraft || !kept.isOf(item))
    }

    /// Shows drafts first, if there are any, and then the good one. `failed` is called if there's none at all.
    @discardableResult public func load(_ item: PhotoItem, failed: (@MainActor () -> Void)? = nil, _ show: @escaping @MainActor (ThumbnailPicture) -> Void) -> Request {
        let request = Request(item, self, show, failed)
        active.insert(ObjectIdentifier(request))
        Task {
            // What the lister marks may be edits that can't be read.
            let edits = item.marks.contains(.edited) ? await store.version(item.id) : nil
            guard isActive(request) else { return }
            request.key = ThumbnailCache.key(item, edits: edits)
            if case .photos = item.id { ask(request, hasEditsHere: edits != nil) } else { read(request, isEdited: edits != nil && edited != nil) }
        }
        return request
    }

    /// After a photo's edits have changed and were written, with what it looks like now. If they change again while that's
    /// drawn, it's found out anew.
    public func replace(_ item: PhotoItem, drawing draw: () async -> ThumbnailPicture?) async {
        func version() async -> String? { item.marks.contains(.edited) ? await store.version(item.id) : nil }
        let edits = await version(), picture = await draw()
        guard let picture, await version() == edits else { return forget(item.id) }
        keep(picture, item)
        for watcher in watchers.values { watcher(item.id) }
        cache.write(picture, ThumbnailCache.key(item, edits: edits))
    }

    /// After a photo's edits have changed, when what it looks like has to be found out.
    public func forget(_ id: PhotoID) {
        memory.removeObject(forKey: Key(id))
        for watcher in watchers.values { watcher(id) }
    }

    /// What's told of a photo. HDR is as its edits have it, once that was found out.
    public func marks(_ item: PhotoItem) -> PhotoMarks {
        guard item.marks.contains(.edited), let isHDR = inHDR[item.id] else { return item.marks }
        return isHDR ? item.marks.union(.hdr) : item.marks.subtracting(.hdr)
    }

    /// The same, found out anew.
    public func findMarks(_ item: PhotoItem) async -> PhotoMarks {
        guard item.marks.contains(.edited), let isHDR else { return item.marks }
        let found = await isHDR(item)
        // Asked again since.
        if !Task.isCancelled { inHDR[item.id] = found }
        return marks(item)
    }

    /// `changed` is called until `stopWatching` with what this returns.
    public func watch(_ changed: @escaping @MainActor (PhotoID) -> Void) -> UUID {
        let id = UUID()
        watchers[id] = changed
        return id
    }

    public func stopWatching(_ id: UUID) { watchers[id] = nil }

    // MARK: Steps

    private func read(_ request: Request, isEdited: Bool) {
        guard case .file(let url) = request.item.id else { return finish(request) }
        let cache = cache, key = request.key, isInCloud = request.item.marks.contains(.inCloud)
        run(request, on: quick, priority: .high) {
            if let picture = cache.read(key) { return (picture, true) }
            // Reading it would bring the file back from iCloud.
            return (isInCloud ? nil : ThumbnailReader.embedded(url), isInCloud)
        } then: { [self] picture, isFinal in
            if isFinal {
                if let picture { deliver(picture, to: request) }
                return finish(request)
            }
            guard let picture else { return decode(request, url, isEdited: isEdited) }
            guard isEdited else {
                deliver(picture, to: request)
                return picture.isDraft ? decode(request, url, isEdited: false) : finish(request)
            }
            request.unedited = picture
            deliverDraft(picture, to: request) { [self] in if picture.isDraft { decode(request, url, isEdited: true) } else { wait(request) } }
        }
    }

    /// The library makes and keeps its own. One of a photo with edits it doesn't have was made while the photo was open.
    /// Without one the library's is shown: making it could mean a download for each photo that's passed by.
    private func ask(_ request: Request, hasEditsHere: Bool) {
        guard let library, case .photos(let id) = request.item.id else { return finish(request) }
        let cache = cache, key = request.key
        run(request, on: quick, priority: .high) { (hasEditsHere ? cache.read(key) : nil, false) } then: { [self] picture, _ in
            if let picture {
                deliver(picture, to: request)
                return finish(request)
            }
            request.task = Task {
                for await picture in library.thumbnail(of: id, side: ThumbnailReader.side) {
                    // Edits the library doesn't have yet are drawn on its picture.
                    let drawn = hasEditsHere ? await draft?(request.item, picture) : nil
                    if let drawn, !picture.isDraft { cache.write(drawn.with(isDraft: false), key) }
                    deliver((drawn ?? picture).with(isDraft: picture.isDraft), to: request)
                }
                finish(request)
            }
        }
    }

    private func decode(_ request: Request, _ url: URL, isEdited: Bool) {
        let isHEIC = ["heic", "heif", "hif"].contains(url.pathExtension.lowercased()), decodes = decodes, cache = cache
        let key = isEdited ? nil : request.key
        run(request, on: isHEIC ? slow : quick, priority: .normal) {
            decodes.withLock { $0 += 1 }
            let picture = ThumbnailReader.decoded(url)
            if let picture, let key { cache.write(picture, key) }
            return (picture, true)
        } then: { [self] picture, _ in
            guard isEdited else {
                if let picture { deliver(picture, to: request) }
                return finish(request)
            }
            guard let picture else { return wait(request) }
            request.unedited = picture
            deliverDraft(picture, to: request) { [self] in wait(request) }
        }
    }

    private func run(_ request: Request, on queue: OperationQueue, priority: Operation.QueuePriority, _ work: @escaping @Sendable () -> (ThumbnailPicture?, Bool),
                     then: @escaping @MainActor (ThumbnailPicture?, Bool) -> Void) {
        let operation = BlockOperation {
            let (picture, isFinal) = autoreleasepool { work() }
            Task { @MainActor in if self.isActive(request) { then(picture, isFinal) } }
        }
        operation.queuePriority = priority
        request.operation = operation
        queue.addOperation(operation)
    }

    private func wait(_ request: Request) {
        waitingForEdits.append(request)
        drawEdited()
    }

    /// One after the other.
    private func drawEdited() {
        guard !isDrawingEdited, !isOpeningPhoto, let edited else { return }
        waitingForEdits.removeAll { !isActive($0) }
        guard !waitingForEdits.isEmpty else { return }
        let request = waitingForEdits.removeFirst()
        isDrawingEdited = true
        Task {
            let picture = await edited(request.item)
            isDrawingEdited = false
            if let picture { cache.write(picture, request.key) }
            if isActive(request) {
                if let picture = picture ?? request.unedited { deliver(picture.with(isDraft: false), to: request) }
                finish(request)
            }
            drawEdited()
        }
    }

    /// With its edits, or a photo that was just pasted onto would look for a moment as if nothing had happened. The picture in a
    /// RAW is the camera's, which they weren't made for.
    private func deliverDraft(_ picture: ThumbnailPicture, to request: Request, then: @escaping @MainActor () -> Void) {
        guard let draft, !request.item.marks.contains(.raw) else {
            deliver(picture.with(isDraft: true), to: request)
            return then()
        }
        request.task = Task {
            let drawn = await draft(request.item, picture)
            guard isActive(request) else { return }
            deliver((drawn ?? picture).with(isDraft: true), to: request)
            then()
        }
    }

    private func deliver(_ picture: ThumbnailPicture, to request: Request) {
        guard isActive(request) else { return }
        keep(picture, request.item)
        request.hasShown = true
        request.show(picture)
    }

    private func keep(_ picture: ThumbnailPicture, _ item: PhotoItem) { memory.setObject(Kept(picture, item), forKey: Key(item.id), cost: picture.surface.allocationSize) }

    private func isActive(_ request: Request) -> Bool { active.contains(ObjectIdentifier(request)) }

    fileprivate func finish(_ request: Request, isCancelled: Bool = false) {
        (request.operation, request.task) = (nil, nil)
        let wasActive = active.remove(ObjectIdentifier(request)) != nil
        if wasActive, !isCancelled, !request.hasShown { request.failed?() }
    }

    /// Waits until nothing is asked for anymore, for tests.
    func settle() async {
        while !active.isEmpty || quick.operationCount > 0 || slow.operationCount > 0 { try? await Task.sleep(for: .milliseconds(5)) }
    }
}
