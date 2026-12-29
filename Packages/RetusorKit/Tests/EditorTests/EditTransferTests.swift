import CoreGraphics
import CoreImage
import Decode
import Edits
import Engine
import Export
import Foundation
import Library
import Retouch
import TestSupport
import Testing
import UniformTypeIdentifiers
@testable import Editor

@MainActor @Suite(.serialized) struct EditTransferTests {
    private static let renderer = try! Renderer(device: TestGPU.device)
    private let folder: URL
    private let library: StubLibrary
    private let store: EditStore
    private let model: EditorModel
    private let transfer: EditTransfer
    private var trip: URL { folder.appending(path: "Trip", directoryHint: .isDirectory) }

    init() throws {
        folder = try FixtureFiles.folder()
        library = try StubLibrary(folder: folder.appending(path: "Library"))
        store = EditStore(appData: folder.appending(path: "App"))
        model = try EditorModel(renderer: Self.renderer, decoder: PhotoDecoder(device: TestGPU.device), store: store, exporter: PhotoExporter(renderer: Self.renderer, device: TestGPU.device, retoucher: Retoucher(device: TestGPU.device)),
                            folders: FolderAccess(storage: folder.appending(path: "folders.plist")), library: library, copies: folder.appending(path: "Copies"))
        model.canvasSize = PixelSize(width: 320, height: 200)
        transfer = EditTransfer(model: model)
        try FileManager.default.createDirectory(at: trip, withIntermediateDirectories: true)
    }

