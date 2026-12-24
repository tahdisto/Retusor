import AppKit
import SwiftUI

/// What a field's key monitor reads. The monitor outlives the view value that installed it, so reading the value and
/// applying the step go through here, refreshed on every redraw.
private final class ArrowStepper {
    var value = 0.0
    var change: (Double) -> Void = { _ in }
    private var monitor: Any?

    /// Takes Up and Down while the field holds focus: one step, or ten with Shift.
    func listen(step: Double) {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            // Only while a field really is being edited, not one left behind when its section was closed.
            guard let self, event.keyCode == 126 || event.keyCode == 125, NSApp.keyWindow?.firstResponder is NSTextView else { return event }
            let amount = step * (event.modifierFlags.contains(.shift) ? 10 : 1)
            change(value + (event.keyCode == 126 ? amount : -amount))
            return nil
        }
    }

    func stopListening() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    isolated deinit { stopListening() }
}

/// A text field takes the arrow keys for its insertion point, so they are caught while it holds focus.
private struct ArrowSteps: ViewModifier {
    let step: Double
    let value: Double
    let change: (Double) -> Void
    @FocusState private var isFocused: Bool
    @State private var stepper = ArrowStepper()

    func body(content: Content) -> some View {
        content
            .focused($isFocused)
            .onChange(of: isFocused) { _, editing in editing ? stepper.listen(step: step) : stepper.stopListening() }
            .onChange(of: value, initial: true) { _, value in
                stepper.value = value
                stepper.change = change
            }
            .onDisappear { stepper.stopListening() }
            // Done typing: the canvas's keys work again.
            .onSubmit { isFocused = false }
            .onExitCommand { isFocused = false }
    }
}

extension View {
    /// Up and Down nudge the value of the focused field, with Shift by ten times as much.
    func arrowSteps(_ step: Double, value: Double, change: @escaping (Double) -> Void) -> some View {
        modifier(ArrowSteps(step: step, value: value, change: change))
    }
}
