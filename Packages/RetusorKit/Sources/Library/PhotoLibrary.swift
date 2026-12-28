import CoreImage
import Edits
import Foundation
import UniformTypeIdentifiers

/// What the person lets the app do with their photo library.
public enum LibraryAccess: Equatable, Sendable {
    case notAsked, allowed
    /// Only the photos they picked. There are no albums.
    case limited
    case denied
    /// By the Mac's settings, so asking makes no sense.
    case restricted
}

public enum PhotoLibraryError: Error, Equatable {
    case noAccess
    /// Deleted, or not among the photos the app may see anymore.
    case gone
    case readOnly
    /// The photo is in iCloud and can't be reached.
    case offline
    /// The person said no to the system's own question, or stopped it.
    case declined
    /// Someone else has edited the photo meanwhile.
    case changedElsewhere
    case noSpace
    /// It was moved or its disk is gone. Only starting the app again helps.
    case unavailable
    /// In the system's words.
    case failed(String)
    /// In ours.
    case refused(String)
}

public enum LibrarySource: Hashable, Sendable {
    case recents, favorites
    case album(String)
}

/// An album, or a folder of albums.
public struct LibraryAlbum: Hashable, Identifiable, Sendable {
    public var id, title: String
    /// Nil for an album.
    public var children: [LibraryAlbum]?

    public init(id: String, title: String, children: [LibraryAlbum]? = nil) { (self.id, self.title, self.children) = (id, title, children) }
}

public struct LibraryPhoto: Equatable, Sendable {
    public var item: PhotoItem
    public var mark: EditMark
    /// Not only by the camera itself.
    public var isEditedByPerson: Bool
    public var canSave: Bool
    public var isLive: Bool

    public init(item: PhotoItem, mark: EditMark, isEditedByPerson: Bool, canSave: Bool, isLive: Bool) {
        (self.item, self.mark, self.isEditedByPerson, self.canSave, self.isLive) = (item, mark, isEditedByPerson, canSave, isLive)
    }
}

/// What the library keeps with a photo this app has edited.
public struct StoredEdits: Codable, Equatable, Sendable {
    public static let format = "local.retusor.edits"
    /// A new one for each save.
    public var revision: UUID
    /// The pixels the settings belong to.
    public var base: EditBase
    public var document: EditDocument

    public init(revision: UUID = UUID(), base: EditBase, document: EditDocument) { (self.revision, self.base, self.document) = (revision, base, document) }

    /// Given one byte more, Photos ends the app.
    static let most = 2 << 20

    /// As the library keeps them.
    public func data() throws -> Data {
        let data = try JSONEncoder().encode(self)
        guard data.count <= Self.most else { throw PhotoLibraryError.refused("Apple Photos keeps up to 2 MB of edits with a photo, and the found masks and strokes of this one take more.") }
        return data
    }
}

public struct OpenedPhoto: Sendable {
    public enum Edits: Equatable, Sendable {
        case none
        case ours(StoredEdits)
        /// By a later version of this app.
        case newer(Int)
        case foreign
    }

    public var photo: LibraryPhoto
    /// A copy, which is the app's own.
    public var file: URL
    public var name: String
    /// What's in the library, whatever pixels were asked for.
    public var edits: Edits

    public init(photo: LibraryPhoto, file: URL, name: String, edits: Edits) { (self.photo, self.file, self.name, self.edits) = (photo, file, name, edits) }
}

public struct PhotoSave: Sendable {
    /// Of a Live Photo's video, upright.
    public struct Frame: @unchecked Sendable {
        public var image: CIImage
        public var seconds: Double
        /// Next to the still.
        public var scale: Double
        public init(image: CIImage, seconds: Double, scale: Double) { (self.image, self.seconds, self.scale) = (image, seconds, scale) }
    }

    public enum Content: Sendable {
        /// Writes the finished photo to where it's told, upright, as the type it's told.
        case still(@Sendable (URL, UTType) async throws -> Void)
        /// `size` is the finished still's. `frame` is called on a queue of the system's, one after the other. `still` is given
        /// what ties the photo to its video.
        case live(size: PixelSize, frame: @Sendable (Frame) throws -> CIImage, still: @Sendable (URL, UTType, _ identifier: String) async throws -> Void)
    }

    public var edits: StoredEdits
    /// With any other in the library nothing is saved.
    public var expected: EditMark
    public var content: Content

    public init(edits: StoredEdits, expected: EditMark, content: Content) { (self.edits, self.expected, self.content) = (edits, expected, content) }
}

/// Apple Photos, or a stub of it in tests. Only the first two may be used before there's access.
public protocol PhotoLibrary: Sendable {
    /// Asks nobody.
    var access: LibraryAccess { get }
    /// The system asks the person, but only the first time.
    func requestAccess() async -> LibraryAccess

    /// Now, and again after each change.
    func albums() -> AsyncStream<[LibraryAlbum]>
    func photos(in source: LibrarySource) -> AsyncStream<ListUpdate>
    /// After each change of it. Nil once it's gone.
    func changes(of id: String) -> AsyncStream<LibraryPhoto?>

    /// A quick one if there is one, then a good one. `side` is in pixels.
    func thumbnail(of id: String, side: Int) -> AsyncStream<ThumbnailPicture>

    func photo(_ id: String) async -> LibraryPhoto?
    /// What its file was called.
    func name(of id: String) async -> String?
    /// The photo, and what the library has of anyone's edits in it. Without its picture, so nothing comes from iCloud.
    func edits(of id: String) async throws -> (photo: LibraryPhoto, edits: OpenedPhoto.Edits)
    /// Copies the photo into `folder`, from iCloud if it has to. `progress`, from 0 to 1, is called only for that.
    func open(_ id: String, base: EditBase, into folder: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> OpenedPhoto
    /// The system may ask the person. Returns the photo as it is afterwards.
    func save(_ save: PhotoSave, to id: String, progress: @escaping @Sendable (Double) -> Void) async throws -> LibraryPhoto
    /// The video of a Live Photo that goes with the still `open` gives for the same `base`.
    func video(of id: String, base: EditBase, into folder: URL) async throws -> URL
    /// A new photo, or a Live Photo, with the date and the place of another one. Returns its identifier.
    func add(photo: URL, video: URL?, like id: String?) async throws -> String
}
