import CoreGraphics
import Decode
import Edits
import Engine
import Export
import Film
import Foundation
import Library
import Observation
import Retouch

/// The open photo: its settings and their history, what's on the canvas, and keeping it all saved.
@MainActor @Observable public final class EditorModel {
    public enum Phase: Equatable {
        case empty, loading, ready
        /// With a sentence for the person.
        case failed(String)
    }

    public internal(set) var phase = Phase.empty
    public private(set) var photo: DecodedPhoto?
    /// The picture saved in the file, to look at until the photo is decoded.
    public internal(set) var preview: CGImage?
    /// From the grid, to look at even sooner.
    public internal(set) var thumbnail: ThumbnailPicture?
    /// The photo isn't at its place anymore. It can still be edited and exported, from memory.
    public private(set) var isFileGone = false
    public private(set) var frame: RenderedFrame?
    /// The size of the whole picture `frame` is a part of. It lags behind `pictureSize` while the crop is changing.
    public private(set) var framePictureSize = PixelSize(width: 0, height: 0)
    public private(set) var histogram: Histogram?
    /// Something the person should know, until they dismiss it.
    public var notice: String? { didSet { noticeAction = nil } }
    /// What can be done about it, as a button beside the words.
    public enum NoticeAction: Sendable { case allowAccess, saveAsNewPhoto }
    public internal(set) var noticeAction: NoticeAction?
    public internal(set) var isReadOnly = false
    public internal(set) var saveLocation: SaveLocation?
    /// 0…1 while a file is being written.
    public private(set) var exportProgress: Double?
    public internal(set) var url: URL?
    /// The photo in Apple Photos that's open, as the library has it now.
    public internal(set) var libraryPhoto: LibraryPhoto?
    /// What it's called there.
    public internal(set) var libraryName: String?
    /// 0…1 while the photo comes from iCloud.
    public internal(set) var downloadProgress: Double?
    /// The photo was edited both here and elsewhere, and the person has to choose. Nothing can be changed until then.
    public internal(set) var asksWhichEdits = false
    /// There are edits here that Apple Photos doesn't have.
    public internal(set) var hasUnsavedEdits = false
    /// 0…1 while a photo is being saved to Apple Photos, also after another one was opened.
    public internal(set) var saveProgress: Double?
    /// Which one that is.
    @ObservationIgnored var beingSaved: PhotoID?
    /// While a batch saves photos to Apple Photos. One save after another is enough.
    public internal(set) var savesMany = false
    /// What to say if the last save to the library failed.
    @ObservationIgnored var saveProblem: String?
    @ObservationIgnored var saveToLibrary: Task<Void, Never>?
    /// Goes up with every photo that's opened.
    public private(set) var visit = 0
    /// Strokes of the brush that aren't on screen yet, by number.
    public internal(set) var strokesInWork: Set<Int> = []
    /// Of what the finished picture is made from: another one with every stroke that's there.
    public internal(set) var sourceID: UUID?
    /// The photo that's open or being opened.
    public private(set) var openID: PhotoID?
    /// Not from the Photos library, whose photos are opened from a copy.
    public var isFromFile: Bool { if case .file = id { true } else { false } }

    public var viewport = Viewport() { didSet { if viewport != oldValue { refresh() } } }
    /// In the screen's own pixels.
    public var canvasSize = PixelSize(width: 0, height: 0) { didSet { if canvasSize != oldValue { refresh() } } }
    public var showsOriginal = false { didSet { if showsOriginal != oldValue { settingsChanged() } } }
    /// Marks what's too bright or too dark to keep its detail.
    public var showsClippedHighlights = false { didSet { if showsClippedHighlights != oldValue { refresh() } } }
    public var showsClippedShadows = false { didSet { if showsClippedShadows != oldValue { refresh() } } }
    /// Takes the place of those marks while a slider is dragged with ⌥ held.
    public var peek: Overlay? { didSet { if peek != oldValue { refresh() } } }
    /// The mask that's to be seen in red, if any, as the tool says.
    @ObservationIgnored var wash: () -> Int? = { nil }
    var overlay: Overlay? {
        peek ?? wash().map(Overlay.mask) ?? (showsClippedHighlights || showsClippedShadows ? .clipping(highlights: showsClippedHighlights, shadows: showsClippedShadows) : nil)
    }
    /// How many times brighter than white the screen can be now. It changes with the screen's brightness.
    public var displayPeak = 1.0 { didSet { if displayPeak != oldValue, isShownInHDR { refresh() } } }
    /// Shows what the crop cuts off as well.
    public var showsWholeFrame = false { didSet { if showsWholeFrame != oldValue { viewport.showAll(); refresh() } } }
    /// Edits to look at on the canvas without taking them on, such as those of a preset that's pointed at.
    public var tried: EditCopy? { didSet { if tried != oldValue { settingsChanged() } } }
    /// A ProRAW is read another way while a preset on film or the original is looked at. Pictures made of it wait for that to end.
    public var isReadForALook: Bool { (tried != nil || showsOriginal) && photo?.format == .proRAW }
    /// Sections left out of the picture on the canvas. Files are written with them.
    public var hiddenSections: Set<EditSection> = [] { didSet { if hiddenSections != oldValue { settingsChanged() } } }

    /// All of them. A view that reads this is drawn again at every step of any slider: `value(_:)` is for views.
    public var settings: EditSettings { history.current }
    public private(set) var canUndo = false
    /// What undo and redo would change: the one group that differs, or nothing more exact than edits.
    public private(set) var undoStep: String?
    public private(set) var redoStep: String?
    public private(set) var canRedo = false
    /// Whether there are any edits to take back.
    public private(set) var canReset = false
    public private(set) var changedSections: Set<EditSection> = []
    /// Whether some of the finished photo is clear: it came like that, or its background is gone.
    public var isClear: Bool { photo?.source.hasAlpha == true || value(\.cutout) != nil }
    /// The size of what the canvas shows, in pixels.
    public private(set) var pictureSize = PixelSize(width: 0, height: 0)

    /// Frames drawn since launch, for tests.
    @ObservationIgnored private(set) var renders = 0
    /// For tests: called with every frame that gets on screen and what it was drawn from.
    @ObservationIgnored var onFrame: ((RenderedFrame, SourceImage) -> Void)?

