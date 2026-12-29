import Editor
import Library
import SwiftUI
import UniformTypeIdentifiers

struct MainWindow: View {
    @Bindable var state: AppState
    let model: EditorModel
    @AppStorage(Hints.defaultsKey) private var showsHints = true
    @State private var isTargeted = false
    /// The photo has been opening long enough to say so.
    @State private var isSlow = false

    /// The panel as it is now. The system also reports it as closed when that was the app's doing, so what it says is taken
    /// as the person's choice only while the panel has a place.
    private var showsPanel: Binding<Bool> {
        let isShown = state.showsPanel && state.hasPanel
        return Binding(get: { isShown }, set: { if state.hasPanel, $0 != state.showsPanel { state.showsPanel = $0 } })
    }

    /// Asked anew each time: the system's button keeps the binding it was given first, and would go on hiding what's hidden.
    private var showsSidebar: Binding<NavigationSplitViewVisibility> {
        Binding(get: { state.showsSidebar && !state.photoOnly ? .all : .detailOnly }, set: { if !state.photoOnly, ($0 != .detailOnly) != state.showsSidebar { state.showsSidebar = $0 != .detailOnly } })
    }

    var body: some View {
        NavigationSplitView(columnVisibility: showsSidebar) {
            Sidebar(state: state, browser: state.browser)
                // Left there, it would keep the toolbar in place.
                .toolbar(removing: state.photoOnly ? .sidebarToggle : nil)
                .navigationSplitViewColumnWidth(min: 180, ideal: 220, max: 320)
        } detail: {
            detail
        }
        .transaction(value: state.photoOnly) { $0.disablesAnimations = true }
        .overlay { if isTargeted { Rectangle().strokeBorder(Color.accentColor, lineWidth: 3).allowsHitTesting(false) } }
        .onDrop(of: [.fileURL], isTargeted: $isTargeted) { providers in
            guard !providers.isEmpty, !state.hasSheet else { return false }
            Task {
                var urls: [URL] = []
                for provider in providers { if let url = await Self.url(provider) { urls.append(url) } }
                state.open(urls)
            }
            return true
        }
        .sheet(isPresented: $state.exports) { ExportSheet(state: state, model: model) }
        .sheet(item: $state.batchRequest) { BatchSheet(state: state, request: $0) }
        .sheet(item: $state.copies) { CopySheet(state: state, request: $0) }
        .sheet(item: $state.presetSheet) { PresetSheet(state: state, purpose: $0) }
        .sheet(isPresented: $state.picksFromPhotos) {
            PhotosPicker { photo in
                state.picksFromPhotos = false
                if let photo { state.open(photo) }
            }
            .frame(width: 900, height: 620)
        }
        .task { await state.browser.start() }
        .environment(\.showsHints, showsHints)
    }

    private static func url(_ provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { done in _ = provider.loadObject(ofClass: URL.self) { url, _ in done.resume(returning: url) } }
    }

