import Edits
import Foundation
import Library
import Testing
@testable import Editor

@Suite struct LibraryEditsTests {
    private static let old = EditMark(date: Date(timeIntervalSince1970: 100), format: StoredEdits.format), new = EditMark(date: Date(timeIntervalSince1970: 200), format: StoredEdits.format)
    private static let revision = UUID()

    private static func document(_ exposure: Double, _ mark: EditMark?, _ revision: UUID? = nil) -> EditDocument {
        var document = EditDocument(seed: 1)
        document.settings.light.exposure = exposure
        document.origin = mark.map { LibraryOrigin(base: .underOurs, mark: $0, revision: revision) }
        return document
    }

    private static let saved = StoredEdits(revision: revision, base: .underOurs, document: document(1, nil))

    struct Row: Sendable, CustomStringConvertible { var description: String; var here: LoadedEdits; var there: OpenedPhoto.Edits; var gives: LibraryEdits.Choice }

    @Test(arguments: [
        Row(description: "nothing anywhere", here: .none, there: .none, gives: .none),
        Row(description: "another app's edit", here: .none, there: .foreign, gives: .none),
        Row(description: "ours in the library", here: .none, there: .ours(saved), gives: .saved(saved)),
        Row(description: "a newer format there", here: .none, there: .newer(9), gives: .viewOnly),
        Row(description: "the mark is the same", here: .edits(document(2, new)), there: .foreign, gives: .unsaved(document(2, new))),
        Row(description: "saved, not tidied up", here: .edits(document(1, old, revision)), there: .ours(saved), gives: .saved(saved)),
        Row(description: "edited while it was saved", here: .edits(document(2, old, revision)), there: .ours(saved), gives: .unsaved(document(2, old, revision))),
        Row(description: "from before the library, untouched there", here: .edits(document(2, nil)), there: .none, gives: .unsaved(document(2, nil))),
        Row(description: "from before the library, edited there", here: .edits(document(2, nil)), there: .foreign, gives: .ask),
        Row(description: "both changed", here: .edits(document(2, old)), there: .ours(saved), gives: .ask),
        Row(description: "reverted there", here: .edits(document(2, old)), there: .none, gives: .ask),
        Row(description: "a newer format here", here: .newerFormat(9), there: .ours(saved), gives: .viewOnly),
        Row(description: "unreadable here", here: .unreadable, there: .none, gives: .viewOnly),
        Row(description: "damaged here", here: .damaged(backup: URL(filePath: "/a")), there: .ours(saved), gives: .saved(saved)),
    ]) func everyRowOfTheTable(row: Row) {
        #expect(LibraryEdits.choose(unsaved: row.here, library: row.there, mark: row.there == .none ? EditMark() : Self.new) == row.gives)
    }

    @Test func marksIgnoreFractionsOfASecond() {
        let mark = EditMark(date: Date(timeIntervalSince1970: 100.4), format: "a")
        #expect(mark.isSame(as: EditMark(date: Date(timeIntervalSince1970: 100), format: "a")))
        #expect(!mark.isSame(as: EditMark(date: Date(timeIntervalSince1970: 102), format: "a")) && !mark.isSame(as: EditMark(date: mark.date, format: "b")))
        #expect(EditMark().isSame(as: EditMark()) && !mark.isSame(as: EditMark()))
    }

    @Test func keptEditsNeverGoOnTopOfThemselves() {
        #expect(LibraryEdits.baseForKeeping(.underOurs, library: .foreign) == .taken && LibraryEdits.baseForKeeping(.current, library: .foreign) == .taken)
        #expect(LibraryEdits.baseForKeeping(.current, library: .ours(Self.saved)) == .underOurs && LibraryEdits.baseForKeeping(.taken, library: .ours(Self.saved)) == .taken)
        #expect(LibraryEdits.baseForKeeping(.underOurs, library: .none) == .current)
    }
}
