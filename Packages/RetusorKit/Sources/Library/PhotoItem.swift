import Edits
import Foundation

public struct PhotoMarks: OptionSet, Hashable, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let edited = Self(rawValue: 1), hdr = Self(rawValue: 2), live = Self(rawValue: 4), raw = Self(rawValue: 8)
    /// A RAW with the camera's own JPEG or HEIC.
    public static let paired = Self(rawValue: 16)
    /// Not on this Mac now.
    public static let inCloud = Self(rawValue: 32)
}

/// A photo in a folder or an album, before it's opened.
public struct PhotoItem: Identifiable, Hashable, Sendable {
    public var id: PhotoID
    /// Nil for a photo in Apple Photos until it's opened, as asking for it takes time.
    public var name: String?
    /// Upright.
    public var size: PixelSize?
    /// Or when the file was changed, if it doesn't say.
    public var taken: Date?
    public var marks: PhotoMarks
    /// The JPEG or HEIC of a RAW.
    public var others: [URL]
    /// Another one whenever the picture may be another.
    public var version: String
    /// Another one whenever its edits were changed by someone else.
    public var edits = ""

    /// Whether iCloud has taken the photo off the disk by now, or still has it only there.
    public var isOffDisk: Bool {
        guard case .file(let url) = id else { return false }
        return FolderLister.isInCloud(url.deletingLastPathComponent(), url.lastPathComponent)
    }

    public init(id: PhotoID, name: String? = nil, size: PixelSize? = nil, taken: Date? = nil, marks: PhotoMarks = [], others: [URL] = [], version: String = "") {
        (self.id, self.name, self.size, self.taken, self.marks, self.others, self.version) = (id, name, size, taken, marks, others, version)
    }
}

/// The photos of a folder or an album at one moment. They're read as they're asked for, so a long list costs nothing.
public protocol PhotoList: Sendable {
    var count: Int { get }
    subscript(index: Int) -> PhotoItem { get }
    func index(of id: PhotoID) -> Int?
}

public final class ItemList: PhotoList {
    public let items: [PhotoItem]
    private let places: [PhotoID: Int]

    public init(_ items: [PhotoItem]) {
        self.items = items
        var places: [PhotoID: Int] = [:]
        places.reserveCapacity(items.count)
        for (index, item) in items.enumerated() {
            places[item.id] = index
            for other in item.others { places[.file(other)] = index }
        }
        self.places = places
    }

    /// With one photo changed that's still called the same.
    public init(_ list: ItemList, changing index: Int, to item: PhotoItem) {
        var items = list.items
        items[index] = item
        (self.items, places) = (items, list.places)
    }

    public var count: Int { items.count }
    public subscript(index: Int) -> PhotoItem { items[index] }
    /// Also by the JPEG of a RAW.
    public func index(of id: PhotoID) -> Int? { places[id] }
}

/// A list of the library's, whose photos may also have edits in the app that it knows nothing of.
public struct MarkedList: PhotoList {
    public let unmarked: any PhotoList
    private let names: EditStore.Names

    public init(_ list: any PhotoList, _ names: EditStore.Names) { (unmarked, self.names) = (list, names) }

    public var count: Int { unmarked.count }
    public subscript(index: Int) -> PhotoItem {
        var item = unmarked[index]
        if names.contains(item.id) { item.marks.insert(.edited) }
        return item
    }
    public func index(of id: PhotoID) -> Int? { unmarked.index(of: id) }
}

public struct ListUpdate: Sendable {
    public struct Steps: Equatable, Sendable {
        /// `removed` counts in the old list, the others in the new one.
        public var removed, inserted, changed: IndexSet
        public init(removed: IndexSet = [], inserted: IndexSet = [], changed: IndexSet = []) {
            (self.removed, self.inserted, self.changed) = (removed, inserted, changed)
        }
    }

    public var list: any PhotoList
    /// Nil if the whole list has to be shown anew.
    public var steps: Steps?

    public init(list: any PhotoList, steps: Steps? = nil) { (self.list, self.steps) = (list, steps) }

    /// Where photos of the old list are in the new one, without looking for any. Nil without steps.
    public func places(of old: IndexSet) -> IndexSet? {
        guard let steps else { return nil }
        var places = old
        for index in steps.removed.reversed() {
            places.remove(index)
            places.shift(startingAt: index + 1, by: -1)
        }
        for index in steps.inserted { places.shift(startingAt: index, by: 1) }
        return places
    }
}
