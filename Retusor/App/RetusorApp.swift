import AppKit
import Carbon.HIToolbox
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
        // The canvas's keys work wherever the focus is, except while typing.
        keys = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { event in
            // Let go of over a sheet or a text field, they'd stay held.
            if event.type == .keyUp, let key = CanvasKey(event), key == .hand || key == .original {
                _ = AppState.shared.press(key, isDown: false)
                return event
            }
            guard let window = event.window, window.isMainWindow, window.attachedSheet == nil else { return event }
            // The menu has ⌘+, which takes Shift on many keyboards. People press the key without it.
            if event.type == .keyDown, Int(event.keyCode) == kVK_ANSI_Equal, event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command,
               AppState.shared.model.phase == .ready {
                AppState.shared.zoom(by: 1.5)
                return nil
            }
            guard !(window.firstResponder is NSText), let key = CanvasKey(event) else { return event }
            if event.isARepeat, key != .hand { return nil }
            // The space bar also presses a button that has the keyboard.
            if key == .hand, event.type == .keyDown, window.firstResponder !== window, !(window.firstResponder is CanvasView) { return event }
            return AppState.shared.press(key, isDown: event.type == .keyDown) ? nil : event
        }
    }

    func applicationDidResignActive(_ notification: Notification) {
        // Its key-up goes to another app.
        AppState.shared.model.showsOriginal = false
        AppState.shared.isHandHeld = false
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        if let url = urls.first { AppState.shared.open(url) }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        AppState.shared.finishTyping()
        Task { sender.reply(toApplicationShouldTerminate: await mayQuit()) }
        return .terminateLater
    }

    /// Saves, and asks what to do if that doesn't work.
    private func mayQuit() async -> Bool {
        let model = AppState.shared.model
        while await !model.flush() {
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
            default: return false
            }
        }
        return true
    }
}
