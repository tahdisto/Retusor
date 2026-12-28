import CoreGraphics
import CoreImage
import Decode
import Edits
import Engine
import Film
import Foundation
import Observation

/// The open photo on every film, small, to choose one by. Drawn once sliders rest, one film after the other.
@MainActor @Observable public final class FilmThumbnails {
    /// The long side, in pixels.
    public static let side = 160

    private var images: [String: CGImage] = [:]
    /// Films drawn so far, for tests.
    @ObservationIgnored private(set) var drawn = 0
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var shown: Shown?
    /// The photo the pictures are of. A ProRAW is read again for film and stays the same photo.
    @ObservationIgnored private var visit: Int?
    @ObservationIgnored private let delay: Duration
    @ObservationIgnored private let context = CIContext(options: [.cacheIntermediates: false])

    /// Everything a thumbnail depends on.
    private struct Shown: Equatable { var source: UUID, settings: EditSettings }

    public init(delay: Duration = .milliseconds(300)) { self.delay = delay }

    /// Nil until it's drawn.
    public subscript(id: String) -> CGImage? { images[id] }

    /// To be called whenever the photo or its settings may have changed, while the films are on screen.
    public func update(from model: EditorModel) {
        if visit != model.visit {
            work?.cancel()
            (images, shown, visit) = ([:], nil, model.visit)
        }
        guard let source = model.finishedSource else { return }
        var settings = model.settings
        // The film is what differs, and grain and halos are too small to see.
        (settings.halation, settings.grain) = (HalationSettings(), GrainSettings())
        // Strokes are in the source already.
        settings.retouch = RetouchSettings()
        (settings.film.isOn, settings.film.film, settings.film.format) = (true, "", .small)
        let wanted = Shown(source: source.id, settings: settings)
        guard wanted != shown else { return }
        work?.cancel()
        shown = wanted
        let renderer = model.renderer, delay = delay, push = settings.film.push
        work = Task {
            try? await Task.sleep(for: delay)
            let size = renderer.outputSize(settings, source: source), scale = min(1, Double(Self.side) / Double(size.longSide))
            for film in FilmCatalog.shared.films {
                guard !Task.isCancelled else { return }
                settings.film.film = film.id
                // As it would be if it was chosen.
                settings.film.push = min(push, EditorModel.pushRange(film).upperBound)
                var request = RenderRequest(settings: settings, region: CGRect(origin: .zero, size: size.cgSize), scale: scale)
                request.caching = .none
                guard let frame = try? await renderer.render(request, source: source), !Task.isCancelled else { continue }
                images[film.id] = picture(frame)
                drawn += 1
            }
            if !Task.isCancelled { work = nil }
        }
    }

    /// The films are out of sight.
    public func stop() {
        // Finished, they're good for as long as the photo stays as it is.
        guard let work, !work.isCancelled else { return }
        work.cancel()
        shown = nil
        self.work = nil
    }

    func settle() async { await work?.value }

    private func picture(_ frame: RenderedFrame) -> CGImage? {
        guard let image = CIImage.drawn(frame.texture) else { return nil }
        return context.createCGImage(image, from: image.extent, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.displayP3)!)
    }
}
