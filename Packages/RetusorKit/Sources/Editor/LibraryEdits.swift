import Edits
import Library

/// Which edits of a photo in Apple Photos are shown, when there are some in the app, some in the library, or both.
enum LibraryEdits {
    enum Choice: Equatable, Sendable {
        case none
        /// Kept in the app, not saved to the library yet.
        case unsaved(EditDocument)
        case saved(StoredEdits)
        case viewOnly
        /// Both have changed since they were the same.
        case ask
    }

    static func choose(unsaved: LoadedEdits, library: OpenedPhoto.Edits, mark: EditMark) -> Choice {
        switch unsaved {
        case .newerFormat, .unreadable: return .viewOnly
        case .none, .damaged, .anotherPhoto:
            switch library {
            case .none, .foreign: return .none
            case .ours(let stored): return .saved(stored)
            case .newer: return .viewOnly
            }
        case .edits(let document):
            // From before the app knew the library: made on what the library showed then.
            guard let origin = document.origin else { return library == .none ? .unsaved(document) : .ask }
            if origin.mark.isSame(as: mark) { return .unsaved(document) }
            guard case .ours(let stored) = library, stored.revision == origin.revision else { return .ask }
            // The save went through, and the app was closed before it could tidy up. Or it was edited on while it was saved.
            return stored.document.settings == document.settings ? .saved(stored) : .unsaved(document)
        }
    }

    /// Where edits that are kept against the library's go on.
    static func baseForKeeping(_ base: EditBase?, library: OpenedPhoto.Edits) -> EditBase {
        if base == .taken { return .taken }
        return switch library {
        case .none: .current
        case .ours, .newer: .underOurs
        // It may be made on a picture of ours.
        case .foreign: .taken
        }
    }
}
