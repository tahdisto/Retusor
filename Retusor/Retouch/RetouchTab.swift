import Editor
import Edits
import SwiftUI

/// The brush, and the strokes painted with it. They're painted and selected on the photo.
struct RetouchTab: View {
    @Bindable var tool: RetouchTool
    let model: EditorModel

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 8) {
                GroupTitle("Brush", help: EditSection.retouch.help)
                VStack(spacing: 4) {
                    SliderRow(title: "Size", help: "How wide the brush is on the screen. Zoom in to paint more finely. ([ and ])", value: tool.brush.size, range: RetouchTool.Brush.sizes, scale: .logarithmic, hasMiddle: false, model: model,
                              set: { tool.brush.size = $0 }, reset: { tool.brush.size = RetouchTool.Brush().size })
                    SliderRow(title: "Hardness", help: "How much of the brush restores the photo fully, before it fades out toward the edge. (⇧[ and ⇧])", value: tool.brush.hardness, range: 0...100, hasMiddle: false, model: model,
                              set: { tool.brush.hardness = $0 }, reset: { tool.brush.hardness = RetouchTool.Brush().hardness })
                }
                Text("Paint over a spot, and it's restored from what's around it. Hold Shift for a straight line.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if model.libraryPhoto?.isLive == true {
                    Text("Only the still of a Live Photo is retouched, not its video.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    GroupTitle("Strokes", help: "Everything painted over so far. A stroke can be selected and deleted at any time. Show Marks shows where they are on the photo.")
                    Spacer(minLength: 0)
                    if model.changedSections.contains(.retouch) {
                        let isHidden = model.hiddenSections.contains(.retouch)
                        Button("Reset Retouch", systemImage: "arrow.counterclockwise") { model.reset(.retouch) }.help("Delete all strokes")
                        Button(isHidden ? "Show Retouch" : "Hide Retouch", systemImage: isHidden ? "eye.slash" : "eye") { model.hiddenSections.formSymmetricDifference([.retouch]) }
                            .help(isHidden ? "Show what Retouch does" : "Look at the photo without Retouch. Exported files keep it.")
                    }
                }
                .iconButtons().controlSize(.small).frame(height: 24)
                Text(summary).font(.callout).foregroundStyle(.secondary)
                HStack {
                    HStack {
                        Button("Previous Stroke", systemImage: "chevron.left") { tool.step(by: -1) }.disabled(tool.marksCount == 0).help("Select the stroke painted before (⌥←)")
                        Button("Next Stroke", systemImage: "chevron.right") { tool.step(by: 1) }.disabled(tool.marksCount == 0).help("Select the stroke painted after (⌥→)")
                        Button("Delete Stroke", systemImage: "trash") { tool.deleteSelected() }.disabled(tool.selected == nil).help("Delete the selected stroke (Delete)")
                    }
                    .iconButtons()
                    Spacer(minLength: 0)
                    GlassToggle(title: "Show Marks", systemImage: "smallcircle.filled.circle", showsTitle: true, isOn: $tool.showsMarks).help("Show where strokes can be selected (H)")
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .disabled(model.isReadOnly)
    }

    private var summary: String {
        let count = tool.strokes.count, outside = tool.outside
        if let selected = tool.selected, let index = tool.strokes.firstIndex(where: { $0.id == selected }) { return "Stroke \(index + 1) of \(count)" }
        let all = count == 0 ? "Nothing painted over yet" : count == 1 ? "1 stroke" : "\(count.formatted()) strokes"
        return outside == 0 ? all : count == 1 ? "1 stroke, outside the crop" : "\(all), \(outside.formatted()) outside the crop"
    }
}

private extension RetouchTool {
    var marksCount: Int { strokes.count - outside }
}
