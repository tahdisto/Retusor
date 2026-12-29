import Editor
import SwiftUI

/// Pictures of the open photo, three in a row.
struct LookGrid<Tiles: View>: View {
    @ViewBuilder let tiles: Tiles

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8, alignment: .top), count: 3), spacing: 8) { tiles }
    }
}

/// The open photo with one look, and the look's name.
struct LookButton: View {
    let name: String
    let picture: CGImage?
    let isChosen: Bool
    let choose: () -> Void

    var body: some View {
        Button(action: choose) {
            VStack(spacing: 3) {
                Color.clear
                    .aspectRatio(4 / 3, contentMode: .fit)
                    .overlay {
                        if let picture { Image(decorative: picture, scale: 2).resizable().scaledToFill() } else { Rectangle().fill(.quaternary) }
                    }
                    .clipShape(.rect(cornerRadius: 6))
                    .overlay { if isChosen { RoundedRectangle(cornerRadius: 6).strokeBorder(Color.accentColor, lineWidth: 2) } }
                // Lines break between words, and not inside X-TRA.
                Text(name.replacingOccurrences(of: "-", with: "\u{2011}"))
                    .font(.caption2.weight(isChosen ? .semibold : .regular))
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }
}

/// Has the pictures drawn again when the photo changes. On its own, so that a slider's steps don't rebuild the grid.
struct LookWatch: View {
    let model: EditorModel
    let update: () -> Void
    let stop: () -> Void

    var body: some View {
        Color.clear
            .onAppear(perform: update)
            .onDisappear(perform: stop)
            .onChange(of: model.value(\.self), update)
            .onChange(of: model.sourceID, update)
            .onChange(of: model.isReadForALook, update)
    }
}
