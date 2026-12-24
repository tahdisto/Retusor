import Editor
import Library
import SwiftUI
import UniformTypeIdentifiers

struct MainWindow: View {
    @Bindable var state: AppState
    let model: EditorModel
    @State private var isTargeted = false

    private var showsPanel: Bool { state.showsPanel && !state.photoOnly && model.phase == .ready }

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                center
                if model.phase == .ready, !state.photoOnly { StatusBar(model: model) }
            }
            if showsPanel {
                Divider()
                SidePanel(state: state, model: model)
                    .frame(width: 312)
            }
        }
        .frame(minWidth: 900, minHeight: 600)
        .navigationTitle(model.phase == .empty ? "Retușor" : state.title)
        .toolbar { if !state.photoOnly { toolbar } }
        .toolbarVisibility(state.photoOnly ? .hidden : .visible, for: .windowToolbar)
        .overlay { if isTargeted { Rectangle().strokeBorder(Color.accentColor, lineWidth: 3).allowsHitTesting(false) } }
        .onDrop(of: [.fileURL], isTargeted: $isTargeted) { providers in
            guard let provider = providers.first else { return false }
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                if let url { Task { @MainActor in state.open(url) } }
            }
            return true
        }
        .sheet(isPresented: $state.picksFromPhotos) {
            PhotosPicker { photo in
                state.picksFromPhotos = false
                if let photo { state.open(photo) }
            }
            .frame(width: 900, height: 620)
        }
    }

    @ViewBuilder private var center: some View {
        switch model.phase {
        case .empty:
            WelcomeView(state: state)
        case .failed(let reason):
            WelcomeView(state: state, problem: reason)
        case .loading, .ready:
            PhotoCanvas(state: state, model: model)
                .overlay(alignment: .top) { NoticeBanner(model: model) }
                .overlay { if model.phase == .loading { ProgressView().controlSize(.small).padding(8).background(.regularMaterial, in: .circle) } }
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Button("Open", systemImage: "folder") { state.openPanel() }
                .help("Open a photo (⌘O)")
        }
        ToolbarItemGroup(placement: .primaryAction) {
            Button("Undo", systemImage: "arrow.uturn.backward") { model.undo() }
                .disabled(!model.canUndo).help("Undo (⌘Z)")
            Button("Redo", systemImage: "arrow.uturn.forward") { model.redo() }
                .disabled(!model.canRedo).help("Redo (⇧⌘Z)")
            Toggle("Panel", systemImage: "sidebar.right", isOn: $state.showsPanel)
                .disabled(model.phase != .ready).help("Show or hide the panel (⌥⌘I)")
        }
    }
}

/// The tabs of tools beside the photo.
struct SidePanel: View {
    @Bindable var state: AppState
    let model: EditorModel

    var body: some View {
        VStack(spacing: 0) {
            Picker("Tools", selection: $state.tab) {
                ForEach(PanelTab.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(12)
            Divider()
            switch state.tab {
            case .edit: EditTab(state: state, model: model)
            case .crop: Spacer()
            }
        }
        .background(Appearance.panel)
    }
}

/// Under the photo: how large it's shown, and where its edits go when that isn't beside it.
struct StatusBar: View {
    let model: EditorModel

    private var zoom: Double { model.viewport.scale(canvas: model.canvasSize, output: model.pictureSize) }

    var body: some View {
        HStack(spacing: 12) {
            let size = model.pictureSize
            Text(verbatim: "\(size.width) × \(size.height)")
            if model.isReadOnly { Label("View only", systemImage: "lock") }
            if model.saveLocation == .appData {
                Label("Edits are stored in Retușor", systemImage: "internaldrive")
                    .help("Not in a file beside the photo: its folder can't be written to, or it came from Photos.")
            }
            Spacer()
            Button(zoom.formatted(.percent.precision(.fractionLength(0)))) {
                model.viewport = model.viewport.zoom == .fit ? { var view = Viewport(); view.zoom = .scale(1); return view }() : Viewport()
            }
            .buttonStyle(.plain).monospacedDigit().help("Switch between the whole photo and 100%")
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .frame(height: 26)
        .background(Appearance.panel)
    }
}

struct NoticeBanner: View {
    let model: EditorModel

    var body: some View {
        if let notice = model.notice {
            HStack(alignment: .firstTextBaseline) {
                Image(systemName: "info.circle")
                Text(notice).fixedSize(horizontal: false, vertical: true)
                Button("Dismiss", systemImage: "xmark") { model.notice = nil }
                    .labelStyle(.iconOnly).buttonStyle(.plain)
            }
            .padding(10)
            .background(.regularMaterial, in: .rect(cornerRadius: 8))
            .frame(maxWidth: 560)
            .padding(12)
        }
    }
}
