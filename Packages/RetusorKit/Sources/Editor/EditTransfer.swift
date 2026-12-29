import Decode
import Edits
import Engine
import Film
import Foundation
import Library
import Observation

/// Copies edits to photos that may not be open, and takes that back in one step.
@MainActor @Observable public final class EditTransfer {
    /// Why a photo was left as it was.
    public enum Reason: Hashable, Sendable {
        /// Its edits are by a later version of the app, or can't be read.
        case viewOnly
        /// It was also edited elsewhere, and the person hasn't said which edits stay.
        case unanswered
        case gone
        /// Its edits are in iCloud, or in Apple Photos, which doesn't have them on this Mac.
        case offline
        /// Film has no HDR to switch.
        case onFilm
        /// With words for the person.
        case failed(String)
    }

    public struct Outcome: Equatable, Sendable {
        public var changed: [PhotoID] = []
        public var left: [PhotoID: Reason] = [:]
        /// Changed since, so not all of it could be taken back.
        public var keptSome: [PhotoID] = []
        /// Of another shape than the photo the strokes are from.
        public var withoutStrokes: [PhotoID] = []
        /// Likewise the masks.
        public var withoutMasks: [PhotoID] = []
        /// Without the masks that were found in the photo they're from.
        public var withoutFound: [PhotoID] = []
        /// Their old edits made no sense, and were set aside for the new ones.
        public var damaged: [PhotoID] = []
        /// The library's picture has our earlier edits in it, and there's no other until the photo is opened.
        public var shownLater: [PhotoID] = []
        /// The library has edits of ours, and keeps them until the photo is saved there again.
        public var savedBefore: [PhotoID] = []
        /// Whether all edits were taken away, or that was taken back.
        public var isRevert = false

        public init(changed: [PhotoID] = [], left: [PhotoID: Reason] = [:], keptSome: [PhotoID] = [], withoutStrokes: [PhotoID] = [], withoutMasks: [PhotoID] = [], withoutFound: [PhotoID] = [], damaged: [PhotoID] = [],
                    shownLater: [PhotoID] = [], isRevert: Bool = false) {
            (self.changed, self.left, self.keptSome, self.damaged, self.shownLater, self.isRevert) = (changed, left, keptSome, damaged, shownLater, isRevert)
            (self.withoutStrokes, self.withoutMasks, self.withoutFound) = (withoutStrokes, withoutMasks, withoutFound)
        }

        /// What of `copy` didn't go onto the photos that were changed.
        mutating func noteLeftOut(_ copy: EditCopy, _ sizes: [PhotoID: PixelSize?]) {
            withoutStrokes = changed.filter { copy.leavesStrokesOut(on: sizes[$0] ?? nil) }
            withoutMasks = changed.filter { copy.leavesMasksOut(on: sizes[$0] ?? nil) == .all }
            withoutFound = changed.filter { copy.leavesMasksOut(on: sizes[$0] ?? nil) == .found }
        }
    }

    public enum Copying: Equatable, Sendable {
        case copied
        /// The photo has no edits.
        case nothing
        /// It has some, but they're out of reach.
        case unreadable(Reason)
        /// The crop, masks or retouching: what belongs to one photo.
        case onlyPlaces
        /// Its white balance is in kelvins, and the light they were chosen for isn't known without opening the photo.
        case copiedForRawOnly
    }

    struct Change: Sendable {
        var item: PhotoItem
        /// A photo without any edits is given the same grain again.
        var seed: UInt32
        var base: EditBase?
        var before, after: EditSettings
    }

    struct Step: Sendable { var title: String, source: BrowserSource?, changes: [Change], isRevert = false }

    public private(set) var copied: EditCopy?
    /// While there are photos left to change.
    public private(set) var progress: Double?
    /// Whether the person looks at the open photo, and not at the grid in front of it.
    @ObservationIgnored public var isPhotoShown: () -> Bool = { true }
    /// Those that can be taken back, and those that were.
    private var steps: (past: [Step], future: [Step]) = ([], [])