    var history = EditHistory(EditSettings()) { didSet { publish() } }
    /// The parts of the settings that views show.
    @ObservationIgnored private var watched: [PartialKeyPath<EditSettings>: any WatchedPart] = [:]
    /// The same as `settings`, to be read without observing them all.
    @ObservationIgnored private var published = EditSettings()
    @ObservationIgnored let renderer: Renderer
    @ObservationIgnored let decoder: PhotoDecoder
    @ObservationIgnored let store: EditStore
    @ObservationIgnored let library: (any PhotoLibrary)?
    /// Where photos of the library are copied to while they're open.
    @ObservationIgnored let copies: URL
    @ObservationIgnored let exporter: PhotoExporter
    @ObservationIgnored private let folders: FolderAccess

    @ObservationIgnored var id: PhotoID? { didSet { set(\.openID, id) } }
    /// What the photo's file is on disk, whatever it's called by now.
    @ObservationIgnored private var original: (any NSObjectProtocol)?
    /// Waits until edits that are being pasted onto many photos are written. They may be for the one that's being opened.
    @ObservationIgnored var untilPasted: (() async -> Void)?
    /// The size and the date of that file. Some programs write new contents into the old one.
    @ObservationIgnored private var contents: String?
    @ObservationIgnored private var stamp: PhotoStamp?
    /// Edits of photos that were left before they could be written, as on a full disk. They're tried again, and taken up when
    /// their photo is opened.
    @ObservationIgnored private var unwritten: [PhotoID: EditDocument] = [:]
    /// What was said of edits that couldn't be written, and of a photo that couldn't be read another way, to be taken back.
    @ObservationIgnored private var saveNotice: String?
    @ObservationIgnored private var decodeNotice: String?
    /// Copies of the library's photos that a save or an export has still to read.
    @ObservationIgnored var beingRead: [URL: Int] = [:]
    @ObservationIgnored var document = EditDocument()
    /// Of every photo opened since launch.
    @ObservationIgnored private var histories: [Kept: EditHistory] = [:]
    /// Steps made on other pixels lead somewhere else.
    private struct Kept: Hashable { var id: PhotoID, base: EditBase? }
    private func kept(_ id: PhotoID) -> Kept { Kept(id: id, base: document.origin?.base) }
    /// Goes up with every photo asked for, so work for an earlier one knows that it's late.
    @ObservationIgnored var ticket = 0
    @ObservationIgnored var download: Task<OpenedPhoto, any Error>?
    @ObservationIgnored var following: Task<Void, Never>?
    /// The edits of ours that the library has for this photo.
    @ObservationIgnored var inLibrary: StoredEdits?
    @ObservationIgnored var decodedWith = DecodeOptions()
    /// Asked for and not possible, so not to be tried again at every step of a slider.
    @ObservationIgnored private var failedOptions: DecodeOptions?
    @ObservationIgnored private var decoding: Task<Void, Never>?
    @ObservationIgnored var opening: Task<DecodedPhoto, any Error>?
    @ObservationIgnored private var fileWatcher: FileWatcher?
    /// The same ProRAW read the other way, for film or for looking as in Photos, to go back to at once.
    @ObservationIgnored private var otherReading: (options: DecodeOptions, photo: DecodedPhoto)?

    /// The photo with its strokes, as far as they're worked out, and those on screen now.
    @ObservationIgnored var version: Version?
    @ObservationIgnored var drawnStrokes: [RetouchStroke] = []
    @ObservationIgnored var retouching: Task<Void, Never>?
    /// What it was asked for, and which one it is.
    @ObservationIgnored var strokesAsked: [RetouchStroke] = []
    @ObservationIgnored var retouchRound = 0
    @ObservationIgnored var failedStrokes: [RetouchStroke]?

    /// Asked for at every move of the brush, while finding the largest crop under perspective takes a while.
    @ObservationIgnored private var lastTransform: (placed: Placed, transform: GeometryTransform)?
    @ObservationIgnored private var rendering: Task<Void, Never>?
    @ObservationIgnored private var needsRender = false
    @ObservationIgnored private var isDragging = false
    /// The person asked for another RAW decoder, and the photo isn't read with it yet.
    @ObservationIgnored private var choseDecoder = false
    /// It is, and the library knows nothing of it.
    @ObservationIgnored var hasNewDecoder = false
    /// A control is still held from the photo before this one.
    @ObservationIgnored private var isDragLeftOver = false
    /// Another photo has been asked for, and this one's edits are being written.
    @ObservationIgnored var isLeaving = false
    /// Half as many pixels until the drag ends, once a full frame has taken too long.
    @ObservationIgnored private var drafts = false
    /// Goes up when the picture changes, but not when it's only moved.
    @ObservationIgnored private var settingsVersion = 0
    @ObservationIgnored private var histogramVersion = -1

    @ObservationIgnored var isDirty = false
    /// Its picture isn't what it was when the photo was opened, or when that was last asked.
    @ObservationIgnored private var isPictureChanged = false
    @ObservationIgnored private var saveFailed = false
    @ObservationIgnored private var autosave: Task<Void, Never>?
    @ObservationIgnored private var saving: Task<Void, Never>?

    /// In milliseconds.
    @ObservationIgnored var frameBudget = 16.0
    /// Frames of this drag in a row that took longer.
    @ObservationIgnored private var slowFrames = 0
    private static let autosaveDelay = Duration.milliseconds(500)

    public init(renderer: Renderer, decoder: PhotoDecoder, store: EditStore, exporter: PhotoExporter, folders: FolderAccess, library: (any PhotoLibrary)? = nil,
                copies: URL = URL.temporaryDirectory.appending(path: "Photos", directoryHint: .isDirectory)) {
        (self.library, self.copies) = (library, copies)
        self.renderer = renderer
        self.decoder = decoder
        self.store = store
        self.exporter = exporter
        self.folders = folders
    }

    // MARK: Opening

