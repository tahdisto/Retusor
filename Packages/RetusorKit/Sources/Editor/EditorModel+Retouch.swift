import Edits
import Engine
import Foundation
import Retouch

/// Strokes on the open photo. They're worked out one after the other beside the drawing, while sliders and more strokes go on.
extension EditorModel {
    /// The photo with strokes over it.
    struct Version {
        var strokes: [RetouchStroke]
        var source: SourceImage
    }

    /// How long new strokes are gathered before they're shown together.
    static let retouchPause = Duration.milliseconds(250)
    private static let nothingAround = "There's nothing left around this stroke to restore it from. Paint a smaller part at a time."
    private static let someLeft = "A part of this stroke couldn't be restored. Paint over what's left."

    /// What the finished picture is made from: the photo with its strokes, as far as they're worked out.
    public var finishedSource: SourceImage? { settings.retouch.strokes.isEmpty ? photo?.source : version?.source ?? photo?.source }
    /// What the canvas is drawn from. The original has no strokes, and neither has a photo whose retouching is hidden.
    var shownSource: SourceImage? { shownSettings.retouch.strokes.isEmpty ? photo?.source : finishedSource }

    private var isRetouchDue: Bool {
        let strokes = settings.retouch.strokes
        return strokes != version?.strokes ?? [] && strokes != failedStrokes
    }

    /// Has strokes worked out that aren't yet, and those that were taken back left out.
    func retouch() {
        noteWork()
        // One that was taken back needn't be waited for.
        if retouching != nil, !settings.retouch.strokes.starts(with: strokesAsked) { stopRetouching() }
        guard retouching == nil, let photo, phase == .ready, isRetouchDue else { return }
        let ticket = ticket
        retouchRound += 1
        let round = retouchRound
        func isCurrent() -> Bool { !Task.isCancelled && ticket == self.ticket && photo.source.id == self.photo?.source.id }
        retouching = Task {
            while isCurrent(), isRetouchDue {
                let strokes = settings.retouch.strokes
                strokesAsked = strokes
                do {
                    let result = try await exporter.retoucher.retouched(photo.source, strokes, within: Self.retouchPause)
                    guard isCurrent() else { break }
                    note(result.strokes, isPainting: true, unfinished: result.unfinished)
                    // Taken back meanwhile, a stroke is never shown. It stays known for a redo.
                    guard settings.retouch.strokes.starts(with: result.strokes) else { continue }
                    version = Version(strokes: result.strokes, source: result.source)
                    pictureChanged()
                } catch {
                    guard isCurrent() else { break }
                    // Not again at every step of a slider, only once the strokes are others.
                    failedStrokes = strokes
                    notice = "A spot couldn't be restored. \(Self.words(error))"
                    noteWork()
                }
            }
            guard ticket == self.ticket, round == retouchRound else { return }
            retouching = nil
            // A ProRAW may have been read the other way meanwhile.
            retouch()
        }
    }

    func stopRetouching() {
        retouching?.cancel()
        (retouching, strokesAsked) = (nil, [])
        retouchRound += 1
    }

    /// For a photo that isn't on screen yet: without its strokes it would have its spots back for a moment. Those that take long
    /// to find come later. Nil if that fails, to be tried again and told of once it's there.
    func laid(over source: SourceImage) async -> Version? {
        let strokes = settings.retouch.strokes
        // One without strokes doesn't ask the retoucher for anything, and what it has of the last photo can be large.
        await exporter.retoucher.forgetReleased()
        guard !strokes.isEmpty, let result = try? await exporter.retoucher.retouched(source, strokes, within: Self.retouchPause, waitsForOne: false) else { return nil }
        return Version(strokes: result.strokes, source: result.source)
    }

    /// Where strokes are copied from is saved with them. That's no edit, so nothing else says that there's something to save.
    func note(_ strokes: [RetouchStroke], isPainting: Bool = false, unfinished: Set<Int> = []) {
        var isNew = false
        for stroke in strokes {
            guard let sources = stroke.sources else { continue }
            let known = settings.retouch.strokes.first { $0 == stroke }
            guard known == nil || known?.sources != sources else { continue }
            history.note(sources, of: stroke)
            guard known != nil else { continue }
            isNew = true
            if isPainting, sources.pieces.isEmpty { notice = Self.nothingAround } else if isPainting, unfinished.contains(stroke.id) { notice = Self.someLeft }
        }
        if isNew { saveSoon() }
    }

    /// A stroke is in work until it's on screen. While it's hidden, until it's worked out.
    func noteWork() {
        let strokes = settings.retouch.strokes, done = shownSettings.retouch.strokes.isEmpty ? version?.strokes ?? [] : drawnStrokes
        set(\.strokesInWork, strokes == failedStrokes ? [] : Set(strokes.filter { !done.contains($0) }.map(\.id)))
        set(\.sourceID, finishedSource?.id)
    }
}
