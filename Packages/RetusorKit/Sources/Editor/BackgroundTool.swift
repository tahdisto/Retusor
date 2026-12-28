import CoreGraphics
import Edits
import Observation
import Subjects

/// Takes the background of a photo away: everything but what stands out in it, as macOS sees it.
@MainActor @Observable public final class BackgroundTool {
    @ObservationIgnored private let model: EditorModel
    /// Everything in the foreground of a picture, as one. For tests to replace.
    @ObservationIgnored var find: @Sendable (CGImage) async throws -> [Found]
    @ObservationIgnored private var searching: Task<Void, Never>?
    /// What the last search ended with, when there's something to tell about it.
    @ObservationIgnored private var told: String?
    /// The visit to a photo during which it searches.
    private var search: Int?

    public init(model: EditorModel, finder: SubjectFinder) {
        self.model = model
        find = { try await finder.subjects(in: $0) }
    }

    public var isRemoved: Bool { model.value(\.cutout) != nil }
    public var isSearching: Bool { search == model.visit }

    public func remove() {
        guard model.phase == .ready, !model.isReadOnly, !isRemoved, !isSearching else { return }
        cancel()
        let visit = model.visit
        search = visit
        searching = Task { [weak self] in
            guard let self else { return }
            var found: Result<FoundMask?, any Error> = .success(nil)
            do {
                guard let picture = try await model.pictureToSearch() else { return finish(visit) }
                found = .success(try await find(picture).first?.mask)
            } catch { found = .failure(error) }
            // Another photo, or back to the grid: nobody waits for this one.
            guard !Task.isCancelled, visit == model.visit else { return }
            finish(visit)
            switch found {
            case .success(let subject?): model.change { $0.cutout = subject }
            case .success(nil): tell("No subject was found in this photo.")
            case .failure(let error): tell("The photo couldn't be searched. \(EditorModel.words(error))")
            }
        }
    }

    public func restore() { model.change { $0.cutout = nil } }

    /// Whoever asked for it has left.
    public func cancel() {
        searching?.cancel()
        searching = nil
        if search != nil { search = nil }
        if let told, model.notice == told { model.notice = nil }
        told = nil
    }

    private func tell(_ words: String) { (told, model.notice) = (words, words) }

    private func finish(_ visit: Int) { if search == visit { search = nil } }
}
