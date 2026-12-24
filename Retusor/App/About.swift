import AppKit

/// The system's About window, with a line of our own under the version.
enum About {
    static func show() {
        let centered = NSMutableParagraphStyle()
        centered.alignment = .center
        NSApp.orderFrontStandardAboutPanel(options: [.applicationName: "Retușor", .credits: NSAttributedString(string: "Vibecoded in Moldova 🇲🇩", attributes: [
            .font: NSFont.systemFont(ofSize: NSFont.systemFontSize), .foregroundColor: NSColor.labelColor, .paragraphStyle: centered,
        ])])
    }
}
