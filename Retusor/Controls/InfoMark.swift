import AppKit
import SwiftUI

enum Hints {
    static let defaultsKey = "showsHints"
}

extension EnvironmentValues {
    /// Whether tools have a mark beside them that explains them. A switch in Settings.
    @Entry var showsHints = true
}

/// A small ⓘ beside the name of a tool. Pointed at, it says what the tool does.
struct InfoMark: View {
    /// What a row's name needs in addition to its own width.
    static let room = 16.0

    let text: String
    @State private var isPointedAt = false
    @State private var isShown = false
    @Environment(\.showsHints) private var showsHints

    init(_ text: String) { self.text = text }

    var body: some View {
        if showsHints {
            Image(systemName: "info.circle")
                .font(.system(size: 10))
                .foregroundStyle(isPointedAt ? .secondary : .tertiary)
                .frame(width: 13, height: 16)
                .contentShape(Rectangle())
                .background { HintAnchor(text: isShown ? text : nil) }
                .pointerStyle(.default)
                .onHover { isPointedAt = $0 }
                // Also beside a tool that's off: there it's wanted most.
                .environment(\.isEnabled, true)
                .task(id: isPointedAt) {
                    // Not for a pointer that's only passing.
                    if isPointedAt { try? await Task.sleep(for: .milliseconds(200)) }
                    if !Task.isCancelled { isShown = isPointedAt }
                }
                // VoiceOver reads the text with the tool itself.
                .accessibilityHidden(true)
        }
    }
}

/// A row in a sheet or in Settings, whose control is given its name with the mark. VoiceOver reads the text with the control.
struct ExplainedRow<Control: View>: View {
    private let label: ExplainedLabel
    private let control: (ExplainedLabel) -> Control

    init(_ title: String, help: String, @ViewBuilder control: @escaping (ExplainedLabel) -> Control) {
        (label, self.control) = (ExplainedLabel(title: title, help: help), control)
    }

    var body: some View { control(label).accessibilityHint(label.help) }
}

struct ExplainedLabel: View {
    let title: String
    let help: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(title)
            InfoMark(help)
        }
    }
}

extension View {
    /// A tooltip that explains a tool, and is switched off along with the marks.
    func hint(_ text: String) -> some View { modifier(Hint(text: text)) }
}

private struct Hint: ViewModifier {
    let text: String
    @Environment(\.showsHints) private var showsHints

    func body(content: Content) -> some View { content.help(showsHints ? text : "") }
}

/// Shows the text next to itself. SwiftUI's popover would take the keyboard from a number that's being typed.
private struct HintAnchor: NSViewRepresentable {
    let text: String?

    func makeNSView(context: Context) -> Anchor { Anchor() }
    func updateNSView(_ view: Anchor, context: Context) { view.show(text) }
    static func dismantleNSView(_ view: Anchor, coordinator: ()) { view.show(nil) }

    final class Anchor: NSView {
        private var popover: NSPopover?

        func show(_ text: String?) {
            guard let text, let pane else {
                popover?.close()
                return popover = nil
            }
            guard popover == nil else { return }
            let popover = NSPopover()
            popover.behavior = .applicationDefined
            popover.animates = false
            let content = NSHostingController(rootView: Text(text).font(.callout).fixedSize(horizontal: false, vertical: true).frame(width: 230, alignment: .leading).padding(12))
            popover.contentViewController = content
            // Known only after it's shown, its size would move it away from the mark.
            popover.contentSize = content.view.fittingSize
            // At the edge, where it covers none of the tools.
            let place = pane.convert(bounds, from: self)
            popover.show(relativeTo: CGRect(x: pane.bounds.minX, y: place.minY, width: 1, height: place.height), of: pane, preferredEdge: .minX)
            self.popover = popover
        }

        /// The panel, or all of a sheet.
        private var pane: NSView? {
            var view: NSView = self
            while let parent = view.superview {
                if parent is NSSplitView { return view }
                view = parent
            }
            return window?.contentView
        }

        override func viewDidMoveToWindow() { if window == nil { show(nil) } }
    }
}
