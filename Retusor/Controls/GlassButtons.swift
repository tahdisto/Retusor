import SwiftUI

/// Every symbol in a box of one size, whatever the shape of its own, so that buttons in a row match.
struct IconLabelStyle: LabelStyle {
    @Environment(\.controlSize) private var size

    func makeBody(configuration: Configuration) -> some View {
        let isSmall = size == .small || size == .mini, box = isSmall ? 14.0 : 16.0
        // The system's own style under it keeps the title for VoiceOver.
        Label { configuration.title } icon: { configuration.icon }
            .labelStyle(.iconOnly)
            .font(.system(size: isSmall ? 10 : 13, weight: .medium))
            .frame(width: box, height: box)
    }
}

extension View {
    /// Round glass buttons with nothing but a symbol.
    func iconButtons() -> some View {
        labelStyle(IconLabelStyle()).buttonStyle(.glass).buttonBorderShape(.circle)
    }
}

/// A setting that's on or off, in the panel.
struct SwitchRow: View {
    let title: String
    let help: String
    @Binding var isOn: Bool
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Toggle(isOn: $isOn) {
            HStack(spacing: 3) {
                Text(title).foregroundStyle(isEnabled ? .primary : .tertiary)
                InfoMark(help)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
            .toggleStyle(.switch)
            .controlSize(.mini)
            .font(.callout)
            .frame(height: 22)
            .accessibilityHint(help)
    }
}

/// A round or a capsule glass button that stays lit while it's on.
struct GlassToggle: View {
    let title: String
    let systemImage: String
    var showsTitle = false
    @Binding var isOn: Bool

    var body: some View {
        let button = Button(title, systemImage: systemImage) { isOn.toggle() }
            .accessibilityAddTraits(isOn ? [.isToggle, .isSelected] : .isToggle)
        Group {
            if showsTitle {
                if isOn { button.buttonStyle(.glassProminent) } else { button.buttonStyle(.glass) }
            } else {
                if isOn { button.labelStyle(IconLabelStyle()).buttonStyle(.glassProminent) } else { button.labelStyle(IconLabelStyle()).buttonStyle(.glass) }
            }
        }
        .buttonBorderShape(showsTitle ? .capsule : .circle)
    }
}
