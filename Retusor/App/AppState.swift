import AppKit
import Decode
import Editor
import Engine
import Export
import Library
import Retouch
import Subjects
import SwiftUI
import UniformTypeIdentifiers

enum PanelTab: String, CaseIterable, Identifiable {
    case edit = "Edit", masks = "Masks", film = "Film", crop = "Crop", retouch = "Retouch"
    var id: Self { self }
}

/// What's painted with on the photo.
enum HeldBrush: Equatable { case retouch(RetouchTool.Brush), mask(MaskTool.Brush) }

/// What the middle of the window shows.
enum CenterMode { case grid, photo }

/// The window's own state, and what menus, keys and dropped files do to the photo.
@Observable final class AppState {
    static let shared = AppState()

    let model: EditorModel
    let crop: CropTool
    let retouch: RetouchTool
    let masks: MaskTool
    let background: BackgroundTool
    /// Edits on their way from photo to photo.
    let transfer: EditTransfer
    let presets: PresetShelf
    let browser: PhotoBrowser
    let loader: ThumbnailLoader
    let folders: FolderAccess
    /// Made when it's first needed.
    var batch: Batch?
    /// While it runs. How far it is changes many times a second, which only what shows that should follow.
    var isBatching = false
    @ObservationIgnored var batchWork: Task<Batch.Outcome, Never>?
    private let edited: EditedThumbnails
    private(set) var mode = CenterMode.grid {
        // What was said of others would seem to be about the photo that's opened.
        didSet { if mode == .photo, oldValue == .grid, message?.isOfGrid == true { message = nil } }
    }
    var showsSidebar = AppState.isShown("sidebar") {
        didSet {
            Self.keep(showsSidebar, "sidebar")
            if !showsSidebar { stopTrying() }
        }
    }
    var showsFilmstrip = AppState.isShown("filmstrip") { didSet { Self.keep(showsFilmstrip, "filmstrip") } }
    /// The window with the photo. Settings can be the main one too, and the keys and questions about a photo aren't for that.
    @ObservationIgnored weak var window: NSWindow?
    /// When the arrows were last used, to know whether photos are only being passed by.
    @ObservationIgnored private var lastStep = ContinuousClock.now - .seconds(10)
    var tab = PanelTab.edit {
        didSet {
            guard tab != oldValue else { return }
            picksWhite = false
            if oldValue == .edit || oldValue == .film { beforeMasks = oldValue }
            if oldValue != .crop, oldValue != .retouch { beforeTool = oldValue }
            if tab == .crop { crop.open() } else { crop.close() }
            if tab == .retouch { retouch.open() } else { retouch.close() }
            if tab == .masks { masks.open() } else { masks.close() }
            if tab != .edit, tab != .film { showsPanel = true }
        }
    }
    /// Where Crop or Retouch was opened from, to go back to.
    @ObservationIgnored private var beforeTool = PanelTab.edit
    /// The same for Masks, which Crop and Retouch go back to as well.
    @ObservationIgnored private var beforeMasks = PanelTab.edit
    let thumbnails = FilmThumbnails()
    let presetThumbnails = PresetThumbnails()
    /// The next click on the photo picks what should be gray.
    var picksWhite = false
    /// What the person chose. Whether there's a place for it is `hasPanel`.
    var showsPanel = AppState.isShown("panel") {
        didSet {
            Self.keep(showsPanel, "panel")
            if !showsPanel { stopTrying() }
        }
    }
    var photoOnly = false { didSet { if photoOnly { stopTrying() } } }
    /// From one photo to the next the panel stays. Before the first it waits: a photo that fails at once would leave it
    /// open.
    var staysOpen = false
    /// Whether there's something to edit, and more than only the photo is shown.
    var hasPanel: Bool { mode == .photo && !photoOnly && (model.phase == .ready || (model.phase == .loading && staysOpen)) }
    /// Also from the menu, with the panel hidden: it says what was found, and asks whom to take.
    func showMasks() { (tab, photoOnly, showsPanel) = (.masks, false, true) }
    var picksFromPhotos = false
    /// A photo picked from Photos is on its way, maybe from iCloud.
    private(set) var isCopying = false
    /// Goes up with every photo asked for, so that a slow copy knows it's no longer wanted.
    @ObservationIgnored private var request = 0
    /// Goes up with every list asked for.
    @ObservationIgnored private var listRequest = 0
    /// The thumbnail that's shown first of a photo that's opening.
    @ObservationIgnored private var firstLook: ThumbnailLoader.Request?
    /// The photo that was asked for last, until it's open or can't be.
    @ObservationIgnored private(set) var wanted: PhotoID?
    /// The space bar is down: a drag moves the photo, whatever tool is active.
    var isHandHeld = false
    /// The photo that was asked for, also when it couldn't be opened.
    private var asked: PhotoID?
    /// The one the center is about: open, on its way, or failed.
    var centered: PhotoID? { model.openID ?? asked }
    /// Whether there are other photos to go to from there.
    var hasNeighbors: Bool { hasNeighbor(-1) || hasNeighbor(1) }
    func hasNeighbor(_ offset: Int) -> Bool { centered.flatMap { browser.neighbor(of: $0, by: offset) } != nil }
    /// Whether that's one from the library, also when it couldn't be opened.
    var isFromLibrary: Bool { if case .photos = centered { true } else { false } }
    /// Whether commands may change the photo: it's on screen, and nothing is asked over it. In the grid the last one stays
    /// open, unseen.
    var canEdit: Bool { mode == .photo && model.phase == .ready && !hasSheet }
    /// The one a command about a photo is for.
    var shownPhoto: PhotoID? { mode == .photo ? centered : browser.current }
    /// Something is asked over the window, which waits for it.
    var hasSheet: Bool { exports || batchRequest != nil || picksFromPhotos || copies != nil || presetSheet != nil || isAsking || panels > 0 }
    var copies: CopyRequest?
    var batchRequest: BatchRequest?
    /// Where many photos were exported to last, as long as it can be reached.
    var exportFolder: URL?
    var presetSheet: PresetSheet.Purpose?
    /// The preset under the pointer, and what's about to be shown because of it.
    @ObservationIgnored var pointedAt: UUID?
    @ObservationIgnored var pointing: Task<Void, Never>?
    var message: Message?
    /// What came of many photos. It stays until it's closed, whatever else is said: it comes when the person may be looking
    /// elsewhere, and nothing else tells which photos were left.
    var batchMessage: Message?
    /// The keyboard is in a text field, whose own undo comes first.
    private(set) var isTyping = false
    func noteTyping(_ window: NSWindow?) {
        let isTyping = window?.firstResponder is NSText
        if isTyping != self.isTyping { self.isTyping = isTyping }
    }
    /// A question about the open photo waits for its answer.
    private var isAsking = false
    /// The system's windows for files that are open. They have a process of their own, and keys told to a menu would be taken
    /// from what's typed there.
    private var panels = 0
    func whileAsking<Answer>(_ ask: () async -> Answer) async -> Answer {
        panels += 1
        defer { panels -= 1 }
        return await ask()
    }
    /// Thumbnails wait for that. Behind the grid it may take as long as it likes.
    var isOpeningPhoto: Bool { mode == .photo && model.phase == .loading }
    var exports = false { didSet { if exports, !oldValue { finishTyping() } } }
    /// As they were for the last file, also after the app was closed.
    var exportOptions = AppState.savedExportOptions {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(exportOptions), forKey: Self.exportOptionsKey) }
    }
    /// The name in the title bar. A photo from Photos has a cached copy with a name of no use to anyone.
    private(set) var title = "Retușor"

    @ObservationIgnored private let photos: PhotosCache

    private init() {
        let files = FileManager.default
        let support = URL.applicationSupportDirectory.appending(path: "Retusor", directoryHint: .isDirectory)
        photos = PhotosCache(folder: URL.cachesDirectory.appending(path: "Photos", directoryHint: .isDirectory))
        do {
            guard let device = MTLCreateSystemDefaultDevice() else { throw CocoaError(.featureUnsupported) }
            try files.createDirectory(at: support, withIntermediateDirectories: true)
            let renderer = try Renderer(device: device), retoucher = try Retoucher(device: device)
            let store = EditStore(appData: support.appending(path: "Edits", directoryHint: .isDirectory)), folders = FolderAccess(storage: support.appending(path: "Folders.plist"))
            self.folders = folders
            let library = ApplePhotos(), copies = URL.cachesDirectory.appending(path: "OpenPhotos", directoryHint: .isDirectory)
            let thumbnails = ThumbnailCache(folder: URL.cachesDirectory.appending(path: "Thumbnails", directoryHint: .isDirectory))
            model = EditorModel(renderer: renderer, decoder: PhotoDecoder(device: device), store: store, exporter: PhotoExporter(renderer: renderer, device: device, retoucher: retoucher), folders: folders,
                                library: library, copies: copies)
            crop = CropTool(model: model)
            retouch = RetouchTool(model: model)
            let finder = SubjectFinder()
            masks = MaskTool(model: model, finder: finder)
            background = BackgroundTool(model: model, finder: finder)
            transfer = EditTransfer(model: model)
            presets = PresetShelf(store: PresetStore(folder: support.appending(path: "Presets", directoryHint: .isDirectory)))
            if let brush = Self.saved(RetouchTool.Brush.self, Self.brushKey) { retouch.brush = brush }
            retouch.keep = { UserDefaults.standard.set(try? JSONEncoder().encode($0), forKey: Self.brushKey) }
            if let brush = Self.saved(MaskTool.Brush.self, Self.maskBrushKey) { masks.brush = brush }
            masks.keep = { UserDefaults.standard.set(try? JSONEncoder().encode($0), forKey: Self.maskBrushKey) }
            browser = PhotoBrowser(folders: folders, lister: FolderLister(cache: URL.cachesDirectory.appending(path: "Headers", directoryHint: .isDirectory)), store: store,
                                   storage: support.appending(path: "Browser.json"), library: library)
            loader = ThumbnailLoader(cache: thumbnails, store: store, library: library)
            edited = EditedThumbnails(renderer: try Renderer(device: device), decoder: PhotoDecoder(device: device), retoucher: retoucher)
            loader.draft = { [edited] item, picture in await edited.draft(picture, of: item, from: store) }
            loader.edited = { [edited] item in
                guard case .file(let url) = item.id else { return nil }
                return await edited.picture(of: url, from: store)
            }
            loader.isHDR = { [edited] item in await edited.isHDR(item, from: store) }
            thumbnails.trim()
            // The last run's.
            for old in [copies, Self.batchCopies] { try? files.removeItem(at: old) }
            browser.folderMoved = { [model, transfer, weak self] old, new in
                transfer.folderMoved(from: old, to: new)
                self?.batch?.folderMoved(from: old, to: new)
                Task { await model.folderMoved(from: old, to: new) }
            }
            transfer.isPhotoShown = { [weak self] in self?.mode == .photo }
            Task { if let notice = await presets.start() { say(notice) } }
        } catch {
            let alert = NSAlert()
            alert.messageText = "Retușor can't start on this Mac."
            alert.informativeText = error.localizedDescription
            alert.runModal()
            exit(1)
        }
    }

    // MARK: Browsing

    func show(_ source: BrowserSource) {
        listRequest += 1
        let request = listRequest
        Task {
            if mode == .photo { await leavePhoto() }
            // Another was clicked while the edits were written.
            guard request == listRequest else { return }
            await browser.show(source)
        }
    }

    /// From the grid or the filmstrip.
    func open(_ item: PhotoItem) {
        browser.select(item.id)
        // Not if another one is on its way, or if this is what the system's picker gave and the library can give more by now.
        let isPickedCopy = if case .photos = item.id { model.libraryPhoto == nil && mayAskLibrary } else { false }
        if model.openID == item.id, model.phase == .ready, wanted == nil || wanted == item.id, !isPickedCopy {
            // Whatever else was on its way.
            request += 1
            (isCopying, wanted) = (false, nil)
            mode = .photo
        } else {
            openPhoto(item.id, first: thumbnail(of: item))
        }
    }

    /// What there is, and a better one once it's there.
    private func thumbnail(of item: PhotoItem) -> ThumbnailPicture? {
        let picture = loader.picture(item)
        // That of a photo only passed by is for nobody.
        firstLook?.cancel()
        firstLook = picture?.isDraft ?? true ? loader.load(item) { [model] in model.show($0, of: item.id) } : nil
        return picture
    }

    func step(by offset: Int) {
        guard mode == .photo, !hasSheet, tab != .crop, let item = browser.step(by: offset, from: centered) else { return }
        let now = ContinuousClock.now, isPassing = now - lastStep < .milliseconds(300)
        lastStep = now
        openPhoto(item.id, first: thumbnail(of: item), after: isPassing ? .milliseconds(150) : .zero)
    }

    /// To the grid. The photo stays open behind it.
    func goBack() { Task { await leavePhoto() } }

    private func leavePhoto() async {
        finishTyping()
        leaveTools()
        background.cancel()
        // The brush is put down. From photo to photo it stays in hand.
        if tab == .retouch || tab == .masks { leaveTool() }
        photoOnly = false
        isHandHeld = false
        mode = .grid
        let left = model.changedPicture()
        await model.flush()
        if let left { await showEdits(left) }
    }

    /// In the grid and the filmstrip, of a photo that was just edited.
    private func showEdits(_ left: (id: PhotoID, photo: DecodedPhoto?, document: EditDocument)) async {
        await browser.editsChanged(left.id)
        // The JPEG of a RAW pair is found as well, and the pair's thumbnail is the RAW's.
        guard let item = browser.list.index(of: left.id).map({ browser.list[$0] }), item.id == left.id else { return }
        await loader.replace(item) {
            guard let photo = left.photo else { return nil }
            return await edited.picture(photo, left.document)
        }
    }

    /// After edits were left behind: what it looks like now has to be found out.
    private func showAnew(_ id: PhotoID) async {
        await browser.editsChanged(id)
        loader.forget(id)
    }

    private var mayAskLibrary: Bool { browser.access == .allowed || browser.access == .limited }

    /// The system asks. A photo that's open from its picker is then opened from the library.
    func allowPhotos() {
        Task {
            await browser.allowAccess()
            reopenPicked()
        }
    }

    private func reopenPicked() {
        guard mode == .photo, mayAskLibrary, model.libraryPhoto == nil, case .photos(let name) = model.openID, !name.hasPrefix(EditorModel.unnamed), let id = model.openID else { return }
        openPhoto(id)
    }

    func openPrivacySettings() { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Photos")!) }

    /// The button beside a notice.
    func perform(_ action: EditorModel.NoticeAction) {
        switch action {
        case .saveAsNewPhoto: Task { await model.saveAsNewPhoto() }
        case .allowAccess:
            if browser.access == .notAsked { allowPhotos() } else if mayAskLibrary { reopenPicked() } else { openPrivacySettings() }
        }
    }

    // MARK: Saving to Apple Photos

    func saveToPhotos() {
        finishTyping()
        guard canEdit else { return }
        if model.needsAccessToSave { return model.askForAccessToSave() }
        guard model.canSaveToPhotos else { return }
        Task {
            switch model.saveWarning {
            case .joins:
                guard await confirm("Save over the edits made in Photos?", "They become part of the picture and can't be adjusted in Photos anymore. Revert to Original there still brings back the photo as it was taken.", "Save") else { return }
            case .replaces:
                guard await confirm("Replace the edits made in Photos?", "You started from the original, so the photo is saved without them. Revert to Original in Photos still brings back the photo as it was taken.", "Replace") else { return }
            case nil: break
            }
            let left = model.changedPicture()
            let id = model.openID, isClear = model.isClear, isLive = model.libraryPhoto?.isLive == true
            await model.saveToPhotos()
            // Not when it didn't work, or when another photo is open by now.
            if isClear, model.openID == id, !model.hasUnsavedEdits {
                say(isLive && background.isRemoved ? "Photos shows the photo on white. The video of this Live Photo keeps its background." : "Photos shows the photo on white. Export it as PNG or TIFF to keep it clear.")
            }
            if let left { await showEdits(left) }
        }
    }

    func startFromOriginal() {
        guard canEdit, model.canStartFromOriginal else { return }
        Task {
            if model.hasUnsavedEdits {
                guard await confirm("Start over from the original?", "Your edits that aren't in Apple Photos yet are lost.", "Start Over", isDestructive: true) else { return }
            }
            let id = model.openID
            await model.startFromOriginal()
            if let id { await showAnew(id) }
        }
    }

    /// A yes is only for the photo it was asked about.
    func confirm(_ question: String, _ consequence: String, _ yes: String, isDestructive: Bool = false) async -> Bool {
        let photo = model.openID
        isAsking = true
        defer { isAsking = false }
        let alert = NSAlert()
        alert.messageText = question
        alert.informativeText = consequence
        alert.addButton(withTitle: yes).hasDestructiveAction = isDestructive
        alert.addButton(withTitle: "Cancel")
        let answer = if let window { await alert.beginSheetModal(for: window) } else { alert.runModal() }
        return answer == .alertFirstButtonReturn && model.openID == photo
    }

    /// The person has said which edits of a photo are to stay.
    func choose(mine: Bool) {
        Task {
            if mine { await model.keepMine() } else { await model.useLibraryVersion() }
            if let id = model.openID { await showAnew(id) }
        }
    }

    private func tell(_ problem: String?) { if let problem { say(problem) } }

    func addFolderPanel() { chooseFolder("Choose folders with photos.", "Add", severalAtOnce: true) { [weak self] in await self?.add($0) } }

    private func add(_ folders: [URL]) async { for folder in folders { tell(await browser.addFolder(folder)) } }

    func locatePanel(_ folder: SavedFolder) {
        chooseFolder("Choose where “\(folder.name)” is now.", folder.state == .needsAccess ? "Allow" : "Choose", at: folder.url) { [weak self] in self?.tell(await self?.browser.locateFolder(folder.id, at: $0[0])) }
    }

    func remove(_ folder: SavedFolder) { Task { await browser.removeFolder(folder.id) } }

    private func chooseFolder(_ message: String, _ prompt: String, at place: URL? = nil, severalAtOnce: Bool = false, _ then: @escaping ([URL]) async -> Void) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = severalAtOnce
        panel.directoryURL = place
        panel.message = message
        panel.prompt = prompt
        Task {
            guard await whileAsking({ await panel.begin() }) == .OK, !panel.urls.isEmpty else { return }
            if mode == .photo { await leavePhoto() }
            await then(panel.urls)
        }
    }

    // MARK: Opening

    func openPanel() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = PhotoTypes.all
        Task {
            guard await whileAsking({ await panel.begin() }) == .OK, let url = panel.url else { return }
            open([url])
        }
    }

    /// From Finder, a drop or the Open window: folders go into the sidebar, and of photos the first is opened.
    func open(_ urls: [URL]) {
        let folders = urls.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }, photos = urls.filter { !folders.contains($0) }
        Task {
            if !folders.isEmpty {
                if mode == .photo { await leavePhoto() }
                await add(folders)
            }
            guard let photo = photos.first else { return }
            openPhoto(.file(photo))
            if photos.count > 1 { say("Retușor opens one photo at a time. To see several, add their folder.") }
        }
    }

    private func openPhoto(_ id: PhotoID, first: ThumbnailPicture? = nil, after pause: Duration = .zero) {
        finishTyping()
        request += 1
        let request = request
        isCopying = false
        mode = .photo
        (wanted, asked) = (id, id)
        Task {
            defer { if request == self.request { wanted = nil } }
            let left = model.changedPicture()
            leaveTools()
            switch id {
            case .file(let url):
                title = url.lastPathComponent
                await model.open(url, as: id, first: first, after: pause)
            case .photos(let name):
                title = ""
                await model.open(library: name, first: first, after: pause)
            }
            if request == self.request { wanted = nil }
            if let left { Task { await showEdits(left) } }
            // It has no name that anyone would know.
            if case .photos = id, case .failed = model.phase, request == self.request { title = "Photo" }
            // Passed by for another one.
            guard model.openID == id else { return }
            if case .photos = id { title = model.libraryName ?? "Photo" }
            guard case .file(let url) = id else { return }
            // Going through a folder would leave nothing else in that menu.
            if first == nil { noteRecent(url) }
            // Back in the grid, or on to another photo, while this one was opening: nothing may pull the person back.
            var isWanted: Bool { mode == .photo && request == self.request && model.openID == id }
            guard isWanted else { return }
            await askForFolder()
            // The other photos in the folder, if it's open to the app.
            let folder = url.deletingLastPathComponent()
            if browser.list.index(of: id) == nil, await model.mayUse(folder), isWanted { await browser.show(.folder(folder)) }
            if isWanted { browser.select(id) }
        }
    }

    /// `item` is what the system's photo picker handed over.
    func open(_ item: PickedPhoto) {
        finishTyping()
        request += 1
        let request = request
        isCopying = true
        wanted = nil
        Task {
            // Asked for by its name, the library gives more than the picker does. The picker also has those the app may not see.
            if !item.identifier.hasPrefix(EditorModel.unnamed), await model.isInReach(item.identifier) {
                if request == self.request { openPhoto(.photos(item.identifier)) }
                return
            }
            do {
                let copy = try await photos.copy(item)
                guard request == self.request else { return }
                isCopying = false
                let left = model.changedPicture()
                leaveTools()
                title = item.name
                mode = .photo
                asked = .photos(item.identifier)
                await model.open(copy, as: .photos(item.identifier))
                if let left { await showEdits(left) }
            } catch {
                guard request == self.request else { return }
                isCopying = false
                model.notice = "The photo couldn't be copied from Photos. \(EditorModel.words(error))"
            }
        }
    }

    /// The files a command shows: of the photo on screen, or of those selected in the grid.
    var shownFiles: [URL] {
        let ids = mode == .photo ? [centered].compactMap(\.self) : browser.selection.filter { $0 < browser.list.count }.map { browser.list[$0].id }
        return ids.compactMap { if case .file(let url) = $0 { url } else { nil } }
    }

    private(set) var recents = NSDocumentController.shared.recentDocumentURLs
    private func noteRecent(_ url: URL) {
        NSDocumentController.shared.noteNewRecentDocumentURL(url)
        recents = NSDocumentController.shared.recentDocumentURLs
    }
    func clearRecents() {
        NSDocumentController.shared.clearRecentDocuments(nil)
        recents = []
    }

    /// A number that's being typed is for the photo that's open now.
    func finishTyping() { window?.makeFirstResponder(nil) }

    private func leaveTools() {
        // Film stays open from one photo to the next, as Edit does.
        if tab == .crop { leaveTool() }
        stopTrying()
        picksWhite = false
        exports = false
        // It's about the photo that's left.
        if case .save = presetSheet { presetSheet = nil }
        model.showsOriginal = false
    }

    /// Offers once per folder to keep edits beside its photos.
    private func askForFolder() async {
        guard model.phase == .ready, let folder = await model.folderToAskFor() else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.directoryURL = folder
        panel.message = "Retușor keeps edits in a small file beside each photo. To allow that, choose “\(folder.lastPathComponent)” or a folder it's in.\nWithout it, edits are stored inside Retușor."
        panel.prompt = "Allow"
        // Not run modally: from here that would hold up everything else on the main actor, drawing included.
        let answer = await whileAsking { if let window { await panel.beginSheetModal(for: window) } else { await panel.begin() } }
        guard answer == .OK, let chosen = panel.url else { return }
        await model.folderWasOpened(chosen)
    }

    // MARK: Exporting

    /// The file that's being written. It goes on when another photo is opened, and before quitting it's waited for.
    @ObservationIgnored private var writing: Task<String?, Never>?
    /// While it's written, and while its place is being chosen.
    private(set) var isWriting = false
    /// Why the last one wasn't, for the sheet.
    var exportProblem: String?

    func export() {
        guard !isWriting else { return }
        (exportProblem, isWriting) = (nil, true)
        let visit = model.visit
        writing = Task {
            defer { (writing, isWriting) = (nil, false) }
            guard let destination = await askWhereToExport() else { return nil }
            // The name was for the photo that was open then.
            guard visit == model.visit else {
                exportProblem = "The photo was opened again in the meantime, as it was changed elsewhere. Look at it and try once more."
                return exportProblem
            }
            do {
                // The system has already asked about replacing a file.
                try await model.export(exportOptions, to: destination, replacing: true)
                // The sheet may be another photo's by now.
                if visit == model.visit, exports { exports = false } else { say("“\(destination.lastPathComponent)” was exported.") }
            } catch is CancellationError {
                // Back to the choices, with nothing written.
            } catch {
                // Closed by another photo, the sheet can't say it.
                let problem = EditorModel.words(error)
                if visit == model.visit, exports { exportProblem = problem } else { say("The photo couldn't be exported. \(problem)") }
                return problem
            }
            return nil
        }
    }

    func cancelExport() { writing?.cancel() }
    /// The one that's being written. Its value is what went wrong. While its place is being chosen, there's none.
    var exportUnderWay: Task<String?, Never>? { model.exportProgress != nil ? writing : nil }

    private static let exportOptionsKey = "exportOptions"
    private static var savedExportOptions: ExportOptions {
        UserDefaults.standard.data(forKey: exportOptionsKey).flatMap { try? JSONDecoder().decode(ExportOptions.self, from: $0) } ?? ExportOptions()
    }

    /// Beside the photo, unless another folder is chosen.
    func askWhereToExport() async -> URL? {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [exportOptions.format.type]
        panel.nameFieldStringValue = exportOptions.fileName(for: title)
        // A photo from Photos lies in a cache of ours, which is no place for a file.
        if model.isFromFile, let url = model.url { panel.directoryURL = url.deletingLastPathComponent() }
        let answer = if let window = NSApp.keyWindow { await panel.beginSheetModal(for: window) } else { await panel.begin() }
        return answer == .OK ? panel.url : nil
    }

    // MARK: What stays from launch to launch

    private static func isShown(_ part: String) -> Bool { UserDefaults.standard.object(forKey: "shows.\(part)") as? Bool ?? true }
    private static func keep(_ isShown: Bool, _ part: String) { UserDefaults.standard.set(isShown, forKey: "shows.\(part)") }

    // MARK: Keys

    /// Whether the key was one of the canvas's own.
    func press(_ key: CanvasKey, isDown: Bool) -> Bool {
        // A held key is let go of whatever has happened since.
        if !isDown, key == .original || key == .hand {
            if key == .original { model.showsOriginal = false } else { isHandHeld = false }
            return true
        }
        guard mode == .photo, !hasSheet else { return false }
        // Also while a photo is opening, or if it can't be.
        if key == .previous || key == .next {
            guard tab != .crop, hasNeighbors else { return false }
            if isDown { step(by: key == .next ? 1 : -1) }
            return true
        }
        guard model.phase == .ready else {
            guard key == .cancel else { return false }
            if isDown { goBack() }
            return true
        }
        switch key {
        case .original:
            model.showsOriginal = isDown
        case .photoOnly:
            if isDown { photoOnly.toggle() }
        case .crop:
            if isDown { if tab == .crop { leaveTool() } else { tab = .crop } }
        case .retouch:
            if isDown { if tab == .retouch { leaveTool() } else { tab = .retouch } }
        case .masks:
            if isDown { if tab == .masks { leaveTool() } else { tab = .masks } }
        case .smaller, .larger, .softer, .harder:
            guard heldBrush != nil else { return false }
            if isDown, !isPainting { changeBrush(key) }
        case .eraser:
            guard tab == .masks, heldBrush != nil else { return false }
            if isDown, !isPainting { masks.brush.isErasing.toggle() }
        case .wash:
            guard tab == .masks, masks.selected != nil else { return false }
            if isDown { masks.showsMask.toggle() }
        case .marks:
            guard tab == .retouch else { return false }
            if isDown { retouch.showsMarks.toggle() }
        case .delete:
            guard tab == .retouch ? retouch.selected != nil : tab == .masks && masks.selected != nil else { return false }
            if isDown { if tab == .masks { masks.deleteSelected() } else { retouch.deleteSelected() } }
        case .previousStroke, .nextStroke:
            guard tab == .retouch else { return false }
            if isDown { retouch.step(by: key == .nextStroke ? 1 : -1) }
        case .finish:
            guard tab == .crop || tab == .retouch else { return false }
            if isDown { leaveTool() }
        case .cancel:
            if isDown {
                if picksWhite {
                    picksWhite = false
                } else if tab == .crop {
                    if crop.drawsGuides { crop.drawsGuides = false } else { cancelCrop() }
                } else if tab == .retouch {
                    // One thing at a time: the stroke under the pointer, the selection, the tool.
                    if retouch.cancelStroke() {} else if retouch.selected != nil { retouch.deselect() } else { leaveTool() }
                } else if tab == .masks {
                    if masks.cancel() {} else if masks.selected != nil { masks.selected = nil } else { leaveTool() }
                } else if photoOnly {
                    photoOnly = false
                } else {
                    goBack()
                }
            }
        case .hand:
            isHandHeld = isDown
        case .previous, .next:
            return false
        }
        return true
    }

    /// Closes the tab with the crop as it was when it was opened.
    func cancelCrop() {
        crop.cancel()
        leaveTool()
    }

    func leaveTool() { tab = tab == .masks ? beforeMasks : beforeTool }

    func changeBrush(_ key: CanvasKey) {
        func size(_ now: Double) -> Double { SliderScale.logarithmic.stepped(now, up: key == .larger, in: RetouchTool.Brush.sizes, step: 1) }
        func hardness(_ now: Double) -> Double { SliderScale.linear.stepped(now, up: key == .harder, in: 0...100, step: 5) }
        switch key {
        case .smaller, .larger: if tab == .masks { masks.brush.size = size(masks.brush.size) } else { retouch.brush.size = size(retouch.brush.size) }
        case .softer, .harder: if tab == .masks { masks.brush.hardness = hardness(masks.brush.hardness) } else { retouch.brush.hardness = hardness(retouch.brush.hardness) }
        default: break
        }
    }

    /// The mouse button went down on the photo at a place of the canvas, in the screen's own pixels. Whether it was for
    /// a tool.
    func press(at place: CGPoint, reach: Double, shift: Bool, option: Bool) -> Bool {
        switch tab {
        case .crop: crop.press(at: place, reach: reach)
        case .retouch: retouch.press(at: place, reach: reach, isStraight: shift)
        case .masks: masks.press(at: place, reach: reach, isStraight: shift, swapsBrush: option)
        case .edit, .film: pickWhite(at: place)
        }
    }

    func drag(to place: CGPoint, shift: Bool, option: Bool) {
        switch tab {
        case .crop: crop.drag(to: place, symmetric: option, keepsShape: shift)
        case .retouch: retouch.drag(to: place, isStraight: shift)
        case .masks: masks.drag(to: place, isStraight: shift)
        case .edit, .film: break
        }
    }

    func release() {
        switch tab {
        case .crop: crop.release()
        case .retouch: retouch.release()
        case .masks: masks.release()
        case .edit, .film: break
        }
    }

    // MARK: The brush

    private static let brushKey = "brush", maskBrushKey = "maskBrush"
    /// As it was left, also after the app was closed.
    private static func saved<Brush: Decodable>(_ type: Brush.Type, _ key: String) -> Brush? { UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(type, from: $0) } }

    /// Nil while there's nothing to paint with.
    var heldBrush: HeldBrush? {
        guard mode == .photo, model.phase == .ready, !model.isReadOnly else { return nil }
        return tab == .retouch ? .retouch(retouch.brush) : tab == .masks && masks.selected != nil ? .mask(masks.brush) : nil
    }

    /// A stroke is being painted, or a handle dragged.
    var isPainting: Bool { tab == .retouch ? retouch.isPainting : tab == .masks && masks.isPainting }

    /// The pointer moved over the photo without a press. Nil when it left.
    func hover(at place: CGPoint?, reach: Double) { if tab == .masks { masks.hover(at: place, reach: reach) } else { retouch.hover(at: place, reach: reach) } }

    /// What the brush would cover there. Nil over something that a click would take instead.
    func brushOutline(at place: CGPoint) -> (edge: [CGPoint], core: [CGPoint])? {
        switch heldBrush {
        case .retouch: retouch.hovered == nil ? retouch.outline(at: place) : nil
        case .mask: masks.hovered == nil ? masks.outline(at: place) : nil
        case nil: nil
        }
    }

    private func pickWhite(at place: CGPoint) -> Bool {
        guard picksWhite, model.phase == .ready else { return false }
        let point = model.viewport.outputPoint(place, canvas: model.canvasSize, output: model.pictureSize), size = model.pictureSize
        guard point.x >= 0, point.y >= 0, point.x < Double(size.width), point.y < Double(size.height) else { return true }
        picksWhite = false
        Task { await model.pickWhite(at: point) }
        return true
    }

    var isLargest: Bool { model.viewport.scale(canvas: model.canvasSize, output: model.pictureSize) >= Viewport.largest }

    func zoom(by factor: Double) {
        let canvas = model.canvasSize
        model.viewport.magnify(by: factor, at: CGPoint(x: Double(canvas.width) / 2, y: Double(canvas.height) / 2), canvas: canvas, output: model.pictureSize)
    }
}
