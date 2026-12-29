import Decode
import Edits
import Engine
import Export
import Foundation
import Library
import Observation

/// Goes through many photos, one after the other, while the app is used for other things.
@MainActor @Observable public final class Batch {
    public enum Job: Equatable, Sendable {
        case folder(URL, ExportOptions)
        /// Saves the edits of photos in Apple Photos there.
        case photos
    }

    public struct Progress: Equatable, Sendable {
        public var done, total: Int
        /// Of the photo that's being written. Empty until it's known.
        public var name: String
        /// Of that photo, from 0 to 1.
        public var part: Double
        /// How much of that photo has come from iCloud, from 0 to 1. Nil when it needn't.
        public var download: Double?
        public var isDownloading: Bool { download.map { $0 < 1 } ?? false }
        /// Of all of them. A download is half the work on its photo.
        public var whole: Double { total > 0 ? (Double(done) + (download.map { ($0 + part) / 2 } ?? part)) / Double(total) : 0 }
    }

    public enum Reason: Hashable, Sendable {
        case viewOnly
        /// It was edited here and elsewhere, and nobody has said which edits to keep.
        case unanswered
        /// Saving would replace someone else's edits, or join them.
        case editedElsewhere
        case gone, offline
        case noSpace
        /// The one the files go to, by its name.
        case folderGone(String)
        /// In words for the person.
        case failed(String)

        /// Whether the photos after it would fail as well.
        var stopsAll: Bool {
            switch self {
            case .noSpace, .folderGone: true
            default: false
            }
        }

        init(_ error: any Error, _ item: PhotoItem) {
            self = switch error {
            case let left as EditTransfer.Left:
                switch left.reason {
                // The latter is only said when HDR is switched.
                case .viewOnly, .onFilm: .viewOnly
                case .unanswered: .unanswered
                case .gone: .gone
                case .offline: .offline
                case .failed(let words): .failed(words)
                }
            case DecodeError.missing, PhotoLibraryError.gone: .gone
            case PhotoLibraryError.offline: .offline
            case PhotoLibraryError.changedElsewhere: .editedElsewhere
            // Not stopped by anyone, it couldn't write what it has to before the library changes.
            case is CancellationError: .failed("Its edits couldn't be written.")
            case PhotoLibraryError.noSpace, ExportError.noSpace: .noSpace
            case ExportError.folderGone(let name): .folderGone(name)
            case is DecodeError where item.isOffDisk: .offline
            default: .failed(EditorModel.words(error))
            }
        }
    }

    public struct Outcome: Equatable, Sendable {
        /// With the folder where it is now.
        public var job: Job
        public var done: [PhotoID] = []
        public var left: [PhotoID: Reason] = [:]
        /// What those that were left are called, as far as it's known.
        public var names: [PhotoID: String] = [:]
        /// How many of those that are done have no background.
        public var clear = 0
        /// Photos whose edits the library has already, or without any.
        public var unneeded = 0
        /// Photos whose turn never came.
        public var untouched = 0
        public var wasCanceled = false

        public init(job: Job) { self.job = job }
    }

    typealias Write = @Sendable (DecodedPhoto, EditSettings, ExportOptions, URL, _ seed: UInt32, _ progress: @escaping @Sendable (Double) -> Void) async throws -> Void

    /// Nil when there's nothing to do.
    public private(set) var progress: Progress?
    public var isSaving: Bool { progress != nil && outcome.job == .photos }
    /// How many come after the one under way.
    public var waiting: Int { progress.map { isEnding ? 0 : $0.total - $0.done - 1 } ?? 0 }
    /// The photo under way is the last.
    private var isEnding = false

    @ObservationIgnored let preparer: PhotoPreparer
    @ObservationIgnored var write: Write
    /// How long to wait for news of a folder that isn't there anymore: it may have been renamed.
    @ObservationIgnored var patience = Duration.seconds(3)
    @ObservationIgnored private(set) var isWaitingForNews = false

