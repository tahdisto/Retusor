import Editor
import SwiftUI

/// The photos around the one that's open, in a row under it.
struct Filmstrip: View {
    let state: AppState
    let browser: PhotoBrowser

    var body: some View {
        PhotoGrid(style: .strip, browser: browser, loader: state.loader, isShown: true, selection: browser.selection, current: state.model.openID, edits: state) { state.open($0) }
            .frame(height: 72)
            .clipShape(.rect(cornerRadius: 16))
            .glassEffect(.regular, in: .rect(cornerRadius: 16))
            .padding(EdgeInsets(top: 0, leading: 8, bottom: 8, trailing: 8))
    }
}
