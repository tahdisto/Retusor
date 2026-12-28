import AppKit
import Editor
import SwiftUI

/// The app's slider, which looks as the system's does and can have a track of colors. A press on the track puts the knob
/// under the pointer and drags from there; a press on the knob drags it from where it is.
struct SliderTrackView: View {
    let fraction: Double
    /// Where the bar starts, for a value that goes both ways from its default. Nil for one that starts at the end.
    var origin: Double?
    /// Paint the whole track as a gradient in place of the filled bar.
    let colors: [Color]?
    let onBegin: () -> Void
    let onChange: (Double) -> Void
    let onEnd: () -> Void
    /// A double click on the knob.
    let onReset: () -> Void
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reducesMotion
    @State private var grab: CGFloat?
    @State private var resetting = false
    @State private var lastKnobPress: Date?

    /// Solid while it rests; held, it swells into a drop of Liquid Glass, as the system's knob does, and the track shows
    /// through it.
    private var knob: some View {
        let isHeld = grab != nil
        return Capsule()
            .fill(isEnabled ? AnyShapeStyle(.white.opacity(isHeld ? 0.06 : 1)) : AnyShapeStyle(Appearance.idleKnob))
            .shadow(color: .black.opacity(isHeld || !isEnabled ? 0 : 0.3), radius: 1.5, y: 0.5)
            .frame(width: SliderGeometry.knobSize.width, height: SliderGeometry.knobSize.height)
            .glassEffect(isHeld ? .clear.interactive() : .identity, in: .capsule)
            .scaleEffect(isHeld && !reducesMotion ? 1.5 : 1)
            .animation(reducesMotion ? nil : .spring(duration: 0.28, bounce: 0.35), value: isHeld)
    }

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let center = SliderGeometry.knobCenter(fraction: fraction, width: width)
            let thickness = colors == nil ? SliderGeometry.plainTrack : SliderGeometry.colorTrack
            ZStack(alignment: .leading) {
                Group {
                    if let colors, colors.count >= 2 {
                        Capsule().fill(LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing))
                            // In Light, an edge, so a track running to white doesn't fade into the panel.
                            .overlay { if colorScheme == .light { Capsule().strokeBorder(.black.opacity(0.14), lineWidth: 0.5) } }
                            .frame(height: thickness)
                    } else {
                        Capsule().fill(Appearance.ink.opacity(contrast == .increased ? 0.5 : 0.14))
                            .frame(height: thickness)
                        if let origin {
                            let start = SliderGeometry.knobCenter(fraction: origin, width: width)
                            Capsule().fill(Color.accentColor).frame(width: abs(center - start), height: thickness).offset(x: min(center, start))
                        } else {
                            Capsule().fill(Color.accentColor).frame(width: SliderGeometry.fillWidth(fraction: fraction, width: width), height: thickness)
                        }
                    }
                }
                // The knob covers it, on or off.
                .opacity(isEnabled ? 1 : 0.45)
                knob
                    .offset(x: center - SliderGeometry.knobSize.width / 2)
            }
            .frame(width: width, height: proxy.size.height)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                guard isEnabled else { return }
                if grab == nil {
                    // On the knob, it drags from where it is; on the track, it jumps under the pointer first.
                    let onKnob = abs(drag.startLocation.x - center) <= SliderGeometry.knobSize.width / 2 + 3
                    if onKnob, let last = lastKnobPress, Date().timeIntervalSince(last) < NSEvent.doubleClickInterval {
                        lastKnobPress = nil
                        resetting = true
                        grab = 0
                        onReset()
                        return
                    }
                    lastKnobPress = onKnob ? Date() : nil
                    grab = onKnob ? drag.startLocation.x - center : 0
                    onBegin()
                    // Only pressed, it stays where it is: a value between two steps would jump to one.
                    if onKnob { return }
                }
                // A drag isn't half of a double click.
                if abs(drag.translation.width) > 2 { lastKnobPress = nil }
                guard !resetting, let grab else { return }
                onChange(SliderGeometry.fraction(atX: drag.location.x - grab, width: width))
            }.onEnded { _ in
                if !resetting { onEnd() }
                resetting = false
                grab = nil
            })
        }
        // Its panel may close while it's held.
        .onDisappear {
            if grab != nil, !resetting { onEnd() }
            (grab, resetting) = (nil, false)
        }
        .frame(minWidth: 40, maxWidth: .infinity)
        .frame(height: 22)
        // Its own arrow, so a cursor left behind by something else (a label's left-right scrub cursor) doesn't stay.
        .pointerStyle(.default)
    }
}

extension View {
    /// What VoiceOver meets in place of a slider drawn here: the system's own. The drawn one would be "unknown" to it.
    func spokenAsSlider(_ title: String, value: Double, in range: ClosedRange<Double>, format: FloatingPointFormatStyle<Double> = .number.precision(.fractionLength(0)),
                        set: @escaping (Double) -> Void, step: @escaping (_ up: Bool) -> Void) -> some View {
        accessibilityRepresentation {
            Slider(value: Binding(get: { value }, set: { set($0) }), in: range) { Text(title) }
                .accessibilityValue(Text(value, format: format))
                .accessibilityAdjustableAction { step($0 == .increment) }
        }
    }
}