    @ObservationIgnored private let model: EditorModel
    @ObservationIgnored private let exporter: PhotoExporter
    @ObservationIgnored private var items: [PhotoItem] = []
    @ObservationIgnored private var outcome = Outcome(job: .folder(URL(filePath: "/"), ExportOptions()))
    @ObservationIgnored private var work: Task<Void, Never>?
    /// The next photo, read while the one before it is written.
    @ObservationIgnored private var ahead: Task<PhotoPreparer.Prepared, any Error>?
    /// How much has come of the photos that are in iCloud. The next one's download begins before its turn.
    @ObservationIgnored private var downloads: [Int: Double] = [:]
    /// Which reading of a photo tells how far its download is. An earlier one can't always be stopped, and goes on telling.
    @ObservationIgnored private var readings: [Int: UUID] = [:]
    /// The photo under way isn't read yet.
    @ObservationIgnored private var isReading = false
    @ObservationIgnored private var taken = TakenNames([])
    /// Folders that were waited for in vain.
    @ObservationIgnored private var lost: Set<URL> = []

    /// All of these are its own: the open photo's would forget what they have worked out for it.
    public init(model: EditorModel, exporter: PhotoExporter, decoder: PhotoDecoder, copies: URL) {
        (self.model, self.exporter) = (model, exporter)
        preparer = PhotoPreparer(model: model, decoder: decoder, copies: copies)
        write = { try await exporter.export($0, settings: $1, options: $2, to: $3, seed: $4, progress: $5) }
    }

    /// In the order given. While another one is under way, nothing is done.
    public func run(_ job: Job, _ items: [PhotoItem]) async -> Outcome {
        guard progress == nil else {
            var outcome = Outcome(job: job)
            outcome.untouched = items.count
            return outcome
        }
        progress = Progress(done: 0, total: items.count, name: "", part: 0)
        (self.items, outcome, lost, downloads, readings, isEnding) = (items, Outcome(job: job), [], [:], [:], false)
        let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Going through many photos")
        preparer.clear()
        if job == .photos {
            await model.saveToLibrary?.value
            model.savesMany = true
        }
        let work = Task { await goThrough() }
        self.work = work
        await work.value
        ahead?.cancel()
        try? await ahead?.value.done()
        preparer.clear()
        ProcessInfo.processInfo.endActivity(activity)
        model.savesMany = false
        outcome.untouched = items.count - outcome.done.count - outcome.left.count - outcome.unneeded
        outcome.wasCanceled = (work.isCancelled || isEnding) && outcome.untouched > 0
        (progress, self.work, ahead, self.items) = (nil, nil, nil, [])
        return outcome
    }

    /// Those of Apple Photos that have edits which are only in the app.
    public func unsaved(among items: [PhotoItem]) async -> [PhotoItem] {
        let names = await model.store.names()
        return items.filter { item in
            guard case .photos = item.id else { return false }
            if item.id == model.openID, model.phase == .ready { return model.isWorthSaving || model.asksWhichEdits }
            return names.contains(item.id) || model.unwrittenEdits(of: item.id) != nil
        }
    }

    /// What's finished stays.
    public func cancel() {
        work?.cancel()
        ahead?.cancel()
    }

    /// What's under way is still finished, and nothing after it is begun.
    public func finish() {
        isEnding = true
        ahead?.cancel()
    }

    /// The same photos, or the folder they go to, under another path.
    public func folderMoved(from old: URL, to new: URL) {
        guard progress != nil else { return }
        let move = FolderMove(from: old, to: new)
        func moved(_ id: PhotoID) -> PhotoID { if case .file(let url) = id { .file(move.moved(url)) } else { id } }
        for index in items.indices { items[index].id = moved(items[index].id) }
        outcome.done = outcome.done.map(moved)
        outcome.left = Dictionary(uniqueKeysWithValues: outcome.left.map { (moved($0), $1) })
        outcome.names = Dictionary(uniqueKeysWithValues: outcome.names.map { (moved($0), $1) })
        if case .folder(let folder, let options) = outcome.job { outcome.job = .folder(move.moved(folder), options) }
    }