    /// Saves the photo that's open, then opens another. If yet another is asked for meanwhile, this one is dropped.
    /// `first` is shown at once; decoding begins `after` a while, for when photos are only passed by.
    public func open(_ url: URL, as id: PhotoID, first: ThumbnailPicture? = nil, after pause: Duration = .zero) async {
        ticket += 1
        opening?.cancel()
        download?.cancel()
        let ticket = ticket
        // Or a slider that's still moving would hold the next photo up.
        isLeaving = true
        let unsaved = await leave()
        guard ticket == self.ticket else { return }
        close()
        phase = .loading
        self.url = url
        self.id = id
        thumbnail = first
        if pause > .zero {
            try? await Task.sleep(for: pause)
            guard ticket == self.ticket else { return }
        }
        await untilPasted?()
        guard ticket == self.ticket else { return }
        (original, contents) = (Self.identity(of: url), Self.contents(of: url))
        var stamp: PhotoStamp?
        if case .file = id {
            _ = await folders.open(url.deletingLastPathComponent())
            stamp = await decoder.stamp(url)
        }
        guard ticket == self.ticket else { return }
        self.stamp = stamp
        // A photo the system's picker gave, without a way to ask the library what it has.
        var isUnsure = false
        if case .photos = id {
            let origin = await store.peek(id)?.origin
            isUnsure = await store.wasSaved(id) || origin?.base == .taken || origin?.mark.format != nil
        }
        guard ticket == self.ticket else { return }
        await load(url, id, ticket: ticket, unsaved: unsaved) { [store, isUnsure] in
            let edits = isUnsure ? .none : try await store.load(id, stamp: stamp)
            // They may have been waiting for that inside the app. Only now it's known that they're this photo's.
            _ = try? await store.moveBesidePhoto(id)
            return (edits, await store.location(of: id))
        }
        guard isUnsure, ticket == self.ticket, phase == .ready else { return }
        // What the picker gives has those edits in it already.
        isReadOnly = true
        publish()
        notice = "This photo has edits from Retușor in Apple Photos. To change them, let Retușor see your photos."
        noticeAction = .allowAccess
    }

    /// What's the same for every photo, once its file is here: its edits, something to look at, and the photo itself.
    func load(_ url: URL, _ id: PhotoID, ticket: Int, unsaved: String?, edits: () async throws -> (LoadedEdits, SaveLocation)) async {
        do {
            let (edits, location) = try await edits()
            guard ticket == self.ticket else { return }
            take(edits)
            saveLocation = location
            if let kept = unwritten[id], !isReadOnly {
                take(.edits(kept))
                isDirty = true
                saveSoon()
            }
            await tellWhatWasInTheWay()
            guard ticket == self.ticket else { return }
            // One after the other: side by side the photo would be there a little sooner, and something to look at later.
            // With a thumbnail on screen it's only worth it for a RAW, which takes longer.
            if thumbnail == nil || PhotoTypes.isRaw(url.lastPathComponent) {
                let preview = (try? await decoder.preview(url, maxPixel: 2048)) ?? nil
                guard ticket == self.ticket else { return }
                self.preview = preview
            }
            let options = decodeOptions, decoder = decoder, work = Task { try await decoder.decode(url, options: options) }
            opening = work
            let photo = try await work.value
            guard ticket == self.ticket else { return }
            opening = nil
            let version = await laid(over: photo.source)
            guard ticket == self.ticket else { return }
            watchFile()
            take(photo, version, decodedWith: options)
            if photo.isCutShort, notice == nil { notice = "This photo's file was cut short, so a part of it is missing. Copy it again if you can." }
            phase = .ready
            // From here on they're on screen. A photo that can't be opened, or that nobody waited for, doesn't lose them.
            if !isReadOnly, let id = self.id { unwritten[id] = nil }
            retouch()
        } catch {
            guard ticket == self.ticket else { return }
            close()
            phase = .failed(Self.words(error))
        }
        if let unsaved { notice = unsaved }
        refresh()
    }

    /// Writes what's left to write of the open photo. Gives what to say if that can't be done: edits that couldn't be saved are
    /// worth more than what there is to say about the next photo. They're kept, and tried again.
    func leave() async -> String? {
        if await flush() { await writeUnwritten() } else if isDirty, let id { unwritten[id] = document }
        return unwritten.isEmpty ? nil : saveNotice
    }

    func unwrittenEdits(of id: PhotoID) -> EditDocument? { unwritten[id] }

    /// These are in the store by now. Newer ones still aren't.
    func isWritten(_ document: EditDocument, of id: PhotoID) { if unwritten[id]?.settings == document.settings { unwritten[id] = nil } }

    func writeUnwritten() async {
        for (id, document) in unwritten {
            var isGone = false
            if case .file(let url) = id { isGone = Self.identity(of: url) == nil }
            if (try? await store.save(document, for: id, isGone: isGone)) != nil { unwritten[id] = nil }
        }
        if unwritten.isEmpty, !saveFailed { takeBack(&saveNotice) }
    }

    /// For quitting: also what was left behind of other photos. False when something couldn't be written.
    public func saveEverything() async -> Bool {
        let isSaved = await flush()
        await writeUnwritten()
        return isSaved && unwritten.isEmpty
    }

    private func takeBack(_ said: inout String?) {
        if let said, notice == said { notice = nil }
        said = nil
    }

    private func tellWhatWasInTheWay() async {
        guard let id, let backup = await store.whatWasInTheWay(of: id), id == self.id else { return }
        notice = "There were other edits of this photo, maybe from another Mac. \(whereIs(backup))"
    }

    /// Where edits are that were set aside: beside the photo, or in the app, where their name says nothing.
    private func whereIs(_ backup: URL) -> String {
        guard case .file(let url) = id, backup.deletingLastPathComponent().standardizedFileURL == url.deletingLastPathComponent().standardizedFileURL else { return "They're kept in Retușor." }
        return backup.pathExtension == "bak" ? "They're kept beside it as \(backup.lastPathComponent)." : "They're still beside it, as \(backup.lastPathComponent)."
    }

    /// Forgets a photo that's still being opened.
    func letGo() {
        guard phase == .loading else { return }
        ticket += 1
        opening?.cancel()
        download?.cancel()
        close()
    }

    func close() {
        if let id, history.canUndo || history.canRedo {
            history.end()
            histories[kept(id)] = history
        }
        failedOptions = nil
        (choseDecoder, hasNewDecoder) = (false, false)
        history = EditHistory(EditSettings())
        document = EditDocument()
        (photo, preview, frame, histogram, notice, saveLocation, url, id) = (nil, nil, nil, nil, nil, nil, nil, nil)
        isDragLeftOver = isDragLeftOver || isDragging
        isLeaving = false
        visit += 1
        (isReadOnly, isDirty, isDragging, drafts, isPictureChanged) = (false, false, false, false, false)
        saveFailed = false
        (original, stamp) = (nil, nil)
        otherReading = nil
        stopRetouching()
        (version, drawnStrokes, failedStrokes) = (nil, [], nil)
        // What was worked out for it can take hundreds of megabytes.
        Task { [retoucher = exporter.retoucher] in await retoucher.forgetReleased() }
        (libraryPhoto, libraryName, downloadProgress, asksWhichEdits, hasUnsavedEdits) = (nil, nil, nil, false, false)
        inLibrary = nil
        following?.cancel()
        following = nil
        (thumbnail, fileWatcher, isFileGone) = (nil, nil, false)
        hiddenSections = []
        tried = nil
        viewport.showAll()
        peek = nil
        settingsVersion += 1
        phase = .empty
        publish()
        noteWork()
        measure()
    }

