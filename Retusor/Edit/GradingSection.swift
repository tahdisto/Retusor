import AppKit
import Editor
import Edits
import SwiftUI

struct GradingSection: View {
    let model: EditorModel

    var body: some View {
        HStack(spacing: 14) {
            wheel("Shadows", \.shadows)
            wheel("Midtones", \.midtones)
            wheel("Highlights", \.highlights)
        }
        .padding(.bottom, 4)
        SettingSlider(\.grading.balance, model: model)
    }

    private func wheel(_ title: String, _ path: WritableKeyPath<GradingSettings, GradeWheel>) -> some View {
        let group: WritableKeyPath<EditSettings, GradingSettings> = \.grading
        let wheel = model.value(\.grading)[keyPath: path], luminance = SliderList[group.appending(path: path).appending(path: \.luminance)]
        return VStack(spacing: 4) {
            Text(title).font(.caption)
            ColorWheel(hue: wheel.hue, saturation: wheel.saturation, onBegin: model.beginDrag, onChange: { hue, saturation in
                model.change {
                    $0.grading[keyPath: path].hue = hue
                    $0.grading[keyPath: path].saturation = saturation
                }
            }, onEnd: model.endDrag)
            .aspectRatio(1, contentMode: .fit)
            .accessibilityRepresentation {
                Slider(value: Binding(get: { wheel.hue }, set: { hue in model.change { $0.grading[keyPath: path].hue = hue } }), in: 0...360, step: 5) { Text("\(title) Hue") }
                Slider(value: Binding(get: { wheel.saturation }, set: { saturation in model.change { $0.grading[keyPath: path].saturation = saturation } }), in: 0...100, step: 5) {
                    Text("\(title) Saturation")
                }
            }
            HStack(spacing: 8) {
                number("H", "\(title) Hue", wheel.hue, 0...360) { hue in model.change { $0.grading[keyPath: path].hue = hue } }
                number("S", "\(title) Saturation", wheel.saturation, 0...100) { saturation in model.change { $0.grading[keyPath: path].saturation = saturation } }
            }
            SliderTrackView(fraction: SliderScale.linear.fraction(of: wheel.luminance, in: luminance.range), colors: [.black, .white], onBegin: model.beginDrag,
                            onChange: { fraction in model.change { $0[keyPath: luminance.path] = SliderScale.linear.value(at: fraction, in: luminance.range).rounded() } },
                            onEnd: model.endDrag, onReset: { model.change { $0[keyPath: luminance.path] = 0 } })
                .hint(luminance.help)
                .spokenAsSlider("\(title) Luminance", value: wheel.luminance, in: luminance.range, set: { value in model.change { $0[keyPath: luminance.path] = value } },
                                step: { up in model.change { $0[keyPath: luminance.path] = SliderScale.linear.stepped(wheel.luminance, up: up, in: luminance.range, step: 1) } })
            number("L", "\(title) Luminance", wheel.luminance, luminance.range) { value in model.change { $0[keyPath: luminance.path] = value } }
        }
    }

    /// A letter and a field to type in, as the wheel alone takes a mouse.
    private func number(_ letter: String, _ title: String, _ value: Double, _ range: ClosedRange<Double>, _ set: @escaping (Double) -> Void) -> some View {
        HStack(spacing: 1) {
            Text(letter).accessibilityHidden(true)
            NumberField(title: title, value: value, decimals: 0, step: 1, visit: model.visit) { set(min(range.upperBound, max(range.lowerBound, $0))) }
                .frame(width: 23)
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
        .help(title)
    }
}

/// Angle is hue, distance from the center is saturation.
private struct ColorWheel: View {
    let hue: Double
    let saturation: Double
    let onBegin: () -> Void
    let onChange: (Double, Double) -> Void
    let onEnd: () -> Void
    @State private var isDragging = false
    /// Between a double click and letting go.
    @State private var isReset = false

    var body: some View {
        GeometryReader { geometry in
            let side = min(geometry.size.width, geometry.size.height), radius = side / 2 - 5, angle = hue * .pi / 180
            ZStack {
                // Hue runs counterclockwise from red at the right, as the drag and the dot measure it; SwiftUI's
                // angular gradient runs clockwise, so its stops go through the hues backwards.
                Circle()
                    .fill(AngularGradient(colors: stride(from: 360.0, through: 0, by: -30).map { Color(hue: $0 / 360, saturation: 0.9, brightness: 0.9) }, center: .center))
                    .overlay { Circle().fill(RadialGradient(colors: [Color(white: 0.5), Color(white: 0.5).opacity(0)], center: .center, startRadius: 0, endRadius: side / 2)) }
                Circle().fill(.white).frame(width: 10, height: 10).shadow(color: .black.opacity(0.5), radius: 1.5)
                    .offset(x: cos(angle) * saturation / 100 * radius, y: -sin(angle) * saturation / 100 * radius)
            }
            .contentShape(Circle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { value in
                    if !isDragging {
                        isDragging = true
                        onBegin()
                        if NSApp.currentEvent?.clickCount == 2 {
                            isReset = true
                            onChange(0, 0)
                        }
                    }
                    guard !isReset else { return }
                    let x = value.location.x - side / 2, y = side / 2 - value.location.y, degrees = atan2(y, x) * 180 / .pi
                    onChange((degrees < 0 ? degrees + 360 : degrees).rounded(), min(100, hypot(x, y) / radius * 100).rounded())
                }
                .onEnded { _ in end() })
            .onDisappear { end() }
        }
        .hint("Drag to lay in a color. Double-click to take it out.")
    }

    private func end() {
        if isDragging { onEnd() }
        (isDragging, isReset) = (false, false)
    }
}
