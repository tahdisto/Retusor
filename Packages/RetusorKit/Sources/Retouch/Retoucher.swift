import Edits
import Engine
import Foundation
import Metal
import os

/// Lays strokes over a photo. The photo stays as it is: a retouched one is another, with its own `id`.
public actor Retoucher {
    public struct Result: Sendable {
        /// The photo itself when there's nothing to lay.
        public let source: SourceImage
        /// Those laid, with their sources.
        public let strokes: [RetouchStroke]
        /// Of those that sources were just found for, the ones with a part that has none.
        public var unfinished: Set<Int> = []
    }

    /// A stroke whose sources are known, over what it meets.
    private struct Key: Hashable {
        var stroke: RetouchStroke
        var sources: RetouchSources
        /// Those before it that changed what it looks at. Told apart by number, as each was worked out from others in turn.
        var below: [Int]
    }

    /// One whose sources aren't: they depend on all that lies before it.
    private struct Search: Hashable {
        var stroke: RetouchStroke
        var before: [Int]
    }

    private struct Entry {
        let number: Int
        let box: PixelBox
        let work: Task<HealedPatch, any Error>
        /// Nil until it's worked out.
        var bytes: Int?
    }

    /// Looking for one stroke's sources, for everyone who waits for them. Stays on this actor.
    private final class Quest {
        let task: Task<Found, any Error>
        var waiting = 0, isDone = false
        init(_ task: Task<Found, any Error>) { self.task = task }
    }

    /// Everything worked out for a photo. Gone with it.
    private struct Album {
        weak var photo: SourceImage?
        var entries: [Key: Entry] = [:]
        var found: [Search: Quest] = [:]
        /// The last version made. It belongs to whoever shows or exports it.
        weak var version: SourceImage?
        /// Held while it's being made, for whoever else asks for it.
        var making: Task<SourceImage, any Error>?
        var laid: [Int] = []
    }

    private struct Found: Sendable {
        let sources: RetouchSources
        let patch: HealedPatch?
        var isUnfinished = false
    }

    /// Of patches that no stroke in the photo has now, for undo and redo.
    private static let mostSpareBytes = 256 << 20
    /// How long a search goes on that nobody waits for: whoever gave up may be about to ask again.
    private static let patience = Duration.milliseconds(500)

    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private var albums: [UUID: Album] = [:]
    private var count = 0

    /// For tests: strokes whose sources were looked for, patches and versions made so far.
    struct Counts { var searched = 0, healed = 0, versions = 0 }
    private(set) var counts = Counts()
    /// For tests: called before a stroke is worked out, to hold it back or to fail it.
    private var beforeHealing: (@Sendable (RetouchStroke) async throws -> Void)?
    func hold(_ body: (@Sendable (RetouchStroke) async throws -> Void)?) { beforeHealing = body }

    public init(device: MTLDevice) throws {
        guard let queue = device.makeCommandQueue() else { throw EngineError.allocation }
        (self.device, self.queue) = (device, queue)
    }

    /// `photo` with `strokes` over it, in their order. With `limit`, as many as there's time to find sources for: the first ones
    /// that have them, and one more however long that takes, unless `waitsForOne` is false. A search that's given up on goes on
    /// for a moment, for the next who asks. Cancelled, nobody waits any longer.
    public func retouched(_ photo: SourceImage, _ strokes: [RetouchStroke], within limit: Duration? = nil, waitsForOne: Bool = true) async throws -> Result {
        let photo = photo.untouched ?? photo
        forgetReleased()
        guard !strokes.isEmpty else { return Result(source: photo, strokes: []) }
        if albums[photo.id] == nil { albums[photo.id] = Album(photo: photo) }
        let end = limit.map { ContinuousClock.now + $0 }
        var laid: [(stroke: RetouchStroke, entry: Entry)] = [], done: [RetouchStroke] = [], hasSearched = false, unfinished = Set<Int>()
        for var stroke in strokes {
            try Task.checkCancellation()
            if stroke.sources == nil || Healing.hasToSearch(stroke, in: photo.size) {
                stroke.sources = nil
                let search = Search(stroke: stroke, before: laid.map(\.entry.number)), isKnown = albums[photo.id]?.found[search]?.isDone == true
                let latest = isKnown || (waitsForOne && !hasSearched) ? nil : end
                if let latest, ContinuousClock.now >= latest { break }
                if !isKnown { hasSearched = true }
                guard let found = try await find(search, in: photo, laid, until: latest) else { break }
                stroke.sources = found.sources
                if found.isUnfinished { unfinished.insert(stroke.id) }
            }
            done.append(stroke)
            if let sources = stroke.sources, !sources.pieces.isEmpty { laid.append((stroke, entry(for: stroke, sources, in: photo, laid))) }
        }
        var patches: [HealedPatch] = []
        for (_, entry) in laid {
            do {
                patches.append(try await entry.work.value)
                note(entry, patches.last!.bytes, photo.id)
            } catch {
                // To be tried again when it's asked for the next time.
                albums[photo.id]?.entries = albums[photo.id]?.entries.filter { $0.value.number != entry.number } ?? [:]
                throw error
            }
        }
        guard !patches.isEmpty else { return Result(source: photo, strokes: done) }
        return Result(source: try await version(of: photo, laid.map(\.entry.number), patches), strokes: done, unfinished: unfinished)
    }

    /// Drops what was worked out for photos that nobody has anymore.
    public func forgetReleased() {
        if albums.contains(where: { $0.value.photo == nil }) { albums = albums.filter { $0.value.photo != nil } }
    }

    // MARK: Strokes

    /// Nil when there was no time.
    private func find(_ search: Search, in photo: SourceImage, _ laid: [(stroke: RetouchStroke, entry: Entry)], until latest: ContinuousClock.Instant?) async throws -> Found? {
        let quest: Quest
        if let known = albums[photo.id]?.found[search] {
            quest = known
        } else {
            counts.searched += 1
            counts.healed += 1
            let stroke = search.stroke, hold = beforeHealing
            quest = Quest(Task.detached(priority: .userInitiated) {
                var below: [(stroke: RetouchStroke, patch: HealedPatch)] = []
                for (stroke, entry) in laid { below.append((stroke, try await entry.work.value)) }
                try await hold?(stroke)
                guard let (patch, sources) = try Healing.heal(stroke, in: photo, below: below) else { return Found(sources: RetouchSources(side: 0, pieces: []), patch: nil) }
                return Found(sources: sources, patch: patch, isUnfinished: Healing.leavesSome(of: stroke, sources, in: photo.size))
            })
            albums[photo.id]?.found[search] = quest
            Task { await end(quest) }
        }
        quest.waiting += 1
        defer {
            quest.waiting -= 1
            if quest.waiting == 0, !quest.isDone { Task { await giveUp(quest, search, photo.id) } }
        }
        let found: Found
        do {
            guard let answer = try await Self.value(of: quest.task, until: latest) else { return nil }
            found = answer
        } catch {
            // It's the search that failed, not whoever waits that was cancelled: to be tried again the next time.
            if !Task.isCancelled, albums[photo.id]?.found[search] === quest { albums[photo.id]?.found[search] = nil }
            throw error
        }
        // Found, it's as if it had been known.
        if let patch = found.patch {
            let key = key(search.stroke, found.sources, in: photo, laid)
            if albums[photo.id]?.entries[key] == nil {
                count += 1
                albums[photo.id]?.entries[key] = Entry(number: count, box: patch.box, work: Task { patch }, bytes: patch.bytes)
            }
        }
        return found
    }

    private func end(_ quest: Quest) async {
        _ = await quest.task.result
        quest.isDone = true
    }

    /// Taken back, or its photo left: nobody needs it anymore.
    private func giveUp(_ quest: Quest, _ search: Search, _ photo: UUID) async {
        try? await Task.sleep(for: Self.patience)
        guard quest.waiting == 0, !quest.isDone else { return }
        quest.task.cancel()
        if albums[photo]?.found[search] === quest { albums[photo]?.found[search] = nil }
    }

    /// Waits for work that others may wait for as well: until it's there, `latest` has come, which gives nil, or this task is
    /// cancelled.
    private nonisolated static func value<Value: Sendable>(of work: Task<Value, any Error>, until latest: ContinuousClock.Instant?) async throws -> Value? {
        let waiting = OSAllocatedUnfairLock(initialState: (continuation: CheckedContinuation<Value?, any Error>?.none, isOver: false))
        @Sendable func finish(_ result: Swift.Result<Value?, any Error>) {
            waiting.withLock { state in
                defer { state = (nil, true) }
                return state.continuation
            }?.resume(with: result)
        }
        let clock = latest.map { latest in Task { try await Task.sleep(until: latest); finish(.success(nil)) } }
        defer { clock?.cancel() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let isOver = waiting.withLock { state in
                    if !state.isOver { state.continuation = continuation }
                    return state.isOver
                }
                // Before it began to wait.
                if isOver { return continuation.resume(with: Task.isCancelled ? .failure(CancellationError()) : .success(nil)) }
                Task.detached { finish(await work.result.map { $0 }) }
            }
        } onCancel: { finish(.failure(CancellationError())) }
    }

    private func note(_ entry: Entry, _ bytes: Int, _ photo: UUID) {
        guard entry.bytes == nil, let key = albums[photo]?.entries.first(where: { $0.value.number == entry.number })?.key else { return }
        albums[photo]?.entries[key]?.bytes = bytes
    }

    private func key(_ stroke: RetouchStroke, _ sources: RetouchSources, in photo: SourceImage, _ laid: [(stroke: RetouchStroke, entry: Entry)]) -> Key {
        let reads = Healing.reads(stroke, in: photo)
        return Key(stroke: stroke, sources: sources, below: laid.filter { $0.entry.box.meets(reads) }.map(\.entry.number))
    }

    /// Worked out beside the others that it doesn't meet.
    private func entry(for stroke: RetouchStroke, _ sources: RetouchSources, in photo: SourceImage, _ laid: [(stroke: RetouchStroke, entry: Entry)]) -> Entry {
        let key = key(stroke, sources, in: photo, laid)
        if let known = albums[photo.id]?.entries[key] { return known }
        count += 1
        counts.healed += 1
        let below = laid.filter { key.below.contains($0.entry.number) }, hold = beforeHealing
        let entry = Entry(number: count, box: StrokeCoverage.box(stroke, in: photo.size), work: Task.detached(priority: .userInitiated) {
            var patches: [(stroke: RetouchStroke, patch: HealedPatch)] = []
            for (stroke, entry) in below { patches.append((stroke, try await entry.work.value)) }
            try await hold?(stroke)
            guard let patch = try Healing.heal(stroke, in: photo, below: patches)?.patch else { throw EngineError.emptyRegion }
            return patch
        })
        albums[photo.id]?.entries[key] = entry
        return entry
    }

    // MARK: The photo with them

    private func version(of photo: SourceImage, _ numbers: [Int], _ patches: [HealedPatch]) async throws -> SourceImage {
        if let album = albums[photo.id], album.laid == numbers {
            if let version = album.version { return version }
            if let making = album.making { return try await making.value }
        }
        counts.versions += 1
        let device = device, queue = queue, making = Task.detached(priority: .userInitiated) { try await Self.copy(photo, patches, device, queue) }
        albums[photo.id]?.laid = numbers
        albums[photo.id]?.version = nil
        albums[photo.id]?.making = making
        dropSpares(of: photo.id, but: Set(numbers))
        defer { if albums[photo.id]?.laid == numbers { albums[photo.id]?.making = nil } }
        let version = try await making.value
        if albums[photo.id]?.laid == numbers { albums[photo.id]?.version = version }
        return version
    }

    /// The oldest go first.
    private func dropSpares(of photo: UUID, but numbers: Set<Int>) {
        guard let entries = albums[photo]?.entries else { return }
        var bytes = 0
        for (key, entry) in entries.sorted(by: { $0.value.number > $1.value.number }) where !numbers.contains(entry.number) {
            bytes += entry.bytes ?? 0
            guard bytes > Self.mostSpareBytes else { continue }
            albums[photo]?.entries[key] = nil
            albums[photo]?.found = albums[photo]?.found.filter { $0.key.stroke != key.stroke } ?? [:]
        }
    }

    /// In new textures, as the last version may still be read. All mipmaps are made again: that takes 2 ms.
    private static func copy(_ photo: SourceImage, _ patches: [HealedPatch], _ device: MTLDevice, _ queue: MTLCommandQueue) async throws -> SourceImage {
        guard let commands = queue.makeCommandBuffer(), let blit = commands.makeBlitCommandEncoder() else { throw EngineError.allocation }
        func paste<Pixel>(_ parts: [HealedPatch.Part<Pixel>], over texture: MTLTexture) throws -> MTLTexture {
            let copy = try SourceImage.makeTexture(device, PixelSize(width: texture.width, height: texture.height), texture.pixelFormat), stride = MemoryLayout<Pixel>.stride
            blit.copy(from: texture, sourceSlice: 0, sourceLevel: 0, to: copy, destinationSlice: 0, destinationLevel: 0, sliceCount: 1, levelCount: 1)
            // One buffer for them all: a long stroke has many parts.
            let bytes = parts.reduce(0) { $0 + $1.pixels.count } * stride
            if bytes > 0 {
                guard let buffer = device.makeBuffer(length: bytes, options: .storageModeShared) else { throw EngineError.allocation }
                var start = 0
                for part in parts {
                    part.pixels.withUnsafeBytes { buffer.contents().advanced(by: start).copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
                    blit.copy(from: buffer, sourceOffset: start, sourceBytesPerRow: part.box.width * stride, sourceBytesPerImage: part.pixels.count * stride, sourceSize: MTLSize(width: part.box.width, height: part.box.height, depth: 1),
                              to: copy, destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin(x: part.box.x0, y: part.box.y0, z: 0))
                    start += part.pixels.count * stride
                }
            }
            if copy.mipmapLevelCount > 1 { blit.generateMipmaps(for: copy) }
            return copy
        }
        let color: MTLTexture, gain: MTLTexture?, colorGain: MTLTexture?
        do {
            color = try paste(patches.flatMap(\.color), over: photo.color)
            gain = try photo.gain.map { try paste(patches.flatMap(\.gain), over: $0) }
            colorGain = try photo.colorGain.map { try paste(patches.flatMap(\.colorGain), over: $0) }
        } catch {
            blit.endEncoding()
            throw error
        }
        blit.endEncoding()
        let error: (any Error)? = await withCheckedContinuation { done in
            commands.addCompletedHandler { done.resume(returning: $0.error) }
            commands.commit()
        }
        if let error { throw EngineError.failed(error.localizedDescription) }
        return SourceImage(retouching: photo, color: color, gain: gain, colorGain: colorGain)
    }

    /// For tests: photos that anything is kept for.
    var photos: Int { albums.count }
}