    func take(_ edits: LoadedEdits) {
        switch edits {
        case .none: bringBackHistory(of: EditSettings())
        case .edits(let saved):
            document = saved
            history = EditHistory(saved.settings)
            bringBackHistory(of: saved.settings)
            if saved.settings.film.isOn {
                if FilmCatalog.shared.film(for: saved.settings.film) == nil {
                    notice = "This photo is on a film this version of Retușor doesn't have, so it's shown without it. The choice is kept."
                } else if let paper = saved.settings.film.paper, FilmCatalog.shared.paper(paper) == nil {
                    notice = "This photo is printed on a paper this version of Retușor doesn't have, so it's shown the film's usual way. The choice is kept."
                }
            }
        case .newerFormat:
            isReadOnly = true
            notice = Self.newerNotice
        case .damaged(let backup):
            notice = damaged(backup)
        case .unreadable:
            isReadOnly = true
            notice = "The saved edits of this photo can't be read at the moment, so it's shown without them and can't be changed. Open it again when its folder can be reached."
        case .anotherPhoto(let backup):
            notice = "The saved edits belong to another photo that had this name, so this one is shown without them. \(whereIs(backup))"
        }
        settingsVersion += 1
        publish()
    }

    func damaged(_ backup: URL) -> String { "The saved edits of this photo were damaged, so it's shown without them. \(whereIs(backup))" }

    static let newerNotice = "This photo was edited with a newer version of Retușor, so it's shown without those edits and can't be changed."
    /// The library's picture has them in it.
    static let newerInLibraryNotice = "This photo was edited with a newer version of Retușor, so it can be viewed but not changed."

    /// Unless the edits were changed by someone else since, and the steps lead somewhere else.
    private func bringBackHistory(of settings: EditSettings) {
        guard let id, let earlier = histories[kept(id)], earlier.current == settings else { return }
        history = earlier
        for stroke in settings.retouch.strokes { if let sources = stroke.sources { history.note(sources, of: stroke) } }
    }

    private func take(_ photo: DecodedPhoto, _ version: Version?, decodedWith options: DecodeOptions) {
        (self.photo, self.version) = (photo, version)
        if let version { note(version.strokes) }
        noteWork()
        // From here on it's the version that was really used, or the first save would look like a change of it.
        document.decoder = photo.decoderVersion ?? document.decoder
        // What the edits are made on. The library only tells the size of what comes of them.
        if libraryPhoto != nil { document.photo = PhotoStamp(width: photo.source.size.width, height: photo.source.size.height, date: nil) }
        decodedWith = options
        decodedWith.decoderVersion = document.decoder
        decodedWith.hdr = decodeOptions.hdr && options.hdr
        // Before it was read it might have been a ProRAW. Other RAW files are the same either way.
        if photo.format != .proRAW { decodedWith.localToneMap = decodeOptions.localToneMap }
        failedOptions = nil
        measure()
    }

    /// The folder to ask the person for, so that edits can be kept beside the photo. Nil when they can be already, or
    /// when this was asked before.
    public func folderToAskFor() async -> URL? {
        guard case .file(let url) = id, saveLocation == .appData else { return nil }
        let folder = url.deletingLastPathComponent()
        return await folders.shouldAsk(for: folder) ? folder : nil
    }

    /// Whether the folder was opened to the app, by itself or with one it's in.
    public func mayUse(_ folder: URL) async -> Bool { await folders.open(folder) }

    /// Call with the folder the person has chosen.
    public func folderWasOpened(_ folder: URL) async {
        do { try await folders.remember(folder) } catch { notice = "Retușor can't remember this folder and will have to ask for it again. \(Self.words(error))" }
        _ = await folders.open(folder)
        guard let id else { return }
        await flush()
        do {
            let location = try await store.moveBesidePhoto(id)
            guard id == self.id else { return }
            saveLocation = location
            await tellWhatWasInTheWay()
            // Edits made earlier may have been out of reach until now.
            guard !history.canUndo, !history.canRedo else { return }
            let edits = try await store.load(id, stamp: stamp)
            guard id == self.id, !history.canUndo else { return }
            take(edits)
            settingsChanged()
        } catch {
            notice = Self.words(error)
        }
    }

    /// A thumbnail that wasn't there yet when the photo was asked for.
    public func show(_ thumbnail: ThumbnailPicture, of id: PhotoID) {
        if id == self.id, frame == nil { self.thumbnail = thumbnail }
    }

    /// A folder is somewhere else now. If the open photo is in it, it goes along.
    public func folderMoved(from old: URL, to new: URL) async {
        let move = FolderMove(from: old, to: new)
        // Each photo has its own steps back, also those that aren't open.
        for key in Array(histories.keys) where key.id != id {
            if case .file(let url) = key.id, let place = move.place(of: url) { histories[Kept(id: .file(place), base: key.base)] = histories.removeValue(forKey: key) }
        }
        for key in Array(unwritten.keys) where key != id { takeUnwritten(key, along: move) }
        guard let id, case .file(let url) = id, let place = move.place(of: url) else { return }
        await moved(to: place)
        // Gone on from meanwhile, it's like the others.
        if self.id != id { takeUnwritten(id, along: move) }
    }

    private func takeUnwritten(_ id: PhotoID, along move: FolderMove) {
        if case .file(let url) = id, let place = move.place(of: url), let document = unwritten.removeValue(forKey: id) { unwritten[.file(place)] = document }
    }

    /// Its folder was renamed or moved, and the photo is there under another path.
    public func moved(to new: URL) async {
        guard let id, case .file(let old) = id, old != new, let original, let there = Self.identity(of: new) else { return }
        // On a disk that was connected again even the same file may be known by another number.
        if !there.isEqual(original) {
            guard isFileGone, let stamp, await decoder.stamp(new) == stamp, id == self.id else { return }
            self.original = there
        }
        contents = Self.contents(of: new)
        // A save on its way still goes by the old path.
        await saving?.value
        guard id == self.id else { return }
        let place = PhotoID.file(new)
        (self.id, url) = (place, new)
        // Only now: the photo may have become ready while this waited, and has them since then.
        if let document = unwritten.removeValue(forKey: id) { unwritten[place] = document }
        histories[kept(place)] = histories.removeValue(forKey: kept(id))
        await store.move(id, to: place)
        await fileIsBack()
    }

