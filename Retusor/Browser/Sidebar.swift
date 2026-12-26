import Editor
import Library
import SwiftUI

struct Sidebar: View {
    let state: AppState
    let browser: PhotoBrowser

    var body: some View {
        List(selection: Binding(get: { browser.source }, set: { if let source = $0 { state.show(source) } })) {
            Section("Photos") {
                row(.recents, "Recents", "photo.on.rectangle")
                row(.favorites, "Favorites", "heart")
                if !browser.albums.isEmpty { DisclosureGroup("Albums") { ForEach(browser.albums) { AlbumRow(state: state, album: $0) } } }
            }
            Section {
                ForEach(browser.savedFolders) { folder in
                    FolderRow(state: state, browser: browser, folder: folder, url: folder.url)
                }
            } header: {
                HStack {
                    Text("Folders")
                    Spacer()
                    Menu("Add", systemImage: "plus") {
                        Button("Add Folder…", systemImage: "folder.badge.plus") { state.addFolderPanel() }
                        Button("Open Photo…", systemImage: "photo") { state.openPanel() }
                    }
                    .labelStyle(.iconOnly)
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("Add a folder, or open one photo")
                }
            }
            PresetList(state: state, shelf: state.presets)
        }
        .listStyle(.sidebar)
    }

    private func row(_ source: BrowserSource, _ title: String, _ symbol: String) -> some View { Label(title, systemImage: symbol).modifier(SourceRow(state: state, source: source)) }
}

/// Chosen like any row. Clicked while a photo of it is open, it's the way back.
private struct SourceRow: ViewModifier {
    let state: AppState
    let source: BrowserSource

    func body(content: Content) -> some View {
        content
            .tag(source)
            .simultaneousGesture(TapGesture().onEnded { if state.mode == .photo, state.browser.source == source { state.goBack() } })
    }
}

/// An album, or a folder of them.
private struct AlbumRow: View {
    let state: AppState
    let album: LibraryAlbum

    var body: some View {
        if let children = album.children {
            DisclosureGroup { ForEach(children) { AlbumRow(state: state, album: $0) } } label: { Label(album.title, systemImage: "folder") }
        } else {
            Label(album.title, systemImage: "rectangle.stack").modifier(SourceRow(state: state, source: .album(album.id)))
        }
    }
}

/// A folder, and those in it once it's opened up.
private struct FolderRow: View {
    let state: AppState
    let browser: PhotoBrowser
    /// The one in the sidebar that this is or lies in.
    let folder: SavedFolder
    let url: URL
    @State private var isOpen = false
    @State private var inside: [URL] = []

    private var isRoot: Bool { url == folder.url }
    private var isReady: Bool { folder.state == .ready }

    var body: some View {
        Group {
            if inside.isEmpty {
                label
            } else {
                DisclosureGroup(isExpanded: $isOpen) {
                    ForEach(inside, id: \.self) { FolderRow(state: state, browser: browser, folder: folder, url: $0) }
                } label: {
                    label
                }
            }
        }
        .task(id: Shown(url: url, version: browser.treeVersion, isReady: isReady)) {
            let found = isReady ? await browser.subfolders(of: url) : []
            if found != inside { inside = found }
        }
    }

    private struct Shown: Hashable { var url: URL, version: Int, isReady: Bool }

    private var label: some View {
        Label(url.lastPathComponent, systemImage: isReady ? "folder" : "folder.badge.questionmark")
            .foregroundStyle(isReady ? .primary : .secondary)
            .help(isReady ? url.path(percentEncoded: false) : EmptyState.reason(folder.state))
            .modifier(SourceRow(state: state, source: .folder(url)))
            .contextMenu {
                if isReady { Button("Show in Finder", systemImage: "finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) } }
                if isRoot {
                    if !isReady { Button("Locate…", systemImage: "folder") { state.locatePanel(folder) } }
                    Button("Remove from Sidebar", systemImage: "minus.circle") { state.remove(folder) }
                }
            }
    }
}