    // MARK: One after the other

    private func goThrough() async {
        if case .folder(let folder, _) = outcome.job { taken = await TakenNames.inside(folder) }
        for index in items.indices where !isEnding {
            progress = Progress(done: index, total: items.count, name: items[index].name ?? "", part: 0, download: downloads[index])
            isReading = true
            do {
                let (photo, document) = try await take(index)
                defer { photo.done() }
                isReading = false
                progress?.name = photo.name
                if progress?.download != nil { progress?.download = 1 }
                if index + 1 < items.count, !isEnding { ahead = Task { try await prepare(items[index + 1], index + 1, for: edits(of: items[index + 1])) } }
                try await put(photo, document, index)
                outcome.done.append(items[index].id)
                if photo.photo.source.hasAlpha || document.settings.cutout != nil { outcome.clear += 1 }
            } catch is NothingToDo {
                outcome.unneeded += 1
            } catch {
                // Whatever it says: that's how it was stopped.
                if Task.isCancelled { return }
                let item = items[index], reason = Reason(error, item)
                outcome.left[item.id] = reason
                outcome.names[item.id] = await name(of: item)
                if reason.stopsAll { return }
            }
        }
    }

    private func prepare(_ item: PhotoItem, _ index: Int, for edits: ItemEdits) async throws -> PhotoPreparer.Prepared {
        let reading = UUID()
        readings[index] = reading
        return try await preparer.prepare(item, for: edits) { share in Task { @MainActor in self.downloaded(share, of: index, reading) } }
    }

    private struct NothingToDo: Error {}

    /// Before the photo itself is read, as there may be no need to.
    private func edits(of item: PhotoItem) async throws -> ItemEdits {
        guard outcome.job == .photos else { return try await preparer.edits(of: item) }
        guard case .photos(let name) = item.id else { throw NothingToDo() }
        let edits = try await preparer.edits(of: item)
        guard edits.isUnsaved else { throw NothingToDo() }
        guard let photo = edits.photo else {
            // Asked again, it says why it can't be.
            _ = try await model.library?.edits(of: name)
            throw PhotoLibraryError.unavailable
        }
        guard photo.canSave else { throw PhotoLibraryError.readOnly }
        guard !edits.coversOthers else { throw PhotoLibraryError.changedElsewhere }
        return edits
    }

    private func name(of item: PhotoItem) async -> String? {
        switch item.id {
        case .file(let url): url.lastPathComponent
        case .photos(let id): if let name = item.name { name } else { await model.library?.name(of: id) }
        }
    }

