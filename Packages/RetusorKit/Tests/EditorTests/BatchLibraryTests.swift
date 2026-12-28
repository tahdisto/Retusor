import CoreGraphics
import Decode
import Edits
import Engine
import Export
import Foundation
import Library
import Retouch
import Synchronization
import TestSupport
import Testing
@testable import Editor

@MainActor @Suite struct BatchLibraryTests {
    private static let renderer = try! Renderer(device: TestGPU.device), own = try! Renderer(device: TestGPU.device)
    private let folder: URL
    private let library: StubLibrary
    private let store: EditStore
    private let model: EditorModel
    private let batch: Batch

    init() throws {
        folder = try FixtureFiles.folder()
        library = try StubLibrary(folder: folder.appending(path: "Library"))
        store = EditStore(appData: folder.appending(path: "App"))
        (model, batch) = try Self.make(folder, library)
    }

    /// As after the app was closed and started again.
    private static func make(_ folder: URL, _ library: StubLibrary) throws -> (EditorModel, Batch) {
        let model = try EditorModel(renderer: renderer, decoder: PhotoDecoder(device: TestGPU.device), store: EditStore(appData: folder.appending(path: "App")),
                                    exporter: PhotoExporter(renderer: renderer, device: TestGPU.device, retoucher: Retoucher(device: TestGPU.device)), folders: FolderAccess(storage: folder.appending(path: "folders.plist")),
                                    library: library, copies: folder.appending(path: "Copies"))
        model.canvasSize = PixelSize(width: 320, height: 200)
        let exporter = try PhotoExporter(renderer: own, device: TestGPU.device, retoucher: Retoucher(device: TestGPU.device))
        return (model, Batch(model: model, exporter: exporter, decoder: PhotoDecoder(device: TestGPU.device), copies: folder.appending(path: "BatchCopies")))
    }

    /// Photos in the library, called by their identifiers.
    private func put(_ ids: String..., isLive: Bool = false, canSave: Bool = true) -> [PhotoItem] {
        ids.map { id in
            let url = folder.appending(path: "\(id).png")
            spottedPhoto(at: url)
            library.put(id, url, name: "\(id).HEIC", canSave: canSave, isLive: isLive)
            return PhotoItem(id: .photos(id))
        }
    }

