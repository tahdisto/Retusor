import CoreGraphics
import Decode
import Edits
import Engine
import Export
import Foundation
import ImageIO
import Library
import Retouch
import TestSupport
import Testing
import UniformTypeIdentifiers
import os
@testable import Editor

@MainActor @Suite struct BatchTests {
    private static let renderer = try! Renderer(device: TestGPU.device), own = try! Renderer(device: TestGPU.device)
    private let folder: URL
    private let library: StubLibrary
    private let store: EditStore
    private let model: EditorModel
    private let batch: Batch
    private let exporter: PhotoExporter
    private var trip: URL { folder.appending(path: "Trip", directoryHint: .isDirectory) }
    private var out: URL { folder.appending(path: "Out", directoryHint: .isDirectory) }
    private var copies: URL { folder.appending(path: "BatchCopies", directoryHint: .isDirectory) }
    private let png = ExportOptions(format: .png)

    init() throws {
        folder = try FixtureFiles.folder()
        library = try StubLibrary(folder: folder.appending(path: "Library"))
        store = EditStore(appData: folder.appending(path: "App"))
        model = try EditorModel(renderer: Self.renderer, decoder: PhotoDecoder(device: TestGPU.device), store: store, exporter: PhotoExporter(renderer: Self.renderer, device: TestGPU.device, retoucher: Retoucher(device: TestGPU.device)),
                            folders: FolderAccess(storage: folder.appending(path: "folders.plist")), library: library, copies: folder.appending(path: "Copies"))
        model.canvasSize = PixelSize(width: 320, height: 200)
        exporter = try PhotoExporter(renderer: Self.own, device: TestGPU.device, retoucher: Retoucher(device: TestGPU.device))
        batch = Batch(model: model, exporter: exporter, decoder: PhotoDecoder(device: TestGPU.device), copies: folder.appending(path: "BatchCopies"))
        batch.patience = .milliseconds(30)
        for place in [trip, out] { try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true) }
    }

    private func file(_ name: String, in place: String = "Trip") throws -> PhotoItem {
        let url = folder.appending(path: "\(place)/\(name)", directoryHint: .notDirectory)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        spottedPhoto(at: url)
        return PhotoItem(id: .file(url), name: name, size: PixelSize(width: 600, height: 400))
    }
    private func url(_ item: PhotoItem) -> URL { if case .file(let url) = item.id { url } else { fatalError() } }
    private func names(_ place: URL) -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: place.path(percentEncoded: false))) ?? []).sorted() }
    private func edits(_ change: (inout EditSettings) -> Void) -> EditDocument {
        var document = EditDocument(seed: 7)
        change(&document.settings)
        return document
    }
    private func pixels(_ url: URL) throws -> Data {
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil)), image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        return try #require(image.dataProvider?.data) as Data
    }
    /// The first byte of a file, which is how bright its first corner is.
    private func corner(_ name: String) throws -> Int { Int(try pixels(out.appending(path: name))[0]) }
    /// Holds each write back until the gate lets it pass.
    private func hold(_ gate: Gate) { batch.write = { [exporter] in await gate.pass(); try await exporter.export($0, settings: $1, options: $2, to: $3, seed: $4, progress: $5) } }

    // MARK: Files

    @Test func eachPhotoWithItsOwnEdits() async throws {
        let items = try ["mask", "film", "strokes", "crop", "none"].map { try file("\($0).png") }
        let documents = [
            edits { var mask = Mask(id: 1, shape: .linear(MaskLine(full: CGPoint(x: 0, y: 3000), none: CGPoint(x: 9000, y: 3000)))); mask.changes.exposure = 2; $0.masks.masks = [mask] },
            edits { $0.film.isOn = true; $0.grain.isOn = true },
            edits { $0.retouch.strokes = [RetouchStroke(id: 1, points: [CGPoint(x: 100, y: 100)], diameter: 40, hardness: 80)] },
            edits { $0.geometry.crop = CGRect(x: 0.1, y: 0.1, width: 0.5, height: 0.5); $0.light.exposure = 0.5 },
        ]
        for (item, document) in zip(items, documents) { try await store.save(document, for: item.id) }
        let outcome = await batch.run(.folder(out, png), items)
        #expect(outcome.done == items.map(\.id) && outcome.left.isEmpty && outcome.untouched == 0 && !outcome.wasCanceled && batch.progress == nil)
        #expect(names(out) == ["crop", "film", "mask", "none", "strokes"].map { "\($0) Edited.png" })
        for (index, item) in items.enumerated() {
            let alone = folder.appending(path: "alone \(index).png"), document = index < 4 ? documents[index] : EditDocument(seed: 0)
            try await model.exporter.export(try await model.decoder.decode(url(item)), settings: document.settings, options: png, to: alone, seed: document.seed)
            #expect(try pixels(alone) == pixels(out.appending(path: png.fileName(for: item.name!))), "\(item.name!)")
        }
    }

    @Test func namesNeverCollide() async throws {
        let items = try [file("IMG_1.HEIC"), file("IMG_1.dng", in: "B"), file("img_1.jpg", in: "C"), file("IMG_7.HEIC")]
        try Data("an older one".utf8).write(to: out.appending(path: "IMG_1.jpg"))
        try Data("a raw".utf8).write(to: out.appending(path: "img_7.DNG"))
        let outcome = await batch.run(.folder(out, ExportOptions(format: .jpeg)), items)
        #expect(outcome.done.count == 4)
        // The last would be taken for what the camera made with that RAW.
        #expect(Set(names(out)) == ["IMG_1.jpg", "img_7.DNG", "IMG_1-2.jpg", "IMG_1 Edited.jpg", "img_1 Edited-2.jpg", "IMG_7-2.jpg"])
        #expect(try Data(contentsOf: out.appending(path: "IMG_1.jpg")) == Data("an older one".utf8))
    }

    /// Edits lie beside photos by their names, and these would be taken for the new file's.
    @Test func aNameWithEditsOfItsOwnIsTaken() async throws {
        try Data("{}".utf8).write(to: out.appending(path: "a.png.retusor"))
        _ = await batch.run(.folder(out, png), [try file("a.heic")])
        #expect(names(out) == ["a-2.png", "a.png.retusor"])
    }

    @Test func aFileThatAppearsMeanwhileIsKept() async throws {
        let other = Data("someone else's".utf8)
        batch.write = { [exporter] in
            if $3.lastPathComponent == "a.png" { try other.write(to: $3) }
            try await exporter.export($0, settings: $1, options: $2, to: $3, seed: $4, progress: $5)
        }
        let outcome = await batch.run(.folder(out, png), [try file("a.heic")])
        #expect(outcome.done.count == 1 && names(out) == ["a-2.png", "a.png"])
        #expect(try Data(contentsOf: out.appending(path: "a.png")) == other)
    }

    @Test func thePhotosFolderCanTakeThemToo() async throws {
        let item = try file("a.png"), before = try Data(contentsOf: url(item))
        let outcome = await batch.run(.folder(trip, png), [item])
        #expect(outcome.done == [item.id] && names(trip) == ["a Edited.png", "a.png"])
        #expect(try Data(contentsOf: url(item)) == before)
    }

    // MARK: What can't be written

    @Test func whatFailsIsNamed() async throws {
        let items = try ["good", "damaged", "gone", "newer", "last"].map { try file("\($0).png") }
        try Data("no photo".utf8).write(to: url(items[1]))
        try FileManager.default.removeItem(at: url(items[2]))
        try Data(#"{"format": 999, "settings": {}}"#.utf8).write(to: URL(filePath: url(items[3]).path(percentEncoded: false) + ".retusor"))
        library.put("asked", url(items[0]), name: "IMG_5.HEIC")
        var unsaved = edits { $0.light.exposure = 1 }
        unsaved.origin = LibraryOrigin(base: .current, mark: EditMark())
        try await store.save(unsaved, for: .photos("asked"))
        library.editElsewhere("asked", picture: url(items[0]))
        let outcome = await batch.run(.folder(out, ExportOptions(format: .tiff)), [items[0], items[1], items[2], items[3], PhotoItem(id: .photos("asked")), items[4]])
        #expect(outcome.done == [items[0].id, items[4].id] && names(out) == ["good.tiff", "last.tiff"])
        #expect(outcome.left[items[1].id] == .failed(EditorModel.words(DecodeError.unreadable)) && outcome.left[items[2].id] == .gone)
        #expect(outcome.left[items[3].id] == .viewOnly && outcome.left[.photos("asked")] == .unanswered && outcome.left.count == 4)
        #expect(outcome.names[items[1].id] == "damaged.png")
    }

    @Test func aFullDiskStopsIt() async throws {
        let items = try (0..<5).map { try file("\($0).heic") }
        batch.write = { [exporter] in
            if $3.lastPathComponent == "2.png" { throw ExportError.noSpace }
            try await exporter.export($0, settings: $1, options: $2, to: $3, seed: $4, progress: $5)
        }
        let outcome = await batch.run(.folder(out, png), items)
        #expect(outcome.done == [items[0].id, items[1].id] && outcome.left == [items[2].id: .noSpace] && outcome.untouched == 2 && !outcome.wasCanceled)
        #expect(names(out) == ["0.png", "1.png"] && batch.progress == nil && names(copies).isEmpty)
    }

    @Test func aFolderThatIsGoneStopsIt() async throws {
        let items = try (0..<4).map { try file("\($0).heic") }, out = out
        batch.write = { [exporter] in
            if $3.lastPathComponent == "1.png" { try FileManager.default.removeItem(at: out) }
            try await exporter.export($0, settings: $1, options: $2, to: $3, seed: $4, progress: $5)
        }
        let outcome = await batch.run(.folder(out, png), items)
        #expect(outcome.done == [items[0].id] && outcome.left == [items[1].id: .folderGone("Out")] && outcome.untouched == 2)
        #expect(!FileManager.default.fileExists(atPath: out.path(percentEncoded: false)))
    }

    @Test func canceledInTheMiddle() async throws {
        let items = try (0..<5).map { try file("\($0).heic") }, gate = Gate()
        hold(gate)
        let running = Task { await batch.run(.folder(out, png), items) }
        #expect(await waits { names(out).count == 2 })
        await gate.close()
        #expect(await waits { await gate.arrivals >= 3 })
        batch.cancel()
        await gate.open()
        let outcome = await running.value
        // The third may have been through the gate already.
        #expect(outcome.wasCanceled && outcome.left.isEmpty && outcome.done.count + outcome.untouched == 5 && (2...3).contains(outcome.done.count))
        #expect(names(out).count == outcome.done.count && batch.progress == nil && batch.preparer.held == 0)
        // And once more, from the beginning.
        batch.write = { [exporter] in try await exporter.export($0, settings: $1, options: $2, to: $3, seed: $4, progress: $5) }
        #expect(await batch.run(.folder(trip, ExportOptions(format: .tiff)), items).done.count == 5)
    }

    /// As before quitting.
    @Test func endedItFinishesThePhotoUnderWay() async throws {
        let items = try (0..<5).map { try file("\($0).heic") }, gate = Gate()
        #expect(batch.waiting == 0)
        await gate.close()
        hold(gate)
        let running = Task { await batch.run(.folder(out, png), items) }
        #expect(await waits { await gate.arrivals >= 1 })
        #expect(batch.waiting == 4 && !batch.isSaving)
        batch.finish()
        #expect(batch.waiting == 0)
        await gate.open()
        let outcome = await running.value
        #expect(outcome.done == [items[0].id] && outcome.untouched == 4 && outcome.wasCanceled && outcome.left.isEmpty)
        #expect(names(out) == ["0.png"] && batch.progress == nil && names(copies).isEmpty)
        // The next one goes through all of them.
        #expect(await batch.run(.folder(out, png), items).done.count == 5)
    }

    @Test func oneAtATime() async throws {
        let item = try file("a.heic"), gate = Gate()
        await gate.close()
        hold(gate)
        let running = Task { await batch.run(.folder(out, png), [item]) }
        #expect(await waits { await gate.arrivals == 1 })
        #expect(batch.progress?.total == 1 && batch.progress?.done == 0 && batch.progress?.name == "a.heic")
        #expect(await batch.run(.folder(out, png), [item, item]).untouched == 2)
        await gate.open()
        #expect(await running.value.done == [item.id])
    }

    /// How much of a file in iCloud Drive has come isn't known, only that it's coming.
    @Test func aFileThatIsInICloud() async throws {
        let items = try [file("a.heic"), file("b.heic")], preparer = batch.preparer
        preparer.isOffDisk = { $0.id == items[0].id }
        for (item, expected) in zip(items, [[0, 1], [Double]()]) {
            let told = OSAllocatedUnfairLock(initialState: [Double]())
            try await preparer.prepare(item, for: preparer.edits(of: item)) { share in told.withLock { $0.append(share) } }.done()
            #expect(told.withLock { $0 } == expected)
        }
    }

    // MARK: Edits as they are when it's a photo's turn

    @Test func editedWhileItRuns() async throws {
        let items = try (0..<3).map { try file("\($0).heic") }, gate = Gate()
        await model.open(url(items[2]), as: items[2].id)
        await gate.close()
        hold(gate)
        let running = Task { await batch.run(.folder(out, png), items) }
        // The first is about to be written, and the second is decoded.
        #expect(await waits { await gate.arrivals == 1 && batch.preparer.held == 2 })
        try await store.save(edits { $0.light.exposure = 1 }, for: items[1].id)
        model.change { $0.light.exposure = 2 }
        await gate.open()
        #expect(await running.value.done.count == 3)
        let plain = try corner("0.png"), bright = try corner("1.png"), brighter = try corner("2.png")
        #expect(bright > plain + 10 && brighter > bright + 10)
    }

    @Test func theOpenPhotoIsNoException() async throws {
        let newer = try file("newer.png"), kept = try file("kept.png")
        try Data(#"{"format": 999, "settings": {}}"#.utf8).write(to: URL(filePath: url(newer).path(percentEncoded: false) + ".retusor"))
        await model.open(url(newer), as: newer.id)
        #expect(model.isReadOnly)
        #expect(await batch.run(.folder(out, png), [newer]).left == [newer.id: .viewOnly])
        library.put("asked", url(kept), name: "IMG_5.HEIC")
        var unsaved = edits { $0.light.exposure = 1 }
        unsaved.origin = LibraryOrigin(base: .current, mark: EditMark())
        try await store.save(unsaved, for: .photos("asked"))
        library.editElsewhere("asked", picture: url(kept))
        await model.open(library: "asked")
        #expect(model.asksWhichEdits)
        #expect(await batch.run(.folder(out, png), [PhotoItem(id: .photos("asked"))]).left == [.photos("asked"): .unanswered])
        #expect(names(out).isEmpty)
    }

    /// Those that couldn't be written, as on a disk that's full: they're nowhere but in the app.
    @Test func editsThatCouldNotBeWrittenAreInTheFile() async throws {
        let item = try file("a.heic"), other = try file("b.heic"), app = folder.appending(path: "App")
        await model.open(url(item), as: item.id)
        // Neither beside the photo nor in the app.
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        for place in [trip, app] { try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: place.path(percentEncoded: false)) }
        defer { for place in [trip, app] { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: place.path(percentEncoded: false)) } }
        model.change { $0.light.exposure = 2 }
        await model.open(url(other), as: other.id)
        #expect(await store.peek(item.id) == nil)
        #expect(await batch.run(.folder(out, png), [other, item]).done.count == 2)
        #expect(try corner("a.png") > corner("b.png") + 20)
    }

    /// Edits that are nowhere but in the app, of `item`, with `other` on screen.
    private func leaveUnwritten(_ item: PhotoItem, _ other: PhotoItem) async throws {
        let app = folder.appending(path: "App")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        for place in [trip, app] { try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: place.path(percentEncoded: false)) }
        await model.open(url(item), as: item.id)
        model.change { $0.light.exposure = 2 }
        await model.open(url(other), as: other.id)
        #expect(model.phase == .ready && model.unwrittenEdits(of: item.id)?.settings.light.exposure == 2)
    }
    private func makeWritable() { for place in [trip, folder.appending(path: "App")] { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: place.path(percentEncoded: false)) } }

    @Test func theyAreKnownWhileThePhotoOpens() async throws {
        let item = try file("a.heic"), other = try file("b.heic")
        defer { makeWritable() }
        try await leaveUnwritten(item, other)
        let opening = Task { await model.open(url(item), as: item.id) }
        while model.openID != item.id || model.settings.light.exposure != 2 { await Task.yield() }
        #expect(model.phase == .loading)
        #expect(try await model.edits(of: item).document?.settings.light.exposure == 2)
        await opening.value
        // From now on it's the open photo that has them.
        #expect(model.phase == .ready && model.settings.light.exposure == 2 && model.unwrittenEdits(of: item.id) == nil)
    }

    @Test func theyGoAlongWithAFolderRenamedWhileThePhotoOpens() async throws {
        let item = try file("a.heic"), other = try file("b.heic"), trip2 = folder.appending(path: "Trip 2", directoryHint: .isDirectory)
        defer { makeWritable() }
        try await leaveUnwritten(item, other)
        let opening = Task { await model.open(url(item), as: item.id) }
        while model.openID != item.id || model.settings.light.exposure != 2 { await Task.yield() }
        try FileManager.default.moveItem(at: trip, to: trip2)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: trip2.path(percentEncoded: false)) }
        await model.folderMoved(from: trip, to: trip2)
        await opening.value
        // Whether or not it could still be read.
        let known = model.phase == .ready ? model.settings : model.unwrittenEdits(of: .file(trip2.appending(path: "a.heic")))?.settings
        #expect(known?.light.exposure == 2 && model.unwrittenEdits(of: item.id) == nil)
    }

    /// The photo is there before the save that the move waits for has ended.
    @Test func newerEditsWinOverThemAfterARename() async throws {
        let item = PhotoItem(id: .file(trip.appending(path: "large.png", directoryHint: .notDirectory))), other = try file("b.heic"), trip2 = folder.appending(path: "Trip 2", directoryHint: .isDirectory)
        try FixtureFiles.flat(at: url(item), type: .png, size: PixelSize(width: 12000, height: 9000), color: CGColor(srgbRed: 0.5, green: 0.5, blue: 0.5, alpha: 1), space: CGColorSpace.sRGB)
        defer { makeWritable() }
        try await leaveUnwritten(item, other)
        let opening = Task { await model.open(url(item), as: item.id) }
        while model.openID != item.id || model.settings.light.exposure != 2 { await Task.yield() }
        makeWritable()
        // Under both names, so that it can be read whenever that begins.
        try FileManager.default.createDirectory(at: trip2, withIntermediateDirectories: false)
        try FileManager.default.linkItem(at: url(item), to: trip2.appending(path: "large.png"))
        try await Task.sleep(for: .milliseconds(50))
        // A slow disk.
        let store = store, busy = Task { try await store.change(other.id) { _ in Thread.sleep(forTimeInterval: 2); return (nil, 0) } }
        try await Task.sleep(for: .milliseconds(50))
        let saving = Task { await model.flush() }
        try await Task.sleep(for: .milliseconds(50))
        try #require(model.phase == .loading)
        let moving = Task { await model.folderMoved(from: trip, to: trip2) }
        await opening.value
        #expect(model.phase == .ready && model.openID == item.id)
        _ = try await busy.value
        _ = await saving.value
        await moving.value
        let place = PhotoID.file(trip2.appending(path: "large.png", directoryHint: .notDirectory))
        #expect(model.phase == .ready && model.openID == place && model.unwrittenEdits(of: place) == nil && model.unwrittenEdits(of: item.id) == nil)
        model.change { $0.light.exposure = 3 }
        #expect(await model.saveEverything())
        #expect(await store.peek(place)?.settings.light.exposure == 3)
    }

    @Test func theyAreNotKeptOnceTheLibraryHasThem() async throws {
        let app = folder.appending(path: "App"), x = PhotoItem(id: .photos("x")), y = PhotoItem(id: .photos("y"))
        for item in ["x", "y"] { library.put(item, url(try file("\(item).heic")), name: "\(item).HEIC") }
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: app.path(percentEncoded: false))
        defer { makeWritable() }
        await model.open(library: "x")
        model.change { $0.light.exposure = 2 }
        await model.open(library: "y")
        #expect(model.unwrittenEdits(of: x.id) != nil && model.openID == y.id)
        makeWritable()
        #expect(await batch.run(.photos, [x]).done == [x.id])
        #expect(model.unwrittenEdits(of: x.id) == nil)
        #expect(await batch.unsaved(among: [x]).isEmpty)
        await model.open(library: "x")
        #expect(!model.asksWhichEdits && !model.isReadOnly && model.settings.light.exposure == 2)
    }

    @Test func theyStayWhenThePhotoIsLetGoOf() async throws {
        let item = try file("a.heic"), other = try file("b.heic")
        defer { makeWritable() }
        try await leaveUnwritten(item, other)
        let opening = Task { await model.open(url(item), as: item.id) }
        while model.openID != item.id || model.settings.light.exposure != 2 { await Task.yield() }
        model.letGo()
        await opening.value
        #expect(model.phase == .empty && model.unwrittenEdits(of: item.id)?.settings.light.exposure == 2)
        #expect(await !model.saveEverything())
        makeWritable()
        #expect(await model.saveEverything())
        #expect(await store.peek(item.id)?.settings.light.exposure == 2)
    }

    @Test func theyStayWhenThePhotoCannotBeOpened() async throws {
        let item = try file("a.heic"), other = try file("b.heic")
        defer { makeWritable() }
        try await leaveUnwritten(item, other)
        try Data("no photo".utf8).write(to: url(item))
        await model.open(url(item), as: item.id)
        guard case .failed = model.phase else { return #expect(Bool(false), "It was opened") }
        #expect(model.unwrittenEdits(of: item.id)?.settings.light.exposure == 2)
    }

    @Test func theyStayWhenThePhotoCanOnlyBeViewed() async throws {
        let item = try file("a.heic"), other = try file("b.heic")
        defer { makeWritable() }
        try await leaveUnwritten(item, other)
        makeWritable()
        // Something is where its edits belong, and can't be read.
        try FileManager.default.createDirectory(at: URL(filePath: url(item).path(percentEncoded: false) + ".retusor"), withIntermediateDirectories: false)
        await model.open(url(item), as: item.id)
        #expect(model.phase == .ready && model.isReadOnly && model.unwrittenEdits(of: item.id)?.settings.light.exposure == 2)
    }

    // MARK: Folders that move

    @Test func aRenamedFolderIsFollowed() async throws {
        let items = try (0..<5).map { try file("\($0).heic") }, gate = Gate()
        try await store.save(edits { $0.light.exposure = 2 }, for: items[4].id)
        hold(gate)
        let running = Task { await batch.run(.folder(out, png), items) }
        #expect(await waits { names(out).count == 2 })
        await gate.close()
        #expect(await waits { let here = await gate.arrivals; return here >= 3 && names(out).count == here - 1 })
        let trip2 = folder.appending(path: "Trip 2", directoryHint: .isDirectory), out2 = folder.appending(path: "Out 2", directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: trip, to: trip2)
        try FileManager.default.moveItem(at: out, to: out2)
        await store.move(in: trip, to: trip2)
        batch.folderMoved(from: trip, to: trip2)
        batch.folderMoved(from: out, to: out2)
        await gate.open()
        let outcome = await running.value
        #expect(outcome.done.count == 5 && outcome.left.isEmpty && names(out2) == (0..<5).map { "\($0).png" })
        #expect(outcome.done.last == .file(trip2.appending(path: "4.heic")) && outcome.job == .folder(out2, png))
        let pixel = try Int(pixels(out2.appending(path: "4.png"))[0]), plain = try Int(pixels(out2.appending(path: "0.png"))[0])
        #expect(pixel > plain + 20)
    }

    /// The news comes a moment after the folder has moved.
    @Test func newsOfAMoveMayBeLate() async throws {
        let item = try file("a.heic"), trip2 = folder.appending(path: "Trip 2", directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: trip, to: trip2)
        batch.patience = .seconds(20)
        let running = Task { await batch.run(.folder(out, png), [item]) }
        #expect(await waits { batch.isWaitingForNews })
        batch.folderMoved(from: trip, to: trip2)
        #expect(await running.value.done == [.file(trip2.appending(path: "a.heic"))])
    }

    /// Decoded already, but its edits lie where they aren't looked for yet.
    @Test func editsOfARenamedFolderAreNotMissed() async throws {
        let items = try (0..<2).map { try file("\($0).heic") }, gate = Gate(), trip2 = folder.appending(path: "Trip 2", directoryHint: .isDirectory)
        try await store.save(edits { $0.light.exposure = 2 }, for: items[1].id)
        await gate.close()
        hold(gate)
        batch.patience = .seconds(20)
        let running = Task { await batch.run(.folder(out, png), items) }
        #expect(await waits { batch.preparer.held == 2 })
        try FileManager.default.moveItem(at: trip, to: trip2)
        await gate.open()
        #expect(await waits { batch.isWaitingForNews })
        await store.move(in: trip, to: trip2)
        batch.folderMoved(from: trip, to: trip2)
        #expect(await running.value.done.count == 2)
        #expect(try corner("1.png") > corner("0.png") + 20)
    }

    // MARK: Apple Photos

    @Test func fromTheLibraryToo() async throws {
        let plain = try file("plain.png"), bright = folder.appending(path: "bright.png")
        try FixtureFiles.flat(at: bright, type: .png, size: PixelSize(width: 600, height: 400), color: CGColor(gray: 0.9, alpha: 1), space: CGColorSpace.sRGB)
        for (id, name) in [("ours", "IMG_1.HEIC"), ("theirs", "IMG_2.HEIC"), ("cloud", "IMG_3.HEIC"), ("far", "IMG_4.HEIC"), ("unsaved", "IMG_5.HEIC")] { library.put(id, url(plain), name: name) }
        library.editElsewhere("ours", picture: bright, edits: .ours(StoredEdits(base: .underOurs, document: edits { $0.light.exposure = 1 })))
        library.editElsewhere("theirs", picture: bright)
        var unsaved = edits { $0.light.exposure = 2 }
        unsaved.origin = LibraryOrigin(base: .current, mark: EditMark())
        try await store.save(unsaved, for: .photos("unsaved"))
        library.hooks.onOpen = { if $0 == "far" { throw PhotoLibraryError.offline } }
        let items = ["ours", "theirs", "cloud", "far", "unsaved"].map { PhotoItem(id: .photos($0)) }
        let outcome = await batch.run(.folder(out, png), items)
        #expect(outcome.left == [.photos("far"): .offline] && outcome.names == [.photos("far"): "IMG_4.HEIC"] && outcome.done.count == 4)
        #expect(names(out) == ["IMG_1.png", "IMG_2.png", "IMG_3.png", "IMG_5.png"])
        let (one, two, three, five) = (try corner("IMG_1.png"), try corner("IMG_2.png"), try corner("IMG_3.png"), try corner("IMG_5.png"))
        // Ours on what's under them, someone else's as they look, and none.
        #expect(one > three + 10 && five > one + 10 && two > 200 && names(copies).isEmpty && !library.calls.contains("save"))
    }

    @Test func openingAnotherPhotoTakesNoFileAway() async throws {
        for id in ["a", "b", "c"] { library.put(id, url(try file("\(id).png")), name: "\(id).HEIC") }
        let gate = Gate(), items = ["a", "b"].map { PhotoItem(id: .photos($0)) }
        await gate.close()
        library.hooks.onOpen = { if $0 != "c" { await gate.pass() } }
        let running = Task { await batch.run(.folder(out, png), items) }
        #expect(await waits { await gate.arrivals == 1 })
        await model.open(library: "c")
        #expect(model.phase == .ready)
        await gate.open()
        #expect(await running.value.done.count == 2)
        #expect(names(folder.appending(path: "Copies")).count == 1 && names(copies).isEmpty)
    }

    // MARK: Memory

    @Test func onlyTwoAtATime() async throws {
        let items = try (0..<6).map { try file("\($0).heic") }, gate = Gate()
        await gate.close()
        hold(gate)
        let running = Task { await batch.run(.folder(out, png), items) }
        #expect(await waits { batch.preparer.held == 2 })
        // Long enough for a third to be read, if it were.
        try await Task.sleep(for: .milliseconds(200))
        await gate.open()
        #expect(await running.value.done.count == 6)
        #expect(batch.preparer.mostHeld == 2 && batch.preparer.held == 0)
    }
}
