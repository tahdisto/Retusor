import Editor
import Library
import SwiftUI

struct Sidebar: View {
    let state: AppState
    let browser: PhotoBrowser

    var body: some View {
        List(selection: Binding(get: { browser.source }, set: { if let source = $0 { state.show(source) } })) {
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
        }
        .listStyle(.sidebar)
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
            .tag(BrowserSource.folder(url))
            // Clicked while a photo of it is open, it's the way back.
            .simultaneousGesture(TapGesture().onEnded { if state.mode == .photo, browser.source == .folder(url) { state.goBack() } })
            .contextMenu {
                if isReady { Button("Show in Finder", systemImage: "finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) } }
                if isRoot {
                    if !isReady { Button("Locate…", systemImage: "folder") { state.locatePanel(folder) } }
                    Button("Remove from Sidebar", systemImage: "minus.circle") { state.remove(folder) }
                }
            }
    }
}
