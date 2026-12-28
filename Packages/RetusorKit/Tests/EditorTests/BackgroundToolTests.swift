import CoreGraphics
import Decode
import Edits
import Engine
import Export
import Foundation
import Library
import Retouch
@testable import Subjects
import TestSupport
import Testing
@testable import Editor

@MainActor @Suite struct BackgroundToolTests {
    private static let renderer = try! Renderer(device: TestGPU.device)
    private let model: EditorModel
    private let tool: BackgroundTool
    private let url: URL

    init() async throws {
        let folder = try FixtureFiles.folder()
        url = folder.appending(path: "a.png")
        try FixtureFiles.flat(at: url, type: .png, size: PixelSize(width: 600, height: 400), color: CGColor(gray: 0.5, alpha: 1), space: CGColorSpace.sRGB)
        model = try EditorModel(renderer: Self.renderer, decoder: PhotoDecoder(device: TestGPU.device), store: EditStore(appData: folder.appending(path: "App")),
                            exporter: PhotoExporter(renderer: Self.renderer, device: TestGPU.device, retoucher: Retoucher(device: TestGPU.device)), folders: FolderAccess(storage: folder.appending(path: "folders.plist")))
        model.canvasSize = PixelSize(width: 600, height: 400)
        tool = BackgroundTool(model: model, finder: SubjectFinder())
        tool.find = { _ in [Self.left] }
        await model.open(url, as: .file(url))
    }

    /// The left half of a photo.
    private nonisolated static let left = Found(id: 0, mask: FoundMask(kind: .subject, size: PixelSize(width: 60, height: 40), weights: (0..<60 * 40).map { $0 % 60 < 30 ? 255 : 0 })!,
                                                bounds: CGRect(x: 0, y: 0, width: 5000, height: 6667))

    /// How much there is on the left and on the right of the canvas.
    private func seen() async throws -> [Float] {
        await model.settle()
        let picture = try #require(model.frame).read()
        return [picture[100, 200].w, picture[500, 200].w]
    }

    @Test func theBackgroundGoesAndComesBack() async throws {
        #expect(!tool.isRemoved && !tool.isSearching)
        tool.remove()
        #expect(tool.isSearching && !tool.isRemoved)
        #expect(await waits { !tool.isSearching })
        #expect(tool.isRemoved && model.settings.cutout == Self.left.mask && model.undoStep == "Background")
        #expect(try await seen() == [1, 0] && model.frame?.hasAlpha == true && model.isClear)
        // The photo as it was taken has all of it.
        model.showsOriginal = true
        #expect(try await seen() == [1, 1] && model.frame?.hasAlpha == false)
        model.showsOriginal = false
        tool.restore()
        #expect(!tool.isRemoved && !model.isClear && model.settings.isIdentity)
        #expect(try await seen() == [1, 1])
        model.undo()
        #expect(tool.isRemoved)
        model.undo()
        #expect(!tool.isRemoved && !model.canUndo)
    }

    /// It's still there after the photo was closed.
    @Test func itIsSavedWithTheEdits() async throws {
        tool.remove()
        #expect(await waits { tool.isRemoved })
        let other = url.deletingLastPathComponent().appending(path: "b.png")
        try FileManager.default.copyItem(at: url, to: other)
        await model.open(other, as: .file(other))
        #expect(!tool.isRemoved)
        await model.open(url, as: .file(url))
        #expect(tool.isRemoved)
        #expect(try await seen() == [1, 0])
    }

    @Test func aLateAnswerIsDropped() async throws {
        let gate = Gate()
        await gate.close()
        tool.find = { _ in await gate.pass(); return [Self.left] }
        tool.remove()
        #expect(await waits { await gate.arrivals == 1 })
        let other = url.deletingLastPathComponent().appending(path: "b.png")
        try FileManager.default.copyItem(at: url, to: other)
        await model.open(other, as: .file(other))
        #expect(!tool.isSearching)
        tool.remove()
        #expect(await waits { await gate.arrivals == 2 })
        // Back to the grid, say.
        tool.cancel()
        #expect(!tool.isSearching)
        await gate.open()
        for _ in 0..<50 { await Task.yield() }
        try await Task.sleep(for: .milliseconds(50))
        #expect(!tool.isRemoved && !model.canUndo)
        await model.open(url, as: .file(url))
        #expect(!tool.isRemoved)
    }

    /// What's changed while it searches stays, and is a step of its own.
    @Test func otherEditsGoOn() async throws {
        let gate = Gate()
        await gate.close()
        tool.find = { _ in await gate.pass(); return [Self.left] }
        tool.remove()
        tool.remove()
        #expect(await waits { await gate.arrivals == 1 })
        model.change { $0.light.exposure = 1 }
        await gate.open()
        #expect(await waits { tool.isRemoved })
        #expect(await gate.arrivals == 1 && model.settings.light.exposure == 1)
        model.undo()
        #expect(!tool.isRemoved && model.settings.light.exposure == 1)
    }

    @Test func nothingFoundIsSaid() async throws {
        tool.find = { _ in [] }
        tool.remove()
        #expect(await waits { !tool.isSearching })
        #expect(model.notice == "No subject was found in this photo." && !tool.isRemoved && !model.canUndo)
        // It's of no use in the grid. What else is told there stays.
        tool.cancel()
        #expect(model.notice == nil)
        model.notice = "Something else."
        tool.cancel()
        #expect(model.notice == "Something else.")
        struct Broken: Error {}
        tool.find = { _ in throw Broken() }
        tool.remove()
        #expect(await waits { !tool.isSearching })
        #expect(model.notice?.hasPrefix("The photo couldn't be searched.") == true && !tool.isRemoved)
    }

    @Test func aPhotoThatIsViewOnlyIsLeftAlone() async throws {
        model.isReadOnly = true
        tool.remove()
        #expect(!tool.isSearching)
        model.isReadOnly = false
        tool.remove()
        #expect(await waits { tool.isRemoved })
        model.isReadOnly = true
        tool.restore()
        #expect(tool.isRemoved)
    }
}
