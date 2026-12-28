import AppKit
import Editor
import Edits
import SwiftUI

struct CurveEditor: View {
    let model: EditorModel
    @State private var page = CurvePage.parametric
    @State private var drag: CurveDrag?
    @State private var selected: Int?

    private var curve: CurveSettings { model.value(\.curve) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Picker("Curve", selection: $page) { ForEach(CurvePage.allCases) { Text($0.rawValue).tag($0) } }
                .labelsHidden()
                .pickerStyle(.segmented)
                .buttonSizing(.flexible)
                .controlSize(.small)
                .onChange(of: page) { selected = nil }
                // By undo, a preset or Reset: the number may be another point's by now.
                .onChange(of: page.points(of: curve)) { if drag == nil { selected = nil } }
            graph
                .aspectRatio(1.6, contentMode: .fit)
                .help(page == .parametric ? "Drag up or down to lift or lower the tones under the pointer. Drag a mark along the bottom to change where they end."
                                          : "Click to add a point and drag it. Double-click a point to remove it.")
            if page == .parametric {
                SettingSliders([\.curve.highlights, \.curve.lights, \.curve.darks, \.curve.shadows], model: model)
            } else {
                let points = page.points(of: curve)
                Text(selected.flatMap { points.indices.contains($0) ? points[$0] : nil }
                    .map { "In \(Int(($0.x * 255).rounded()))   Out \(Int(($0.y * 255).rounded()))" } ?? "Click the curve to add a point.")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var graph: some View {
        GeometryReader { geometry in
            Canvas { context, size in draw(context, size) }
                .contentShape(Rectangle())
                // One gesture does everything: with two, the second never got its turn.
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        if drag == nil, value.translation == .zero { begin(at: place(value.startLocation, in: geometry.size)) }
                        guard let drag, value.translation != .zero else { return }
                        model.change { drag.move(to: place(value.location, in: geometry.size), curve: &$0.curve) }
                    }
                    .onEnded { _ in end() })
                .onDisappear { if drag != nil { end() } }
        }
        .background(Appearance.graph)
        .clipShape(.rect(cornerRadius: 5))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Curve")
        .accessibilityChildren {
            ForEach(Array(page.points(of: curve).enumerated()), id: \.offset) { index, point in
                Rectangle()
                    .spokenAsSlider("Point at \(Int((point.x * 255).rounded()))", value: (point.y * 255).rounded(), in: 0...255,
                                    set: { value in model.change { page.movePoint(index, by: value / 255 - point.y, in: &$0.curve) } },
                                    step: { up in model.change { page.movePoint(index, by: up ? 0.02 : -0.02, in: &$0.curve) } })
                    .accessibilityAction(named: "Remove Point") { model.change { page.removePoint(at: CGPoint(x: point.x, y: point.y), from: &$0.curve) } }
            }
        }
        .accessibilityAction(named: "Add Point") { model.change { page.addPoint(to: &$0.curve) } }
        // The parametric curve has its sliders; the others are changed by their points. Last, as an action after it shows it again.
        .accessibilityHidden(page == .parametric)
    }

    private func end() {
        drag = nil
        model.endDrag()
    }

    /// 0…1 with black at the bottom left.
    private func place(_ point: CGPoint, in size: CGSize) -> CGPoint {
        CGPoint(x: point.x / max(1, size.width), y: 1 - point.y / max(1, size.height))
    }

    private func begin(at place: CGPoint) {
        model.beginDrag()
        var curve = curve
        if NSApp.currentEvent?.clickCount == 2, page != .parametric {
            page.removePoint(at: place, from: &curve)
            selected = nil
        } else {
            drag = CurveDrag(at: place, page: page, curve: &curve)
            selected = drag?.point
        }
        model.change { $0.curve = curve }
    }

    private var ink: Color {
        switch page {
        case .parametric, .rgb: Appearance.ink
        case .red: .red
        case .green: .green
        case .blue: .blue
        }
    }

    private func draw(_ context: GraphicsContext, _ size: CGSize) {
        func at(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: x * size.width, y: (1 - y) * size.height) }
        var grid = Path()
        for quarter in [0.25, 0.5, 0.75] {
            grid.move(to: at(quarter, 0))
            grid.addLine(to: at(quarter, 1))
            grid.move(to: at(0, quarter))
            grid.addLine(to: at(1, quarter))
        }
        grid.move(to: at(0, 0))
        grid.addLine(to: at(1, 1))
        context.stroke(grid, with: .color(Appearance.ink.opacity(0.12)), lineWidth: 1)

        let samples = page.samples(of: curve, count: 129)
        var line = Path()
        line.addLines(samples.enumerated().map { at(Double($0.offset) / Double(samples.count - 1), $0.element) })
        context.stroke(line, with: .color(ink), lineWidth: 1.5)
        for (index, point) in page.points(of: curve).enumerated() {
            let center = at(point.x, point.y)
            context.fill(Path(ellipseIn: CGRect(x: center.x - 4, y: center.y - 4, width: 8, height: 8)), with: .color(selected == index ? .accentColor : ink))
        }
        guard page == .parametric else { return }
        for split in [curve.shadowSplit, curve.darkSplit, curve.lightSplit] {
            let foot = at(split / 100, 0)
            var mark = Path()
            mark.addLines([CGPoint(x: foot.x - 5, y: foot.y), CGPoint(x: foot.x, y: foot.y - 9), CGPoint(x: foot.x + 5, y: foot.y)])
            context.fill(mark, with: .color(Appearance.ink.opacity(0.8)))
        }
    }
}
