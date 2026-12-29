import CoreGraphics
import CoreImage
import Edits
import Engine
import Foundation
import Observation

/// The open photo with several looks, small, to choose one by. Drawn once sliders rest, one after the other.
@MainActor @Observable final class LookThumbnails<ID: Hashable & Sendable> {
    typealias Look = (id: ID, settings: EditSettings)

    private var images: [ID: CGImage] = [:]
    /// Pictures drawn so far, for tests.
    @ObservationIgnored private(set) var drawn = 0
    @ObservationIgnored private var work: Task<Void, Never>?
    /// What was asked for last, and what each picture there is was made of.
    @ObservationIgnored private var wanted: [ID: Made]?
    @ObservationIgnored private var made: [ID: Made] = [:]
    /// The photo the pictures are of. A ProRAW is read again for film and stays the same photo.
    @ObservationIgnored private var visit: Int?
    @ObservationIgnored private let delay: Duration
    @ObservationIgnored private let context = CIContext(options: [.cacheIntermediates: false])

    /// Everything a picture depends on.
    private struct Made: Equatable { var source: UUID, settings: EditSettings }

    init(delay: Duration) { self.delay = delay }

    /// Nil until it's drawn.
    subscript(id: ID) -> CGImage? { images[id] }

    /// `looks` are the photo's whole settings with each one.
    func update(from model: EditorModel, looks: () -> [Look]) {
        if visit != model.visit {
            work?.cancel()
            (images, made, wanted, visit) = ([:], [:], nil, model.visit)
        }
        guard !model.isReadForALook, let source = model.finishedSource else { return }
        let looks = looks().map { look in
            var look = look
            // Strokes are in the source already.
            look.settings.retouch = RetouchSettings()
            return look
        }
        let new = Dictionary(looks.map { ($0.id, Made(source: source.id, settings: $0.settings)) }) { first, _ in first }
        guard new != wanted else { return }
        work?.cancel()
        wanted = new
        for id in made.keys where new[id] == nil { (made[id], images[id]) = (nil, nil) }
        let due = looks.filter { made[$0.id] != new[$0.id] }, renderer = model.renderer, delay = delay
        guard !due.isEmpty else { return work = nil }
        work = Task {
            try? await Task.sleep(for: delay)
            for (id, settings) in due {
                guard !Task.isCancelled else { return }
                let size = renderer.outputSize(settings, source: source)
                var request = RenderRequest(settings: settings, region: CGRect(origin: .zero, size: size.cgSize), scale: min(1, Double(FilmThumbnails.side) / Double(size.longSide)))
                request.caching = .none
                guard let frame = try? await renderer.render(request, source: source), !Task.isCancelled else { continue }
                (images[id], made[id]) = (picture(frame), new[id])
                drawn += 1
            }
            if !Task.isCancelled { work = nil }
        }
    }

    /// They're out of sight. What's drawn stays good for as long as the photo stays as it is.
    func stop() {
        guard let work, !work.isCancelled else { return }
        work.cancel()
        (self.work, wanted) = (nil, nil)
    }

    func settle() async { await work?.value }

    private func picture(_ frame: RenderedFrame) -> CGImage? {
        guard let image = CIImage.drawn(frame.texture) else { return nil }
        return context.createCGImage(image, from: image.extent, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.displayP3)!)
    }
}
