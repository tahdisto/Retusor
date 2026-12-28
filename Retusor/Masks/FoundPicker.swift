import Editor
import Edits
import Subjects
import SwiftUI

/// Asks which of the people in the photo the mask is for.
struct FoundPicker: View {
    let found: [Found]
    let cutouts: [Int: CGImage]
    /// Gets those that were chosen, or none.
    let finish: (Set<Int>) -> Void
    @State private var chosen: Set<Int> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Choose People").font(.headline)
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(96), spacing: 8), count: min(3, found.count)), spacing: 8) { ForEach(found) { choice($0) } }
            }
            .frame(maxHeight: 280)
            .scrollBounceBehavior(.basedOnSize)
            .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Cancel", role: .cancel) { finish([]) }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Add Mask") { finish(chosen) }.keyboardShortcut(.defaultAction).buttonStyle(.glassProminent).disabled(chosen.isEmpty)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.capsule)
        }
        .padding(16)
    }

    private func choice(_ one: Found) -> some View {
        let isChosen = chosen.contains(one.id), name = one.mask.name
        return Button { chosen.formSymmetricDifference([one.id]) } label: {
            VStack(spacing: 4) {
                Group {
                    if let picture = cutouts[one.id] { Image(decorative: picture, scale: 1).resizable().scaledToFit() } else { Image(systemName: "person").font(.title) }
                }
                .padding(6)
                .frame(width: 96, height: 96)
                .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 8))
                .overlay { if isChosen { RoundedRectangle(cornerRadius: 8).strokeBorder(Color.accentColor, lineWidth: 2) } }
                .overlay(alignment: .topTrailing) {
                    if isChosen { Image(systemName: "checkmark.circle.fill").symbolRenderingMode(.palette).foregroundStyle(.white, Color.accentColor).padding(5) }
                }
                Text(name).font(.caption).lineLimit(1)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
        .accessibilityAddTraits(isChosen ? [.isToggle, .isSelected] : .isToggle)
    }
}

private extension FoundMask {
    var name: String { if case .person(let index) = kind { "Person \(index + 1)" } else { "Everyone" } }
}
