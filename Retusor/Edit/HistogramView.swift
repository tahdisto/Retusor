import Editor
import Engine
import SwiftUI

/// The tones of the photo on the canvas, from black on the left to white on the right.
struct HistogramView: View {
    @Bindable var model: EditorModel
    @Environment(\.showsHints) private var showsHints

    var body: some View {
        Canvas { context, size in
            guard let histogram = model.histogram else { return }
            // One tall bar of black or white would flatten the rest.
            let peak = [histogram.red, histogram.green, histogram.blue].flatMap { $0.dropFirst(2).dropLast(2) }.max() ?? 0
            guard peak > 0 else { return }
            for (bins, color) in [(histogram.red, Color.red), (histogram.green, .green), (histogram.blue, .blue)] {
                var path = Path()
                path.move(to: CGPoint(x: 0, y: size.height))
                for (index, bin) in bins.enumerated() {
                    path.addLine(to: CGPoint(x: Double(index) / Double(bins.count - 1) * size.width, y: size.height * (1 - Double(min(1, bin / peak)))))
                }
                path.addLine(to: CGPoint(x: size.width, y: size.height))
                context.fill(path, with: .color(color.opacity(0.55)))
            }
        }
        .frame(height: 96)
        .background(Appearance.graph)
        .clipShape(.rect(cornerRadius: 5))
        .accessibilityElement()
        .accessibilityLabel("Histogram")
        .accessibilityAddTraits(.isImage)
        .overlay(alignment: .top) {
            HStack {
                mark("Show Clipped Shadows", .shadows, isOn: $model.showsClippedShadows, share: model.histogram?.clippedShadows, color: .blue)
                InfoMark("How much of the photo is dark, medium or light, from black on the left to white on the right. The triangles light up when tones are clipped at that end, with no detail left in them. Click one to mark those places on the photo; exported files don't have the marks.")
                Spacer()
                mark("Show Clipped Highlights", .highlights, isOn: $model.showsClippedHighlights, share: model.histogram?.clippedHighlights, color: .red)
            }
            .padding(.horizontal, 1.5)
            .padding(.vertical, 1)
        }
    }

    private var isPrint: Bool { model.isOnFilm && model.paper != nil && !model.hiddenSections.contains(.film) }

    /// Bright while there's something it would show.
    private func mark(_ title: String, _ end: HistogramWords.End, isOn: Binding<Bool>, share: Double?, color: Color) -> some View {
        Button { isOn.wrappedValue.toggle() } label: {
            Image(systemName: "triangle.fill")
                .font(.caption2)
                .foregroundStyle(isOn.wrappedValue ? color : Appearance.ink.opacity(HistogramWords.isLost(share) ? 0.9 : 0.3))
                .frame(width: 20, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(showsHints ? HistogramWords.help(end, share: share, isPrint: isPrint, isOn: isOn.wrappedValue) : title)
        .accessibilityLabel(title)
        .accessibilityValue(isOn.wrappedValue ? "On" : "Off")
    }
}
