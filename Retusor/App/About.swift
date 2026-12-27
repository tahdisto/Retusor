import AppKit

/// The system's About window, with a line of our own under the version.
enum About {
    /// What the app does and its shortcuts, on the web.
    static let page = URL(string: "https://github.com/tahdisto/Retusor#readme")!

    static func show() {
        let centered = NSMutableParagraphStyle()
        centered.alignment = .center
        NSApp.orderFrontStandardAboutPanel(options: [.applicationName: "Retușor", .credits: NSAttributedString(string: "Vibecoded in Moldova 🇲🇩", attributes: [
            .font: NSFont.systemFont(ofSize: NSFont.systemFontSize), .foregroundColor: NSColor.labelColor, .paragraphStyle: centered,
        ])])
    }
}