    private var detail: some View {
        // Both stay, so that each is as it was when one comes back to it.
        ZStack {
            PhotoCanvas(state: state, model: model)
                .overlay(alignment: .bottom) { if state.mode == .photo, model.phase == .ready, !state.photoOnly, state.tab != .crop { ZoomControl(state: state, model: model) } }
                .safeAreaBar(edge: .bottom, spacing: 0) { if state.mode == .photo, state.showsFilmstrip, !state.photoOnly, state.hasNeighbors { Filmstrip(state: state, browser: state.browser) } }
                .allowsHitTesting(state.mode == .photo)
                .accessibilityHidden(state.mode != .photo)
            PhotoGrid(style: .grid, browser: state.browser, loader: state.loader, isShown: state.mode == .grid, selection: state.browser.selection, current: state.browser.current, edits: state) { state.open($0) }
                .ignoresSafeArea(edges: .vertical)
                .allowsHitTesting(state.mode == .grid)
                .accessibilityHidden(state.mode != .grid)
            if state.mode == .grid, state.browser.state != .photos { EmptyState(state: state, browser: state.browser) }
            if state.mode == .photo, case .failed(let reason) = model.phase { FailedPhoto(state: state, reason: reason) }
        }
        .overlay(alignment: .top) { NoticeBanner(state: state, model: model) }
        .overlay(alignment: .bottom) { MessageView(state: state) }
        .overlay(alignment: .bottomTrailing) {
            VStack(alignment: .trailing, spacing: 8) {
                if let progress = model.saveProgress { work("Saving to Photos", progress) { model.cancelSave() } }
                // Its sheet shows it, unless that was closed by another photo.
                if let progress = model.exportProgress, !state.exports { work("Exporting", progress) { state.cancelExport() } }
            }
            .padding(EdgeInsets(top: 0, leading: 0, bottom: state.mode == .photo && state.hasNeighbors && state.showsFilmstrip ? 92 : 12, trailing: 12))
        }
        .overlay {
            if isBusy {
                Group {
                    if let progress = model.downloadProgress, state.mode == .photo {
                        ProgressView(value: progress) { Text("Downloading from iCloud").font(.callout) }.frame(width: 180).padding(14).glassEffect(in: .rect(cornerRadius: 16))
                    } else {
                        ProgressView().controlSize(.small).padding(10).glassEffect(in: .circle)
                    }
                }
                    .accessibilityLabel(state.isCopying ? "Copying from Photos" : "Opening")
            }
        }
        .frame(minWidth: 560, maxWidth: .infinity, minHeight: 600, maxHeight: .infinity)
        .navigationTitle(title)
        .navigationSubtitle(subtitle)
        .toolbar { if !state.photoOnly { toolbar } }
        .toolbarVisibility(state.photoOnly ? .hidden : .visible, for: .windowToolbar)
        .inspector(isPresented: showsPanel) {
            SidePanel(state: state, model: model)
                .inspectorColumnWidth(min: 340, ideal: 340, max: 420)
        }
        // A change that comes while the last one is still moving is lost, and then reported as the person's.
        .transaction(value: showsPanel.wrappedValue) { $0.disablesAnimations = true }
        .task(id: model.visit) {
            isSlow = false
            try? await Task.sleep(for: .milliseconds(300))
            if !Task.isCancelled { isSlow = true }
        }
        .onChange(of: NoticeBanner.words(state, model)) { _, words in if let words { AccessibilityNotification.Announcement(words).post() } }
        .onChange(of: state.isOpeningPhoto) { _, isOpening in state.loader.isOpeningPhoto = isOpening }
        .onChange(of: model.phase) { _, phase in
            if phase != .loading { state.staysOpen = phase == .ready }
            // There's no photo to show alone, and the toolbar is needed.
            if case .failed(let reason) = phase {
                state.photoOnly = false
                AccessibilityNotification.Announcement("Can't open this photo. \(reason)").post()
            }
        }
    }