    /// A photo with its edits as they are now that it's its turn.
    private func take(_ index: Int) async throws -> (photo: PhotoPreparer.Prepared, document: EditDocument) {
        // What went wrong ahead of time may be all right by now, and otherwise goes wrong again.
        var ready = try? await ahead?.value
        ahead = nil
        do {
            // More often than that it isn't changed by hand.
            for _ in 0..<5 {
                try Task.checkCancellation()
                let item = items[index]
                do {
                    let edits = try await edits(of: item)
                    // None were found, if its folder was renamed just now.
                    if case .file(let url) = item.id, !FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) { throw DecodeError.missing }
                    if let ready, preparer.fits(ready, edits) { return (ready, edits.document ?? EditDocument(seed: 0)) }
                    ready?.done()
                    ready = nil
                    ready = try await prepare(item, index, for: edits)
                } catch DecodeError.missing {
                    guard case .file(let url) = item.id, await isElsewhere(url.deletingLastPathComponent(), { self.items[index].id != item.id }) else { throw DecodeError.missing }
                }
            }
            throw PhotoLibraryError.refused("It was changed again and again while it was read.")
        } catch {
            ready?.done()
            throw error
        }
    }

    private func put(_ photo: PhotoPreparer.Prepared, _ document: EditDocument, _ index: Int) async throws {
        let show: @Sendable (Double) -> Void = { part in Task { @MainActor in self.note(part, of: index) } }
        if let there = photo.library?.photo, case .photos(let name) = there.item.id, outcome.job == .photos {
            var document = document
            document.decoder = photo.photo.decoderVersion ?? document.decoder
            document.engine = EditDocument(seed: 0).engine
            document.origin = LibraryOrigin(base: photo.base == .taken ? .taken : there.mark.format == StoredEdits.format ? .underOurs : .current, mark: there.mark)
            model.beingSaved = there.item.id
            let result: Result<Void, any Error>
            do { result = .success(try await model.save(photo.photo, document, to: name, isLive: there.isLive, with: exporter, progress: show)) } catch { result = .failure(error) }
            await model.isSaved(name)
            return try result.get()
        }
        while case .folder(let folder, let options) = outcome.job {
            let name = ExportOptions.freeName(options.fileName(for: photo.name), isTaken: taken.contains)
            do {
                try await write(photo.photo, document.settings, options, folder.appending(path: name, directoryHint: .notDirectory), document.seed, show)
                return taken.insert(name)
            } catch ExportError.exists {
                // It wasn't there a moment ago.
                taken.insert(name)
            } catch ExportError.folderGone(let gone) {
                guard await isElsewhere(folder, { self.outcome.job != .folder(folder, options) }) else { throw ExportError.folderGone(gone) }
            }
        }
    }

    /// These may come late, and one after another that says more.
    private func note(_ part: Double, of index: Int) {
        guard let now = progress, now.done == index, part > now.part else { return }
        progress?.part = part
    }

    /// These too, and by then the photo may be read.
    private func downloaded(_ share: Double, of index: Int, _ reading: UUID) {
        guard let now = progress, readings[index] == reading, now.done < index || (now.done == index && isReading), share >= downloads[index] ?? 0 else { return }
        downloads[index] = share
        if now.done == index { progress?.download = share }
    }

    /// Whether a folder that isn't there turns out to have been moved. The news of it comes a little later than the move. A photo
    /// that's missing from a folder that's there isn't waited for.
    private func isElsewhere(_ folder: URL, _ isKnown: () -> Bool) async -> Bool {
        if isKnown() { return true }
        guard !lost.contains(folder), !FileManager.default.fileExists(atPath: folder.path(percentEncoded: false)) else { return false }
        isWaitingForNews = true
        defer { isWaitingForNews = false }
        let end = ContinuousClock.now + patience
        while ContinuousClock.now < end, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(5))
            if isKnown() { return true }
        }
        lost.insert(folder)
        return false
    }
}

/// Names that a new file in a folder can't have.
struct TakenNames {
    private var names: Set<String> = []
    /// Of its RAW files, without the ending.
    private var raws: Set<String> = []

    init(_ names: [String]) { names.forEach { insert($0) } }

    static func inside(_ folder: URL) async -> TakenNames {
        TakenNames((try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? [])
    }

    mutating func insert(_ name: String) {
        names.insert(Self.plain(name))
        if PhotoTypes.isRaw(name) { raws.insert(Self.base(name)) }
    }

    func contains(_ name: String) -> Bool {
        // Edits that lie there without their photo would be taken for the new one's.
        names.contains(Self.plain(name)) || names.contains(Self.plain(name + ".retusor"))
            || PhotoTypes.isFromCamera(name) && raws.contains(Self.base(name))
    }

    /// As most disks compare them.
    private static func plain(_ name: String) -> String { name.lowercased().precomposedStringWithCanonicalMapping }
    private static func base(_ name: String) -> String { plain((name as NSString).deletingPathExtension) }
}
