import Editor
import Library
import SwiftUI

/// What stands in the grid's place when there are no photos in it.
struct EmptyState: View {
    let state: AppState
    let browser: PhotoBrowser
    @State private var isSlow = false

    var body: some View {
        Group {
            switch browser.state {
            case .photos: EmptyView()
            case .reading:
                // Most folders are there before anyone would see it.
                ProgressView().opacity(isSlow ? 1 : 0).task {
                    try? await Task.sleep(for: .milliseconds(300))
                    if !Task.isCancelled { isSlow = true }
                }
                .onDisappear { isSlow = false }
            case .nothingAdded:
                ContentUnavailableView {
                    Label("No Photos Yet", systemImage: "photo.on.rectangle.angled")
                } description: {
                    Text("Add a folder, or open one photo.")
                } actions: {
                    Button("Add Folder…") { state.addFolderPanel() }.buttonStyle(.glassProminent)
                    Button("Open Photo…") { state.openPanel() }
                    Button("Open from Photos…") { state.picksFromPhotos = true }
                }
            case .empty:
                ContentUnavailableView {
                    Label("No Photos in “\(browser.title ?? "")”", systemImage: "photo.on.rectangle.angled")
                } description: {
                    Text(browser.canSort ? "Photos put in this folder show up here." : browser.access == .limited ? "Retușor may see only the photos you picked. Allow all of them in System Settings." : browser.source == .favorites ? "Photos you mark as favorites in Apple Photos show up here."
                         : browser.source == .recents ? "Photos added in Apple Photos show up here." : "Photos you add to this album in Apple Photos show up here.")
                } actions: {
                    if case .folder(let url) = browser.source { Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) } }
                }
            case .askAccess:
                ContentUnavailableView {
                    Label("Your Photos Library", systemImage: "photo.on.rectangle.angled")
                } description: {
                    Text("Retușor can show your photos from Apple Photos. Nothing in the library changes until you save a photo to it.")
                } actions: {
                    Button("Allow Access…") { state.allowPhotos() }.buttonStyle(.glassProminent)
                    Button("Open from Photos…") { state.picksFromPhotos = true }
                }
            case .noAccess(let canChange):
                ContentUnavailableView {
                    Label("Retușor Can't See Your Photos", systemImage: "lock")
                } description: {
                    Text(canChange ? "Allow it in System Settings, under Privacy & Security." : "This Mac's settings don't allow it.")
                } actions: {
                    if canChange { Button("Open System Settings") { state.openPrivacySettings() }.buttonStyle(.glassProminent) }
                    Button("Open from Photos…") { state.picksFromPhotos = true }
                }
            case .unavailable(let folder):
                ContentUnavailableView {
                    Label(folder.state == .needsAccess ? "Retușor Can't See “\(folder.name)”" : "“\(folder.name)” Isn't There", systemImage: "folder.badge.questionmark")
                } description: {
                    Text(Self.reason(folder.state))
                } actions: {
                    if let around = browser.sidebarFolder(of: folder) {
                        Button("Show “\(around.name)”") { state.show(.folder(around.url)) }.buttonStyle(.glassProminent)
                    } else if browser.savedFolders.contains(where: { $0.id == folder.id }) {
                        Button(folder.state == .needsAccess ? "Allow…" : "Locate…") { state.locatePanel(folder) }.buttonStyle(.glassProminent)
                        Button("Remove from Sidebar") { state.remove(folder) }
                    }
                }
            }
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.capsule)
        .controlSize(.large)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    static func reason(_ state: SavedFolder.State) -> String {
        switch state {
        case .ready: ""
        case .offline(let volume): "Connect “\(volume)” to see it again."
        case .missing: "It may have been moved, renamed or deleted."
        case .needsAccess: "macOS needs your permission again for this folder."
        }
    }
}

/// In place of a photo that didn't open.
struct FailedPhoto: View {
    let state: AppState
    let reason: String

    var body: some View {
        ContentUnavailableView {
            Label("Can't Open This Photo", systemImage: "exclamationmark.triangle")
        } description: {
            Text(reason)
        } actions: {
            Button("Back") { state.goBack() }.buttonStyle(.glassProminent)
            Button("Open Another…") { state.openPanel() }
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.capsule)
        .controlSize(.large)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
