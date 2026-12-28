import Edits
import Foundation
import Testing
@testable import Library

/// Two files with a photo's edits: one beside it and one in the app.
@Suite struct EditCopiesTests {
    private let files = FileManager.default
    private let root: URL, folder: URL, appData: URL, photo: URL
    private let store: EditStore
    private var sidecar: URL { folder.appending(path: "IMG_0001.HEIC.retusor") }

    init() throws {
        root = files.temporaryDirectory.appending(path: "RetusorTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        folder = root.appending(path: "Photos", directoryHint: .isDirectory)
        appData = root.appending(path: "App", directoryHint: .isDirectory)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        photo = folder.appending(path: "IMG_0001.HEIC")
        try Data("the photo".utf8).write(to: photo)
        store = EditStore(appData: appData)
    }
    private func document(_ exposure: Double, _ stamp: PhotoStamp? = nil) -> EditDocument {
        var document = EditDocument(seed: 7)
        document.settings.light.exposure = exposure
        document.photo = stamp
        return document
    }
    private func date(_ url: URL, _ back: Double) throws { try files.setAttributes([.modificationDate: Date.now.addingTimeInterval(back)], ofItemAtPath: url.path(percentEncoded: false)) }
    private func own() throws -> [URL] { try files.contentsOfDirectory(at: appData, includingPropertiesForKeys: nil).filter { $0.pathExtension == "retusor" } }

    /// A reset made while the disk is away.
    @Test func aResetWhileTheDiskIsAwayIsKept() async throws {
        try await store.save(document(1), for: .file(photo))
        let away = root.appending(path: "Away")
        try files.moveItem(at: folder, to: away)
        try await store.save(EditDocument(seed: 7), for: .file(photo), isGone: true)
        try files.moveItem(at: away, to: folder)
        let loaded = try await store.load(.file(photo))
        #expect(loaded == .none || loaded == .edits(EditDocument(seed: 7)), "\(loaded)")
    }

    /// Two cards: the edits kept in the app belong to the other card's photo; this card's photo has a newer sidecar.
    @Test(arguments: [false, true]) func editsWaitingForAnotherCardSurviveANewerSidecar(pastes: Bool) async throws {
        let first = PhotoStamp(width: 4032, height: 3024, date: "2026:05:01 10:00:00"), second = PhotoStamp(width: 4032, height: 3024, date: "2026:06:02 10:00:00")
        try await store.save(document(1, first), for: .file(photo), isGone: true)
        for url in try own() { try date(url, -3600) }
        try JSONEncoder().encode(document(2, second)).write(to: sidecar)
        if pastes {
            _ = try await store.change(.file(photo), stamp: second) { found in
                guard case .edits(var now) = found else { return (nil, 0) }
                now.settings.light.contrast = 20
                return (now, 1)
            }
        } else {
            #expect(try await store.load(.file(photo), stamp: second) == .edits(document(2, second)))
            try await store.moveBesidePhoto(.file(photo))
        }
        // The first card again, with nothing beside its photo.
        for name in try files.contentsOfDirectory(atPath: folder.path) where name != "IMG_0001.HEIC" { try files.removeItem(at: folder.appending(path: name)) }
        #expect(try await store.load(.file(photo), stamp: first) == .edits(document(1, first)))
    }

    /// The newest copy is damaged, and the other is fine.
    @Test func aDamagedCopyDoesNotHideAGoodOne() async throws {
        try await store.save(document(1), for: .file(photo))
        try date(sidecar, -3600)
        try files.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        try await store.save(document(2), for: .file(photo))
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
        try Data().write(to: try #require(try own().first))
        let loaded = try await store.load(.file(photo))
        #expect(await store.peek(.file(photo)) == document(1))
        #expect(loaded == .edits(document(1)))
    }

    /// A photo reset in a folder that can't be written to.
    @Test func aResetPhotoInAReadOnlyFolderIsNotMarked() async throws {
        let jpeg = folder.appending(path: "a.jpg")
        try Data("x".utf8).write(to: jpeg)
        try files.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        defer { try? files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }
        try await store.save(document(1), for: .file(jpeg))
        #expect(await store.edited(among: [.file(jpeg)]).edited == [.file(jpeg)])
        try await store.save(EditDocument(seed: 7), for: .file(jpeg))
        #expect(await store.edited(among: [.file(jpeg)]).edited.isEmpty)
        // With a file beside it from before.
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
        try await store.save(document(1), for: .file(jpeg))
        try files.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        try await store.save(EditDocument(seed: 7), for: .file(jpeg))
        #expect(await store.edited(among: [.file(jpeg)]).edited.isEmpty, "marked though it was reset")
        #expect(await store.version(.file(jpeg)) == nil, "version says it's edited")
    }

    /// Where edits are said to be, in a folder that can't be written to, after a reset.
    @Test func afterAResetTheLocationIsRight() async throws {
        try files.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        defer { try? files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }
        #expect(try await store.save(document(1), for: .file(photo)) == .appData)
        #expect(try await store.save(EditDocument(seed: 7), for: .file(photo)) == .appData)
    }

    /// Another Mac's, through a folder that both share.
    @Test func aFileThatCameMeanwhileIsNotWrittenOver() async throws {
        _ = try await store.load(.file(photo))
        try await store.save(document(1), for: .file(photo))
        #expect(await !store.isChangedElsewhere(.file(photo)))
        #expect(await store.whatWasInTheWay(of: .file(photo)) == nil)
        try JSONEncoder().encode(document(5)).write(to: sidecar)
        #expect(await store.isChangedElsewhere(.file(photo)))
        try await store.save(document(2), for: .file(photo))
        let backup = try #require(await store.whatWasInTheWay(of: .file(photo)))
        #expect(try JSONDecoder().decode(EditDocument.self, from: Data(contentsOf: backup)) == document(5))
        #expect(await store.peek(.file(photo)) == document(2))
        #expect(await store.whatWasInTheWay(of: .file(photo)) == nil)
        #expect(await !store.isChangedElsewhere(.file(photo)))
    }

    /// The grid draws a photo again when its edits came from elsewhere, and not with each of the app's own saves.
    @Test func ownSavesLookTheSameToTheList() async throws {
        try await store.save(document(1), for: .file(photo))
        let first = await store.tokens(of: [.file(photo)])
        try await store.save(document(2.25), for: .file(photo))
        #expect(await store.tokens(of: [.file(photo)]) == first && first.count == 1)
        try JSONEncoder().encode(document(5)).write(to: sidecar)
        let theirs = await store.tokens(of: [.file(photo)])
        #expect(theirs != first)
        _ = try await store.load(.file(photo))
        try await store.save(document(3), for: .file(photo))
        #expect(await store.tokens(of: [.file(photo)]) == theirs)
    }
}