    @ObservationIgnored private let model: EditorModel
    @ObservationIgnored private var last: Task<Void, Never>?
    /// The step that's writing now.
    @ObservationIgnored private var underWay: Task<Void, Never>?
    /// The copy that's being read now.
    @ObservationIgnored private var copying: Task<Void, Never>?
    /// Pastes that wait for their photo to open.
    @ObservationIgnored private var expecting = 0
    /// The app is about to quit, and a photo that's being opened isn't needed.
    @ObservationIgnored private var isFinishing = false
    private static let batch = 64

    public init(model: EditorModel) {
        self.model = model
        model.untilPasted = { [weak self] in await self?.underWay?.value }
    }

    // MARK: Copying

    public func copy(_ edits: EditCopy) { copied = edits }

    /// Whether a copy was asked for and isn't there yet.
    public var isCopying: Bool { copying != nil }

    /// Reading edits can take a moment. Whoever pastes meanwhile means these: `latestCopy` waits for them.
    public func beginCopying(from item: PhotoItem, _ groups: Set<EditGroup>, isChosen: Bool = false) -> Task<Copying, Never> {
        let previous = copying, task = Task {
            await previous?.value
            return await copy(from: item, groups, isChosen: isChosen)
        }
        let waiting = Task { _ = await task.value }
        copying = waiting
        Task {
            await waiting.value
            if copying == waiting { copying = nil }
        }
        return task
    }

    public func latestCopy() async -> EditCopy? {
        while let copying {
            await copying.value
            if self.copying == copying { self.copying = nil }
        }
        return copied
    }

    /// From a photo that may not be open. What was copied before stays if there's nothing to copy. `isChosen`: the person has
    /// picked these groups, so ones with nothing in them are meant too.
    public func copy(from item: PhotoItem, _ groups: Set<EditGroup>, isChosen: Bool = false) async -> Copying {
        if model.openID == item.id, model.phase == .ready { return take(model.copy(groups), of: model.settings, isChosen) }
        let found: EditDocument?
        do { found = try await document(of: item) } catch { return .unreadable(error.reason) }
        guard let document = found else { return .nothing }
        let settings = document.settings
        var size = item.size, light: WhitePoint?
        if case .photos = item.id { size = Self.size(of: item, under: document) }
        if case .file(let url) = item.id, !item.marks.contains(.inCloud) {
            if size == nil { size = await model.decoder.size(of: url) }
            if item.marks.contains(.raw), case .kelvin = settings.color.whiteBalance { light = await model.decoder.asShot(of: url) }
        }
        return take(EditCopy(settings, groups: groups, shift: light.map { WhiteBalanceMath.shift(settings.color.whiteBalance, asShot: $0) }, size: size), of: settings, isChosen)
    }

    private func take(_ copy: EditCopy?, of settings: EditSettings, _ isChosen: Bool) -> Copying {
        guard let copy else { return .nothing }
        if copy.isEmpty, !isChosen {
            let changed = settings.differences(from: EditSettings())
            return !changed.isEmpty && changed != [.background] && changed.isSubset(of: [.crop, .masks, .retouch, .background]) ? .onlyPlaces : .nothing
        }
        copied = copy
        if copy.groups.contains(.whiteBalance), copy.shift == nil, case .kelvin = copy.settings.color.whiteBalance { return .copiedForRawOnly }
        return .copied
    }

    /// The size of what the edits are made on. The library tells that of the finished picture, with whatever edits it has.
    private nonisolated static func size(of item: PhotoItem, under document: EditDocument, isOurs: Bool = false) -> PixelSize? {
        if let photo = document.photo { return PixelSize(width: photo.width, height: photo.height) }
        return isOurs || document.origin?.mark.format != nil ? nil : item.size
    }

    /// The edits of a photo, open or not. Nil without any.
    public func settings(of item: PhotoItem) async throws(Left) -> EditSettings? { try await document(of: item)?.settings }

