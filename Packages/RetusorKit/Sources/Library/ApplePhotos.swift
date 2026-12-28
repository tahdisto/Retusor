import AppKit
import CoreImage
import Edits
import Foundation
import ImageIO
import Photos
import Synchronization
import UniformTypeIdentifiers

/// The person's own photo library. Tests never make one: without the text in Info.plist that says what the access is for,
/// the system ends the process.
public final class ApplePhotos: PhotoLibrary {
    private let images = PHCachingImageManager()
    /// Makes surfaces of thumbnails, in the order they come.
    private let queue = DispatchQueue(label: "local.retusor.photos", qos: .userInitiated)

    public init() {}

    // MARK: Access

    public var access: LibraryAccess { LibraryAccess(PHPhotoLibrary.authorizationStatus(for: .readWrite)) }

    public func requestAccess() async -> LibraryAccess { LibraryAccess(await PHPhotoLibrary.requestAuthorization(for: .readWrite)) }

    // MARK: Lists

    public func albums() -> AsyncStream<[LibraryAlbum]> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { stream in
            // One after the other, so that what's read last is also told last.
            let reading = Mutex(())
            @Sendable func tell() { reading.withLock { _ in _ = stream.yield(Self.tree()) } }
            let observer = Observer { _ in tell() }
            stream.onTermination = { _ in observer.stop() }
            observer.start()
            Task.detached { tell() }
        }
    }

    private static func tree(in folder: PHCollectionList? = nil) -> [LibraryAlbum] {
        let found = folder.map { PHCollection.fetchCollections(in: $0, options: nil) } ?? PHCollection.fetchTopLevelUserCollections(with: nil)
        var result: [LibraryAlbum] = []
        found.enumerateObjects { collection, _, _ in
            let title = collection.localizedTitle ?? "Untitled"
            if let folder = collection as? PHCollectionList {
                result.append(LibraryAlbum(id: folder.localIdentifier, title: title, children: tree(in: folder)))
            } else if let album = collection as? PHAssetCollection, album.assetCollectionSubtype != .albumCloudShared {
                result.append(LibraryAlbum(id: album.localIdentifier, title: title))
            }
        }
        return result
    }

    public func photos(in source: LibrarySource) -> AsyncStream<ListUpdate> {
        AsyncStream { stream in
            let shown = Mutex<PHFetchResult<PHAsset>?>(nil)
            let observer = Observer { change in
                shown.withLock { list in
                    guard let old = list, let details = change.changeDetails(for: old) else { return }
                    let new = details.fetchResultAfterChanges
                    list = new
                    stream.yield(ListUpdate(list: FetchedPhotos(new), steps: Self.steps(details)))
                }
            }
            stream.onTermination = { _ in observer.stop() }
            // Watching first, so that nothing is missed in between.
            observer.start()
            Task.detached {
                shown.withLock { list in
                    let found = Self.fetch(source)
                    list = found
                    stream.yield(ListUpdate(list: FetchedPhotos(found)))
                }
            }
        }
    }

    private static func fetch(_ source: LibrarySource) -> PHFetchResult<PHAsset> {
        let options = PHFetchOptions()
        options.predicate = NSPredicate(format: "mediaType == %d", PHAssetMediaType.image.rawValue)
        let album: PHAssetCollection?
        switch source {
        case .recents, .favorites:
            options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
            album = PHAssetCollection.fetchAssetCollections(with: .smartAlbum, subtype: source == .recents ? .smartAlbumUserLibrary : .smartAlbumFavorites, options: nil).firstObject
        case .album(let id):
            // In the order the person gave it.
            album = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [id], options: nil).firstObject
        }
        guard let album else {
            if source == .recents { return PHAsset.fetchAssets(with: options) }
            options.predicate = NSPredicate(value: false)
            return PHAsset.fetchAssets(with: options)
        }
        return PHAsset.fetchAssets(in: album, options: options)
    }

    private static func steps(_ details: PHFetchResultChangeDetails<PHAsset>) -> ListUpdate.Steps? {
        guard details.hasIncrementalChanges, !details.hasMoves else { return nil }
        let removed = details.removedIndexes ?? [], inserted = details.insertedIndexes ?? []
        return removed.count + inserted.count > 200 ? nil : .init(removed: removed, inserted: inserted, changed: details.changedIndexes ?? [])
    }

    public func photo(_ id: String) async -> LibraryPhoto? { Self.asset(id).map(LibraryPhoto.init) }
    public func name(of id: String) async -> String? { Self.asset(id).flatMap(Self.original)?.filename }

    public func edits(of id: String) async throws -> (photo: LibraryPhoto, edits: OpenedPhoto.Edits) {
        guard let asset = Self.asset(id) else { throw PhotoLibraryError.gone }
        let photo = LibraryPhoto(asset)
        // Whose they are is known without asking for them, and what the camera did by itself isn't someone's edit.
        guard photo.mark.format == StoredEdits.format else { return (photo, photo.isEditedByPerson ? .foreign : .none) }
        let found = Mutex(OpenedPhoto.Edits?.none)
        do {
            // The edits as they are, without the pictures they go with if these aren't on this Mac.
            _ = try await input(of: asset, base: .current, mayDownload: false, found: { edits in found.withLock { $0 = edits } }) { _ in }
        } catch {
            guard found.withLock({ $0 }) != nil else { throw error }
        }
        return (photo, found.withLock { $0 } ?? .none)
    }

    public func changes(of id: String) -> AsyncStream<LibraryPhoto?> {
        AsyncStream { stream in
            // Photos tells of every change to any photo.
            let last = Mutex<LibraryPhoto??>(.none)
            let observer = Observer { _ in
                last.withLock { last in
                    let photo = Self.asset(id).map(LibraryPhoto.init)
                    guard last != .some(photo) else { return }
                    last = .some(photo)
                    stream.yield(photo)
                }
            }
            stream.onTermination = { _ in observer.stop() }
            observer.start()
        }
    }

    fileprivate static func asset(_ id: String) -> PHAsset? { PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject }

    /// Photos the grid has asked a list for, so that a thumbnail costs no search. Not for edits: these may be out of date.
    fileprivate static let shown = ShownPhotos()

    // MARK: Thumbnails

    /// Without the network: photos are brought from iCloud when they're opened, not when they're passed by.
    private static func thumbnailOptions() -> PHImageRequestOptions {
        let options = PHImageRequestOptions()
        options.deliveryMode = .opportunistic
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = false
        return options
    }

    public func thumbnail(of id: String, side: Int) -> AsyncStream<ThumbnailPicture> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { stream in
            guard let asset = Self.shown.asset(id) ?? Self.asset(id) else { return stream.finish() }
            let images = images, queue = queue
            let request = images.requestImage(for: asset, targetSize: CGSize(width: side, height: side), contentMode: .aspectFit, options: Self.thumbnailOptions()) { image, info in
                let isDraft = info?[PHImageResultIsDegradedKey] as? Bool ?? false, picture = Box(value: image)
                queue.async {
                    if let image = picture.value?.cgImage(forProposedRect: nil, context: nil, hints: nil), let thumbnail = ThumbnailReader.picture(image, isDraft: isDraft) { stream.yield(thumbnail) }
                    // The last call may bring no picture: it's in iCloud, or the request was canceled.
                    if !isDraft { stream.finish() }
                }
            }
            stream.onTermination = { reason in
                if case .cancelled = reason { images.cancelImageRequest(request) }
            }
        }
    }

    // MARK: Opening

    public func open(_ id: String, base: EditBase, into folder: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> OpenedPhoto {
        guard let asset = Self.asset(id) else { throw PhotoLibraryError.gone }
        let files = FileManager.default, input: Box<PHContentEditingInput>?, found: OpenedPhoto.Edits
        // The original comes by itself, after what was made of it.
        let both = TwoDownloads(progress)
        if base == .taken, LibraryPhoto(asset).mark.format != StoredEdits.format {
            // Whose edits they are is known, and the picture with them isn't wanted.
            (input, found) = (nil, asset.hasAdjustments ? .foreign : .none)
        } else {
            (input, found) = try await self.input(of: asset, base: base, progress: base == .taken ? both.first : progress)
        }
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let place: URL
        if base == .taken {
            guard let original = Self.original(asset) else { throw PhotoLibraryError.refused("Apple Photos has no original of it.") }
            place = folder.appending(path: UUID().uuidString, directoryHint: .notDirectory).appendingPathExtension(((original.filename ?? "") as NSString).pathExtension)
            try await Self.write(original, to: place, progress: both.second)
        } else {
            guard let source = input?.value.fullSizeImageURL else { throw PhotoLibraryError.refused("Apple Photos gave no file.") }
            place = folder.appending(path: UUID().uuidString, directoryHint: .notDirectory).appendingPathExtension(source.pathExtension)
            // On one disk this takes no time and no space. Photos' own file may be used only as long as `input` lives.
            try files.copyItem(at: source, to: place)
        }
        withExtendedLifetime(input) {}
        // What the camera did by itself isn't someone's edit.
        let edits: OpenedPhoto.Edits = if case .foreign = found, asset.adjustmentsState != .userAdjusted { .none } else { found }
        return OpenedPhoto(photo: LibraryPhoto(asset), file: place, name: Self.original(asset)?.filename ?? "Photo", edits: edits)
    }

    /// The file as the camera saved it, the RAW of two.
    private static func original(_ asset: PHAsset) -> PHAssetResource? {
        let all = PHAssetResource.assetResources(for: asset).filter { $0.type == .photo || $0.type == .alternatePhoto }
        return all.first { $0.contentType.conforms(to: .rawImage) } ?? all.first { $0.type == .photo }
    }

    private static func write(_ resource: PHAssetResource, to place: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = true
        options.progressHandler = progress
        do {
            let waiting = Once<Void>()
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    waiting.set(continuation)
                    PHAssetResourceManager.default().writeData(for: resource, toFile: place, options: options) { error in
                        waiting.finish(error.map { .failure($0) } ?? .success(()))
                    }
                }
            } onCancel: {
                // There's no way to stop it, but nobody has to wait for it.
                waiting.finish(.failure(CancellationError()))
            }
        } catch let error as CancellationError {
            throw error
        } catch {
            throw PhotoLibraryError(error)
        }
    }

    private func input(of asset: PHAsset, base: EditBase, mayDownload: Bool = true, found tell: @escaping @Sendable (OpenedPhoto.Edits) -> Void = { _ in }, progress: @escaping @Sendable (Double) -> Void) async throws -> (Box<PHContentEditingInput>, OpenedPhoto.Edits) {
        let edits = Mutex(OpenedPhoto.Edits.none), isStopped = Mutex(false)
        let options = PHContentEditingInputRequestOptions()
        options.isNetworkAccessAllowed = mayDownload
        options.skipsDisplaySizeImage = true
        options.canHandleAdjustmentData = { data in
            let found = Self.read(data)
            edits.withLock { $0 = found }
            tell(found)
            // Saying yes gives the pixels under the last edit, no gives the pixels with it.
            guard base != .current, case .ours = found else { return false }
            return true
        }
        options.progressHandler = { value, stop in
            progress(value)
            if isStopped.withLock({ $0 }) { stop.pointee = true }
        }
        if Self.isRawPair(asset) { options.originalResourceChoice = .raw }
        let waiting = Once<Box<PHContentEditingInput>>(), request = Mutex<PHContentEditingInputRequestID?>(nil)
        let input = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                waiting.set(continuation)
                let number = asset.requestContentEditingInput(with: options) { input, info in
                    if let input { return waiting.finish(.success(Box(value: input))) }
                    if info[PHContentEditingInputCancelledKey] as? Bool == true { return waiting.finish(.failure(CancellationError())) }
                    let error = info[PHContentEditingInputErrorKey] as? any Error
                    if error == nil, info[PHContentEditingInputResultIsInCloudKey] as? Bool == true { return waiting.finish(.failure(PhotoLibraryError.offline)) }
                    waiting.finish(.failure(PhotoLibraryError(error)))
                }
                request.withLock { $0 = number }
                if isStopped.withLock({ $0 }) { asset.cancelContentEditingInputRequest(number) }
            }
        } onCancel: {
            isStopped.withLock { $0 = true }
            if let number = request.withLock({ $0 }) { asset.cancelContentEditingInputRequest(number) }
            // The system may never call back.
            waiting.finish(.failure(CancellationError()))
        }
        return (input, edits.withLock { $0 })
    }

    private static func read(_ data: PHAdjustmentData) -> OpenedPhoto.Edits {
        guard data.formatIdentifier == StoredEdits.format else { return .foreign }
        guard let version = Int(data.formatVersion) else { return .foreign }
        guard version <= EditDocument.currentFormat else { return .newer(version) }
        // What can't be read is as good as someone else's: the picture itself is fine.
        return (try? JSONDecoder().decode(StoredEdits.self, from: data.data)).map { .ours($0) } ?? .foreign
    }

    /// Choosing the RAW of a photo that has nothing else is an error.
    private static func isRawPair(_ asset: PHAsset) -> Bool {
        let types = PHAssetResource.assetResources(for: asset).filter { $0.type == .photo || $0.type == .alternatePhoto }.map { $0.contentType.conforms(to: .rawImage) }
        return types.contains(true) && types.contains(false)
    }

    // MARK: Saving

    public func save(_ save: PhotoSave, to id: String, progress: @escaping @Sendable (Double) -> Void) async throws -> LibraryPhoto {
        guard let asset = Self.asset(id) else { throw PhotoLibraryError.gone }
        // Asked to change one that can't be changed, Photos would end the app.
        guard asset.canPerform(.content) else { throw PhotoLibraryError.readOnly }
        guard LibraryPhoto(asset).mark.isSame(as: save.expected) else { throw PhotoLibraryError.changedElsewhere }
        let edits = try save.edits.data()
        let (input, found) = try await input(of: asset, base: .underOurs) { _ in }
        // Its video comes with what's under our edit, while the still is the one that was taken: the halves would differ.
        if case .live = save.content, save.edits.base == .taken, found == .foreign || Self.isMadeOnAnEdit(asset) {
            throw PhotoLibraryError.refused("The video of this Live Photo has edits from another app, which can't be left out.")
        }
        let output = PHContentEditingOutput(contentEditingInput: input.value)
        output.adjustmentData = PHAdjustmentData(formatIdentifier: StoredEdits.format, formatVersion: String(EditDocument.currentFormat), data: edits)
        switch save.content {
        case .still(let write):
            let type = output.supportedRenderedContentTypes.contains(.heic) ? UTType.heic : output.defaultRenderedContentType ?? .jpeg
            try await write(try output.renderedContentURL(for: type), type)
        case .live(let size, let frame, let still): try await Self.write(input.value, to: output, size: size, frame: frame, still: still, progress: progress)
        }
        try Task.checkCancellation()
        let finished = Box(value: output), isLate = Mutex(false), expected = save.expected
        do {
            try await PHPhotoLibrary.shared().performChanges {
                // The person may have taken a while to answer, and rendering took some time too.
                guard let now = Self.asset(id), now.canPerform(.content), LibraryPhoto(now).mark.isSame(as: expected) else { return isLate.withLock { $0 = true } }
                PHAssetChangeRequest(for: now).contentEditingOutput = finished.value
            }
        } catch { throw PhotoLibraryError(error) }
        guard !isLate.withLock({ $0 }) else { throw PhotoLibraryError.changedElsewhere }
        guard let saved = Self.asset(id) else { throw PhotoLibraryError.gone }
        return LibraryPhoto(saved)
    }

    /// Apple's way writes both halves, but its still has lost its HDR. So it's given a gray one of the right size, by which it
    /// makes the video, and ours is written over that one, with what ties it to the new video.
    private static func write(_ input: PHContentEditingInput, to output: PHContentEditingOutput, size: PixelSize, frame render: @escaping @Sendable (PhotoSave.Frame) throws -> CIImage,
                              still: @Sendable (URL, UTType, String) async throws -> Void, progress: @escaping @Sendable (Double) -> Void) async throws {
        guard let editing = PHLivePhotoEditingContext(livePhotoEditingInput: input) else { throw PhotoLibraryError.refused("It isn't a Live Photo.") }
        let context = Box(value: editing), length = editing.duration.seconds
        // Only once, and before anything is written: it changes where that goes.
        let isHEIC = output.supportedRenderedContentTypes.contains(.heic), place = isHEIC ? try output.renderedContentURL(for: .heic) : output.renderedContentURL
        editing.frameProcessor = { @Sendable frame, error in
            guard frame.type == .video else {
                return CIImage(color: .gray).cropped(to: CGRect(x: 0, y: 0, width: size.width, height: size.height))
            }
            do {
                let seconds = frame.time.seconds, result = try render(.init(image: frame.image, seconds: seconds, scale: frame.renderScale))
                progress(length > 0 ? min(0.8, max(0, seconds / length * 0.8)) : 0)
                return result
            } catch let reason {
                error?.pointee = reason as NSError
                return nil
            }
        }
        do {
            try await withTaskCancellationHandler { try await context.value.saveLivePhoto(to: output) } onCancel: { context.value.cancel() }
        } catch {
            try Task.checkCancellation()
            throw PhotoLibraryError(error)
        }
        try Task.checkCancellation()
        guard let source = CGImageSourceCreateWithURL(place as CFURL, nil), let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let identifier = (properties[kCGImagePropertyMakerAppleDictionary] as? [String: Any])?["17"] as? String else { throw PhotoLibraryError.refused("The Live Photo couldn't be put together.") }
        try await still(place, isHEIC ? .heic : .jpeg, identifier)
    }

    /// Whether something was there before our edit that isn't as it was taken.
    private static func isMadeOnAnEdit(_ asset: PHAsset) -> Bool {
        PHAssetResource.assetResources(for: asset).contains { $0.type == .adjustmentBasePhoto || $0.type == .adjustmentBasePairedVideo }
    }

    public func video(of id: String, base: EditBase, into folder: URL) async throws -> URL {
        guard let asset = Self.asset(id) else { throw PhotoLibraryError.gone }
        let all = PHAssetResource.assetResources(for: asset), isOurs = asset.hasAdjustments && asset.adjustmentFormatIdentifier == StoredEdits.format
        let edited: PHAssetResourceType? = switch base {
        case .taken: nil
        case .underOurs where isOurs: .adjustmentBasePairedVideo
        case .underOurs, .current: .fullSizePairedVideo
        }
        // Without edits there's only the one.
        guard let video = all.first(where: { $0.type == edited }) ?? all.first(where: { $0.type == .pairedVideo }) else { throw PhotoLibraryError.gone }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let place = folder.appending(path: UUID().uuidString + ".mov", directoryHint: .notDirectory)
        try await Self.write(video, to: place) { _ in }
        return place
    }

    public func add(photo: URL, video: URL?, like id: String?) async throws -> String {
        let like = id.flatMap(Self.asset), date = like?.creationDate, place = Box(value: like?.location), new = Mutex("")
        do {
            try await PHPhotoLibrary.shared().performChanges {
                let request = PHAssetCreationRequest.forAsset(), options = PHAssetResourceCreationOptions()
                options.originalFilename = photo.lastPathComponent
                request.addResource(with: .photo, fileURL: photo, options: options)
                if let video { request.addResource(with: .pairedVideo, fileURL: video, options: nil) }
                if let date { request.creationDate = date }
                if let location = place.value { request.location = location }
                new.withLock { $0 = request.placeholderForCreatedAsset?.localIdentifier ?? "" }
            }
        } catch { throw PhotoLibraryError(error) }
        return new.withLock { $0 }
    }
}

