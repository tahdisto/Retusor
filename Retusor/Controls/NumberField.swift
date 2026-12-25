import AppKit
import Carbon.HIToolbox
import Editor
import SwiftUI

/// A number beside its slider. What's typed counts once it's finished, by Return or by leaving the field: half of it would
/// already change the photo. Esc takes it back. Up and Down nudge it, with Shift by ten times as much.
struct NumberField: View {
    let title: String
    let value: Double
    let decimals: Int
    /// For Up and Down.
    let step: Double
    /// Changes when another photo is opened: what was being typed isn't for that one.
    let visit: Int
    let set: (Double) -> Void
    /// Nil while nothing has been typed.
    @State private var typed: String?
    @State private var keys = FieldKeys()
    @FocusState private var isFocused: Bool

    var body: some View {
        // As they are now: the value may have changed together with another one.
        let _ = keys.nudge = { amount in
            let start = typed.flatMap(number) ?? value
            typed = nil
            set(start + amount * step)
        }
        let _ = keys.cancel = {
            typed = nil
            isFocused = false
        }
        TextField(title, text: Binding(get: { typed ?? shown }, set: { if $0 != typed ?? shown { typed = $0 } }))
            .labelsHidden()
            .textFieldStyle(.plain)
            .multilineTextAlignment(.trailing)
            .monospacedDigit()
            .focused($isFocused)
            .onChange(of: isFocused) { _, isEditing in if isEditing { keys.listen() } else { keys.stopListening() } }
            .onChange(of: visit) { typed = nil }
            // Its slider, Reset or Undo has the last word over a number that wasn't finished.
            .onChange(of: value) { typed = nil }
            // What they hold holds them.
            .onDisappear { (keys.nudge, keys.cancel) = ({ _ in }, {}); keys.stopListening() }
            // Right away, before whatever ended the typing goes on: opening another photo, exporting or quitting.
            .onReceive(NotificationCenter.default.publisher(for: NSControl.textDidEndEditingNotification)) { _ in take() }
            // Done typing: the canvas's keys work again.
            .onSubmit {
                take()
                isFocused = false
            }
            .accessibilityLabel(title)
    }

    /// Rounded first, or what's a little under zero would be shown with a minus.
    private var shown: String { (rounded(value) + 0).formatted(.number.precision(.fractionLength(0...decimals)).grouping(.never)) }

    private func rounded(_ value: Double) -> Double {
        let places = pow(10, Double(decimals))
        return (value * places).rounded() / places
    }

    /// With no more decimals than are shown.
    private func number(_ text: String) -> Double? { TypedNumber.value(of: text, isWhole: decimals == 0).map(rounded) }

    private func take() {
        guard let text = typed else { return }
        typed = nil
        if let number = number(text) { set(number) }
    }
}

/// A text field takes the arrow keys for its insertion point and Esc for completing words, so they're caught before it
/// while it holds focus.
private final class FieldKeys {
    var nudge: (Double) -> Void = { _ in }
    var cancel: () -> Void = {}
    private var monitor: Any?

    func listen() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown]) { [weak self] event in
            if event.type == .leftMouseDown {
                // A click anywhere else ends the typing before it does what it's for.
                if let window = event.window, let text = window.firstResponder as? NSTextView, !text.visibleRect.contains(text.convert(event.locationInWindow, from: nil)) {
                    window.makeFirstResponder(nil)
                }
                return event
            }
            // Only while a field really is being edited, not one left behind when its section was closed.
            guard let self, NSApp.keyWindow?.firstResponder is NSTextView else { return event }
            let amount = event.modifierFlags.contains(.shift) ? 10.0 : 1
            switch Int(event.keyCode) {
            case kVK_UpArrow: nudge(amount)
            case kVK_DownArrow: nudge(-amount)
            case kVK_Escape: cancel()
            default: return event
            }
            return nil
        }
    }

    func stopListening() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    isolated deinit { stopListening() }
}
