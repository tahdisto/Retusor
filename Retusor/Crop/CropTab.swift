import Editor
import Edits
import SwiftUI

/// The crop's shape, turning, and perspective. The crop itself is dragged on the photo.
struct CropTab: View {
    let state: AppState
    let model: EditorModel
    @State private var showsCustomShape = false

    private var tool: CropTool { state.crop }
    private var geometry: GeometrySettings { model.value(\.geometry) }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            group("Aspect Ratio", help: "The shape of the crop. Drag its corners and edges on the photo.") {
                HStack {
                    shapes.menuStyle(.button).buttonStyle(.glass).buttonBorderShape(.capsule).fixedSize()
                    Button("Swap Sides", systemImage: "rectangle.portrait.rotate") { tool.swapSides() }
                        .iconButtons().help("Make a wide crop tall, or a tall one wide")
                }
            }
            group("Rotate and Flip", help: "Turns the photo by a quarter or mirrors it. Straighten levels a tilted horizon.") {
                HStack {
                    Button("Rotate Left", systemImage: "rotate.left") { tool.turn(clockwise: false) }.help("Rotate left (⌘[)")
                    Button("Rotate Right", systemImage: "rotate.right") { tool.turn(clockwise: true) }.help("Rotate right (⌘])")
                    Button("Flip Horizontally", systemImage: "arrow.left.and.right.righttriangle.left.righttriangle.right") { tool.flip(horizontally: true) }.help("Mirror left to right")
                    Button("Flip Vertically", systemImage: "arrow.up.and.down.righttriangle.up.righttriangle.down") { tool.flip(horizontally: false) }.help("Mirror top to bottom")
                }
                .iconButtons()
                SettingSlider(\.geometry.angle, model: model)
            }
            group("Perspective", help: "Straightens buildings that seem to lean, with the sliders or by lines you draw along what should be upright or level.") {
                SettingSliders([\.geometry.vertical, \.geometry.horizontal], model: model)
                HStack {
                    GlassToggle(title: "Draw Guides", systemImage: "line.diagonal", showsTitle: true, isOn: Bindable(tool).drawsGuides)
                        .hint("Drag along a wall or the horizon, and the photo is straightened by it.")
                    if !geometry.guides.isEmpty { Button("Remove Guides") { tool.removeGuides() }.buttonStyle(.glass).buttonBorderShape(.capsule) }
                }
                if tool.drawsGuides {
                    let left = GeometrySettings.maximumGuides - geometry.guides.count
                    Text(left == 0 ? "That's as many as there can be." : "Drag along a wall or the horizon. Up to \(left) more.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .disabled(model.isReadOnly)
    }

    private func group(_ title: String, help: String, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            GroupTitle(title, help: help)
            content()
        }
    }

    private var shapes: some View {
        Menu(geometry.aspect.title) {
            Picker("Aspect Ratio", selection: Binding(get: { geometry.aspect }, set: { tool.choose($0) })) {
                ForEach(CropAspect.presets, id: \.self) { Text($0.title).tag($0) }
                if !CropAspect.presets.contains(geometry.aspect) { Text(geometry.aspect.title).tag(geometry.aspect) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
            Divider()
            Button("Custom…") { showsCustomShape = true }
        }
        .popover(isPresented: $showsCustomShape, arrowEdge: .leading) {
            CustomShape(start: geometry.aspect) { shape in
                if let shape { tool.choose(shape) }
                showsCustomShape = false
            }
        }
    }
}

private struct CustomShape: View {
    let finish: (CropAspect?) -> Void
    @State private var text: String

    init(start: CropAspect, finish: @escaping (CropAspect?) -> Void) {
        self.finish = finish
        let text = if case .ratio = start { start.title } else { "5:4" }
        _text = State(initialValue: text)
    }

    var body: some View {
        let shape = CropAspect(text)
        VStack(alignment: .leading, spacing: 12) {
            Text("Custom Ratio").font(.headline)
            TextField("Width:Height", text: $text)
                .textFieldStyle(.roundedBorder)
                .onSubmit { if let shape { finish(shape) } }
            Text("Width and height, such as 5:4 or 2.39:1.").font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("Cancel", role: .cancel) { finish(nil) }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Apply") { finish(shape) }.keyboardShortcut(.defaultAction).buttonStyle(.glassProminent).disabled(shape == nil)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.capsule)
        }
        .padding(16)
        .frame(width: 240)
    }
}

/// Under the crop's controls.
struct CropButtons: View {
    let state: AppState
    let model: EditorModel

    var body: some View {
        HStack {
            Button("Reset") { model.reset(.geometry) }
                .disabled(!model.changedSections.contains(.geometry) || model.isReadOnly)
                .hint("The whole photo, not turned and not cropped")
            Spacer()
            Button("Cancel") { state.cancelCrop() }.help("Leave the crop as it was (Esc)")
            Button("Done") { state.leaveTool() }.buttonStyle(.glassProminent).help("Go back to editing (Return)")
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.capsule)
        .controlSize(.large)
        .padding(14)
    }
}