private struct Box<Value>: @unchecked Sendable { var value: Value }

/// Resumes a continuation once, whoever comes first.
private final class Once<Value: Sendable>: Sendable {
    private enum State { case empty, waiting(CheckedContinuation<Value, any Error>), early(Result<Value, any Error>), done }
    private let state = Mutex(State.empty)

    func set(_ continuation: CheckedContinuation<Value, any Error>) {
        let result: Result<Value, any Error>? = state.withLock { state in
            if case .early(let result) = state { state = .done; return result }
            state = .waiting(continuation)
            return nil
        }
        if let result { continuation.resume(with: result) }
    }

    func finish(_ result: Result<Value, any Error>) {
        let continuation: CheckedContinuation<Value, any Error>? = state.withLock { state in
            switch state {
            case .waiting(let continuation): state = .done; return continuation
            case .empty: state = .early(result); return nil
            case .early, .done: return nil
            }
        }
        continuation?.resume(with: result)
    }
}

private final class Observer: NSObject, PHPhotoLibraryChangeObserver, Sendable {
    private let changed: @Sendable (PHChange) -> Void
    init(_ changed: @escaping @Sendable (PHChange) -> Void) { self.changed = changed }
    func start() { PHPhotoLibrary.shared().register(self) }
    func stop() { PHPhotoLibrary.shared().unregisterChangeObserver(self) }
    func photoLibraryDidChange(_ change: PHChange) { changed(change) }
}