    private func file(_ name: String, in folder: URL? = nil) throws -> PhotoItem {
        let url = (folder ?? trip).appending(path: name, directoryHint: .notDirectory)
        try FixtureFiles.flat(at: url, type: .png, size: PixelSize(width: 300, height: 200), color: CGColor(gray: 0.5, alpha: 1).converted(to: CGColorSpace(name: CGColorSpace.sRGB)!, intent: .defaultIntent, options: nil)!, space: CGColorSpace.sRGB)
        return PhotoItem(id: .file(url), name: name, size: PixelSize(width: 300, height: 200))
    }
    private var film: EditCopy { var s = EditSettings(); s.film.isOn = true; s.light.contrast = 20; return EditCopy(s, groups: EditGroup.usual) }
    private func sidecar(_ item: PhotoItem) -> URL { if case .file(let url) = item.id { URL(filePath: url.path(percentEncoded: false) + ".retusor") } else { fatalError() } }
    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) }
    private var here: BrowserSource { .folder(trip) }

    /// As on a disk that was full, and has room again later.
    @Test func editsThatCouldNotBeWrittenAreChangedToo() async throws {
        let item = try file("a.png"), other = try file("b.png"), app = folder.appending(path: "App")
        func allow(_ isAllowed: Bool) { for place in [trip, app] { try? FileManager.default.setAttributes([.posixPermissions: isAllowed ? 0o700 : 0o500], ofItemAtPath: place.path(percentEncoded: false)) } }
        defer { allow(true) }
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        allow(false)
        await model.open(url(item), as: item.id)
        model.change { $0.geometry.angle = 3 }
        await model.open(url(other), as: other.id)
        #expect(await transfer.apply(film, title: "Paste Edits", to: [item], in: here).left[item.id] != nil)
        #expect(model.unwrittenEdits(of: item.id)?.settings.geometry.angle == 3)
        allow(true)
        #expect(await transfer.apply(film, title: "Paste Edits", to: [item], in: here).changed == [item.id])
        #expect(await model.saveEverything())
        let settings = try #require(await store.peek(item.id)).settings
        #expect(settings.geometry.angle == 3 && settings.film.isOn && settings.light.contrast == 20)
    }

    @Test func manyAreChangedAndTakenBackInOneStep() async throws {
        let items = try (0..<5).map { try file("\($0).png") }
        var own = EditDocument(seed: 42)
        own.settings.light.exposure = 1; own.settings.geometry.angle = 3
        try await store.save(own, for: items[1].id)
        let outcome = await transfer.apply(film, title: "Paste Edits", to: items, in: here)
        #expect(Set(outcome.changed) == Set(items.map(\.id)) && outcome.left.isEmpty)
        let second = try #require(await store.peek(items[1].id))
        #expect(second.seed == 42 && second.settings.geometry.angle == 3 && second.settings.light.exposure == 0 && second.settings.film.isOn)
        let seed = try #require(await store.peek(items[0].id)).seed
        #expect(transfer.undoTitle(in: here) == "Paste Edits" && transfer.undoTitle(in: .recents) == nil)
        #expect(await transfer.undo(in: .recents) == nil)
        let back = try #require(await transfer.undo(in: here))
        #expect(back.changed.count == 5 && back.keptSome.isEmpty && !exists(sidecar(items[0])))
        #expect(await store.peek(items[1].id)?.settings == own.settings)
        #expect(transfer.undoTitle(in: here) == nil && transfer.redoTitle(in: here) == "Paste Edits")
        _ = await transfer.redo(in: here)
        #expect(await store.peek(items[0].id)?.seed == seed)
        #expect(await store.peek(items[1].id)?.settings == second.settings)
    }

    @Test func manyAreRevertedAndTakenBackInOneStep() async throws {
        let items = try (0..<4).map { try file("\($0).png") }
        // All there is, also what's never copied along.
        var all = EditDocument(seed: 42)
        all.settings.light.exposure = 1; all.settings.film.isOn = true; all.settings.geometry.crop = CGRect(x: 0.1, y: 0.1, width: 0.5, height: 0.5)
        all.settings.retouch.strokes = [RetouchStroke(id: 1, points: [CGPoint(x: 50, y: 50)], diameter: 20, hardness: 50)]
        all.settings.masks.masks = [Mask(id: 1, shape: .linear(MaskLine(full: .zero, none: CGPoint(x: 0, y: 900))))]
        all.settings.cutout = FoundMask(kind: .subject, size: PixelSize(width: 2, height: 1), weights: [0, 255])
        var some = EditDocument(seed: 7)
        some.settings.light.contrast = 30
        try await store.save(all, for: items[0].id)
        try await store.save(some, for: items[1].id)
        let photo = try Data(contentsOf: url(items[0]))
        // One of them is open behind the grid.
        await model.open(url(items[1]), as: items[1].id)
        let outcome = await transfer.revert(items, in: here)
        #expect(Set(outcome.changed) == Set(items[..<2].map(\.id)) && outcome.left.isEmpty && outcome.isRevert && outcome.savedBefore.isEmpty)
        #expect(!exists(sidecar(items[0])) && !exists(sidecar(items[1])) && model.settings.isIdentity && model.canUndo)
        #expect(try Data(contentsOf: url(items[0])) == photo)
        #expect(transfer.undoTitle(in: here) == "Revert to Original")
        let back = try #require(await transfer.undo(in: here))
        #expect(back.changed.count == 2 && back.isRevert)
        let restored = try #require(await store.peek(items[0].id))
        #expect(restored.settings == all.settings && restored.seed == 42 && model.settings == some.settings)
        #expect(await transfer.redo(in: here)?.isRevert == true)
        #expect(await store.peek(items[0].id) == nil && model.settings.isIdentity)
        #expect(await transfer.revert(items, in: here) == .init(isRevert: true))
    }

    private func bright(_ name: String) throws -> PhotoItem {
        let url = trip.appending(path: name, directoryHint: .notDirectory)
        try FixtureFiles.gainMapPhoto(at: url, type: .heic)
        return PhotoItem(id: .file(url), name: name, size: PixelSize(width: 1024, height: 512), marks: .hdr)
    }

    @Test func hdrIsSwitchedOnManyInOneStep() async throws {
        let bright = try bright("bright.heic"), plain = try file("plain.png"), onFilm = try file("film.png")
        var own = EditDocument(seed: 42), filmed = EditDocument(seed: 7)
        own.settings.light.exposure = 1
        filmed.settings.film.isOn = true
        try await store.save(own, for: bright.id)
        try await store.save(filmed, for: onFilm.id)
        let items = [bright, plain, onFilm]
        // One without HDR has nothing to turn off, and film has none.
        let off = await transfer.setHDR(false, on: items, in: here)
        #expect(off.changed == [bright.id] && off.left == [onFilm.id: .onFilm])
        let settings = try #require(await store.peek(bright.id)).settings
        #expect(settings.hdr == false && settings.light.exposure == 1 && !exists(sidecar(plain)))
        #expect(await store.peek(onFilm.id)?.settings == filmed.settings)
        #expect(transfer.undoTitle(in: here) == "Turn HDR Off")
        // On again, the first is as it opens by itself.
        #expect(Set(await transfer.setHDR(true, on: items, in: here).changed) == [bright.id, plain.id])
        #expect(await store.peek(bright.id)?.settings == own.settings)
        #expect(await store.peek(plain.id)?.settings.hdr == true && transfer.undoTitle(in: here) == "Turn HDR On")
        _ = try #require(await transfer.undo(in: here))
        #expect(await store.peek(bright.id)?.settings.hdr == false && !exists(sidecar(plain)))
        _ = try #require(await transfer.undo(in: here))
        #expect(await store.peek(bright.id)?.settings == own.settings)
    }

    @Test func hdrIsSwitchedOnThePhotoBehindTheGrid() async throws {
        let item = try bright("bright.heic")
        await model.open(url(item), as: item.id)
        #expect(await transfer.setHDR(true, on: [item], in: here) == .init())
        #expect(await transfer.setHDR(false, on: [item], in: here).changed == [item.id])
        #expect(!model.isHDR && model.settings.hdr == false && model.canUndo)
        model.change { $0.film.isOn = true }
        #expect(await transfer.setHDR(true, on: [item], in: here).left == [item.id: .onFilm])
        #expect(model.settings.hdr == false)
    }

    /// Its header may not have been read yet, and that of one in iCloud can't be. The library doesn't say either.
    @Test func hdrIsSwitchedWhereTheListDoesNotKnowOfIt() async throws {
        var unread = try bright("unread.heic"), away = try bright("away.heic")
        (unread.marks, unread.size) = ([], nil)
        (away.marks, away.size) = (.inCloud, nil)
        guard case .file(let picture) = try bright("library.heic").id else { return }
        library.put("a", picture)
        let kept = PhotoItem(id: .photos("a"))
        #expect(await transfer.setHDR(true, on: [unread], in: here) == .init())
        #expect(Set(await transfer.setHDR(false, on: [unread, away, kept], in: here).changed) == [unread.id, away.id, kept.id])
        for item in [unread, away, kept] { #expect(await store.peek(item.id)?.settings.hdr == false) }
        await model.open(library: "a")
        #expect(!model.isHDR && model.canUndo)
    }

    /// HDR is switched by what the header tells, without opening the photo.
    @Test func theHeaderTellsHowAPhotoOpens() async throws {
        let decoder = PhotoDecoder(device: TestGPU.device), linear = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)!
        let light = CIImage(color: CIColor(red: 3, green: 3, blue: 3, colorSpace: linear)!).cropped(to: CGRect(x: 0, y: 0, width: 64, height: 64))
        for (index, space) in [CGColorSpace.itur_2100_PQ, CGColorSpace.itur_2100_HLG, CGColorSpace.displayP3_PQ, CGColorSpace.displayP3_HLG, CGColorSpace.displayP3].enumerated() {
            let url = trip.appending(path: "\(index).heic", directoryHint: .notDirectory)
            try CIContext().writeHEIF10Representation(of: light, to: url, colorSpace: CGColorSpace(name: space)!)
            let opensInHDR = try await decoder.decode(url).source.opensInHDR
            #expect(opensInHDR == (index < 4) && PhotoHeader.read(url)?.isHDR == opensInHDR, "\(space)")
            let item = PhotoItem(id: .file(url), name: url.lastPathComponent)
            #expect(await transfer.setHDR(false, on: [item], in: here).changed == (opensInHDR ? [item.id] : []), "\(space)")
        }
    }

    /// The library keeps what was saved there until the photo is saved again, and others' edits stay.
    @Test func libraryPhotosAreRevertedInTheApp() async throws {
        func put(_ id: String) throws -> PhotoItem {
            library.put(id, url(try file("\(id).png", in: folder)))
            return PhotoItem(id: .photos(id))
        }
        let ours = try put("ours"), foreign = try put("foreign"), unsaved = try put("unsaved"), newer = try put("newer"), picture = url(try file("picture.png", in: folder))
        var stored = EditDocument(seed: 9)
        stored.settings.light.exposure = 1
        library.editElsewhere("ours", picture: picture, edits: .ours(StoredEdits(base: .underOurs, document: stored)))
        library.editElsewhere("newer", picture: picture, edits: .newer(99))
        library.editElsewhere("foreign", picture: picture)
        _ = await transfer.apply(film, title: "Paste Edits", to: [unsaved], in: .recents)
        let outcome = await transfer.revert([ours, foreign, unsaved, newer], in: .recents)
        #expect(Set(outcome.changed) == [ours.id, unsaved.id] && outcome.left == [newer.id: .viewOnly] && outcome.savedBefore == [ours.id])
        #expect(!library.calls.contains { $0 == "save" })
        #expect(await store.peek(unsaved.id) == nil)
        await model.open(library: "ours")
        #expect(model.settings.isIdentity && model.hasUnsavedEdits && !model.asksWhichEdits)
        // The open one says so too.
        model.undo()
        #expect(model.settings == stored.settings)
        #expect(await transfer.revert([ours], in: .recents).savedBefore == [ours.id])
    }

    /// Edits made on the photo as it was taken belong on that one, and not on what another app made of it.
    @Test func revertedEditsComeBackOnTheirOwnPixels() async throws {
        library.put("one", url(try file("one.png", in: folder)))
        library.editElsewhere("one", picture: url(try file("picture.png", in: folder)))
        let item = PhotoItem(id: .photos("one")), mark = try #require(try await library.edits(of: "one")).photo.mark
        var document = EditDocument(seed: 3)
        document.settings.light.exposure = 1; document.origin = LibraryOrigin(base: .taken, mark: mark)
        try await store.save(document, for: item.id)
        #expect(await transfer.revert([item], in: .recents).changed == [item.id])
        #expect(await store.peek(item.id) == nil)
        _ = await transfer.undo(in: .recents)
        let back = try #require(await store.peek(item.id))
        #expect(back.settings == document.settings && back.origin?.base == .taken)
        // Opened meanwhile it's on the other ones, and stays as it is.
        _ = await transfer.redo(in: .recents)
        await model.open(library: "one")
        #expect(model.document.origin?.base == .current)
        #expect(await transfer.undo(in: .recents)?.keptSome == [item.id] && model.settings.isIdentity)
    }

    @Test func whatWasEditedSinceStays() async throws {
        let items = try (0..<2).map { try file("\($0).png") }
        _ = await transfer.apply(film, title: "Paste Edits", to: items, in: here)
        guard case .file(let url) = items[0].id else { return }
        await model.open(url, as: items[0].id)
        #expect(model.settings.film.isOn && model.canUndo)
        model.change { $0.light.exposure = 1 }
        await model.flush()
        let back = try #require(await transfer.undo(in: here))
        #expect(back.keptSome == [items[0].id] && !model.settings.film.isOn && model.settings.light.exposure == 1 && model.settings.light.contrast == 20)
        #expect(await store.peek(items[1].id) == nil)
    }

    @Test func thePhotosOwnHistoryHasTheStepToo() async throws {
        let item = try file("a.png")
        guard case .file(let url) = item.id else { return }
        _ = await transfer.apply(film, title: "Paste Edits", to: [item], in: here)
        await model.open(url, as: item.id)
        model.undo()
        #expect(model.settings.isIdentity)
        await model.flush()
        let back = try #require(await transfer.undo(in: here))
        #expect(back.changed.isEmpty && back.keptSome.isEmpty && model.settings.isIdentity)
        // The open one goes through its model.
        _ = await transfer.apply(film, title: "Paste Edits", to: [item], in: here)
        #expect(model.settings.film.isOn && exists(sidecar(item)))
        _ = await transfer.undo(in: here)
        #expect(model.settings.isIdentity && !exists(sidecar(item)) && model.canRedo)
    }

    @Test func aMovedFolderIsFollowed() async throws {
        let item = try file("a.png"), new = folder.appending(path: "Trip 2", directoryHint: .isDirectory)
        _ = await transfer.apply(film, title: "Paste Edits", to: [item], in: here)
        try FileManager.default.moveItem(at: trip, to: new)
        transfer.folderMoved(from: trip, to: new)
        let back = try #require(await transfer.undo(in: .folder(new)))
        #expect(back.changed.count == 1 && !exists(new.appending(path: "a.png.retusor")) && !exists(trip))
    }

    @Test func aPhotoThatIsGoneGetsNoFile() async throws {
        let item = try file("a.png")
        _ = await transfer.apply(film, title: "Paste Edits", to: [item], in: here)
        for url in try FileManager.default.contentsOfDirectory(at: trip, includingPropertiesForKeys: nil) { try FileManager.default.removeItem(at: url) }
        let again = try #require(await transfer.undo(in: here))
        #expect(again.left == [item.id: .gone])
        #expect(try FileManager.default.contentsOfDirectory(atPath: trip.path).isEmpty)
    }

    @Test func editsNobodyCanReadAreLeftAlone() async throws {
        let newer = try file("newer.png"), damaged = try file("damaged.png")
        let later = Data(#"{"format":\#(EditDocument.currentFormat + 1)}"#.utf8)
        try later.write(to: sidecar(newer))
        try Data("{".utf8).write(to: sidecar(damaged))
        let outcome = await transfer.apply(film, title: "Paste Edits", to: [newer, damaged], in: here)
        #expect(outcome.left == [newer.id: .viewOnly] && outcome.changed == [damaged.id] && outcome.damaged == [damaged.id])
        #expect(try Data(contentsOf: sidecar(newer)) == later && Data(contentsOf: sidecar(damaged).appendingPathExtension("bak")) == Data("{".utf8))
    }

    @Test func libraryPhotosAreEditedInTheApp() async throws {
        func put(_ id: String) throws -> PhotoItem {
            guard case .file(let url) = try file("\(id).png", in: folder).id else { fatalError() }
            library.put(id, url)
            return PhotoItem(id: .photos(id))
        }
        let plain = try put("plain"), ours = try put("ours"), foreign = try put("foreign"), asks = try put("asks"), newer = try put("newer"), gone = PhotoItem(id: .photos("gone"))
        guard case .file(let picture) = try file("picture.png", in: folder).id else { return }
        var stored = EditDocument(seed: 9)
        stored.settings.light.exposure = 1; stored.settings.geometry.angle = 4
        library.editElsewhere("ours", picture: picture, edits: .ours(StoredEdits(base: .underOurs, document: stored)))
        library.editElsewhere("foreign", picture: picture)
        library.editElsewhere("newer", picture: picture, edits: .newer(99))
        var unsaved = EditDocument(seed: 3)
        unsaved.settings.light.exposure = -1; unsaved.origin = LibraryOrigin(base: .current, mark: EditMark())
        try await store.save(unsaved, for: asks.id)
        library.editElsewhere("asks", picture: picture)
        let outcome = await transfer.apply(film, title: "Paste Edits", to: [plain, ours, foreign, asks, newer, gone], in: .recents)
        #expect(outcome.left == [asks.id: .unanswered, newer.id: .viewOnly, gone.id: .gone])
        #expect(outcome.shownLater == [ours.id])
        #expect(await store.peek(asks.id)?.settings == unsaved.settings)
        #expect(!library.calls.contains { $0.hasPrefix("open") || $0 == "save" })
        // Opened, each goes on from what was pasted, on the right pixels, and nothing is asked.
        for (id, angle, base) in [("plain", 0.0, EditBase.current), ("ours", 4, .underOurs), ("foreign", 0, .current)] {
            await model.open(library: id)
            #expect(model.settings.film.isOn && model.settings.geometry.angle == angle && !model.asksWhichEdits && model.hasUnsavedEdits, "\(id)")
            #expect(model.document.origin?.base == base && model.canUndo, "\(id)")
        }
        _ = try #require(await transfer.undo(in: .recents))
        #expect(await store.peek(plain.id) == nil)
        #expect(await store.peek(foreign.id) == nil)
        await model.open(library: "ours")
        #expect(model.settings == stored.settings && !model.hasUnsavedEdits)
    }

    @Test func aPhotoThatIsStillOpeningIsWaitedFor() async throws {
        let first = try file("a.png"), second = try file("b.png")
        guard case .file(let a) = first.id, case .file(let b) = second.id else { return }
        let opening = Task { await model.open(a, as: first.id, after: .milliseconds(100)) }
        try #require(await waits { model.openID == first.id })
        await transfer.apply(film, title: "Paste Edits", toOpen: first, in: here)
        await opening.value
        #expect(model.settings.film.isOn && model.canUndo)
        // On to the next before this one was there.
        let slow = Task { await model.open(b, as: second.id, after: .milliseconds(300)) }
        try #require(await waits { model.openID == second.id })
        let paste = Task { await transfer.apply(film, title: "Paste Edits", toOpen: second, in: here) }
        try await Task.sleep(for: .milliseconds(30))
        await model.open(a, as: first.id)
        _ = await paste.value
        await slow.value
        #expect(model.openID == first.id)
        #expect(await store.peek(second.id)?.settings.film.isOn == true)
    }

    private func many(_ count: Int) throws -> [PhotoItem] {
        let first = try file("0.png")
        return try (0..<count).map { number in
            let name = "\(number).png", url = trip.appending(path: name, directoryHint: .notDirectory)
            if number > 0, case .file(let from) = first.id { try FileManager.default.copyItem(at: from, to: url) }
            return PhotoItem(id: .file(url), name: name, size: first.size)
        }
    }
    private func url(_ item: PhotoItem) -> URL { if case .file(let url) = item.id { url } else { fatalError() } }

    /// One photo is open behind the grid, and another that isn't among the pasted ones is opened while that goes on.
    @Test func anotherPhotoOpenedMeanwhileIsNotTouched() async throws {
        let all = try many(401), open = all[0], other = all[400]
        await model.open(url(open), as: open.id)
        let work = Task { await transfer.apply(film, title: "Paste Edits", to: Array(all[0..<400]), in: here) }
        try await Task.sleep(for: .milliseconds(10))
        await model.open(url(other), as: other.id)
        let outcome = await work.value
        await model.flush()
        #expect(outcome.changed.count == 400 && model.openID == other.id && model.settings.isIdentity)
        #expect(await store.peek(open.id)?.settings.film.isOn == true)
        #expect(await store.peek(other.id) == nil)
    }

    @Test func onePhotoOpenedMeanwhileHasThePaste() async throws {
        let all = try many(400), last = all[399]
        for pause in [0, 2, 10, 40] {
            for item in all { try await store.remove(item.id) }
            model.forgetHistory(of: last.id)
            let work = Task { await transfer.apply(film, title: "Paste Edits", to: all, in: here) }
            try await Task.sleep(for: .milliseconds(pause))
            await model.open(url(last), as: last.id)
            // Opened a moment before the paste began, it gets that right after.
            if pause > 0 { #expect(model.settings.film.isOn && model.settings.light.contrast == 20, "\(pause)") }
            _ = await work.value
            #expect(model.openID == last.id && model.settings.film.isOn && model.settings.light.contrast == 20, "\(pause)")
            model.change { $0.light.exposure = 1 }
            await model.flush()
            let kept = await store.peek(last.id)?.settings
            #expect(kept?.film.isOn == true && kept?.light.exposure == 1, "\(pause)")
            await model.open(url(all[0]), as: all[0].id)
        }
    }

    /// Left right after it was asked for, a photo that's being opened behind the grid holds nothing up.
    @Test func aPhotoBehindTheGridIsLetGoOf() async throws {
        let items = try [file("a.png"), file("b.png")]
        transfer.isPhotoShown = { false }
        let opening = Task { await model.open(url(items[0]), as: items[0].id, after: .seconds(5)) }
        try #require(await waits { model.phase == .loading })
        let start = ContinuousClock.now, outcome = await transfer.apply(film, title: "Paste Edits", to: items, in: here)
        #expect(ContinuousClock.now - start < .seconds(2) && outcome.changed.count == 2 && model.openID == nil)
        opening.cancel()
        await opening.value
        #expect(model.openID == nil)
        #expect(await store.peek(items[0].id)?.settings.film.isOn == true)
    }

    @Test func aPasteWhileItIsBeingSavedStays() async throws {
        let picture = try url(file("one.png", in: folder)), second = try url(file("two.png", in: folder))
        library.put("one", picture)
        library.put("two", second)
        await model.open(library: "one")
        model.change { $0.light.exposure = 1 }
        // Pasted onto from the grid, with another photo open, before the library has changed and after.
        for isAfter in [false, true] {
            let paste: @Sendable (String) async throws -> Void = { [model, transfer, film] _ in
                await model.open(library: "two")
                _ = await transfer.apply(film, title: "Paste Edits", to: [PhotoItem(id: .photos("one"))], in: .recents)
            }
            if isAfter { library.hooks.onSaved = paste } else { library.hooks.onRendered = paste }
            await model.saveToPhotos()
            library.hooks = StubLibrary.Hooks()
            await model.open(library: "one")
            #expect(!model.asksWhichEdits && model.settings.film.isOn && model.hasUnsavedEdits, "\(isAfter)")
            model.change { $0.film.isOn = false; $0.light.exposure = 1 }
        }
    }

    @Test func aPhotoInICloudIsNotRead() async throws {
        var item = try file("a.png")
        // Reading it would tell its size.
        try Data("not a photo".utf8).write(to: url(item))
        item.marks = .inCloud
        let outcome = await transfer.apply(film, title: "Paste Edits", to: [item], in: here)
        #expect(outcome.changed == [item.id])
        #expect(await store.peek(item.id)?.photo == nil)
    }

    @Test func strokesAreLeftOutOnOtherShapes() async throws {
        var strokes = EditSettings()
        strokes.light.exposure = 1
        strokes.retouch.strokes = [RetouchStroke(id: 1, points: [CGPoint(x: 100, y: 100)], diameter: 20, hardness: 100)]
        let copy = EditCopy(strokes, groups: [.light, .retouch], size: PixelSize(width: 600, height: 400)), same = try file("same.png"), other = try file("other.png")
        var tall = other
        tall.size = PixelSize(width: 200, height: 300)
        let outcome = await transfer.apply(copy, title: "Paste Edits", to: [same, tall], in: here)
        #expect(outcome.withoutStrokes == [tall.id] && outcome.changed.count == 2)
        #expect(await store.peek(same.id)?.settings.retouch.strokes.first?.points == [CGPoint(x: 50, y: 50)])
        #expect(await store.peek(tall.id)?.settings.retouch.strokes.isEmpty == true)
    }

    @Test func masksAreLeftOutOnOtherShapes() async throws {
        var masked = EditSettings()
        masked.light.exposure = 1
        masked.masks.masks = [Mask(id: 1, shape: .radial(MaskEllipse(center: CGPoint(x: 500, y: 500), radii: CGSize(width: 90, height: 90)))),
                              Mask(id: 2, shape: .found(FoundMask(kind: .subject, size: PixelSize(width: 3, height: 2), weights: [0, 1, 2, 3, 4, 5])!))]
        let copy = EditCopy(masked, groups: [.light, .masks], size: PixelSize(width: 600, height: 400)), same = try file("same.png"), other = try file("other.png")
        var tall = other
        tall.size = PixelSize(width: 200, height: 300)
        let outcome = await transfer.apply(copy, title: "Paste Edits", to: [same, tall], in: here)
        #expect(outcome.changed.count == 2 && outcome.withoutMasks == [tall.id] && outcome.withoutFound == [same.id] && outcome.withoutStrokes.isEmpty)
        #expect(await store.peek(same.id)?.settings.masks.masks.map(\.id) == [1])
        #expect(await store.peek(tall.id)?.settings.masks.masks.isEmpty == true)
    }

    /// There are edits, and saying there are none would be wrong.
    @Test func editsThatCannotBeReadAreNotCalledNone() async throws {
        let newer = try file("newer.png"), damaged = try file("damaged.png")
        try Data(#"{"format":99}"#.utf8).write(to: sidecar(newer))
        try Data("{".utf8).write(to: sidecar(damaged))
        func words(_ item: PhotoItem) async -> String { TransferWords.copied(await transfer.copy(from: item, EditGroup.usual), name: nil) }
        #expect(await words(newer) == "This photo's edits can't be copied. They were made with a newer version of Retușor.")
        #expect(await words(damaged) == "This photo's edits can't be copied. The file with its edits is damaged.")
        #expect(exists(sidecar(damaged)))
        guard case .file(let url) = try file("in.png", in: folder).id else { return }
        library.put("one", url)
        let one = PhotoItem(id: .photos("one"))
        #expect(await words(one) == "This photo has no edits to copy.")
        for (error, words) in [(PhotoLibraryError.offline, "It's in iCloud and can't be reached now."), (.gone, "It isn't there anymore."), (.noAccess, EditorModel.words(PhotoLibraryError.noAccess))] {
            library.hooks.onEdits = { _ in throw error }
            #expect(await transfer.copy(from: one, EditGroup.usual) != .nothing)
            #expect(TransferWords.copied(await transfer.copy(from: one, EditGroup.usual), name: nil).hasSuffix(words), "\(error)")
        }
        // Pasting says the same.
        #expect(await transfer.apply(film, title: "Paste Edits", to: [one], in: .recents).left == [one.id: .failed(EditorModel.words(PhotoLibraryError.noAccess))])
        // What's kept here can be copied without the library.
        var document = EditDocument(seed: 1)
        document.settings.film.isOn = true
        try await store.save(document, for: one.id)
        #expect(await transfer.copy(from: one, EditGroup.usual) == .copied)
    }

    @Test func editsAreCopiedFromAPhotoThatIsNotOpen() async throws {
        let edited = try file("edited.png"), plain = try file("plain.png"), cropped = try file("cropped.png")
        var document = EditDocument(seed: 1)
        document.settings.film.isOn = true
        try await store.save(document, for: edited.id)
        document.settings = EditSettings()
        document.settings.geometry.angle = 3
        try await store.save(document, for: cropped.id)
        #expect(await transfer.copy(from: edited, EditGroup.usual) == .copied)
        let copied = transfer.copied
        #expect(copied?.settings.film.isOn == true && copied?.size == PixelSize(width: 300, height: 200))
        #expect(await transfer.copy(from: plain, EditGroup.usual) == .nothing)
        #expect(await transfer.copy(from: cropped, EditGroup.usual) == .onlyPlaces)
        #expect(transfer.copied == copied)
        #expect(await transfer.copy(from: cropped, [.crop]) == .copied)
        // The open one's are in its model, also when they aren't written yet.
        await model.open(url(plain), as: plain.id)
        model.change { $0.light.exposure = 2 }
        #expect(await transfer.copy(from: plain, EditGroup.usual) == .copied)
        #expect(transfer.copied?.settings.light.exposure == 2)
    }

    @Test func aTitleIsThereOnlyWhereItWasMade() async throws {
        let item = try file("a.png")
        // Nothing changes, so there's nothing to take back.
        _ = await transfer.apply(EditCopy(EditSettings(), groups: EditGroup.usual), title: "Paste Edits", to: [item], in: here)
        #expect(transfer.undoTitle(in: here) == nil)
    }

    // MARK: At the wrong moment

    /// ⌘V right after an arrow key: the photo that's left is still the open one while its edits are written.
    @Test func aPasteWhileLeavingGoesToTheNextPhoto() async throws {
        let first = try file("a.png"), second = try file("b.png")
        await model.open(url(first), as: first.id)
        model.change { $0.light.exposure = 1 }
        let next = Task { await model.open(url(second), as: second.id) }
        try #require(await waits { model.isLeaving })
        #expect(!model.apply(film))
        await transfer.apply(film, title: "Paste Edits", toOpen: second, in: here)
        await next.value
        #expect(model.openID == second.id && model.settings.film.isOn)
        #expect(await store.peek(first.id)?.settings.film.isOn == false)
    }

    /// Quitting while a photo comes from iCloud: what was pasted is written, and nobody waits for the photo.
    @Test func quittingDoesNotWaitForADownload() async throws {
        let one = try file("a.png"), two = try file("b.png"), taken = try url(file("taken.png", in: folder)), gate = Gate()
        library.put("cloud", taken)
        library.hooks.onOpen = { _ in await gate.pass() }
        await gate.close()
        let opening = Task { await model.open(library: "cloud") }
        try #require(await waits { await gate.arrivals != 0 })
        let paste = Task { await transfer.apply(film, title: "Paste Edits", to: [one], in: nil) }, other = Task { await transfer.apply(film, title: "Paste Edits", toOpen: PhotoItem(id: .photos("cloud")), in: nil) }
        try await Task.sleep(for: .milliseconds(50))
        let start = ContinuousClock.now
        await transfer.finish()
        #expect(ContinuousClock.now - start < .seconds(2))
        #expect(await store.peek(one.id)?.settings.film.isOn == true)
        #expect(await store.peek(.photos("cloud"))?.settings.film.isOn == true)
        await gate.open()
        (_, _, _) = (await opening.value, await paste.value, await other.value)
        // The app stayed after all: the next one works as before.
        await model.open(url(two), as: two.id)
        #expect(await transfer.apply(film, title: "Paste Edits", to: [two], in: nil).changed == [two.id])
    }

    @Test func aViewOnlyPhotoSaysSoAlsoWhileItOpens() async throws {
        let item = try file("a.png"), other = try file("b.png")
        try Data(#"{"format": 99}"#.utf8).write(to: sidecar(item))
        let opening = Task { await model.open(url(item), as: item.id) }
        try #require(await waits { model.phase == .loading })
        let outcome = await transfer.apply(film, title: "Paste Edits", toOpen: item, in: here)
        await opening.value
        #expect(model.isReadOnly && outcome?.left == [item.id: .viewOnly])
        // The same for strokes from a photo of another shape.
        var strokes = EditSettings()
        strokes.retouch.strokes = [RetouchStroke(id: 1, points: [CGPoint(x: 100, y: 100)], diameter: 20, hardness: 100)]
        let copy = EditCopy(strokes, groups: [.light, .retouch], size: PixelSize(width: 300, height: 600)), next = Task { await model.open(url(other), as: other.id) }
        try #require(await waits { model.openID == other.id })
        #expect(await transfer.apply(copy, title: "Paste Edits", toOpen: other, in: here)?.withoutStrokes == [other.id])
        await next.value
    }

    /// ⌘C and at once ⌘V: it's the new copy that's pasted, however long it takes to read.
    @Test func aPasteWaitsForTheCopy() async throws {
        let first = try file("a.png"), second = try file("b.png")
        for (item, exposure) in [(first, 1.0), (second, 2)] {
            var document = EditDocument(seed: 1)
            document.settings.light.exposure = exposure
            try await store.save(document, for: item.id)
        }
        _ = await transfer.copy(from: first, EditGroup.usual)
        let copying = transfer.beginCopying(from: second, EditGroup.usual)
        #expect(transfer.isCopying && transfer.copied?.settings.light.exposure == 1)
        #expect(await transfer.latestCopy()?.settings.light.exposure == 2)
        #expect(await copying.value == .copied)
        #expect(!transfer.isCopying)
    }

    /// The light a RAW in Apple Photos was taken in isn't known until it's opened, and kelvins mean nothing to a HEIC.
    @Test func kelvinsWithoutTheirLightAreToldOf() async throws {
        let raw = try url(file("raw.png", in: folder))
        library.put("raw", raw)
        var document = EditDocument(seed: 1)
        document.settings.color.whiteBalance = .kelvin(temperature: 4000, tint: 0)
        document.origin = LibraryOrigin(base: .current, mark: EditMark())
        try await store.save(document, for: .photos("raw"))
        #expect(await transfer.copy(from: PhotoItem(id: .photos("raw")), EditGroup.usual) == .copiedForRawOnly)
        #expect(await transfer.copy(from: PhotoItem(id: .photos("raw")), [.light, .film], isChosen: true) == .copied)
    }

    // MARK: Trying

    @Test func tryingChangesNothing() async throws {
        let item = try file("a.png"), out = folder.appending(path: "out.png")
        await model.open(url(item), as: item.id)
        await model.settle()
        let before = model.frame?.texture, renders = model.renders
        model.tried = film
        await model.settle()
        #expect(model.renders == renders + 1 && model.settings.isIdentity && !model.canUndo && model.frame?.texture !== before)
        try await model.export(ExportOptions(format: .png), to: out, replacing: true)
        let written = try await PhotoDecoder(device: TestGPU.device).decode(out).source.pixel(100, 100), plain = try #require(model.photo).source.pixel(100, 100)
        #expect(abs(written.x - plain.x) < 0.01)
        model.tried = nil
        await model.settle()
        await model.flush()
        #expect(!exists(sidecar(item)))
        model.tried = film
        model.apply(film)
        #expect(model.tried == nil && model.settings.film.isOn && model.canUndo)
        model.tried = film
        model.undo()
        #expect(model.tried == nil && model.settings.isIdentity && !model.canUndo)
    }

    @Test func aTriedFilmIsNotInHDRAndIsSeenWithFilmHidden() async throws {
        let url = folder.appending(path: "hdr.heic")
        try FixtureFiles.gainMapPhoto(at: url, type: .heic)
        await model.open(url, as: .file(url))
        await model.settle()
        #expect(model.isShownInHDR)
        model.tried = film
        #expect(!model.isShownInHDR && model.isHDR)
        model.tried = nil
        #expect(model.isShownInHDR)
        model.change { $0.film.isOn = true }
        model.hiddenSections = [.film]
        await model.settle()
        #expect(model.isShownInHDR)
        model.tried = film
        #expect(!model.isShownInHDR && model.shownSettings.film.isOn)
    }

    @Test func anotherPhotoIsNotTriedOn() async throws {
        let first = try file("a.png"), second = try file("b.png")
        await model.open(url(first), as: first.id)
        model.tried = film
        await model.open(url(second), as: second.id)
        #expect(model.tried == nil)
    }
}
