import AppKit
import Carbon.HIToolbox
import Editor
import SwiftUI

/// A number beside its slider. What's typed counts once it's finished, by Return or by leaving the field; Esc takes it back.
/// Up and Down nudge it, with Shift by ten times as much.
struct NumberField: View {
    let title: String
    let value: Double
    let decimals: Int
    /// For Up and Down.
    let step: Double
    let set: (Double) -> Void
    @State private var text = ""
    @State private var keys = FieldKeys()
    @FocusState private var isFocused: Bool

    private var shown: String { value.formatted(.number.precision(.fractionLength(0...decimals)).grouping(.never)) }

    var body: some View {
        // As they are now: the value may have changed together with another one.
        let _ = keys.nudge = { amount in set((typed ?? value) + amount * step) }
        let _ = keys.cancel = {
            text = shown
            isFocused = false
        }
        TextField(title, text: $text)
            .labelsHidden()
            .textFieldStyle(.plain)
            .multilineTextAlignment(.trailing)
            .monospacedDigit()
            .focused($isFocused)
            .onChange(of: shown, initial: true) { text = shown }
            .onChange(of: isFocused) { _, isEditing in
                if isEditing {
                    keys.listen()
                } else {
                    keys.stopListening()
                    finish()
                }
            }
            .onDisappear { keys.stopListening() }
            // Done typing: the canvas's keys work again.
            .onSubmit { isFocused = false }
            .accessibilityLabel(title)
    }

    /// With no more decimals than are shown. Nil while it's the value's own text, which may leave some out.
    private var typed: Double? {
        let places = pow(10, Double(decimals))
        return text == shown ? nil : TypedNumber.value(of: text, isWhole: decimals == 0).map { ($0 * places).rounded() / places }
    }

    private func finish() {
        if let typed { set(typed) }
        // Also when it wasn't a number, or was out of range.
        text = shown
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
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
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