/// `NSCache` may be used from any thread.
private final class ShownPhotos: @unchecked Sendable {
    private let cache = NSCache<NSString, PHAsset>()
    init() { cache.countLimit = 2000 }
    func keep(_ asset: PHAsset) { cache.setObject(asset, forKey: asset.localIdentifier as NSString) }
    func asset(_ id: String) -> PHAsset? { cache.object(forKey: id as NSString) }
}

private struct FetchedPhotos: PhotoList {
    private let found: PHFetchResult<PHAsset>
    init(_ found: PHFetchResult<PHAsset>) { self.found = found }
    var count: Int { found.count }
    subscript(index: Int) -> PhotoItem {
        let asset = found.object(at: index)
        ApplePhotos.shown.keep(asset)
        return PhotoItem(asset)
    }
    func index(of id: PhotoID) -> Int? {
        guard case .photos(let id) = id, let asset = ApplePhotos.asset(id) else { return nil }
        let index = found.index(of: asset)
        return index == NSNotFound ? nil : index
    }
}

private extension PhotoItem {
    init(_ asset: PHAsset) {
        var marks: PhotoMarks = []
        if asset.adjustmentsState == .userAdjusted { marks.insert(.edited) }
        if asset.mediaSubtypes.contains(.photoLive) { marks.insert(.live) }
        if asset.contentType.conforms(to: .rawImage) { marks.insert(.raw) }
        self.init(id: .photos(asset.localIdentifier), size: PixelSize(width: asset.pixelWidth, height: asset.pixelHeight), taken: asset.creationDate, marks: marks,
                  // Not the date of the last change, which is also that of being made a favorite.
                  version: "\(asset.adjustmentTimestamp?.timeIntervalSince1970 ?? 0)")
    }
}

