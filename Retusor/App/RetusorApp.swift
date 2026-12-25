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
        // The canvas's keys work wherever the focus is, except while typing.
        keys = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { event in
            guard let window = event.window, window.isMainWindow, window.attachedSheet == nil, !(window.firstResponder is NSText),
                  let key = CanvasKey(event) else { return event }
            if event.isARepeat, key != .hand { return nil }
            return AppState.shared.press(key, isDown: event.type == .keyDown) ? nil : event
        }
    }

    func applicationDidResignActive(_ notification: Notification) {
        // Its key-up goes to another app.
        AppState.shared.model.showsOriginal = false
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        if let url = urls.first { AppState.shared.open(url) }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        Task {
            await AppState.shared.model.flush()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
