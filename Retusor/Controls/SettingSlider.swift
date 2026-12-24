import AppKit
import Edits
import Editor
import Engine
import SwiftUI

/// The slider for one number in the settings.
struct SettingSlider: View {
    private let item: SliderItem
    private let model: EditorModel

    init(_ path: WritableKeyPath<EditSettings, Double>, model: EditorModel) {
        item = SliderList[path]
        self.model = model
    }

    var body: some View {
        SliderRow(title: item.title, help: item.help, value: model.settings[keyPath: item.path], range: item.range, step: pow(10, -Double(item.decimals)),
                  decimals: item.decimals, track: item.track, peek: item.peek, model: model,
                  set: { value in model.change { $0[keyPath: item.path] = value } },
                  reset: { model.change { $0[keyPath: item.path] = item.initial } })
    }
}

/// A label that can be dragged, a slider and a field, all for one value. A drag is undone in one step; a double click on
/// the knob or the label puts back the default.
struct SliderRow: View {
    let title: String
    let help: String
    let value: Double
    let range: ClosedRange<Double>
    /// Dragged values are multiples of this; typing can give any.
    var step = 1.0
    var decimals = 0
    var scale = SliderScale.linear
    var track = SliderTrack.plain
    var peek: Overlay?
    let model: EditorModel
    let set: (Double) -> Void
    let reset: () -> Void
    @State private var isDragging = false

    var body: some View {
        HStack(spacing: 8) {
            Text(title)
                .lineLimit(1)
                .frame(width: 84, alignment: .leading)
                .onTapGesture(count: 2, perform: reset)
                .scrubbable(value, step: step, onBegin: begin, onChange: { set(clamped($0)) }, onEnd: end)
            SliderTrackView(fraction: scale.fraction(of: value, in: range), origin: range.lowerBound < 0 ? scale.fraction(of: 0, in: range) : nil, colors: track.colors?.map { Color(nsColor: $0) },
                            onBegin: begin, onChange: { set(clamped((scale.value(at: $0, in: range) / step).rounded() * step)) }, onEnd: end, onReset: reset)
                .accessibilityLabel(title)
                .accessibilityValue(Text(value, format: format))
                .accessibilityAdjustableAction { direction in
                    let fraction = scale.fraction(of: value, in: range) + (direction == .increment ? 0.05 : -0.05)
                    set(clamped((scale.value(at: fraction, in: range) / step).rounded() * step))
                }
            TextField(title, value: Binding(get: { value }, set: { set(clamped($0)) }), format: format)
                .labelsHidden()
                .textFieldStyle(.plain)
                .multilineTextAlignment(.trailing)
                .monospacedDigit()
                .frame(width: 44)
                .arrowSteps(decimals == 2 ? 0.1 : step, value: value) { set(clamped($0)) }
        }
        .font(.callout)
        .help(help)
        .onModifierKeysChanged(mask: .option) { _, keys in
            if isDragging { model.peek = keys.contains(.option) ? peek : nil }
        }
    }

    private var format: FloatingPointFormatStyle<Double> { .number.precision(.fractionLength(0...decimals)).grouping(.never) }

    private func clamped(_ value: Double) -> Double { min(range.upperBound, max(range.lowerBound, value)) }

    private func begin() {
        isDragging = true
        model.beginDrag()
        if NSEvent.modifierFlags.contains(.option) { model.peek = peek }
    }

    private func end() {
        isDragging = false
        model.peek = nil
        model.endDrag()
    }
}
