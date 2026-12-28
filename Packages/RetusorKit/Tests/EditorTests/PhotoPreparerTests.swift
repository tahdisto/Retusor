import CoreGraphics
import Decode
import Edits
import Engine
import Export
import Foundation
import Library
import Retouch
import TestSupport
import Testing
@testable import Editor

@MainActor @Suite struct PhotoPreparerTests {
    private static let renderer = try! Renderer(device: TestGPU.device)
    private let folder: URL
    private let library: StubLibrary
    private let store: EditStore
    private let model: EditorModel
    private let decoder = PhotoDecoder(device: TestGPU.device)
    private let preparer: PhotoPreparer

    init() throws {
        folder = try FixtureFiles.folder()
        library = try StubLibrary(folder: folder.appending(path: "Library"))
        store = EditStore(appData: folder.appending(path: "App"))
        model = try EditorModel(renderer: Self.renderer, decoder: PhotoDecoder(device: TestGPU.device), store: store, exporter: PhotoExporter(renderer: Self.renderer, device: TestGPU.device, retoucher: Retoucher(device: TestGPU.device)),
                            folders: FolderAccess(storage: folder.appending(path: "folders.plist")), library: library, copies: folder.appending(path: "Copies"))
        preparer = PhotoPreparer(model: model, decoder: decoder, copies: folder.appending(path: "Own"))
    }

    private func edits(_ change: (inout EditSettings) -> Void) -> ItemEdits {
        var document = EditDocument(seed: 7)
        change(&document.settings)
        return ItemEdits(document: document)
    }

    @Test func anOrdinaryPhotoFitsWhateverIsEdited() async throws {
        let url = folder.appending(path: "a.png")
        spottedPhoto(at: url)
        let photo = try await preparer.prepare(PhotoItem(id: .file(url), name: "a.png"), for: ItemEdits())
        #expect(photo.name == "a.png" && photo.photo.source.size == PixelSize(width: 600, height: 400))
        #expect(preparer.fits(photo, edits { $0.optics.lensProfile = false; $0.film.isOn = true; $0.hdr = true; $0.light.exposure = 1 }))
        photo.done()
        #expect(preparer.held == 0)
        await #expect(throws: DecodeError.missing) { try await preparer.prepare(PhotoItem(id: .file(folder.appending(path: "b.png")), name: "b.png"), for: ItemEdits()) }
    }

    @Test(.enabled(if: Sample.hasRAW)) func aRAWIsReadAsItsEditsWant() async throws {
        let item = PhotoItem(id: .file(Sample.raw), name: "raw.dng", marks: .raw)
        let photo = try await preparer.prepare(item, for: ItemEdits())
        #expect(preparer.fits(photo, ItemEdits()) && preparer.fits(photo, edits { $0.light.exposure = 1 }))
        // The decoder it was read with is the one that's noted once it's edited.
        var noted = edits { $0.light.exposure = 1 }
        noted.document?.decoder = photo.photo.decoderVersion
        #expect(preparer.fits(photo, noted))
        #expect(!preparer.fits(photo, edits { $0.optics.lensProfile = false }))
        photo.done()
    }

    /// Edited in Photos since it was copied, or begun anew from the original.
    @Test func aChangeInTheLibraryIsNoticed() async throws {
        let taken = folder.appending(path: "taken.png"), other = folder.appending(path: "other.png")
        for url in [taken, other] { spottedPhoto(at: url) }
        library.put("one", taken, name: "IMG_1.HEIC")
        let item = PhotoItem(id: .photos("one")), before = try await model.edits(of: item)
        let photo = try await preparer.prepare(item, for: before)
        #expect(photo.name == "IMG_1.HEIC" && preparer.fits(photo, before))
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.appending(path: "Own").path(percentEncoded: false)).count == 1)
        library.editElsewhere("one", picture: other)
        #expect(!preparer.fits(photo, try await model.edits(of: item)))
        var fromTaken = before
        fromTaken.document = EditDocument(seed: 1)
        fromTaken.document?.origin = LibraryOrigin(base: .taken, mark: EditMark())
        #expect(!preparer.fits(photo, fromTaken))
        photo.done()
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.appending(path: "Own").path(percentEncoded: false)).isEmpty)
    }
}