    /// What was edited meanwhile goes beside it.
    private func fileIsBack() async {
        let wasLeftAsItWas = failedOptions != nil
        (isFileGone, failedOptions) = (false, nil)
        if let url { contents = Self.contents(of: url) }
        if isNoticeAboutMissingPhoto { notice = nil }
        // A switch that took the file couldn't be followed.
        if wasLeftAsItWas {
            takeBack(&decodeNotice)
            settingsChanged()
        }
        watchFile()
        await flush()
        guard let id, let location = try? await store.moveBesidePhoto(id), id == self.id else { return }
        saveLocation = location
        await tellWhatWasInTheWay()
    }

    /// Only of use while the photo is on screen.
    public var isNoticeAboutMissingPhoto: Bool { notice.map { $0.contains(Self.stillExports) } ?? false }
    static let stillExports = "You can still export it"

    private func watchFile() {
        guard case .file(let url) = id else { return }
        fileWatcher = FileWatcher(url) { [weak self] in
            Task { @MainActor in
                // Other apps save by putting a new file in the place of the old one.
                try? await Task.sleep(for: .milliseconds(300))
                await self?.lookForFile()
            }
        }
    }

    /// Whether the photo's file is still there, or there again. Also to be called when a disk was connected or the app
    /// becomes active.
    public func lookForFile() async {
        guard phase == .ready, !isLeaving, let id, case .file(let url) = id else { return }
        guard let there = Self.identity(of: url) else {
            guard !isFileGone else { return }
            isFileGone = true
            saveLocation = .appData
            notice = "\(url.lastPathComponent) isn't at its place anymore. \(Self.stillExports), and its edits are kept in Retușor."
            return
        }
        guard original?.isEqual(there) == false else {
            // The same one, back with its disk.
            if isFileGone { return await fileIsBack() }
            // Written over in place, or edited on another Mac. What's changed here and not written yet stays, and is told of then.
            var isOther = Self.contents(of: url) != contents
            if !isOther, !isDirty, autosave == nil { isOther = await store.isChangedElsewhere(id) }
            guard isOther, !isDirty || Self.contents(of: url) != contents else { return }
            guard id == self.id, phase == .ready, !isLeaving else { return }
            return await open(url, as: id)
        }
        await open(url, as: id)
    }

