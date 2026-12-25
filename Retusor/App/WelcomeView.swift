import SwiftUI

struct WelcomeView: View {
    let state: AppState
    /// Why the last photo didn't open, if it didn't.
    var problem: String?

    var body: some View {
        VStack(spacing: 14) {
            if state.isCopying {
                ProgressView().frame(height: 44)
            } else {
                Image(systemName: problem == nil ? "photo" : "exclamationmark.triangle")
                    .font(.system(size: 44, weight: .light))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            Text(state.isCopying ? "Copying from Photos…" : problem ?? "Drop a photo here, or open one.")
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
            HStack {
                Button("Open…") { state.openPanel() }
                    .buttonStyle(.glassProminent)
                Button("Open from Photos…") { state.picksFromPhotos = true }
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.capsule)
            .controlSize(.large)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: Appearance.canvas))
    }
}
