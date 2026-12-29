import Editor
import Edits
import Subjects
import SwiftUI

/// The masks of the photo, and what the selected one changes. They're painted and dragged on the photo.
struct MasksTab: View {
    @Bindable var tool: MaskTool
    let model: EditorModel
    @State private var isSlow = false
    @Environment(\.showsHints) private var showsHints

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 8) {
                header
                add
                if !tool.rows.isEmpty { VStack(spacing: 2) { ForEach(tool.rows) { MaskRow(row: $0, isSelected: tool.selected == $0.id, tool: tool) } } }
                if let note { Text(note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                if model.libraryPhoto?.isLive == true {
                    Text("Only the still of a Live Photo is changed by masks, not its video.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            // Another mask has fields of its own: a number that's being typed isn't for it.
            if let selected = tool.selected { SelectedMask(tool: tool, model: model).id(selected) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .disabled(model.isReadOnly)
        .task(id: tool.finding == .searching) {
            isSlow = false
            guard tool.finding == .searching else { return }
            try? await Task.sleep(for: .milliseconds(300))
            if !Task.isCancelled { isSlow = true }
        }
        .onChange(of: tool.finding) { _, finding in if case .nothing(let kind) = finding { AccessibilityNotification.Announcement(Self.nothing(kind)).post() } }
    }

    private var header: some View {
        HStack(spacing: 10) {
            GroupTitle("Masks", help: EditSection.masks.help)
            Spacer(minLength: 0)
            if model.changedSections.contains(.masks) {
                let isHidden = model.hiddenSections.contains(.masks)
                Button("Reset Masks", systemImage: "arrow.counterclockwise") { model.reset(.masks) }.help("Delete all masks")
                Button(isHidden ? "Show Masks" : "Hide Masks", systemImage: isHidden ? "eye.slash" : "eye") { model.hiddenSections.formSymmetricDifference([.masks]) }
                    .help(isHidden ? "Show what Masks does" : "Look at the photo without Masks. Exported files keep it.")
            }
        }
        .iconButtons().controlSize(.small).frame(height: 24)
    }

    private var add: some View {
        HStack(spacing: 10) {
            Menu("Add Mask", systemImage: "plus") { AddMaskItems(tool: tool) }
                .menuStyle(.button).buttonStyle(.glass).buttonBorderShape(.capsule).fixedSize()
                .disabled(!tool.canAdd)
                .help(tool.rows.count >= MaskSettings.most ? "A photo can have \(MaskSettings.most) masks." : showsHints ? "Change only a part of the photo" : "")
                .popover(isPresented: Binding(get: { choices != nil }, set: { if !$0 { tool.choose([]) } }), arrowEdge: .leading) {
                    if let choices { FoundPicker(found: choices, cutouts: tool.cutouts) { tool.choose($0) } }
                }
            if isSlow { ProgressView().controlSize(.small).accessibilityLabel("Searching the photo") }
        }
    }

    private var choices: [Found]? { if case .choosing(let found) = tool.finding { found } else { nil } }

    private var note: String? {
        if case .nothing(let kind) = tool.finding { return Self.nothing(kind) }
        return tool.rows.isEmpty ? "A mask changes light, color and sharpness in one part of the photo." : nil
    }

    private static func nothing(_ kind: FoundMask.Kind) -> String { kind == .subject ? "No subject was found in this photo." : "No people were found in this photo." }
}

/// In the tab and in the Image menu.
struct AddMaskItems: View {
    let tool: MaskTool
    var before = {}

    var body: some View {
        item("Brush", .brush) { tool.addBrush() }
        item("Linear Gradient", .linear) { tool.addLinear() }
        item("Radial Gradient", .radial) { tool.addRadial() }
        Divider()
        item("Subject", .subject) { tool.addSubject() }
        item("People", .people) { tool.addPeople() }
    }

    private func item(_ title: String, _ kind: MaskTool.Row.Kind, add: @escaping () -> Void) -> some View {
        Button(title, systemImage: kind.symbol) {
            before()
            add()
        }
    }
}

extension MaskTool.Row.Kind {
    var symbol: String {
        switch self { case .brush: "paintbrush.pointed"; case .linear: "rectangle.tophalf.filled"; case .radial: "circle.circle"; case .subject: "person.and.background.dotted"; case .person: "person"; case .people: "person.2" }
    }
}

private struct MaskRow: View {
    let row: MaskTool.Row
    let isSelected: Bool
    let tool: MaskTool

    var body: some View {
        HStack(spacing: 8) {
            Button { tool.selected = isSelected ? nil : row.id } label: {
                HStack(spacing: 8) {
                    Image(systemName: row.kind.symbol).frame(width: 20)
                    Text(row.name).lineLimit(1)
                    Spacer(minLength: 0)
                    if row.isInverted { Text("Inverted").font(.caption).foregroundStyle(.secondary) }
                }
                .foregroundStyle(row.isOn ? .primary : .tertiary)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(row.name)
            .accessibilityValue([row.isInverted ? "Inverted" : nil, row.isOn ? nil : "Hidden"].compactMap(\.self).joined(separator: ", "))
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            Button(row.isOn ? "Hide \(row.name)" : "Show \(row.name)", systemImage: row.isOn ? "eye" : "eye.slash") { tool.setOn(row.id, !row.isOn) }
                .iconButtons().controlSize(.small)
                .help(row.isOn ? "Leave this mask out of the photo, also in exported files" : "Use this mask again")
        }
        .font(.callout)
        .padding(EdgeInsets(top: 0, leading: 8, bottom: 0, trailing: 6))
        .frame(height: 30)
        .background { if isSelected { RoundedRectangle(cornerRadius: 8).fill(Color.accentColor.opacity(0.25)) } }
        .contextMenu {
            Button("Duplicate", systemImage: "plus.square.on.square") { tool.duplicate(row.id) }.disabled(!tool.canAdd)
            Button("Invert", systemImage: "circle.righthalf.filled.inverse") { tool.invert(row.id) }
            Divider()
            Button("Delete", systemImage: "trash", role: .destructive) { tool.delete(row.id) }
        }
    }
}

private struct SelectedMask: View {
    @Bindable var tool: MaskTool
    let model: EditorModel

    var body: some View {
        if let row = tool.rows.first(where: { $0.id == tool.selected }) {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 8) {
                    GroupTitle(row.name, help: "Invert changes everything but what the mask covers. Show Mask paints it red on the photo, to see how far it goes.")
                    HStack {
                        GlassToggle(title: "Invert", systemImage: "circle.righthalf.filled.inverse", showsTitle: true, isOn: Binding(get: { row.isInverted }, set: { _ in tool.invert(row.id) }))
                            .hint("Change everything but what the mask covers")
                        GlassToggle(title: "Show Mask", systemImage: "circle.dashed", showsTitle: true, isOn: $tool.showsMask).help("Show in red what the mask covers (O)")
                        Spacer(minLength: 0)
                        Button("Delete Mask", systemImage: "trash") { tool.delete(row.id) }.iconButtons().help("Delete this mask (Delete)")
                    }
                    if let feather = tool.feather {
                        SliderRow(title: "Feather", help: "How softly the ellipse fades out toward its edge.", value: feather, range: 0...100, hasMiddle: false, model: model,
                                  set: { tool.setFeather($0) }, reset: { tool.setFeather(MaskEllipse.usualFeather) })
                    }
                }
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        GroupTitle("Brush", help: "Adds to the mask where you paint, or takes away with the eraser.")
                        Spacer(minLength: 0)
                        GlassToggle(title: "Eraser", systemImage: "eraser", showsTitle: true, isOn: $tool.brush.isErasing).help("Take away from the mask (X). Hold Option for one stroke.")
                    }
                    .controlSize(.small)
                    VStack(spacing: 4) {
                        SliderRow(title: "Size", help: "How wide the brush is on the screen. Zoom in to paint more finely. ([ and ])", value: tool.brush.size, range: RetouchTool.Brush.sizes, scale: .logarithmic, hasMiddle: false, model: model,
                                  set: { tool.brush.size = $0 }, reset: { tool.brush.size = MaskTool.Brush().size })
                        SliderRow(title: "Hardness", help: "How much of the brush covers the photo fully, before it fades out toward the edge. (⇧[ and ⇧])", value: tool.brush.hardness, range: 0...100, hasMiddle: false, model: model,
                                  set: { tool.brush.hardness = $0 }, reset: { tool.brush.hardness = MaskTool.Brush().hardness })
                    }
                    Text(row.kind == .brush ? "Paint over the part of the photo to change. Hold Shift for a straight line." : "Paint to add to the mask, or erase from it.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                group("Light", help: "How bright the photo is inside the mask.", SliderList.maskLight)
                group("Color", help: "The colors inside the mask.", SliderList.maskColor)
                group("Effects", help: "Detail, haze and sharpness inside the mask.", SliderList.maskEffects)
            }
        }
    }

    private func group(_ title: String, help: String, _ items: [SliderList.MaskItem]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            GroupTitle(title, help: help)
            VStack(spacing: 4) { ForEach(items) { MaskSlider(item: $0, tool: tool, model: model) } }
        }
    }
}

/// On its own, so that only the one that's moved is drawn again.
private struct MaskSlider: View {
    let item: SliderList.MaskItem
    let tool: MaskTool
    let model: EditorModel

    var body: some View {
        SliderRow(title: item.title, help: item.help, value: tool.value(item.path), range: item.range, step: pow(10, -Double(item.decimals)), decimals: item.decimals, track: item.track, peek: item.peek, model: model,
                  set: { value in tool.change { $0[keyPath: item.path] = value } }, reset: { tool.change { $0[keyPath: item.path] = 0 } })
    }
}
