import Edits
import Foundation
import Testing
@testable import Library

@Suite struct EditStoreTests {
    private let files = FileManager.default
    private let folder: URL
    private let appData: URL
    private let photo: URL
    private let store: EditStore
    private var sidecar: URL { folder.appending(path: "IMG_0001.HEIC.retusor") }
    private var backup: URL { folder.appending(path: "IMG_0001.HEIC.retusor.bak") }

    init() throws {
        let root = files.temporaryDirectory.appending(path: "RetusorTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        folder = root.appending(path: "Photos", directoryHint: .isDirectory)
        appData = root.appending(path: "App", directoryHint: .isDirectory)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        photo = folder.appending(path: "IMG_0001.HEIC")
        try Data("the photo".utf8).write(to: photo)
        store = EditStore(appData: appData)
    }

    private func document(exposure: Double) -> EditDocument {
        var document = EditDocument(seed: 7)
        document.settings.light.exposure = exposure
        return document
    }

    private func contents(_ url: URL) throws -> [String] { try files.contentsOfDirectory(atPath: url.path(percentEncoded: false)).sorted() }

    @Test func sidecarNameKeepsTheExtension() async throws {
        #expect(try await store.save(document(exposure: 1), for: .file(photo)) == .besidePhoto(sidecar))
        #expect(try contents(folder) == ["IMG_0001.HEIC", "IMG_0001.HEIC.retusor"])
    }

    @Test func savesLoadsAndRemovesOnReset() async throws {
        let date = try files.attributesOfItem(atPath: photo.path(percentEncoded: false))[.modificationDate] as? Date
        #expect(try await store.load(.file(photo)) == .none)
        var edited = document(exposure: 1.25)
        edited.decoder = "8.dng"
        edited.settings.geometry.angle = -3
        try await store.save(edited, for: .file(photo))
        #expect(try await store.load(.file(photo)) == .edits(edited))
        #expect(try await EditStore(appData: appData).load(.file(photo)) == .edits(edited))

        try await store.save(EditDocument(seed: 7), for: .file(photo))
        #expect(try contents(folder) == ["IMG_0001.HEIC"])
        #expect(try await store.load(.file(photo)) == .none)
        #expect(try Data(contentsOf: photo) == Data("the photo".utf8))
        #expect(try files.attributesOfItem(atPath: photo.path(percentEncoded: false))[.modificationDate] as? Date == date)
    }

    @Test func valuesOutOfRangeAreBroughtBack() async throws {
        try JSONEncoder().encode(document(exposure: 900)).write(to: sidecar)
        guard case .edits(let document) = try await store.load(.file(photo)) else { Issue.record("not loaded"); return }
        #expect(document.settings == document.settings.normalized() && document.settings.light.exposure < 100)
    }

    @Test func damagedFileIsKept() async throws {
        try Data("{".utf8).write(to: sidecar)
        #expect(try await store.load(.file(photo)) == .damaged(backup: backup))
        #expect(try Data(contentsOf: backup) == Data("{".utf8) && !files.fileExists(atPath: sidecar.path(percentEncoded: false)))
        try Data("}".utf8).write(to: sidecar)
        let second = folder.appending(path: "IMG_0001.HEIC.retusor.2.bak")
        #expect(try await store.load(.file(photo)) == .damaged(backup: second))
        #expect(try Data(contentsOf: backup) == Data("{".utf8) && Data(contentsOf: second) == Data("}".utf8))
    }

    /// Edits made before there was film are read as they are, and only saving moves them to the new format.
    @Test(arguments: [1, 2]) func olderFormatsAreRead(format: Int) async throws {
        try Data(#"{"format":\#(format),"engine":1,"seed":7,"settings":{"light":{"exposure":1,"contrast":0,"highlights":0,"shadows":0,"whites":0,"blacks":0}}}"#.utf8).write(to: sidecar)
        guard case .edits(var read) = try await store.load(.file(photo)) else { Issue.record("not read"); return }
        #expect(read.settings.light.exposure == 1 && read.settings.film == FilmSettings() && read.seed == 7)
        read.settings.film.isOn = true
        try await store.save(read, for: .file(photo))
        #expect(try String(contentsOf: sidecar, encoding: .utf8).contains("\"format\" : 6"))
    }

    @Test func newerFormatIsNotOverwritten() async throws {
        let newer = Data(#"{"format":\#(EditDocument.currentFormat + 1),"something":"else"}"#.utf8)
        try newer.write(to: sidecar)
        #expect(try await store.load(.file(photo)) == .newerFormat(EditDocument.currentFormat + 1))
        await #expect(throws: EditStoreError.newerFormat(EditDocument.currentFormat + 1)) { try await store.save(document(exposure: 1), for: .file(photo)) }
        await #expect(throws: EditStoreError.newerFormat(EditDocument.currentFormat + 1)) { try await store.save(EditDocument(seed: 1), for: .file(photo)) }
        #expect(try Data(contentsOf: sidecar) == newer)
    }

    @Test func readOnlyFolderFallsBackToAppData() async throws {
        func allow(_ mode: Int) throws { try files.setAttributes([.posixPermissions: mode], ofItemAtPath: folder.path(percentEncoded: false)) }
        try allow(0o555)
        defer { try? allow(0o755) }
        let edited = document(exposure: 0.5)
        #expect(try await store.save(edited, for: .file(photo)) == .appData)
        #expect(try await store.load(.file(photo)) == .edits(edited))
        #expect(try await store.moveBesidePhoto(.file(photo)) == .appData)
        try allow(0o755)
        #expect(try await store.moveBesidePhoto(.file(photo)) == .besidePhoto(sidecar))
        #expect(try contents(folder) == ["IMG_0001.HEIC", "IMG_0001.HEIC.retusor"] && contents(appData).isEmpty)
        #expect(try await store.load(.file(photo)) == .edits(edited))
    }

    @Test func resetSticksInAReadOnlyFolder() async throws {
        try await store.save(document(exposure: 1), for: .file(photo))
        try files.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path(percentEncoded: false))
        defer { try? files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path(percentEncoded: false)) }
        let reset = EditDocument(seed: 7)
        #expect(try await store.save(reset, for: .file(photo)) == .appData)
        #expect(try await store.load(.file(photo)) == .edits(reset))
    }

    @Test func theNewerOfTwoCopiesWins() async throws {
        let older = document(exposure: 1), newer = document(exposure: 2)
        try await store.save(older, for: .file(photo))
        try files.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path(percentEncoded: false))
        try await store.save(newer, for: .file(photo))
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path(percentEncoded: false))
        #expect(try await store.load(.file(photo)) == .edits(newer))
        try await store.moveBesidePhoto(.file(photo))
        #expect(try await store.load(.file(photo)) == .edits(newer))
        // The other one isn't thrown away.
        #expect(try JSONDecoder().decode(EditDocument.self, from: Data(contentsOf: backup)) == older)
    }

    @Test func aFileThatMayNotBeReadIsLeftAlone() async throws {
        let first = document(exposure: 1), second = document(exposure: 2)
        try await store.save(first, for: .file(photo))
        try files.setAttributes([.posixPermissions: 0o000], ofItemAtPath: sidecar.path(percentEncoded: false))
        #expect(try await store.load(.file(photo)) == .none)
        #expect(try await store.save(second, for: .file(photo)) == .appData)
        #expect(try await store.load(.file(photo)) == .edits(second))
        try files.setAttributes([.posixPermissions: 0o644], ofItemAtPath: sidecar.path(percentEncoded: false))
        #expect(try JSONDecoder().decode(EditDocument.self, from: Data(contentsOf: sidecar)) == first)
    }

    @Test func folderRemovedWhileEditing() async throws {
        try files.removeItem(at: folder)
        let edited = document(exposure: -1)
        #expect(try await store.save(edited, for: .file(photo)) == .appData)
        #expect(try await store.load(.file(photo)) == .edits(edited))
    }

    @Test func photosWithTheSameNameDontShareEdits() async throws {
        try files.removeItem(at: folder)
        let other = folder.deletingLastPathComponent().appending(path: "Other/IMG_0001.HEIC")
        try await store.save(document(exposure: 1), for: .file(photo))
        #expect(try await store.load(.file(other)) == .none)
    }

    @Test func photosEditsLiveInAppData() async throws {
        let edited = document(exposure: 2), id = PhotoID.photos("A/L0/001")
        #expect(try await store.save(edited, for: id) == .appData)
        #expect(try await store.load(id) == .edits(edited))
        #expect(try await store.load(.photos("A_L0_001")) == .none)
        #expect(try contents(appData).count == 1)
        try await store.save(EditDocument(seed: 1), for: id)
        #expect(try contents(appData).isEmpty)
    }

    /// There but out of reach for the moment, as with a file iCloud has taken off the disk. Here a folder stands in for it.
    @Test func editsThatCannotBeReadNowAreNotReplaced() async throws {
        try files.createDirectory(at: sidecar, withIntermediateDirectories: false)
        #expect(try await store.load(.file(photo)) == .unreadable)
        await #expect(throws: EditStoreError.unreadable) { try await store.save(document(exposure: 1), for: .file(photo)) }
        #expect(try contents(folder) == ["IMG_0001.HEIC", "IMG_0001.HEIC.retusor"])
    }

    /// As one that iCloud hasn't brought back yet. Once it's here it has the size and the date it had before.
    @Test func editsThatCouldNotBeReadAreSetAsideOnceTheyAreHere() async throws {
        #expect(try await store.load(.file(photo)) == .none)
        let theirs = document(exposure: 2), date = Date(timeIntervalSince1970: 1_790_000_000), path = sidecar.path(percentEncoded: false)
        var data = try JSONEncoder().encode(theirs)
        func size() -> Int { (try? files.attributesOfItem(atPath: path))?[.size] as? Int ?? 0 }
        // A folder by that name can't be read either, and it grows with what's in it.
        try files.createDirectory(at: sidecar, withIntermediateDirectories: false)
        for index in 0..<1000 where size() < data.count { try Data().write(to: sidecar.appending(path: "\(index)")) }
        data += Data(repeating: 32, count: size() - data.count)
        try files.setAttributes([.modificationDate: date], ofItemAtPath: path)
        #expect(try await store.load(.file(photo)) == .unreadable)
        try files.removeItem(at: sidecar)
        try data.write(to: sidecar)
        try files.setAttributes([.modificationDate: date], ofItemAtPath: path)
        try await store.save(document(exposure: 1), for: .file(photo))
        #expect(try JSONDecoder().decode(EditDocument.self, from: Data(contentsOf: backup)) == theirs)
        #expect(await store.whatWasInTheWay(of: .file(photo)) == backup)
        // Only that once.
        try await store.save(document(exposure: 3), for: .file(photo))
        #expect(await store.whatWasInTheWay(of: .file(photo)) == nil)
    }

    @Test func editsOfAnotherPhotoByTheSameNameAreSetAside() async throws {
        var saved = document(exposure: 1)
        saved.photo = PhotoStamp(width: 4032, height: 3024, date: "2026:05:01 10:00:00")
        try await store.save(saved, for: .file(photo))
        // The same one, also when it was turned on its side by another app or nothing is known of it.
        for stamp in [saved.photo, PhotoStamp(width: 3024, height: 4032, date: "2026:05:01 10:00:00"), nil] {
            #expect(try await store.load(.file(photo), stamp: stamp) == .edits(saved))
        }
        #expect(try await store.load(.file(photo), stamp: PhotoStamp(width: 4032, height: 3024, date: "2026:06:02 10:00:00")) == .anotherPhoto(backup: backup))
        #expect(try contents(folder) == ["IMG_0001.HEIC", "IMG_0001.HEIC.retusor.bak"])
        try await store.save(saved, for: .file(photo))
        #expect(try await store.load(.file(photo), stamp: PhotoStamp(width: 800, height: 600, date: nil)) != .edits(saved))
    }

    /// It can't be set aside there, and the photo has nothing to do with it.
    @Test func anotherPhotosEditsInAReadOnlyFolderDoNotBlockThisOne() async throws {
        var saved = document(exposure: 1)
        saved.photo = PhotoStamp(width: 4032, height: 3024, date: nil)
        try await store.save(saved, for: .file(photo))
        try files.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path(percentEncoded: false))
        defer { try? files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path(percentEncoded: false)) }
        #expect(try await store.load(.file(photo), stamp: PhotoStamp(width: 10, height: 10, date: nil)) == .anotherPhoto(backup: sidecar))
    }

    // MARK: Looking without touching

    @Test func peekingChangesNothing() async throws {
        #expect(await store.peek(.file(photo)) == nil)
        #expect(await store.version(.file(photo)) == nil)
        for text in ["{", #"{"format":999,"seed":1}"#] {
            try Data(text.utf8).write(to: sidecar)
            #expect(await store.peek(.file(photo)) == nil)
            #expect(try Data(contentsOf: sidecar) == Data(text.utf8) && contents(folder) == ["IMG_0001.HEIC", "IMG_0001.HEIC.retusor"])
        }
        try files.removeItem(at: sidecar)
        try await store.save(document(exposure: 1), for: .file(photo))
        let first = await store.version(.file(photo))
        #expect(await store.peek(.file(photo))?.settings.light.exposure == 1)
        #expect(first != nil)
        try await store.save(document(exposure: 1.25), for: .file(photo))
        #expect(await store.version(.file(photo)) != first)
    }

    @Test func editsInsideTheAppAreFound() async throws {
        let locked = folder.appending(path: "Locked", directoryHint: .isDirectory), inside = locked.appending(path: "a.jpg"), other = locked.appending(path: "b.jpg")
        try files.createDirectory(at: locked, withIntermediateDirectories: true)
        try files.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path)
        defer { try? files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }
        #expect(await store.edited(among: [.file(inside)]).edited.isEmpty)
        #expect(try await store.save(document(exposure: 1), for: .file(inside)) == .appData)
        #expect(try await store.save(document(exposure: 1), for: .photos("one")) == .appData)
        #expect(await store.edited(among: [.file(inside), .file(other), .photos("one"), .photos("two")]).edited == [.file(inside), .photos("one")])
    }

    // MARK: Photos of the library

    @Test(arguments: [3, 4, 5]) func earlierFormatsStillOpen(format: Int) async throws {
        try files.createDirectory(at: appData, withIntermediateDirectories: true)
        try await store.save(document(exposure: 1), for: .photos("one"))
        let file = try #require(try files.contentsOfDirectory(at: appData, includingPropertiesForKeys: nil).first)
        try Data(#"{"format":\#(format),"engine":1,"seed":7,"settings":\#(String(decoding: JSONEncoder().encode(document(exposure: 2).settings), as: UTF8.self))}"#.utf8).write(to: file)
        guard case .edits(let old) = try await store.load(.photos("one")) else { Issue.record("not read"); return }
        #expect(old.settings.light.exposure == 2 && old.origin == nil)
        try await store.save(old, for: .photos("one"))
        #expect(await store.peek(.photos("one"))?.format == 6)
    }

    @Test func aResetOverTheLibrarysEditsIsKept() async throws {
        var reset = EditDocument(seed: 1)
        reset.origin = LibraryOrigin(base: .underOurs, mark: EditMark(date: .now, format: StoredEdits.format))
        try await store.save(reset, for: .photos("one"))
        #expect(await store.peek(.photos("one"))?.settings.isIdentity == true)
        reset.origin?.mark = EditMark()
        try await store.save(reset, for: .photos("one"))
        #expect(await store.peek(.photos("one")) == nil)
    }

    @Test func onlyWhatWasSavedIsRemoved() async throws {
        let one = document(exposure: 1)
        try await store.save(one, for: .photos("one"))
        #expect(try await !store.remove(.photos("one"), ifStill: document(exposure: 2)))
        #expect(await store.peek(.photos("one")) != nil)
        #expect(try await store.remove(.photos("one"), ifStill: one))
        #expect(await store.peek(.photos("one")) == nil)
        #expect(try await store.remove(.photos("one"), ifStill: one))
    }

    @Test func aPeekKnowsAnotherPhotosEdits() async throws {
        var saved = document(exposure: 1)
        saved.photo = PhotoStamp(width: 4032, height: 3024, date: "2026:05:01 10:00:00")
        try await store.save(saved, for: .file(photo))
        #expect(await store.peek(.file(photo), stamp: saved.photo) == saved)
        #expect(await store.peek(.file(photo), stamp: PhotoStamp(width: 300, height: 200, date: nil)) == nil)
        #expect(try contents(folder) == ["IMG_0001.HEIC", "IMG_0001.HEIC.retusor"])
    }

    @Test func aFoldersEditsInTheAppMoveTogether() async throws {
        let inside = folder.appending(path: "Day 1/IMG_0002.HEIC", directoryHint: .notDirectory), beside = folder.deletingLastPathComponent().appending(path: "Photos 2/IMG_0003.HEIC", directoryHint: .notDirectory)
        for (number, url) in [photo, inside, beside].enumerated() { try await store.save(document(exposure: Double(number + 1)), for: .file(url), isGone: true) }
        func dates() throws -> [Double] { try contents(appData).map { (try files.attributesOfItem(atPath: appData.appending(path: $0).path)[.modificationDate] as! Date).timeIntervalSince1970 }.sorted() }
        let before = try dates()
        let new = folder.deletingLastPathComponent().appending(path: "Holiday", directoryHint: .isDirectory)
        await store.move(in: folder, to: new)
        #expect(await store.peek(.file(new.appending(path: "IMG_0001.HEIC", directoryHint: .notDirectory)))?.settings.light.exposure == 1)
        #expect(await store.peek(.file(new.appending(path: "Day 1/IMG_0002.HEIC", directoryHint: .notDirectory)))?.settings.light.exposure == 2)
        #expect(await store.peek(.file(photo)) == nil)
        #expect(await store.peek(.file(beside))?.settings.light.exposure == 3)
        // Which of two copies is the newer one is told by these.
        #expect(try zip(before, dates()).allSatisfy { abs($0 - $1) < 0.001 })
        // Once more, as they have to know their new place.
        await store.move(in: new, to: folder)
        #expect(await store.peek(.file(photo))?.settings.light.exposure == 1)
        // Beside a photo it's nobody's business where that is.
        try await store.save(document(exposure: 1), for: .file(photo))
        #expect(try !String(contentsOf: sidecar, encoding: .utf8).contains("Photos"))
    }
}
