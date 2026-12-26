import Edits
import Engine
import Foundation
import Metal

/// Lays strokes over a photo. The photo stays as it is: a retouched one is another, with its own `id`.
public actor Retoucher {
    public struct Result: Sendable {
        /// The photo itself when there's nothing to lay.
        public let source: SourceImage
        /// Those laid, with their sources.
        public let strokes: [RetouchStroke]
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
        var bytes: Int { box.width * box.height * MemoryLayout<SIMD4<Float16>>.stride }
    }

    /// Everything worked out for a photo. Gone with it.
    private struct Album {
        weak var photo: SourceImage?
        var entries: [Key: Entry] = [:]
        var found: [Search: Task<Found, any Error>] = [:]
        /// What repeating a stroke looks at. Working that out takes longer than looking it up.
        var reads: [Key: PixelBox] = [:]
        /// The last version made. It belongs to whoever shows or exports it.
        weak var version: SourceImage?
        /// Held while it's being made, for whoever else asks for it.
        var making: Task<SourceImage, any Error>?
        var laid: [Int] = []
    }

    private struct Found: Sendable {
        let sources: RetouchSources
        let patch: HealedPatch?
    }

    /// Of patches that no stroke in the photo has now, for undo and redo.
    private static let mostSpareBytes = 256 << 20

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

    /// `photo` with `strokes` over it, in their order. With `limit`, as many as there's time to find sources for: those that
    /// have them and one more at least.
    public func retouched(_ photo: SourceImage, _ strokes: [RetouchStroke], within limit: Duration? = nil) async throws -> Result {
        let photo = photo.untouched ?? photo
        guard !strokes.isEmpty else { return Result(source: photo, strokes: []) }
        albums = albums.filter { $0.value.photo != nil }
        if albums[photo.id] == nil { albums[photo.id] = Album(photo: photo) }
        let start = ContinuousClock.now
        var laid: [(stroke: RetouchStroke, entry: Entry)] = [], done: [RetouchStroke] = [], hasSearched = false
        for var stroke in strokes {
            try Task.checkCancellation()
            if stroke.sources == nil || Healing.hasToSearch(stroke, in: photo.size) {
                stroke.sources = nil
                let search = Search(stroke: stroke, before: laid.map(\.entry.number)), isKnown = albums[photo.id]?.found[search] != nil
                if !isKnown, hasSearched, let limit, ContinuousClock.now - start > limit { break }
                if !isKnown { hasSearched = true }
                stroke.sources = try await find(search, in: photo, laid)
            }
            done.append(stroke)
            if let sources = stroke.sources, !sources.pieces.isEmpty { laid.append((stroke, entry(for: stroke, sources, in: photo, laid))) }
        }
        var patches: [HealedPatch] = []
        for (_, entry) in laid {
            do {
                patches.append(try await entry.work.value)
            } catch {
                // To be tried again when it's asked for the next time.
                albums[photo.id]?.entries = albums[photo.id]?.entries.filter { $0.value.number != entry.number } ?? [:]
                throw error
            }
        }
        guard !patches.isEmpty else { return Result(source: photo, strokes: done) }
        return Result(source: try await version(of: photo, laid.map(\.entry.number), patches), strokes: done)
    }

    // MARK: Strokes

    private func find(_ search: Search, in photo: SourceImage, _ laid: [(stroke: RetouchStroke, entry: Entry)]) async throws -> RetouchSources {
        let task: Task<Found, any Error>
        if let known = albums[photo.id]?.found[search] {
            task = known
        } else {
            counts.searched += 1
            counts.healed += 1
            let stroke = search.stroke, hold = beforeHealing
            task = Task.detached(priority: .userInitiated) {
                var below: [(stroke: RetouchStroke, patch: HealedPatch)] = []
                for (stroke, entry) in laid { below.append((stroke, try await entry.work.value)) }
                try await hold?(stroke)
                guard let (patch, sources) = Healing.heal(stroke, in: photo, below: below) else { return Found(sources: RetouchSources(side: 0, pieces: []), patch: nil) }
                return Found(sources: sources, patch: patch)
            }
            albums[photo.id]?.found[search] = task
        }
        do {
            let found = try await task.value
            // Found, it's as if it had been known.
            if let patch = found.patch {
                let key = key(search.stroke, found.sources, in: photo, laid)
                if albums[photo.id]?.entries[key] == nil {
                    count += 1
                    albums[photo.id]?.entries[key] = Entry(number: count, box: patch.box, work: Task { patch })
                }
            }
            return found.sources
        } catch {
            albums[photo.id]?.found[search] = nil
            throw error
        }
    }

    private func key(_ stroke: RetouchStroke, _ sources: RetouchSources, in photo: SourceImage, _ laid: [(stroke: RetouchStroke, entry: Entry)]) -> Key {
        var key = Key(stroke: stroke, sources: RetouchSources(side: sources.side, pieces: []), below: []), known = stroke
        // By the size of the pieces alone.
        known.sources = sources
        let reads = albums[photo.id]?.reads[key] ?? Healing.reads(known, in: photo.size)
        albums[photo.id]?.reads[key] = reads
        (key.sources, key.below) = (sources, laid.filter { $0.entry.box.meets(reads) }.map(\.entry.number))
        return key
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
            guard let patch = Healing.heal(stroke, in: photo, below: patches)?.patch else { throw EngineError.emptyRegion }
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
            bytes += entry.bytes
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
            for part in parts {
                guard let buffer = part.pixels.withUnsafeBytes({ device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) }) else { throw EngineError.allocation }
                blit.copy(from: buffer, sourceOffset: 0, sourceBytesPerRow: part.box.width * stride, sourceBytesPerImage: part.pixels.count * stride, sourceSize: MTLSize(width: part.box.width, height: part.box.height, depth: 1),
                          to: copy, destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin(x: part.box.x0, y: part.box.y0, z: 0))
            }
            if copy.mipmapLevelCount > 1 { blit.generateMipmaps(for: copy) }
            return copy
        }
        let color: MTLTexture, gain: MTLTexture?, colorGain: MTLTexture?
        do {
            color = try paste(patches.map { .init(box: $0.box, pixels: $0.color) }, over: photo.color)
            gain = try photo.gain.map { try paste(patches.compactMap(\.gain), over: $0) }
            colorGain = try photo.colorGain.map { try paste(patches.compactMap(\.colorGain), over: $0) }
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

    /// Photos that anything is kept for, for tests.
    var photos: Int { albums.values.count { $0.photo != nil } }
}