    private func document(of item: PhotoItem) async throws(Left) -> EditDocument? { try await model.edits(of: item).document }

    // MARK: Steps

    /// `source` is what's on screen: a step is only taken back where it was made.
    public func apply(_ copy: EditCopy, title: String, to items: [PhotoItem], in source: BrowserSource?) async -> Outcome {
        await inTurn { [self] in
            var (outcome, changes, sizes) = await change(items.map { ($0, nil) }) { copy.applied(to: $0, isRaw: $1.isRaw, size: $1.size) }
            outcome.noteLeftOut(copy, sizes)
            note(Step(title: title, source: source, changes: changes))
            return outcome
        }
    }

    /// Takes all edits away, also those that are never copied. What the library has stays until it's saved there.
    public func revert(_ items: [PhotoItem], in source: BrowserSource?) async -> Outcome {
        await inTurn { [self] in
            var (outcome, changes, _) = await change(items.map { ($0, nil) }) { _, _ in EditSettings() }
            outcome.isRevert = true
            note(Step(title: Self.revertTitle, source: source, changes: changes, isRevert: true))
            return outcome
        }
    }

    public nonisolated static let revertTitle = "Revert to Original"

    /// What's on film is left as it is, as its switch is dimmed when it's open.
    public func setHDR(_ isOn: Bool, on items: [PhotoItem], in source: BrowserSource?) async -> Outcome {
        await inTurn { [self] in
            let (outcome, changes, _) = await change(items.map { ($0, nil) }) { settings, facts throws(Left) in
                guard FilmCatalog.shared.film(for: settings.film) == nil else { throw Left(reason: .onFilm) }
                var settings = settings
                settings.hdr = isOn == facts.opensInHDR ? nil : isOn
                return settings
            }
            note(Step(title: Self.hdrTitle(isOn), source: source, changes: changes))
            return outcome
        }
    }

    public nonisolated static func hdrTitle(_ isOn: Bool) -> String { "Turn HDR \(isOn ? "On" : "Off")" }

    private func note(_ step: Step) {
        if !step.changes.isEmpty { steps = (steps.past + [step], steps.future.filter { $0.source != step.source }) }
    }

    /// On the photo on screen, as a step of its own. One that's still opening gets them once it's there, or beside it if the
    /// person has gone on by then. It may not even have begun to open, while the one before it is left. Nil if there's nothing
    /// to say about it.
    @discardableResult public func apply(_ copy: EditCopy, title: String, toOpen item: PhotoItem, in source: BrowserSource?) async -> Outcome? {
        expecting += 1
        defer { expecting -= 1 }
        while model.isLeaving || (model.openID == item.id && model.phase == .loading) {
            if isFinishing { model.letGo() }
            try? await Task.sleep(for: .milliseconds(5))
        }
        guard model.openID == item.id, model.phase == .ready else { return await apply(copy, title: title, to: [item], in: source) }
        guard model.apply(copy) else { return Outcome(left: [item.id: model.asksWhichEdits ? .unanswered : .viewOnly]) }
        var outcome = Outcome(changed: [item.id])
        outcome.noteLeftOut(copy, [item.id: model.photo?.source.size])
        return outcome == Outcome(changed: [item.id]) ? nil : outcome
    }

    public func undoTitle(in source: BrowserSource?) -> String? { steps.past.last { $0.source == source }?.title }
    public func redoTitle(in source: BrowserSource?) -> String? { steps.future.last { $0.source == source }?.title }

    /// Nil if there's nothing to take back here.
    public func undo(in source: BrowserSource?) async -> Outcome? {
        await inTurn { [self] in
            guard let index = steps.past.lastIndex(where: { $0.source == source }) else { return nil }
            steps.future.append(steps.past.remove(at: index))
            let outcome = await go(steps.future.last!, isBack: true), (done, later) = Self.split(steps.future.removeLast(), by: outcome)
            if let done { steps.future.append(done) }
            if let later { steps.past.insert(later, at: index) }
            return outcome
        }
    }

