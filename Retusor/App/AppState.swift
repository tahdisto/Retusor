import AppKit
import Decode
import Editor
import Engine
import Export
import Library
import SwiftUI
import UniformTypeIdentifiers

enum PanelTab: String, CaseIterable, Identifiable {
    case edit = "Edit", film = "Film", crop = "Crop"
    var id: Self { self }
}

/// The window's own state, and what menus, keys and dropped files do to the photo.
@Observable final class AppState {
    static let shared = AppState()

    let model: EditorModel
    let crop: CropTool
    var tab = PanelTab.edit {
        didSet {
            guard tab != oldValue else { return }
            picksWhite = false
            if tab == .crop {
                beforeCrop = oldValue
                crop.open()
                showsPanel = true
            } else {
                crop.close()
            }
        }
    }
    /// Where Crop was opened from, to go back to.
    @ObservationIgnored private var beforeCrop = PanelTab.edit
    let thumbnails = FilmThumbnails()
    /// The next click on the photo picks what should be gray.
    var picksWhite = false
    /// What the person chose. Whether there's a place for it is `hasPanel`.
    var showsPanel = true
    var photoOnly = false
    /// From one photo to the next the panel stays. Before the first it waits: a photo that fails at once would leave it
    /// open.
    var staysOpen = false
    /// Whether there's something to edit, and more than only the photo is shown.
    var hasPanel: Bool { !photoOnly && (model.phase == .ready || (model.phase == .loading && staysOpen)) }
    var picksFromPhotos = false
    /// A photo picked from Photos is on its way, maybe from iCloud.
    private(set) var isCopying = false
    /// Goes up with every photo asked for, so that a slow copy knows it's no longer wanted.
    @ObservationIgnored private var request = 0
    /// The space bar is down: a drag moves the photo, whatever tool is active.
    var isHandHeld = false
    /// Something is asked over the window, which waits for it.
    var hasSheet: Bool { exports || picksFromPhotos }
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
            let renderer = try Renderer(device: device)
            model = EditorModel(renderer: renderer, decoder: PhotoDecoder(device: device), store: EditStore(appData: support.appending(path: "Edits", directoryHint: .isDirectory)),
                                exporter: PhotoExporter(renderer: renderer, device: device), folders: FolderAccess(storage: support.appending(path: "Folders.plist")))
            crop = CropTool(model: model)
        } catch {
            let alert = NSAlert()
            alert.messageText = "Retușor can't start on this Mac."
            alert.informativeText = error.localizedDescription
            alert.runModal()
            exit(1)
        }
    }

    // MARK: Opening

    static let photoTypes: [UTType] = [.heic, .heif, .jpeg, .png, .tiff, .webP, .rawImage]

    func openPanel() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = Self.photoTypes
        Task {
            guard await panel.begin() == .OK, let url = panel.url else { return }
            open(url)
        }
    }

    func open(_ url: URL) {
        finishTyping()
        request += 1
        isCopying = false
        Task {
            title = url.lastPathComponent
            NSDocumentController.shared.noteNewRecentDocumentURL(url)
            leaveTools()
            await model.open(url, as: .file(url))
            await askForFolder()
        }
    }

    /// `item` is what the system's photo picker handed over.
    func open(_ item: PickedPhoto) {
        finishTyping()
        request += 1
        let request = request
        isCopying = true
        Task {
            do {
                let copy = try await photos.copy(item)
                guard request == self.request else { return }
                isCopying = false
                leaveTools()
                title = item.name
                await model.open(copy, as: .photos(item.identifier))
            } catch {
                guard request == self.request else { return }
                isCopying = false
                model.notice = "The photo couldn't be copied from Photos. \(error.localizedDescription)"
            }
        }
    }

    /// A number that's being typed is for the photo that's open now.
    func finishTyping() { NSApp.mainWindow?.makeFirstResponder(nil) }

    private func leaveTools() {
        // Film stays open from one photo to the next, as Edit does.
        if tab == .crop { leaveCrop() }
        picksWhite = false
        exports = false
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
        let answer = if let window = NSApp.mainWindow { await panel.beginSheetModal(for: window) } else { await panel.begin() }
        guard answer == .OK, let chosen = panel.url else { return }
        await model.folderWasOpened(chosen)
    }

    // MARK: Exporting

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

    // MARK: Keys

    /// Whether the key was one of the canvas's own.
    func press(_ key: CanvasKey, isDown: Bool) -> Bool {
        // A held key is let go of whatever has happened since.
        if !isDown, key == .original || key == .hand {
            if key == .original { model.showsOriginal = false } else { isHandHeld = false }
            return true
        }
        guard model.phase == .ready else { return false }
        switch key {
        case .original:
            model.showsOriginal = isDown
        case .photoOnly:
            if isDown { photoOnly.toggle() }
        case .crop:
            if isDown { if tab == .crop { leaveCrop() } else { tab = .crop } }
        case .finish:
            guard tab == .crop else { return false }
            if isDown { leaveCrop() }
        case .cancel:
            guard picksWhite || tab == .crop || photoOnly else { return false }
            if isDown {
                if picksWhite {
                    picksWhite = false
                } else if tab == .crop {
                    if crop.drawsGuides { crop.drawsGuides = false } else { cancelCrop() }
                } else {
                    photoOnly = false
                }
            }
        case .hand:
            isHandHeld = isDown
        }
        return true
    }

    /// Closes the tab with the crop as it was when it was opened.
    func cancelCrop() {
        crop.cancel()
        leaveCrop()
    }

    func leaveCrop() { tab = beforeCrop }

    /// The mouse button went down on the photo at a place of the canvas, in the screen's own pixels. Whether it was for
    /// a tool.
    func press(at place: CGPoint, reach: Double) -> Bool {
        tab == .crop ? crop.press(at: place, reach: reach) : pickWhite(at: place)
    }

    private func pickWhite(at place: CGPoint) -> Bool {
        guard picksWhite, model.phase == .ready else { return false }
        let point = model.viewport.outputPoint(place, canvas: model.canvasSize, output: model.pictureSize), size = model.pictureSize
        guard point.x >= 0, point.y >= 0, point.x < Double(size.width), point.y < Double(size.height) else { return true }
        picksWhite = false
        Task { await model.pickWhite(at: point) }
        return true
    }

    func zoom(by factor: Double) {
        let canvas = model.canvasSize
        model.viewport.magnify(by: factor, at: CGPoint(x: Double(canvas.width) / 2, y: Double(canvas.height) / 2), canvas: canvas, output: model.pictureSize)
    }
}
