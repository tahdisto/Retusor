import SwiftUI

/// Laid out like the system's About window, where the version is small and has the number of the build after it.
enum About {
    /// What the app does and its shortcuts, on the web.
    static let page = URL(string: "https://github.com/tahdisto/Retusor#readme")!
    private static var panel: NSPanel?

    static func show() {
        let panel = panel ?? make()
        if !panel.isVisible { panel.center() }
        panel.makeKeyAndOrderFront(nil)
        self.panel = panel
    }

    private static func make() -> NSPanel {
        let content = NSHostingController(rootView: AboutView())
        // The room for the title is part of the view's own padding.
        content.safeAreaRegions = []
        let panel = NSPanel(contentRect: .zero, styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: true)
        panel.contentViewController = content
        // Or it would only get its size once it's shown, and not be in the middle.
        panel.setContentSize(content.view.fittingSize)
        // Not seen, but read out.
        panel.title = "About Retușor"
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        return panel
    }
}

private struct AboutView: View {
    private let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""

    var body: some View {
        VStack(spacing: 4) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 64, height: 64).padding(.bottom, 8).accessibilityHidden(true)
            Text("Retușor").font(.headline)
            Text("Version \(version)").font(.title3).textSelection(.enabled)
            Text("Vibecoded in Moldova 🇲🇩").font(.subheadline).foregroundStyle(.secondary).padding(.top, 4)
        }
        .padding(EdgeInsets(top: 40, leading: 24, bottom: 24, trailing: 24))
        .frame(width: 284)
    }
}