    public func redo(in source: BrowserSource?) async -> Outcome? {
        await inTurn { [self] in
            guard let index = steps.future.lastIndex(where: { $0.source == source }) else { return nil }
            steps.past.append(steps.future.remove(at: index))
            let outcome = await go(steps.past.last!, isBack: false), (done, later) = Self.split(steps.past.removeLast(), by: outcome)
            if let done { steps.past.append(done) }
            if let later { steps.future.insert(later, at: index) }
            return outcome
        }
    }

    /// What was out of reach for now can be tried again. A photo that's deleted would only come up each time.
    private static func split(_ step: Step, by outcome: Outcome) -> (done: Step?, later: Step?) {
        func comesLater(_ change: Change) -> Bool {
            switch outcome.left[change.item.id] {
            case .offline, .failed: return true
            case .gone:
                guard case .file(let url) = change.item.id else { return false }
                return !FileManager.default.fileExists(atPath: url.deletingLastPathComponent().path(percentEncoded: false))
            default: return false
            }
        }
        var done = step, later = step
        done.changes.removeAll(where: comesLater)
        later.changes = step.changes.filter(comesLater)
        return (done.changes.isEmpty ? nil : done, later.changes.isEmpty ? nil : later)
    }

    private func go(_ step: Step, isBack: Bool) async -> Outcome {
        var outcome = await change(step.changes.map { ($0.item, isBack ? Change(item: $0.item, seed: $0.seed, base: $0.base, before: $0.after, after: $0.before) : $0) }) { now, _ in now }.0
        outcome.isRevert = step.isRevert
        return outcome
    }

    /// Before quitting. What was pasted is written, and a photo that's still being opened is let go of.
    public func finish() async {
        isFinishing = true
        defer { isFinishing = false }
        while expecting > 0 { try? await Task.sleep(for: .milliseconds(5)) }
        await last?.value
    }

    /// One after the other, in the order they were asked for. A photo that's being opened is waited for first, as it has read
    /// its edits already. From then on, opening waits for the step.
    private func inTurn<Result: Sendable>(_ work: @escaping @MainActor () async -> Result) async -> Result {
        let previous = last, task = Task { @MainActor in
            await previous?.value
            while model.phase == .loading || model.isLeaving {
                if model.phase == .loading, isFinishing || !isPhotoShown() { model.letGo() } else { try? await Task.sleep(for: .milliseconds(5)) }
            }
            let step = Task { @MainActor in
                // Left at the very moment this began: its own edits are written before it's closed.
                while model.isLeaving { try? await Task.sleep(for: .milliseconds(2)) }
                return await work()
            }
            underWay = Task { _ = await step.value }
            defer { underWay = nil }
            return await step.value
        }
        last = Task { _ = await task.value }
        return await task.value
    }

    /// The same photos under other paths.
    public func folderMoved(from old: URL, to new: URL) {
        let move = FolderMove(from: old, to: new)
        func follow(_ steps: [Step]) -> [Step] {
            steps.map { step in
                var step = step
                if case .folder(let url) = step.source { step.source = .folder(move.moved(url)) }
                for index in step.changes.indices {
                    if case .file(let url) = step.changes[index].item.id { step.changes[index].item.id = .file(move.moved(url)) }
                }
                return step
            }
        }
        steps = (follow(steps.past), follow(steps.future))
    }

    // MARK: Changing

    /// What's known of a photo without decoding it.
    private struct Facts {
        var isRaw: Bool, size: PixelSize?
        /// By itself, with no edits. Nil if that isn't known.
        var opensInHDR: Bool?
    }
    private typealias Body = @Sendable (EditSettings, Facts) throws(Left) -> EditSettings