    private func work(_ title: String, _ progress: Double, cancel: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            ProgressView(value: progress) { Text(title).font(.callout) }.frame(width: 160)
            Button("Cancel", action: cancel).buttonStyle(.glass).buttonBorderShape(.capsule).controlSize(.small)
        }
        .padding(12).glassEffect(in: .rect(cornerRadius: 16))
    }

    private var isBusy: Bool { state.isCopying || (state.mode == .photo && (model.downloadProgress != nil || (model.phase == .loading && isSlow))) }

    private var title: String {
        if state.mode == .photo { return state.title }
        return state.browser.title ?? "Retușor"
    }

    /// How large the photo is, and where its edits go when that isn't beside it. Of a folder, how many photos there are.
    private var subtitle: String {
        guard state.mode == .photo else {
            let count = state.browser.list.count, selected = state.browser.selection.count
            guard state.browser.state == .photos else { return "" }
            return selected > 1 ? "\(selected.formatted()) of \(count.formatted()) selected" : count == 1 ? "1 photo" : "\(count.formatted()) photos"
        }
        guard model.phase == .ready else { return "" }
        let size = model.pictureSize
        // Picked without access to the library, a photo has its edits here and nowhere else.
        let isOnlyHere = model.isFromFile ? model.saveLocation == .appData : model.libraryPhoto == nil && model.canReset
        return ["\(size.width) × \(size.height)", model.isReadOnly ? "View only" : isOnlyHere ? "Edits stored in Retușor" : model.hasUnsavedEdits ? "Not saved to Photos" : nil, model.showsOriginal ? "Original" : nil]
            .compactMap(\.self).joined(separator: " · ")
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        if state.isBatching, let batch = state.batch {
            ToolbarItem(placement: .primaryAction) { BatchProgress(batch: batch) }
            ToolbarSpacer(.fixed, placement: .primaryAction)
        }
        if state.mode == .grid {
            ToolbarItem(placement: .primaryAction) {
                Menu("Sort", systemImage: "arrow.up.arrow.down") { SortPicker(browser: state.browser) }
                    .disabled(state.browser.state != .photos || !state.browser.canSort).help("Choose the order of the photos")
            }
            ToolbarSpacer(.fixed, placement: .primaryAction)
            if state.isInLibrary {
                ToolbarItem(placement: .primaryAction) {
                    Button("Save to Photos", systemImage: "photo.badge.checkmark") { state.saveEdits() }
                        .disabled(!state.canBatch).help("Save the edits of the selected photos to Apple Photos (⌘S)")
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Button("Export", systemImage: "square.and.arrow.up") { state.askHowToExport() }
                    .buttonStyle(.borderedProminent)
                    .disabled(!state.canBatch).help("Save the selected photos to files (⇧⌘E)")
            }
        } else {
            ToolbarItem(placement: .navigation) {
                Button("Back", systemImage: "chevron.left") { state.goBack() }
                    .help("Back to all photos (Esc)")
            }
            ToolbarItemGroup(placement: .primaryAction) {
                Button("Undo", systemImage: "arrow.uturn.backward") { model.undo() }
                    .disabled(!model.canUndo).help("Undo (⌘Z)")
                Button("Redo", systemImage: "arrow.uturn.forward") { model.redo() }
                    .disabled(!model.canRedo).help("Redo (⇧⌘Z)")
                Button(state.showsPanel ? "Hide Panel" : "Show Panel", systemImage: "sidebar.right") { state.showsPanel.toggle() }
                    .disabled(model.phase != .ready).help("Show or hide the panel (⌥⌘I)")
            }
            ToolbarSpacer(.fixed, placement: .primaryAction)
            ToolbarItemGroup(placement: .primaryAction) {
                BackgroundButton(tool: state.background)
                    .disabled(model.phase != .ready || model.isReadOnly)
                HDRButton(model: model)
                    .disabled(model.phase != .ready || model.isReadOnly)
            }
            ToolbarSpacer(.fixed, placement: .primaryAction)
            if state.isFromLibrary {
                ToolbarItem(placement: .primaryAction) {
                    Button("Save to Photos", systemImage: "photo.badge.checkmark") { state.saveToPhotos() }
                        .disabled(!model.canSaveToPhotos && !model.needsAccessToSave).help("Save the finished photo to Apple Photos (⌘S)")
                }
            }
            // The one that matters most, at the very end.
            ToolbarItem(placement: .primaryAction) {
                Button("Export", systemImage: "square.and.arrow.up") { state.exports = true }
                    // The toolbar draws it as glass of its own size; asked for glass here, it comes out in another.
                    .buttonStyle(.borderedProminent)
                    .disabled(model.phase != .ready).help("Save the finished photo to a file (⇧⌘E)")
            }
        }
    }
}

/// How far the batch is. In the toolbar it covers no photos, however long it takes.
private struct BatchProgress: View {
    let batch: Batch

    var body: some View {
        if let progress = batch.progress {
            let title = "\(batch.isSaving ? "Saving" : "Exporting") \(BatchWords.place(progress))", doing = BatchWords.doing(progress)
            HStack(spacing: 8) {
                ProgressView(value: progress.whole).progressViewStyle(.circular).controlSize(.small).accessibilityLabel(title)
                VStack(alignment: .leading, spacing: 0) {
                    Text(title).monospacedDigit()
                    Text(doing.isEmpty ? " " : doing).foregroundStyle(.secondary).truncationMode(.middle)
                }
                .font(.caption).lineLimit(1).frame(width: 130, alignment: .leading)
                Button("Cancel", systemImage: "xmark") { batch.cancel() }.labelStyle(.iconOnly).buttonStyle(.borderless).help("Cancel. What's finished stays.")
            }
            .padding(.horizontal, 10)
            .help(progress.name)
        }
    }
}

