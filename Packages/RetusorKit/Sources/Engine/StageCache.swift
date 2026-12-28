import Foundation

/// A piece of the picture on the grid of rendered pixels.
struct StageImage {
    let color: PooledTexture
    /// What each pixel's surroundings are like, on the same grid. Nil once no stage needs it.
    var surroundings: PooledTexture?
    /// The stops HDR adds to red, green and blue, where they differ.
    var colorGain: PooledTexture?
    let grid: GridRect
    /// How far each layer's density is from what the exposure alone would give: the crystals, before their dye spreads.
    var grain: PooledTexture?
    /// The picture as it was cut out, for a later stage that asks what the camera had.
    var cut: CutPicture?
}

/// The picture right after geometry.
final class CutPicture {
    let color: PooledTexture
    let surroundings: PooledTexture
    /// The share of each pixel the camera clipped, and the stops the gain map adds to it. Only when halation asks.
    let bright: PooledTexture?
    let grid: GridRect

    init(color: PooledTexture, surroundings: PooledTexture, bright: PooledTexture?, grid: GridRect) {
        (self.color, self.surroundings, self.bright, self.grid) = (color, surroundings, bright, grid)
    }
}

/// Whole rendered pixels, counted from the picture's top left.
struct GridRect: Hashable {
    var x, y, width, height: Int

    func contains(_ other: GridRect) -> Bool { x <= other.x && y <= other.y && x + width >= other.x + other.width && y + height >= other.y + other.height }

    func expanded(by margin: Int) -> GridRect {
        GridRect(x: x - margin, y: y - margin, width: width + 2 * margin, height: height + 2 * margin)
    }
}

/// Everything a stage's result depends on: its own settings and those of every stage before it.
struct StageKey: Hashable {
    private(set) var parts: [AnyHashable] = []

    func adding(_ part: some Hashable) -> StageKey {
        var key = self
        key.parts.append(AnyHashable(part))
        return key
    }
}

/// The last result of each stage, for the open photo with and without its strokes.
struct StageCache {
    struct Entry {
        let key: StageKey
        let image: StageImage
        /// Done when the GPU is.
        let work: Task<Void, any Error>
    }

    static let versions = 2
    private var photo: UUID?
    private var recent: [(version: UUID, entries: [Stage: Entry])] = []

    func entry(_ stage: Stage, _ key: StageKey, version: UUID) -> Entry? {
        guard let entry = recent.first(where: { $0.version == version })?.entries[stage], entry.key == key else { return nil }
        return entry
    }

    /// Another photo's results go: opened again, it's decoded again, and nothing would find them.
    mutating func store(_ entry: Entry, _ stage: Stage, photo: UUID, version: UUID) {
        if photo != self.photo {
            recent.removeAll()
            self.photo = photo
        }
        if let index = recent.firstIndex(where: { $0.version == version }) {
            recent.append(recent.remove(at: index))
        } else {
            recent.append((version, [:]))
            if recent.count > Self.versions { recent.removeFirst() }
        }
        recent[recent.count - 1].entries[stage] = entry
    }

}