    /// With a change for a photo, only what's still as that found it goes along.
    private nonisolated static func result(_ now: EditSettings, _ again: Change?, _ facts: Facts, _ body: Body) throws(Left) -> EditSettings {
        if let again { now.undoing(from: again.after, to: again.before) } else { try body(now, facts) }
    }

    private func change(_ items: [(item: PhotoItem, again: Change?)], _ body: @escaping Body) async -> (Outcome, [Change], [PhotoID: PixelSize?]) {
        var outcome = Outcome(), changes: [Change] = [], sizes: [PhotoID: PixelSize?] = [:]
        func note(_ item: PhotoItem, _ again: Change?, _ after: EditSettings) { if let again, again.after != after { outcome.keptSome.append(item.id) } }
        // The open one first, and at once: its edits are in its model, which would write over what's put beside it.
        let open = model.phase == .ready ? model.openID : nil
        if let (item, again) = items.first(where: { $0.item.id == open }) {
            if !model.isReadOnly, let source = model.photo?.source {
                let before = model.settings
                // Made on the photo as it was taken, they'd be something else on what another app made of it.
                let isElsewhere = again?.base == .taken && model.document.origin?.base != .taken
                var after = before
                if !isElsewhere {
                    do throws(Left) { after = try Self.result(before, again, Facts(isRaw: source.asShot != nil, size: source.size, opensInHDR: source.opensInHDR), body) } catch { outcome.left[item.id] = error.reason }
                }
                sizes[item.id] = source.size
                if after != before {
                    model.go(to: after)
                    changes.append(Change(item: item, seed: model.document.seed, base: model.document.origin?.base, before: before, after: after))
                    if model.document.origin?.mark.format == StoredEdits.format { outcome.savedBefore.append(item.id) }
                }
                note(item, again, after)
            } else {
                outcome.left[item.id] = model.asksWhichEdits ? .unanswered : .viewOnly
            }
        }
        // Edits that couldn't be written would later go over what's put there now.
        await model.writeUnwritten()
        let store = model.store, library = model.library, decoder = model.decoder
        defer { progress = nil }
        for start in stride(from: 0, to: items.count, by: Self.batch) {
            if items.count > Self.batch { progress = Double(start) / Double(items.count) }
            await withTaskGroup(of: (PhotoItem, Change?, Result<Done, any Error>).self) { group in
                for (item, again) in items[start..<min(items.count, start + Self.batch)] where item.id != open {
                    if model.unwrittenEdits(of: item.id) != nil {
                        outcome.left[item.id] = .failed("Its latest edits couldn't be saved.")
                        continue
                    }
                    group.addTask {
                        do { return (item, again, .success(try await Self.one(item, again, store, library, decoder, body))) } catch { return (item, again, .failure(error)) }
                    }
                }
                for await (item, again, result) in group {
                    switch result {
                    case .success(let done):
                        sizes[item.id] = done.size
                        if done.isDamaged { outcome.damaged.append(item.id) }
                        if done.isShownLater, done.change != nil { outcome.shownLater.append(item.id) }
                        if done.isSavedBefore, done.change != nil { outcome.savedBefore.append(item.id) }
                        if let change = done.change {
                            changes.append(change)
                            model.wentElsewhere(item.id, base: change.base, from: change.before, to: change.after)
                        }
                        note(item, again, done.settings)
                    case .failure(let error): outcome.left[item.id] = Left(error).reason
                    }
                }
            }
        }
        if open != nil { await model.flush() }
        outcome.changed = changes.map(\.item.id)
        return (outcome, changes, sizes)
    }

    /// Why a photo's edits can't be read or changed.
    public struct Left: Error {
        public let reason: Reason
        init(reason: Reason) { self.reason = reason }
        init(_ error: any Error) {
            reason = switch error {
            case let left as Left: left.reason
            case PhotoLibraryError.offline: .offline
            case PhotoLibraryError.gone: .gone
            default: .failed(EditorModel.words(error))
            }
        }
    }
    private struct Done: Sendable {
        var change: Change?, settings = EditSettings(), size: PixelSize?, isDamaged = false, isShownLater = false, isSavedBefore = false
        /// What was written, if it's just what the library has.
        var spare: EditDocument?
    }

