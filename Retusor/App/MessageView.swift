import Editor
import SwiftUI

/// What was just done, for a few seconds. How far it has come, if it takes a while.
struct MessageView: View {
    @Bindable var state: AppState
    @State private var isSlow = false

    var body: some View {
        VStack(spacing: 8) {
            if let message = state.batchMessage { MessageBar(state: state, message: message, isLasting: true) { state.batchMessage = nil }.id(message.id) }
            if let progress = state.transfer.progress, isSlow {
                ProgressView(value: progress) { Text("Changing photos").font(.callout) }.frame(width: 200).padding(12).glassEffect(in: .rect(cornerRadius: 16))
            } else if let message = state.message {
                MessageBar(state: state, message: message) { if state.message?.id == message.id { state.message = nil } }.id(message.id)
            }
        }
        .frame(maxWidth: 560)
        .padding(EdgeInsets(top: 0, leading: 12, bottom: state.mode == .grid ? 16 : state.hasNeighbors && state.showsFilmstrip && !state.photoOnly ? 144 : 64, trailing: 12))
        .task(id: state.transfer.progress != nil) {
            isSlow = false
            guard state.transfer.progress != nil else { return }
            try? await Task.sleep(for: .milliseconds(300))
            if !Task.isCancelled { isSlow = true }
        }
    }
}

private struct MessageBar: View {
    let state: AppState
    let message: AppState.Message
    var isLasting = false
    let close: () -> Void
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 12) {
            Text(message.text).fixedSize(horizontal: false, vertical: true)
            if let undo = message.undo, !message.isOfGrid || (state.mode == .grid && state.browser.source == message.source && state.transfer.undoTitle(in: message.source) != nil) {
                Button("Undo") {
                    close()
                    undo()
                }
                .buttonStyle(.glass).buttonBorderShape(.capsule).controlSize(.small)
            }
            if let action = message.action { Button(action.title, action: action.perform).buttonStyle(.glass).buttonBorderShape(.capsule).controlSize(.small) }
            if isLasting {
                Button(action: close) { Label("Dismiss", systemImage: "xmark").labelStyle(.iconOnly).frame(width: 20, height: 20).contentShape(.rect) }
                    .buttonStyle(.plain).help("Dismiss")
            }
        }
        .font(.callout)
        .padding(EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16))
        .glassEffect(in: .rect(cornerRadius: 18))
        .onHover { isHovered = $0 }
        // The brush ends here.
        .pointerStyle(.default)
        .task(id: isHovered) {
            guard !isHovered, !isLasting else { return }
            // Longer if there's something to press.
            try? await Task.sleep(for: .seconds(message.undo == nil ? 6 : 12))
            if !Task.isCancelled { close() }
        }
        .onAppear { AccessibilityNotification.Announcement(message.text).post() }
    }
}
