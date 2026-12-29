import CoreGraphics
import Edits
import Foundation

/// The open photo with every preset, as it would be if it was applied.
@MainActor public final class PresetThumbnails {
    private let pictures: LookThumbnails<UUID>
    var drawn: Int { pictures.drawn }

    public init(delay: Duration = .milliseconds(300)) { pictures = LookThumbnails(delay: delay) }

    /// Nil until it's drawn, and for a preset this version can't use.
    public subscript(id: UUID) -> CGImage? { pictures[id] }

    /// To be called whenever the photo, its settings or the presets may have changed, while they're on screen.
    public func update(from model: EditorModel, presets: [Preset]) {
        pictures.update(from: model) { presets.filter(\.isUsable).compactMap { preset in model.settings(with: preset.edits).map { (preset.id, $0) } } }
    }

    /// The presets are out of sight.
    public func stop() { pictures.stop() }

    func settle() async { await pictures.settle() }
}