    /// By the same rules as when it's opened.
    private nonisolated static func one(_ item: PhotoItem, _ again: Change?, _ store: EditStore, _ library: (any PhotoLibrary)?, _ decoder: PhotoDecoder, _ body: @escaping Body) async throws -> Done {
        var stamp: PhotoStamp?, size = item.size, opensInHDR: Bool?, there: (photo: LibraryPhoto, edits: OpenedPhoto.Edits)?
        switch item.id {
        case .file(let url):
            guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else { throw Left(reason: .gone) }
            guard !store.isInCloud(item.id) else { throw Left(reason: .offline) }
            // Reading its header would bring it back from iCloud.
            if !item.marks.contains(.inCloud) {
                stamp = await decoder.stamp(url)
                // The list has both from the header, once that's read.
                opensInHDR = !item.marks.contains(.raw) && (size == nil ? PhotoHeader.read(url)?.isHDR == true : item.marks.contains(.hdr))
                if size == nil { size = await decoder.size(of: url) }
            }
        case .photos(let id):
            do { there = try await library?.edits(of: id) } catch { throw Left(error) }
            guard there != nil else { throw Left(reason: .gone) }
        }
        let library = there, known = size, isBright = opensInHDR
        let done = try await store.change(item.id, stamp: stamp) { found in
            var document: EditDocument, done = Done(size: known)
            if let library {
                switch LibraryEdits.choose(unsaved: found, library: library.edits, mark: library.photo.mark) {
                case .none:
                    document = EditDocument()
                    // Edits that come back belong on the pixels they were made on.
                    document.origin = LibraryOrigin(base: again?.base == .taken ? .taken : .current, mark: library.photo.mark)
                case .unsaved(let kept):
                    document = kept
                    document.origin = LibraryOrigin(base: kept.origin?.base ?? .current, mark: library.photo.mark, revision: kept.origin?.revision)
                case .saved(let stored):
                    document = stored.document
                    document.origin = LibraryOrigin(base: stored.base == .taken ? .taken : .underOurs, mark: library.photo.mark, revision: stored.revision)
                case .viewOnly: throw Left(reason: .viewOnly)
                case .ask: throw Left(reason: .unanswered)
                }
                done.size = Self.size(of: item, under: document, isOurs: library.photo.mark.format == StoredEdits.format)
                done.isShownLater = !EditedThumbnails.areMadeOnWhatIsShown(document)
            } else {
                switch found {
                case .none, .anotherPhoto: document = EditDocument()
                case .damaged: (document, done.isDamaged) = (EditDocument(), true)
                case .edits(let kept): document = kept
                case .newerFormat, .unreadable: throw Left(reason: .viewOnly)
                }
            }
            if let again, document.settings.isIdentity { document.seed = again.seed }
            document.engine = EditDocument(seed: 0).engine
            let before = document.settings
            // One in Apple Photos may be a RAW. A shift does the same there as kelvins.
            let isRaw = if case .file = item.id { item.marks.contains(.raw) } else { false }
            document.settings = try result(before, again, Facts(isRaw: isRaw, size: done.size, opensInHDR: isBright), body)
            done.settings = document.settings
            guard document.settings != before else { return (nil, done) }
            done.change = Change(item: item, seed: document.seed, base: document.origin?.base, before: before, after: document.settings)
            if case .ours(let stored) = library?.edits {
                if stored.document.settings == document.settings, (stored.base == .taken) == (document.origin?.base == .taken) { done.spare = document } else { done.isSavedBefore = true }
            }
            return (document, done)
        }
        // Kept here as well, it would be asked about once the photo is changed elsewhere, though there's nothing to lose.
        if let spare = done.spare { try await store.remove(item.id, ifStill: spare) }
        return done
    }
}