private extension LibraryPhoto {
    init(_ asset: PHAsset) {
        self.init(item: PhotoItem(asset), mark: EditMark(date: asset.adjustmentTimestamp, format: asset.hasAdjustments ? asset.adjustmentFormatIdentifier : nil),
                  isEditedByPerson: asset.adjustmentsState == .userAdjusted,
                  // A Loop, a Bounce or a Long Exposure is made of the video, which would have to be made again.
                  canSave: asset.canPerform(.content) && asset.playbackVariation == .none, isLive: asset.mediaSubtypes.contains(.photoLive))
    }
}

private extension LibraryAccess {
    init(_ status: PHAuthorizationStatus) {
        self = switch status {
        case .notDetermined: .notAsked
        case .authorized: .allowed
        case .limited: .limited
        case .restricted: .restricted
        case .denied: .denied
        @unknown default: .denied
        }
    }
}

private extension PhotoLibraryError {
    init(_ error: (any Error)?) {
        guard let error else { self = .refused("Apple Photos gave no reason."); return }
        self = switch (error as? PHPhotosError)?.code {
        case .userCancelled: .declined
        case .accessUserDenied, .accessRestricted: .noAccess
        case .networkAccessRequired, .networkError: .offline
        case .notEnoughSpace: .noSpace
        case .identifierNotFound: .gone
        case .requestNotSupportedForAsset, .changeNotSupported: .readOnly
        case .libraryVolumeOffline, .relinquishingLibraryBundleToWriter, .switchingSystemPhotoLibrary: .unavailable
        default: .failed(error.localizedDescription)
        }
    }
}
