import Edits
import Export
import Foundation
import Library

/// The edits of a photo as they are at this moment, open or not.
struct ItemEdits: Sendable {
    /// Nil without any.
    var document: EditDocument?
    /// In Apple Photos. Nil if it can't be asked.
    var photo: LibraryPhoto?
    /// The pixels they're made on.
    var base: EditBase { document?.origin?.base == .taken ? .taken : .underOurs }
}

extension EditorModel {
    /// By the same rules as when the photo is opened, wherever the app or the library has them. The open one's are those on screen.
    func edits(of item: PhotoItem) async throws(EditTransfer.Left) -> ItemEdits {
        if openID == item.id, phase == .ready {
            if asksWhichEdits { throw EditTransfer.Left(reason: .unanswered) }
            if isReadOnly { throw EditTransfer.Left(reason: .viewOnly) }
            var document = document
            document.settings = settings
            return ItemEdits(document: document, photo: libraryPhoto)
        }
        var here = LoadedEdits.none
        if let kept = unwrittenEdits(of: item.id) {
            here = .edits(kept)
        } else {
            guard !store.isInCloud(item.id) else { throw EditTransfer.Left(reason: .offline) }
            var stamp: PhotoStamp?
            if case .file(let url) = item.id, !item.marks.contains(.inCloud) { stamp = await decoder.stamp(url) }
            here = await store.look(at: item.id, stamp: stamp)
        }
        if case .newerFormat = here { throw EditTransfer.Left(reason: .viewOnly) }
        if case .unreadable = here { throw EditTransfer.Left(reason: .failed(Self.words(EditStoreError.unreadable))) }
        guard case .photos(let id) = item.id, let library else {
            switch here {
            case .edits(let document): return ItemEdits(document: document)
            case .damaged: throw EditTransfer.Left(reason: .failed("The file with them is damaged."))
            default: return ItemEdits()
            }
        }
        let there: (photo: LibraryPhoto, edits: OpenedPhoto.Edits)
        do { there = try await library.edits(of: id) } catch {
            if case .edits(let document) = here { return ItemEdits(document: document) }
            throw EditTransfer.Left(error)
        }
        switch LibraryEdits.choose(unsaved: here, library: there.edits, mark: there.photo.mark) {
        case .unsaved(let document): return ItemEdits(document: document, photo: there.photo)
        case .saved(let stored):
            var document = stored.document
            document.origin = LibraryOrigin(base: stored.base, mark: there.photo.mark)
            return ItemEdits(document: document, photo: there.photo)
        case .none: return ItemEdits(photo: there.photo)
        case .viewOnly: throw EditTransfer.Left(reason: .viewOnly)
        case .ask: throw EditTransfer.Left(reason: .unanswered)
        }
    }
}