    /// Edits that are only here, made on what the library has now.
    private func edit(_ item: PhotoItem, base: EditBase = .current, _ change: (inout EditSettings) -> Void = { $0.light.exposure = 1 }) async throws {
        guard case .photos(let id) = item.id else { return }
        var document = EditDocument(seed: 7)
        change(&document.settings)
        document.origin = LibraryOrigin(base: base, mark: try #require(await library.photo(id)).mark)
        try await store.save(document, for: item.id)
    }
    private func stored(_ id: String) -> StoredEdits? { if case .ours(let stored) = library.shown(id)?.edits { stored } else { nil } }
    private var saves: Int { library.calls.count { $0 == "save" } }

    // MARK: Which ones

    @Test func allThatHaveEditsAreSaved() async throws {
        let items = put("0", "1", "2", "3", "4", "5", "6", "7", "8", "9"), edited = Array(items.prefix(7))
        for item in edited.dropFirst(3) { try await edit(item) }
        try await edit(items[0]) { $0.film.isOn = true; $0.grain.isOn = true }
        // Never opened since, so where it's healed from isn't worked out yet.
        try await edit(items[1]) { $0.retouch.strokes = [RetouchStroke(id: 1, points: [CGPoint(x: 100, y: 100)], diameter: 40, hardness: 80)] }
        try await edit(items[2]) { $0.geometry.crop = CGRect(x: 0.1, y: 0.1, width: 0.5, height: 0.5) }
        #expect(await batch.unsaved(among: items).map(\.id) == edited.map(\.id))
        let outcome = await batch.run(.photos, items)
        #expect(outcome.done == edited.map(\.id) && outcome.unneeded == 3 && outcome.left.isEmpty && outcome.untouched == 0 && !outcome.wasCanceled)
        // The others weren't even read.
        #expect(saves == 7 && library.calls.count { $0.hasPrefix("open") } == 7)
        #expect(stored("1")?.document.settings.retouch.strokes.first?.sources?.pieces.isEmpty == false)
        #expect(await batch.unsaved(among: items).isEmpty)
        for (index, item) in edited.enumerated() {
            #expect(await store.peek(item.id) == nil)
            let (model, _) = try Self.make(folder, library)
            await model.open(library: "\(index)")
            #expect(model.phase == .ready && !model.asksWhichEdits && !model.hasUnsavedEdits && !model.settings.isIdentity)
        }
    }

    @Test func aResetIsSavedOnlyOverOurs() async throws {
        let items = put("ours", "none")
        try await edit(items[0])
        _ = await batch.run(.photos, items)
        try await edit(items[0], base: .underOurs) { _ in }
        try await edit(items[1]) { _ in }
        let outcome = await batch.run(.photos, items)
        #expect(outcome.done == [items[0].id] && outcome.unneeded == 1 && stored("ours")?.document.settings.isIdentity == true && library.shown("none")?.edits == OpenedPhoto.Edits.none)
    }

    @Test func clearOnesAreCounted() async throws {
        let items = put("cut", "whole", "gone"), half = FoundMask(kind: .subject, size: PixelSize(width: 8, height: 4), weights: (0..<32).map { $0 % 8 < 4 ? 255 : 0 })
        try await edit(items[0]) { $0.cutout = half }
        try await edit(items[1])
        try await edit(items[2]) { $0.cutout = half }
        library.delete("gone")
        let outcome = await batch.run(.photos, items)
        #expect(outcome.done == [items[0].id, items[1].id] && outcome.clear == 1)
    }

    @Test func aPhotoInAFolderIsNoneOfIts() async throws {
        let url = folder.appending(path: "a.png")
        spottedPhoto(at: url)
        try await store.save(EditDocument(seed: 1), for: .file(url))
        let outcome = await batch.run(.photos, [PhotoItem(id: .file(url), name: "a.png")])
        #expect(outcome.done.isEmpty && outcome.unneeded == 1 && saves == 0)
    }

    // MARK: What it leaves

    @Test func anothersEditIsNeverReplaced() async throws {
        let items = put("joins", "replaces", "asks", "meanwhile", "fine"), theirs = folder.appending(path: "theirs.png"), library = library
        spottedPhoto(at: theirs)
        for id in ["joins", "replaces"] { library.editElsewhere(id, picture: theirs) }
        for item in items { try await edit(item, base: item.id == .photos("replaces") ? .taken : .current) }
        library.editElsewhere("asks", picture: theirs)
        library.hooks.onRendered = { if $0 == "meanwhile" { library.editElsewhere($0, picture: theirs) } }
        let outcome = await batch.run(.photos, items)
        #expect(outcome.done == [.photos("fine")])
        #expect(outcome.left == [.photos("joins"): .editedElsewhere, .photos("replaces"): .editedElsewhere, .photos("asks"): .unanswered, .photos("meanwhile"): .editedElsewhere])
        for item in items.dropLast() {
            guard case .photos(let id) = item.id else { continue }
            #expect(library.shown(id)?.edits == .foreign)
            #expect(await store.peek(item.id)?.settings.light.exposure == 1)
        }
    }

    @Test func aFailureLeavesTheRestSaved() async throws {
        let items = put("0", "1", "2", "3", "4") + put("locked", canSave: false)
        for item in items { try await edit(item) }
        library.hooks.onSave = { if $0 == "3" { throw PhotoLibraryError.refused("Not this one.") } }
        let outcome = await batch.run(.photos, items)
        #expect(outcome.done.count == 4 && outcome.left == [items[3].id: .failed("Not this one."), items[5].id: .failed(EditorModel.words(PhotoLibraryError.readOnly))])
        #expect(outcome.names == [items[3].id: "3.HEIC", items[5].id: "locked.HEIC"])
        #expect(await store.peek(items[3].id)?.settings.light.exposure == 1 && library.shown("3")?.edits == OpenedPhoto.Edits.none)
        #expect(model.notice == nil && stored("4") != nil)
    }

    @Test func aFullDiskStopsIt() async throws {
        let items = put("0", "1", "2")
        for item in items { try await edit(item) }
        library.hooks.onSave = { if $0 == "1" { throw PhotoLibraryError.noSpace } }
        let outcome = await batch.run(.photos, items)
        #expect(outcome.done == [items[0].id] && outcome.left == [items[1].id: .noSpace] && outcome.untouched == 1)
    }

    @Test func canceledNothingIsHalfSaved() async throws {
        let items = put("0", "1", "2", "3"), library = library
        for item in items { try await edit(item) }
        library.hooks.onSave = { if $0 == "1" { try await Task.sleep(for: .seconds(30)) } }
        let running = Task { await batch.run(.photos, items) }
        #expect(await waits { library.calls.count { $0 == "save" } == 2 })
        batch.cancel()
        let outcome = await running.value
        #expect(outcome.done == [items[0].id] && outcome.wasCanceled && outcome.untouched == 3 && outcome.left.isEmpty)
        #expect(library.shown("1")?.edits == OpenedPhoto.Edits.none && model.beingSaved == nil && !model.savesMany)
        await model.open(library: "1")
        #expect(!model.asksWhichEdits && model.hasUnsavedEdits && model.canSaveToPhotos && model.settings.light.exposure == 1)
    }

    /// The library has them, and the app was closed before it could tidy up.
    @Test func closedInBetweenItKnows() async throws {
        let items = put("one")
        try await edit(items[0])
        library.hooks.onSaved = { _ in throw PhotoLibraryError.unavailable }
        _ = await batch.run(.photos, items)
        #expect(await store.peek(items[0].id) != nil && stored("one") != nil)
        library.hooks = .init()
        let (again, batch) = try Self.make(folder, library)
        #expect(await batch.run(.photos, items).unneeded == 1 && saves == 1)
        await again.open(library: "one")
        #expect(!again.asksWhichEdits && !again.hasUnsavedEdits && again.settings.light.exposure == 1)
    }

    @Test func aLivePhotoStaysLive() async throws {
        let items = put("live", isLive: true)
        try await edit(items[0]) { $0.film.isOn = true }
        #expect(await batch.run(.photos, items).done.count == 1)
        #expect(library.frames.withLock { $0.count } == 3 && library.stillSize.withLock { $0 } == PixelSize(width: 600, height: 400))
        #expect(await library.photo("live")?.isLive == true && stored("live")?.document.settings.film.isOn == true)
    }

    // MARK: The photo that's open

    @Test func theOpenPhotoStaysOpen() async throws {
        let items = put("one", "two", "three"), gate = Gate(), library = library
        for item in [items[0], items[2]] { try await edit(item) }
        await model.open(library: "two")
        model.change { $0.light.exposure = 1 }
        let visit = model.visit
        #expect(await batch.unsaved(among: items).count == 3)
        await gate.close()
        library.hooks.onRendered = { if $0 == "two" { await gate.pass() } }
        // Told before `save` returns, as the real library may.
        library.hooks.onSaved = { _ in try await Task.sleep(for: .milliseconds(50)) }
        let running = Task { await batch.run(.photos, items) }
        #expect(await waits { await gate.arrivals == 1 })
        #expect(!model.canSaveToPhotos && model.hasUnsavedEdits && model.savesMany)
        model.change { $0.light.contrast = 10 }
        await gate.open()
        let outcome = await running.value
        #expect(outcome.done.count == 3 && model.visit == visit && !model.asksWhichEdits && model.canUndo && model.notice == nil)
        #expect(stored("two")?.document.settings.light.contrast == 0 && stored("two")?.document.settings.light.exposure == 1)
        #expect(model.settings.light.contrast == 10 && model.hasUnsavedEdits && model.canSaveToPhotos)
        #expect(await store.peek(.photos("two"))?.settings.light.contrast == 10)
        await model.saveToPhotos()
        #expect(!model.hasUnsavedEdits && stored("two")?.document.settings.light.contrast == 10)
    }

    // MARK: From iCloud

    /// What's shown moves while a photo comes from iCloud, the first one as well as those that are read ahead of time.
    @Test func aDownloadIsSeen() async throws {
        let items = put("one", "two", "three"), first = Gate(), rest = Gate(), saving = Gate()
        for item in items { try await edit(item) }
        for gate in [first, rest, saving] { await gate.close() }
        library.hooks.onDownload = { id, progress in
            guard id != "three" else { return }
            progress(0.4)
            await (id == "one" ? first : rest).pass()
            progress(1)
        }
        library.hooks.onRendered = { if $0 == "one" { await saving.pass() } }
        var shares: [Double] = []
        func whole() -> Double { batch.progress?.whole ?? 0 }
        let running = Task { await batch.run(.photos, items) }
        #expect(await waits { batch.progress?.download == 0.4 })
        #expect(batch.progress?.isDownloading == true && batch.progress?.part == 0)
        shares.append(whole())
        // Written now, while half of the next one is there.
        await first.open()
        #expect(await waits { await saving.arrivals == 1 })
        #expect(await waits { await rest.arrivals == 1 })
        #expect(batch.progress?.done == 0 && batch.progress?.isDownloading == false && batch.progress?.name == "one.HEIC")
        shares.append(whole())
        await saving.open()
        #expect(await waits { batch.progress?.done == 1 && batch.progress?.isDownloading == true })
        #expect(batch.progress?.download == 0.4)
        shares.append(whole())
        await rest.open()
        #expect(await waits { batch.progress?.done == 2 || batch.progress == nil })
        shares.append(batch.progress == nil ? 1 : whole())
        #expect(await running.value.done.count == 3)
        #expect(shares == shares.sorted() && Set(shares).count == 4 && shares[0] > 0, "\(shares)")
    }

    /// Apple Photos can't be told to stop a download, so it goes on telling how far it is.
    @Test func aDownloadOfAnEarlierRunIsNotSeen() async throws {
        let items = put("one", "two"), first = Gate(), second = Gate(), told = Mutex<(@Sendable (Double) -> Void)?>(nil)
        for item in items { try await edit(item) }
        for gate in [first, second] { await gate.close() }
        library.hooks.onDownload = { id, progress in
            if id == "one" { told.withLock { $0 = progress } }
            progress(0.4)
            await (id == "one" ? first : second).pass()
        }
        let running = Task { await batch.run(.photos, [items[0]]) }
        #expect(await waits { batch.progress?.download == 0.4 })
        batch.cancel()
        await first.open()
        #expect(await running.value.wasCanceled)

        let again = Task { await batch.run(.photos, [items[1]]) }
        #expect(await waits { batch.progress?.download == 0.4 })
        told.withLock { $0 }?(0.9)
        try await Task.sleep(for: .milliseconds(100))
        #expect(batch.progress?.download == 0.4)
        await second.open()
        #expect(await again.value.done == [items[1].id])
    }

    @Test func whatIsHereIsNotDownloaded() async throws {
        let items = put("one", "two"), saving = Gate()
        for item in items { try await edit(item) }
        await saving.close()
        library.hooks.onRendered = { if $0 == "one" { await saving.pass() } }
        let running = Task { await batch.run(.photos, items) }
        #expect(await waits { await saving.arrivals == 1 })
        #expect(batch.progress?.download == nil && batch.progress?.isDownloading == false)
        await saving.open()
        #expect(await running.value.done.count == 2)
    }

    @Test func openedWhileItIsSaved() async throws {
        let items = put("one"), gate = Gate()
        try await edit(items[0])
        await gate.close()
        library.hooks.onRendered = { _ in await gate.pass() }
        let running = Task { await batch.run(.photos, items) }
        #expect(await waits { await gate.arrivals == 1 })
        await model.open(library: "one")
        let visit = model.visit
        await gate.open()
        #expect(await running.value.done.count == 1)
        #expect(model.visit == visit && !model.asksWhichEdits && !model.hasUnsavedEdits && model.settings.light.exposure == 1)
        #expect(await store.peek(items[0].id) == nil)
    }

    @Test func aSaveUnderWayIsFinishedFirst() async throws {
        let items = put("one", "two"), gate = Gate(), library = library
        try await edit(items[1])
        await model.open(library: "one")
        model.change { $0.light.exposure = 1 }
        await gate.close()
        library.hooks.onRendered = { if $0 == "one" { await gate.pass() } }
        let saving = Task { await model.saveToPhotos() }
        #expect(await waits { await gate.arrivals == 1 })
        let running = Task { await batch.run(.photos, items) }
        #expect(await waits { batch.progress != nil })
        await gate.open()
        await saving.value
        let outcome = await running.value
        #expect(outcome.done == [items[1].id] && outcome.unneeded == 1 && saves == 2 && !model.hasUnsavedEdits)
    }
}