/// Takes the background away and brings it back.
private struct BackgroundButton: View {
    let tool: BackgroundTool
    /// It has been looking for the subject long enough to say so.
    @State private var isSlow = false

    var body: some View {
        Button { tool.toggle() } label: {
            Label {
                Text(tool.title)
            } icon: {
                // The symbol keeps its place, so that the toolbar doesn't move.
                Image(systemName: tool.symbol).opacity(isSlow ? 0 : 1).overlay { if isSlow { ProgressView().controlSize(.small) } }
            }
        }
        .disabled(tool.isSearching)
        .help(tool.isRemoved ? "Bring the background back (⇧⌘K)" : "Keep only the subject of the photo (⇧⌘K)")
        .accessibilityValue(tool.isSearching ? "Looking for the subject" : "")
        .task(id: tool.isSearching) {
            isSlow = false
            guard tool.isSearching else { return }
            try? await Task.sleep(for: .milliseconds(300))
            if !Task.isCancelled { isSlow = true }
        }
        // Found, that is: when nothing was, a notice says so.
        .onChange(of: tool.isSearching) { _, isSearching in if !isSearching, tool.isRemoved { AccessibilityNotification.Announcement("Background removed").post() } }
    }
}

private struct HDRButton: View {
    let model: EditorModel
    /// Of the photo before, while the next one opens. Without it the button would blink at every step.
    @State private var wasHDR = false

    private var isHDR: Bool { model.phase == .loading ? wasHDR : model.isHDR }

    var body: some View {
        // There's no symbol for it, and everyone knows it by these letters.
        Toggle(isOn: Binding(get: { isHDR }, set: { model.setHDR($0) })) { Text("HDR") }
            .toggleStyle(.button)
            // Blue is for Export, the one that matters most.
            .tint(.secondary)
            .disabled(model.isOnFilm)
            .help(model.isOnFilm ? EditorModel.noHDROnFilm : isHDR ? "Show the photo without HDR" : "Let bright light shine brighter than white")
            .onChange(of: isHDR, initial: true) { wasHDR = $1 }
    }
}

/// Of the Image menu and the Edit tab.
extension EditorModel {
    var hdrSwitch: Binding<Bool> { Binding(get: { self.isHDR }, set: { self.setHDR($0) }) }
    static let noHDROnFilm = "A print has a white of its own, so there's no HDR with film."
}

extension BackgroundTool {
    var title: String { isRemoved ? "Restore Background" : "Remove Background" }
    var symbol: String { isRemoved ? "person.and.background.striped.horizontal" : "person.and.background.dotted" }
    func toggle() { if isRemoved { restore() } else { remove() } }
}

/// In the toolbar and in the View menu.
struct SortPicker: View {
    @Bindable var browser: PhotoBrowser

    var body: some View {
        Picker("Sort By", selection: $browser.sort) {
            Text("Capture Date").tag(PhotoSort.taken)
            Text("Name").tag(PhotoSort.name)
        }
        .pickerStyle(.inline)
    }
}

/// The tabs of tools beside the photo. The system draws its glass; the tools scroll under the tabs and the histogram.
struct SidePanel: View {
    @Bindable var state: AppState
    let model: EditorModel

    var body: some View {
        ScrollView {
            switch state.tab {
            case .edit: EditTab(state: state, model: model)
            case .masks: MasksTab(tool: state.masks, model: model)
            case .film: FilmTab(state: state, model: model)
            case .crop: CropTab(state: state, model: model)
            case .retouch: RetouchTab(tool: state.retouch, model: model)
            }
        }
        .safeAreaBar(edge: .bottom, spacing: 0) { if state.tab == .crop { CropButtons(state: state, model: model) } }
        .safeAreaBar(edge: .top, spacing: 0) {
            VStack(spacing: 12) {
                Picker("Tools", selection: $state.tab) {
                    ForEach(PanelTab.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.large)
                .disabled(model.phase != .ready)
                if state.tab != .crop { HistogramView(model: model) }
            }
            .padding(EdgeInsets(top: 10, leading: 14, bottom: 10, trailing: 14))
        }
    }
}

/// Floats over the photo: how large it's shown, and the way to change that.
struct ZoomControl: View {
    let state: AppState
    let model: EditorModel