    private static func contents(of url: URL) -> String? {
        guard let values = try? URL(filePath: url.path(percentEncoded: false)).resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]) else { return nil }
        return "\(values.fileSize ?? 0) \(values.contentModificationDate?.timeIntervalSince1970 ?? 0)"
    }

    // MARK: For the views

    /// A part of the settings, observed on its own: a slider's step tells only the views that show something of it.
    public func value<Value: Equatable>(_ path: KeyPath<EditSettings, Value>) -> Value {
        if let part = watched[path] as? Watched<Value> { return part.value }
        let part = Watched(path, in: published)
        watched[path] = part
        return part.value
    }

    private func publish() {
        let settings = history.current
        published = settings
        for part in watched.values { part.update(from: settings) }
        set(\.canUndo, history.canUndo && !isReadOnly)
        set(\.canRedo, history.canRedo && !isReadOnly)
        func name(_ other: EditSettings?) -> String? {
            guard !isReadOnly, let changed = other?.differences(from: settings) else { return nil }
            return changed.count == 1 ? changed.first?.title : "Edits"
        }
        set(\.undoStep, name(history.previous))
        set(\.redoStep, name(history.next))
        set(\.canReset, !settings.isIdentity && !isReadOnly)
        set(\.changedSections, Set(EditSection.allCases.filter { $0.isChanged(in: settings) }))
    }

    /// Setting the same value again would still draw the views.
    func set<Value: Equatable>(_ path: ReferenceWritableKeyPath<EditorModel, Value>, _ value: Value) {
        if self[keyPath: path] != value { self[keyPath: path] = value }
    }

    // MARK: Changing

    public func change(_ body: (inout EditSettings) -> Void) {
        guard phase == .ready, !isReadOnly, !isDragLeftOver, !isLeaving else { return }
        var settings = settings
        body(&settings)
        settings = settings.normalized()
        guard settings != self.settings else { return tried = nil }
        history.update(settings)
        edited()
        showWhatIsUnchanged()
    }

    /// Everything until `endDrag` is undone in one step.
    public func beginDrag() {
        // Grabbed while the photo is still opening, it isn't about this one either.
        isDragLeftOver = phase != .ready
        guard phase == .ready, !isReadOnly else { return }
        isDragging = true
        slowFrames = 0
        history.begin()
    }

    public func endDrag() {
        isDragLeftOver = false
        guard isDragging else { return }
        isDragging = false
        slowFrames = 0
        history.end()
        showWhatIsUnchanged()
        if drafts {
            drafts = false
            refresh()
        }
    }

    public func undo() { step { $0.undo() } }
    public func redo() { step { $0.redo() } }

    private func step(_ body: (inout EditHistory) -> Bool) {
        guard phase == .ready, !isReadOnly, !isLeaving, body(&history) else { return }
        edited()
        showWhatIsUnchanged()
    }

    /// There's no eye to open again for a section with nothing in it.
    private func showWhatIsUnchanged() {
        guard !hiddenSections.isEmpty, !isDragging else { return }
        hiddenSections.formIntersection(changedSections)
    }

    /// What the open photo's edits are with these in their place.
    public func settings(with copy: EditCopy) -> EditSettings? { photo.map { copy.applied(to: settings, isRaw: $0.source.asShot != nil, size: $0.source.size) } }

    /// False if the photo can't be changed now: it's view only, still opening, or about to be left for another.
    @discardableResult public func apply(_ copy: EditCopy) -> Bool {
        guard phase == .ready, !isReadOnly, !isLeaving, let new = settings(with: copy) else { return false }
        // Hidden, it would look as if nothing had happened.
        hiddenSections = []
        change { $0 = new }
        return true
    }

    public func copy(_ groups: Set<EditGroup>) -> EditCopy? {
        photo.map { photo in EditCopy(settings, groups: groups, shift: photo.source.asShot.map { WhiteBalanceMath.shift(settings.color.whiteBalance, asShot: $0) }, size: photo.source.size) }
    }

    /// To edits that weren't made here, in one step.
    func go(to settings: EditSettings) {
        hiddenSections = []
        step { $0.go(to: settings); return true }
    }

    /// Edits of a photo that isn't open were changed: opened again, that can be taken back there too.
    func wentElsewhere(_ id: PhotoID, base: EditBase?, from before: EditSettings, to after: EditSettings) {
        let key = Kept(id: id, base: base)
        var history = histories[key].flatMap { $0.current == before ? $0 : nil } ?? EditHistory(before)
        history.go(to: after)
        histories[key] = history
    }

    /// Steps made before belong to other edits.
    func forgetHistory(of id: PhotoID) { histories = histories.filter { $0.key.id != id } }

    public func resetAll() { change { $0 = EditSettings() } }
    public func reset(_ section: EditSection) { change { section.reset(&$0) } }

    /// Whether bright light may be brighter than white. On film it may not: paper has a white of its own.
    public var isHDR: Bool { !isOnFilm && photo?.source.isHDR(value(\.hdr)) ?? false }
    /// The same for what the canvas shows, which may be the original, or without Light or Film.
    public var isShownInHDR: Bool {
        if !showsOriginal, tried != nil { return photo?.source.isHDR(shownSettings) ?? false }
        guard showsOriginal || hiddenSections.contains(.film) || !isOnFilm else { return false }
        return photo?.source.isHDR(showsOriginal || hiddenSections.contains(.light) ? nil : value(\.hdr)) ?? false
    }

    public func setHDR(_ isOn: Bool) {
        guard let source = photo?.source else { return }
        // Hidden, it would look as if nothing had happened.
        hiddenSections.remove(.light)
        change { $0.hdr = isOn == source.opensInHDR ? nil : isOn }
    }

    public func autoWhiteBalance() async {
        guard let photo, let source = finishedSource else { return }
        let found: WhiteBalance?
        do { found = try await WhiteBalanceMath.auto(source) } catch { return }
        guard photo.source.id == self.photo?.source.id else { return }
        guard let balance = found else { return notice = "There's nothing nearly gray in this photo to tell its light by. Pick a gray spot, or set the temperature yourself." }
        change { $0.color.whiteBalance = balance }
    }

    /// Makes what's at a point of the picture, in its pixels, neutral gray.
    public func pickWhite(at output: CGPoint) async {
        guard let photo, let source = shownSource else { return }
        let point = transform(photo.source, shownSettings).sourcePoint(output)
        guard let color = source.average(around: point, radius: 2) else { return }
        guard let balance = WhiteBalanceMath.neutralizing(color, source: photo.source) else { return notice = "This spot is too dark to tell the light by. Pick a brighter gray." }
        change { $0.color.whiteBalance = balance }
    }

    /// What a thumbnail has to be made of, if edits have changed since the last time.
    public func changedPicture() -> (id: PhotoID, photo: DecodedPhoto?, document: EditDocument)? {
        guard isPictureChanged, let id else { return nil }
        isPictureChanged = false
        var document = document
        document.settings = settings
        // What's on screen may be without the film.
        return (id, decodeOptions(showing: settings) == decodedWith ? photo : nil, document)
    }

    private func edited() {
        tried = nil
        // What was just done has to be seen.
        if showsOriginal { showsOriginal = false }
        isPictureChanged = true
        noteUnsaved()
        saveSoon()
        settingsChanged()
    }

    func saveSoon() {
        isDirty = true
        autosave?.cancel()
        autosave = Task {
            try? await Task.sleep(for: Self.autosaveDelay)
            if !Task.isCancelled { await save() }
        }
    }

    /// Of a photo in Apple Photos.
    func noteUnsaved() {
        let isUnsaved = libraryPhoto != nil && !isAsInLibrary
        if isUnsaved != hasUnsavedEdits { hasUnsavedEdits = isUnsaved }
    }

    private func settingsChanged() {
        settingsVersion += 1
        if let photo, photo.format.isRaw, decodeOptions != failedOptions {
            // Something else is asked for, so what failed may be tried again after it.
            failedOptions = nil
            if decodeOptions != decodedWith { decodeAgain() }
        }
        retouch()
        refresh()
    }

    /// Without a change of the settings.
    func pictureChanged() {
        settingsVersion += 1
        refresh()
    }

    // MARK: Decoding

    private var decodeOptions: DecodeOptions { decodeOptions(showing: shownSettings) }

    func decodeOptions(showing shown: EditSettings) -> DecodeOptions {
        .needed(for: settings, showing: shown, decoder: document.decoder, format: photo?.format)
    }

    /// For a choice the RAW decoder makes. The photo stays on screen as it is until it's done.
    private func decodeAgain() {
        guard let url else { return }
        let ticket = ticket, previous = decoding
        decoding = Task {
            await previous?.value
            // Asked for now, as the one before may have settled on another decoder.
            let options = decodeOptions
            guard ticket == self.ticket, options != decodedWith else { return }
            do {
                let reading = try await reading(options, of: url)
                guard ticket == self.ticket else { return }
                // Its strokes come with it, copied from the same places.
                let version = await laid(over: reading.source)
                guard ticket == self.ticket else { return }
                guard options == decodeOptions else {
                    // Something else is wanted by now, and is either on its way or still here.
                    if reading.format == .proRAW { otherReading = (options, reading) }
                    return
                }
                if let photo, photo.format == .proRAW { otherReading = (decodedWith, photo) }
                take(reading, version, decodedWith: options)
                retouch()
                pictureChanged()
                // Only now that the photo was read with it.
                if choseDecoder { keepDecoder() }
            } catch {
                guard ticket == self.ticket else { return }
                failedOptions = options
                decodeNotice = Self.words(error)
                notice = decodeNotice
            }
        }
    }

    private func keepDecoder() {
        choseDecoder = false
        guard !isReadOnly, !settings.isIdentity else { return }
        (isPictureChanged, hasNewDecoder) = (true, true)
        noteUnsaved()
        saveSoon()
    }

    /// Keeps a copy of a library photo until what's returned is called: it may have to be read again after another was opened.
    func reads(_ url: URL?) -> () -> Void {
        guard let url else { return {} }
        beingRead[url, default: 0] += 1
        return { self.beingRead[url] = self.beingRead[url].flatMap { $0 > 1 ? $0 - 1 : nil } }
    }

    /// The photo to write a file from: what's on screen may be without the film. What that takes is noted now, as by the time
    /// it's needed another photo may be open.
    func photoForFile(_ settings: EditSettings) -> (@Sendable () async throws -> DecodedPhoto)? {
        guard let photo else { return nil }
        let needed = decodeOptions(showing: settings), other = otherReading, decoder = decoder
        guard photo.format.isRaw, needed != decodedWith, let url else { return { photo } }
        return {
            if let other, other.options == needed { return other.photo }
            // Gone, it's written as it's shown.
            do { return try await decoder.decode(url, options: needed) } catch DecodeError.missing { return photo }
        }
    }

    func reading(_ options: DecodeOptions, of url: URL) async throws -> DecodedPhoto {
        if let otherReading, otherReading.options == options { return otherReading.photo }
        return try await decoder.decode(url, options: options)
    }

    /// Another version of the RAW decoder, that is on this Mac.
    func use(decoder version: String) {
        (document.decoder, choseDecoder) = (version, true)
        settingsChanged()
    }

    /// Gets Apple's newer RAW decoder and shows the photo with it. Only ever called from a button.
    public func downloadNewerDecoder() async {
        guard let url, let newer = photo?.newerDecoder else { return }
        let ticket = ticket
        do {
            try await decoder.downloadNewerDecoder(for: url)
            guard ticket == self.ticket else { return }
            use(decoder: newer)
        } catch {
            if ticket == self.ticket { notice = "Apple's RAW model couldn't be downloaded. \(error.localizedDescription)" }
        }
    }

    // MARK: Drawing

    private func measure() {
        let transform = photo.map { transform($0.source, shownSettings) }
        set(\.pictureSize, transform.map { showsWholeFrame ? $0.frame : $0.outputSize } ?? PixelSize(width: 0, height: 0))
    }

    /// The finished picture's, also while the whole frame is shown.
    public var finishedSize: PixelSize { photo.map { transform($0.source, settings).outputSize } ?? PixelSize(width: 0, height: 0) }

    /// Where the crop, the guides and the strokes lie on the photo as it's shown, without what's hidden with the eye.
    public var geometry: GeometryTransform? { photo.map { transform($0.source, shownSettings) } }

    private func transform(_ source: SourceImage, _ settings: EditSettings) -> GeometryTransform {
        let wanted = Placed(geometry: settings.geometry, distortion: settings.optics.distortion, size: source.size)
        if let last = lastTransform, last.placed == wanted { return last.transform }
        let transform = GeometryTransform(settings.geometry, distortion: settings.optics.distortion, source: source.size)
        lastTransform = (wanted, transform)
        return transform
    }

    private struct Placed: Equatable { var geometry: GeometrySettings, distortion: Double, size: PixelSize }

    var shownSettings: EditSettings {
        // All of a look that's tried is seen, also what's hidden with the eye.
        if !showsOriginal, let tried, let shown = settings(with: tried) { return shown }
        var shown = settings
        if showsOriginal {
            shown = EditSettings()
            shown.geometry = settings.geometry
            shown.optics.distortion = settings.optics.distortion
        } else {
            for section in hiddenSections { section.reset(&shown) }
        }
        return shown
    }

    /// Draws again, once: changes that come while a frame is on its way wait and go into the next one together.
    func refresh() {
        measure()
        needsRender = true
        guard rendering == nil else { return }
        rendering = Task {
            while needsRender {
                needsRender = false
                await draw()
            }
            rendering = nil
        }
    }

    private func draw() async {
        guard phase == .ready, let source = shownSource else { return }
        let picture = pictureSize, layout = viewport.layout(canvas: canvasSize, output: picture), isDraft = drafts, version = settingsVersion, isHDR = isShownInHDR
        guard !layout.region.isEmpty else { return }
        var request = RenderRequest(settings: shownSettings, region: layout.region, scale: min(1, layout.scale) * (isDraft ? 0.5 : 1), overlay: overlay)
        request.showsWholeFrame = showsWholeFrame
        request.peak = displayPeak
        request.seed = document.seed
        do {
            let frame = try await renderer.render(request, source: source)
            renders += 1
            guard source.photo == photo?.source.id else { return }
            self.frame = frame
            onFrame?(frame, source)
            if let laid = self.version, laid.source.id == source.id { drawnStrokes = laid.strokes }
            noteWork()
            framePictureSize = picture
            // The first frame after a pause is often slow, and the rest aren't.
            if isDragging, !isDraft {
                slowFrames = frame.milliseconds > frameBudget ? slowFrames + 1 : 0
                if slowFrames >= 3 { drafts = true }
            }
            guard histogramVersion != version || histogram == nil else { return }
            // Of the whole picture, whatever part is on screen, without what's painted over it, and as bright as its file, whatever
            // the screen can show: that changes as an HDR photo appears.
            var counted = frame
            if request.overlay != nil || showsWholeFrame || layout.region.size != picture.cgSize || (isHDR && frame.peak != RenderRequest.brightest) {
                let size = renderer.outputSize(request.settings, source: source)
                var small = RenderRequest(settings: request.settings, region: CGRect(origin: .zero, size: size.cgSize), scale: min(1, 1024 / Double(size.longSide)))
                small.caching = .histogram
                small.peak = RenderRequest.brightest
                small.seed = document.seed
                counted = try await renderer.render(small, source: source)
            }
            let histogram = try await renderer.histogram(counted)
            guard source.photo == photo?.source.id else { return }
            self.histogram = histogram
            histogramVersion = version
        } catch {
            if source.photo == photo?.source.id { notice = "The photo couldn't be drawn. \(Self.words(error))" }
        }
    }

    /// Waits until everything asked for so far has been drawn.
    func settle() async {
        while true {
            if let decoding {
                await decoding.value
                self.decoding = nil
            } else if let retouching {
                await retouching.value
            } else if let rendering {
                await rendering.value
            } else {
                return
            }
        }
    }

    // MARK: Saving

    /// Writes what hasn't been written yet, also what's changed while it's being written. For switching photos and for
    /// quitting. False when it couldn't be.
    @discardableResult public func flush() async -> Bool {
        repeat {
            autosave?.cancel()
            autosave = nil
            await saving?.value
            guard isDirty else { return true }
            await save()
        } while !saveFailed
        return false
    }

    private func save() async {
        guard isDirty, let id else { return }
        saveFailed = false
        isDirty = false
        document.settings = settings
        document.engine = EditDocument(seed: 0).engine
        document.photo = stamp ?? document.photo
        // Another decoder may have been chosen that the photo isn't read with yet. The file says what it was seen with.
        if !choseDecoder { document.decoder = photo?.decoderVersion ?? document.decoder }
        var document = document
        document.decoder = photo?.decoderVersion ?? document.decoder
        let previous = saving, isGone = isFileGone
        // Undone back to what the library has, there's nothing to keep here. While a save is under way, that's about to change.
        let isInLibrary = libraryPhoto != nil && isAsInLibrary && beingSaved != id
        let task = Task { [document] in
            await previous?.value
            do {
                if isInLibrary { return _ = try await store.remove(id) }
                let location = try await store.save(document, for: id, isGone: isGone)
                guard id == self.id else { return }
                saveLocation = location
                takeBack(&saveNotice)
                await tellWhatWasInTheWay()
            } catch {
                guard id == self.id else { return }
                isDirty = true
                saveFailed = true
                let name = libraryName ?? (isFromFile ? url?.lastPathComponent : nil) ?? "this photo"
                saveNotice = "The edits of \(name) couldn't be saved. \(Self.words(error))"
                notice = saveNotice
            }
        }
        saving = task
        await task.value
    }

    // MARK: Export

    /// Writes the photo with all of its edits, hidden sections included.
    public func export(_ options: ExportOptions, to destination: URL, replacing: Bool) async throws {
        guard let read = photoForFile(settings) else { throw ExportError.noPhoto }
        guard exportProgress == nil else { throw ExportError.busy }
        guard !isOriginal(destination) else { throw ExportError.isOriginal }
        exportProgress = 0
        defer { exportProgress = nil }
        let done = reads(url)
        defer { done() }
        let settings = settings, seed = document.seed
        try await exporter.export(read(), settings: settings, options: options, to: destination, replacing: replacing, seed: seed) { progress in
            Task { @MainActor in
                if let shown = self.exportProgress { self.exportProgress = max(shown, progress) }
            }
        }
    }

    /// By what it is on disk: the photo may have been renamed since it was opened, and names can differ in case or go
    /// through links.
    private func isOriginal(_ destination: URL) -> Bool {
        guard case .file(let url) = id else { return false }
        guard let there = Self.identity(of: destination) else { return original == nil && destination.standardizedFileURL == url.standardizedFileURL }
        // Another app may also have saved the photo by putting a new file in its place.
        return [original, Self.identity(of: url)].contains { $0?.isEqual(there) == true }
    }

    private static func identity(of url: URL) -> (any NSObjectProtocol)? {
        // A new URL, as one that was asked before remembers its answer.
        let url = URL(filePath: url.resolvingSymlinksInPath().path(percentEncoded: false))
        return try? url.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier
    }

    // MARK: Words

    /// The system's reasons end in a period or don't.
    private nonisolated static func sentence(_ text: String) -> String { text.hasSuffix(".") ? text : text + "." }

    public nonisolated static func words(_ error: any Error) -> String {
        switch error {
        case DecodeError.unreadable: "This photo can't be opened. The file may be damaged."
        case DecodeError.unknownRAW: "macOS can't develop this RAW file. It may be from a camera it doesn't know yet, or damaged."
        case DecodeError.unsupported: "Retușor doesn't open this kind of file."
        case DecodeError.missing: "The photo isn't there anymore. It may have been moved or deleted."
        case DecodeError.tooLarge(let size):
            "This photo is \(size.width.formatted()) × \(size.height.formatted()) pixels. Retușor opens photos of up to \(SourceImage.largestSide.formatted()) pixels on a side."
        case PhotoLibraryError.gone: "This photo isn't in Apple Photos anymore, or isn't among those that Retușor may see."
        case PhotoLibraryError.offline: "This photo is in iCloud and can't be downloaded now. Try again when you're online."
        case PhotoLibraryError.noAccess: "Retușor may not see your photos. Allow it in System Settings, under Privacy & Security."
        case PhotoLibraryError.readOnly: "Apple Photos doesn't let this photo be changed. You can export it instead."
        case PhotoLibraryError.declined: "The photo wasn't saved."
        case PhotoLibraryError.changedElsewhere: "The photo was changed elsewhere in the meantime."
        case PhotoLibraryError.noSpace: "There isn't enough space left on the disk."
        case PhotoLibraryError.unavailable: "Apple Photos can't be reached. Quit Retușor and open it again."
        case PhotoLibraryError.failed(let reason): "Apple Photos says: \(sentence(reason))"
        case PhotoLibraryError.refused(let reason): reason
        case ExportError.isOriginal: "That's the photo itself, which Retușor never changes. Choose another name or folder."
        case ExportError.noPhoto: "The photo is being opened again. Try once more when it's there."
        case ExportError.busy: "Another photo is still being exported. Try again when it's done."
        case ExportError.exists: "There's already a file by that name."
        case ExportError.cannotWrite(let reason): "The file couldn't be written. \(reason)"
        case ExportError.noSpace: "There isn't enough space left on the disk."
        case ExportError.folderGone(let name): "The folder “\(name)” isn't there anymore."
        case DecodeError.failed(let reason): "This photo couldn't be read. \(sentence(reason))"
        case EditStoreError.newerFormat: "They were made with a newer version of Retușor."
        case EditStoreError.unreadable: "The file with its edits can't be read at the moment."
        case EngineError.allocation: "There isn't enough memory for this. Close other apps and try again."
        case EngineError.failed(let reason): "The graphics processor says: \(sentence(reason))"
        case EngineError.tooLarge(let width, let height): "\(width.formatted()) × \(height.formatted()) pixels are more than the graphics processor can hold."
        case is EngineError: "The graphics processor couldn't do it."
        default: error.localizedDescription
        }
    }
}

@MainActor private protocol WatchedPart: AnyObject {
    func update(from settings: EditSettings)
}

@MainActor @Observable private final class Watched<Value: Equatable>: WatchedPart {
    private(set) var value: Value
    @ObservationIgnored private let path: KeyPath<EditSettings, Value>

    init(_ path: KeyPath<EditSettings, Value>, in settings: EditSettings) {
        self.path = path
        value = settings[keyPath: path]
    }

    func update(from settings: EditSettings) {
        let new = settings[keyPath: path]
        if new != value { value = new }
    }
}
