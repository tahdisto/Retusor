import Editor
import Edits
import SwiftUI

/// A title that opens and closes what's under it, with an eye that hides the section's work, a button that undoes it, and a
/// switch where the section can be off.
struct SectionView<Controls: View>: View {
    let section: EditSection
    let model: EditorModel
    var hasSwitch = false
    @Binding var isOpen: Bool
    @ViewBuilder let controls: Controls

    var body: some View {
        let isHidden = model.hiddenSections.contains(section)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                SectionTitle(title: section.title, help: section.help, isOpen: $isOpen)
                if model.changedSections.contains(section) {
                    Button("Reset \(section.title)", systemImage: "arrow.counterclockwise") { model.reset(section) }
                        .disabled(model.isReadOnly)
                        .help("Reset \(section.title)")
                    Button(isHidden ? "Show \(section.title)" : "Hide \(section.title)", systemImage: isHidden ? "eye.slash" : "eye") {
                        model.hiddenSections.formSymmetricDifference([section])
                    }
                    .help(isHidden ? "Show what \(section.title) does" : "Look at the photo without \(section.title). Exported files keep it.")
                }
                if hasSwitch {
                    Toggle(section.title, isOn: Binding(get: { model.isOn(section) }, set: { model.setOn(section, $0) }))
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                        .labelsHidden()
                        .disabled(model.isReadOnly)
                        .help("Switch \(section.title) on or off")
                }
            }
            .iconButtons()
            .controlSize(.small)
            .frame(height: 24)
            if isOpen { controls }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }
}

/// Opens and closes what's under it.
struct SectionTitle: View {
    let title: String
    let help: String
    @Binding var isOpen: Bool

    var body: some View {
        HStack(spacing: 3) {
            Button { isOpen.toggle() } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(isOpen ? 90 : 0))
                        .frame(width: 12)
                    Text(title).font(.headline)
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(isOpen ? "Open" : "Closed")
            .accessibilityHint(help)
            InfoMark(help)
            Spacer(minLength: 0)
        }
        // The rest of the line opens it too.
        .contentShape(Rectangle())
        .onTapGesture { isOpen.toggle() }
    }
}

/// The name of a group of tools that's always open.
struct GroupTitle: View {
    private let title: String
    private let help: String

    init(_ title: String, help: String) { (self.title, self.help) = (title, help) }

    var body: some View {
        HStack(spacing: 3) {
            Text(title).font(.headline).accessibilityHint(help)
            InfoMark(help)
        }
    }
}

struct SettingSliders: View {
    private let paths: [WritableKeyPath<EditSettings, Double>]
    private let model: EditorModel

    init(_ paths: [WritableKeyPath<EditSettings, Double>], model: EditorModel) {
        self.paths = paths
        self.model = model
    }

    var body: some View {
        VStack(spacing: 4) { ForEach(paths, id: \.self) { SettingSlider($0, model: model) } }
    }
}

struct Subheading: View {
    private let title: String
    private let help: String
    @Environment(\.isEnabled) private var isEnabled

    init(_ title: String, help: String) { (self.title, self.help) = (title, help) }

    var body: some View {
        HStack(spacing: 3) {
            Text(title).font(.subheadline.weight(.medium)).foregroundStyle(isEnabled ? .secondary : .quaternary).accessibilityHint(help)
            InfoMark(help)
        }
        .padding(.top, 6)
    }
}

extension Binding<String> {
    /// Whether a section is among the open ones, whose names are kept as one string.
    func contains(_ section: EditSection) -> Binding<Bool> {
        let names = Set(wrappedValue.split(separator: ",").map(String.init))
        return Binding<Bool>(get: { names.contains(section.rawValue) },
                             set: { wrappedValue = ($0 ? names.union([section.rawValue]) : names.subtracting([section.rawValue])).sorted().joined(separator: ",") })
    }
}

/// A setting that's one of a few, in the panel.
struct ChoiceRow<Value: Hashable>: View {
    let title: String
    let help: String
    let choices: [(value: Value, title: String)]
    @Binding var choice: Value
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        HStack {
            HStack(spacing: 3) {
                Text(title).foregroundStyle(isEnabled ? .primary : .tertiary)
                InfoMark(help)
            }
            Spacer()
            Menu(choices.first { $0.value == choice }?.title ?? "") {
                Picker(title, selection: $choice) { ForEach(choices, id: \.value) { Text($0.title).tag($0.value) } }
                    .pickerStyle(.inline)
                    .labelsHidden()
            }
            .menuStyle(.button)
            .buttonStyle(.glass)
            .buttonBorderShape(.capsule)
            .controlSize(.small)
            .fixedSize()
            .accessibilityLabel(title)
            .accessibilityValue(choices.first { $0.value == choice }?.title ?? "")
            .accessibilityHint(help)
        }
        .font(.callout)
        .frame(minHeight: 24)
    }
}