    var body: some View {
        HStack(spacing: 0) {
            Button("Zoom Out", systemImage: "minus") { state.zoom(by: 1 / 1.5) }
                .disabled(model.viewport.zoom == .fit).help("Zoom out (⌘−)")
            Button(model.viewport.scale(canvas: model.canvasSize, output: model.pictureSize).formatted(.percent.precision(.fractionLength(0)))) {
                if model.viewport.zoom == .fit { model.viewport.zoom = .scale(1) } else { model.viewport.showAll() }
            }
            .labelStyle(.titleOnly).monospacedDigit().frame(minWidth: 48).help("Switch between the whole photo and 100%")
            Button("Zoom In", systemImage: "plus") { state.zoom(by: 1.5) }
                .disabled(state.isLargest).help("Zoom in (⌘+)")
        }
        .buttonStyle(ZoomButtonStyle())
        .labelStyle(.iconOnly)
        .glassEffect(.regular.interactive(), in: .capsule)
        // The brush ends here.
        .pointerStyle(.default)
        .padding(16)
    }

    private struct ZoomButtonStyle: ButtonStyle {
        @Environment(\.isEnabled) private var isEnabled

        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .frame(minWidth: 32, minHeight: 32)
                .contentShape(.rect)
                .opacity(!isEnabled ? 0.35 : configuration.isPressed ? 0.6 : 1)
        }
    }
}

struct NoticeBanner: View {
    let state: AppState
    let model: EditorModel

    var body: some View {
        if model.asksWhichEdits, state.mode == .photo {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("This photo was also edited elsewhere.").fontWeight(.semibold)
                    Text("Your edits here aren't in Apple Photos yet. Only one of the two can stay.").foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    // Why the last answer couldn't be followed.
                    if let notice = model.notice { Label(notice, systemImage: "exclamationmark.triangle").fixedSize(horizontal: false, vertical: true) }
                }
                Spacer(minLength: 0)
                Button("Use the Version in Photos") { state.choose(mine: false) }
                Button("Keep Mine") { state.choose(mine: true) }.buttonStyle(.glassProminent)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.capsule)
            .disabled(model.downloadProgress != nil)
            .modifier(Banner())
        } else if let notice = model.notice, state.mode == .photo || !model.isNoticeAboutMissingPhoto {
            HStack(alignment: .firstTextBaseline) {
                Image(systemName: "exclamationmark.triangle")
                Text(notice).fixedSize(horizontal: false, vertical: true)
                if let action = model.noticeAction {
                    Button(Self.title(action)) { state.perform(action) }.buttonStyle(.glass).buttonBorderShape(.capsule)
                }
                Button { model.notice = nil } label: { Label("Dismiss", systemImage: "xmark").labelStyle(.iconOnly).frame(width: 20, height: 20).contentShape(.rect) }
                    .buttonStyle(.plain).help("Dismiss")
            }
            .modifier(Banner())
        }
    }

    /// What's shown here is read out, as it comes without the person having asked.
    static func words(_ state: AppState, _ model: EditorModel) -> String? {
        if model.asksWhichEdits, state.mode == .photo { return "This photo was also edited elsewhere. Choose which edits to keep." }
        return state.mode == .photo || !model.isNoticeAboutMissingPhoto ? model.notice : nil
    }

    private static func title(_ action: EditorModel.NoticeAction) -> String {
        switch action {
        case .allowAccess: "Allow Access…"
        case .saveAsNewPhoto: "Save as New Photo"
        }
    }

    private struct Banner: ViewModifier {
        func body(content: Content) -> some View {
            content.padding(12).glassEffect(in: .rect(cornerRadius: 16)).frame(maxWidth: 640).padding(12)
        }
    }
}
