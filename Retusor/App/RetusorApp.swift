import AppKit
import Editor
import SwiftUI

@main
struct RetusorApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    private let state = AppState.shared

    var body: some Scene {
        Window("Retușor", id: "main") {
            MainWindow(state: state, model: state.model)
        }
        .defaultSize(width: 1400, height: 900)
        .commands { AppCommands(state: state, model: state.model) }
        Settings { SettingsView(state: state) }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var keys: Any?

    func applicationDidFinishLaunching(_ notification: Notification) {
        Appearance.saved.apply()
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(disksChanged), name: name, object: nil)
        }
        // Nothing tells when the keyboard goes from one view to another, but a window is updated after each event.
        NotificationCenter.default.addObserver(forName: NSWindow.didUpdateNotification, object: nil, queue: .main) { _ in MainActor.assumeIsolated { AppState.shared.noteTyping(NSApp.keyWindow) } }
        // The canvas's keys work wherever the focus is, except while typing.
        keys = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { event in
            // Let go of over a sheet or a text field, they'd stay held.
            if event.type == .keyUp, let key = CanvasKey(event), key == .hand || key == .original {
                _ = AppState.shared.press(key, isDown: false)
                return event
            }
            guard let window = event.window, window === AppState.shared.window, window.attachedSheet == nil else { return event }
            guard !(window.firstResponder is NSText), let key = CanvasKey(event) else { return event }
            // The grid has keys of its own.
            guard AppState.shared.mode == .photo else { return event }
            // Held since before the photo was opened with it, the space bar isn't the hand.
            if event.isARepeat, key != .hand || !AppState.shared.isHandHeld, key != .previous, key != .next, ![.smaller, .larger, .softer, .harder].contains(key) { return nil }
            // The space bar also presses a button that has the keyboard. The filmstrip does nothing with it.
            if key == .hand, event.type == .keyDown, window.firstResponder !== window, !(window.firstResponder is CanvasView), !(window.firstResponder is NSCollectionView) { return event }
            // A slider has a use of its own for the arrows.
            if [.previous, .next, .previousStroke, .nextStroke].contains(key), window.firstResponder !== window, !(window.firstResponder is CanvasView), !(window.firstResponder is NSCollectionView) { return event }
            return AppState.shared.press(key, isDown: event.type == .keyDown) ? nil : event
        }
    }

    @objc private func disksChanged() {
        Task {
            await AppState.shared.browser.refresh()
            await AppState.shared.model.lookForFile()
        }
    }

    /// Not everything that happens to files elsewhere is told.
    func applicationDidBecomeActive(_ notification: Notification) { disksChanged() }

    func applicationDidResignActive(_ notification: Notification) {
        // Its key-up goes to another app.
        AppState.shared.model.showsOriginal = false
        AppState.shared.isHandHeld = false
        AppState.shared.stopTrying()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        AppState.shared.open(urls)
    }

    // MARK: Copy and Paste

    /// Only what nobody before took comes here. In a text field, also one of the system's, they're about the text.
    @objc func copy(_ sender: Any?) { AppState.shared.copyEdits() }
    @objc func paste(_ sender: Any?) { AppState.shared.pasteEdits() }

    @objc func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(copy(_:)): AppState.shared.canCopyEdits
        case #selector(paste(_:)): AppState.shared.canPasteEdits
        default: true
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        AppState.shared.finishTyping()
        Task { sender.reply(toApplicationShouldTerminate: await mayQuit()) }
        return .terminateLater
    }

    /// Saves, and asks what to do if that doesn't work.
    private func mayQuit() async -> Bool {
        let state = AppState.shared, model = state.model
        // It may fail while the batch is waited for.
        let exporting = state.exportUnderWay
        guard await state.endBatch() else { return stay() }
        await state.transfer.finish()
        // They can be cancelled in the window. Closed, which is why the app quits, it comes back for that.
        if model.saveProgress != nil || model.exportProgress != nil { state.window?.makeKeyAndOrderFront(nil) }
        var exportProblem = await exporting?.value
        if exportProblem == nil { exportProblem = await state.exportUnderWay?.value }
        if let exportProblem, !state.wantsToQuit("The photo wasn't exported. Quit anyway?", exportProblem) { return stay() }
        if let problem = await model.finishSaving(), !state.wantsToQuit("The photo wasn't saved to Apple Photos. Quit anyway?", problem) { return stay() }
        while await !model.saveEverything() {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "The latest edits couldn't be saved. Quit anyway?"
            alert.informativeText = model.notice ?? ""
            alert.addButton(withTitle: "Try Again")
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: "Quit and Lose Edits").hasDestructiveAction = true
            switch alert.runModal() {
            case .alertFirstButtonReturn: continue
            case .alertThirdButtonReturn: return true
            default: return stay()
            }
        }
        return true
    }

    /// There has to be a window to go on in.
    private func stay() -> Bool {
        AppState.shared.window?.makeKeyAndOrderFront(nil)
        return false
    }
}
