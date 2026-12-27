import Foundation
import TestSupport
import Testing
@testable import Editor

@Suite struct FolderMoveTests {
    @Test func whatIsInAFolderGoesAlong() throws {
        let root = try FixtureFiles.folder(), old = root.appending(path: "Trip", directoryHint: .isDirectory), new = root.appending(path: "Lake", directoryHint: .isDirectory)
        let move = FolderMove(from: old, to: new)
        #expect(move.moved(old.appending(path: "a.jpg")).path() == new.appending(path: "a.jpg").path())
        #expect(move.moved(old.appending(path: "Day 1/b.jpg")).lastPathComponent == "b.jpg" && move.place(of: old) == new)
        // Beside it, however alike the names are.
        let beside = root.appending(path: "Trip 2/a.jpg")
        #expect(move.moved(beside) == beside && move.place(of: root) == nil)
    }

    /// The same folder may be known through a link.
    @Test func aLinkLeadsThereToo() throws {
        let root = try FixtureFiles.folder(), real = root.appending(path: "Real", directoryHint: .isDirectory), link = root.appending(path: "Link", directoryHint: .isDirectory), new = root.appending(path: "New", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: root.appending(path: "Link"), withDestinationURL: real)
        #expect(FolderMove(from: real, to: new).moved(link.appending(path: "a.jpg")).path() == new.appending(path: "a.jpg").path())
        #expect(FolderMove.isInside(link.appending(path: "a.jpg"), real) && !FolderMove.isInside(root, real))
    }
}
