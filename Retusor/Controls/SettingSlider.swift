import AppKit
import Editor
import Edits
import Engine
import SwiftUI

/// The slider for one number in the settings.
struct SettingSlider: View {
    private let item: SliderItem
    private let model: EditorModel
    private let range: ClosedRange<Double>
    private let initial: Double

    /// `range` is for a slider that can't go as far as the setting at the moment, `initial` for one that starts elsewhere.
    init(_ path: WritableKeyPath<EditSettings, Double>, range: ClosedRange<Double>? = nil, initial: Double? = nil, model: EditorModel) {
        item = SliderList[path]
        self.initial = initial ?? item.initial
        self.range = range ?? item.range
        self.model = model
    }

    var body: some View {
        SliderRow(title: item.title, help: item.help, value: model.value(item.path), range: range, step: pow(10, -Double(item.decimals)),
                  decimals: item.decimals, track: item.track, peek: item.peek, hasMiddle: item.initial == 0, model: model,
                  set: { value in model.change { $0[keyPath: item.path] = value } },
                  reset: { model.change { $0[keyPath: item.path] = initial } })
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
    /// Whether zero is a place to start from in either direction, and not one value among others.
    var hasMiddle = true
    let model: EditorModel
    let set: (Double) -> Void
    let reset: () -> Void
    @State private var isDragging = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.labelWidth) private var labelWidth
    @Environment(\.showsHints) private var showsHints

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 3) {
                Text(title)
                    .foregroundStyle(isEnabled ? .primary : .tertiary)
                    .lineLimit(1)
                InfoMark(help)
            }
            .frame(width: labelWidth + (showsHints ? InfoMark.room : 0), alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture(count: 2, perform: reset)
            .scrubbable(value, step: step, onBegin: begin, onChange: { set(clamped($0)) }, onEnd: end)
            SliderTrackView(fraction: scale.fraction(of: value, in: range), origin: hasMiddle && range.lowerBound < 0 ? scale.fraction(of: 0, in: range) : nil, colors: track.colors?.map { Color(nsColor: $0) },
                            onBegin: begin, onChange: { set(clamped((scale.value(at: $0, in: range) / step).rounded() * step)) }, onEnd: end, onReset: reset)
                .spokenAsSlider(title, value: value, in: range, format: format, set: { set(clamped($0)) }, step: { set(scale.stepped(value, up: $0, in: range, step: step)) })
                .accessibilityHint(help)
            NumberField(title: title, value: value, decimals: decimals, step: decimals == 2 ? 0.1 : step, visit: model.visit) { set(clamped($0)) }
                .frame(width: 44)
        }
        .font(.callout)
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

extension EnvironmentValues {
    /// Of the names of sliders, so that the ones on a tab line up.
    @Entry var labelWidth = 84.0
}
