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
import UniformTypeIdentifiers
@testable import Editor

@MainActor @Suite struct PresetThumbnailsTests {
    private static let renderer = try! Renderer(device: TestGPU.device)
    private let folder: URL
    private let model: EditorModel
    private let thumbnails = PresetThumbnails(delay: .milliseconds(1))

    init() throws {
        folder = try FixtureFiles.folder()
        model = EditorModel(renderer: Self.renderer, decoder: PhotoDecoder(device: TestGPU.device), store: EditStore(appData: folder.appending(path: "App")),
                            exporter: PhotoExporter(renderer: Self.renderer, device: TestGPU.device, retoucher: try! Retoucher(device: TestGPU.device)), folders: FolderAccess(storage: folder.appending(path: "folders.plist")))
        model.canvasSize = PixelSize(width: 640, height: 400)
    }

    private func open(_ name: String = "a.png") async throws {
        let url = folder.appending(path: name)
        try FixtureFiles.flat(at: url, type: .png, size: PixelSize(width: 600, height: 400), color: CGColor(colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!, components: [0.6, 0.4, 0.3, 1])!, space: CGColorSpace.sRGB)
        await model.open(url, as: .file(url))
        await model.settle()
    }

    private func draw(_ presets: [Preset]) async {
        thumbnails.update(from: model, presets: presets)
        await thumbnails.settle()
    }

    /// In the middle of the picture, away from darker corners.
    private func color(_ id: UUID) throws -> SIMD3<Int> {
        let picture = try #require(thumbnails[id]), width = picture.width, height = picture.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.displayP3)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            .draw(picture, in: CGRect(x: 0, y: 0, width: width, height: height))
        var sum = SIMD3<Int>.zero
        for y in height / 2 - 10..<height / 2 + 10 { for x in width / 2 - 10..<width / 2 + 10 { sum &+= SIMD3((0..<3).map { Int(pixels[(y * width + x) * 4 + $0]) }) } }
        return SIMD3(sum.x / 400, sum.y / 400, sum.z / 400)
    }

    @Test func thePhotoIsShownWithEachPreset() async throws {
        try await open()
        await draw(Preset.examples)
        let colors = try Preset.examples.map { try color($0.id) }
        #expect(Set(colors).count == colors.count, "\(colors)")
        let blackAndWhite = colors[6]
        #expect(blackAndWhite.max() - blackAndWhite.min() <= 12 && colors[1].x > colors[1].z + 20, "\(colors)")
        let first = try #require(thumbnails[Preset.examples[0].id])
        #expect(max(first.width, first.height) == FilmThumbnails.side)
    }

    /// With its groups in place of the photo's, and what isn't in it left as it is.
    @Test func aThumbnailIsWhatApplyingGives() async throws {
        try await open()
        model.change { $0.light.exposure = 1; $0.color.saturation = -100 }
        var changed = EditSettings()
        changed.color.vibrance = 1
        let preset = Preset(name: "Color", edits: EditCopy(changed, groups: [.color])), plain = Preset(name: "Nothing", edits: EditCopy(EditSettings(), groups: [.grain]))
        await draw([preset, plain])
        let colorful = try color(preset.id), gray = try color(plain.id)
        #expect(colorful.x > colorful.z + 30 && gray.max() - gray.min() <= 3, "\(colorful) \(gray)")
        model.apply(preset.edits)
        await draw([preset, plain])
        #expect(try color(plain.id) == colorful)
    }

    @Test func onlyWhatChangesIsDrawnAgain() async throws {
        try await open()
        await draw(Preset.examples)
        #expect(thumbnails.drawn == 8)
        // The whole look is theirs, whichever is applied.
        model.apply(Preset.examples[2].edits)
        await draw(Preset.examples)
        #expect(thumbnails.drawn == 8)
        let own = Preset(name: "Mine", edits: try #require(model.copy(EditGroup.look)))
        await draw(Preset.examples + [own])
        #expect(thumbnails.drawn == 9 && thumbnails[own.id] != nil)
        await draw(Preset.examples)
        #expect(thumbnails.drawn == 9 && thumbnails[own.id] == nil)
        model.change { $0.light.exposure = -1 }
        await draw(Preset.examples)
        #expect(thumbnails.drawn == 17)
    }

    /// A ProRAW is read another way for film, and so for a look at a preset on film.
    @Test(.enabled(if: Sample.hasProRAW, "Run scripts/fetch-samples.sh first.")) func lookingAtAPresetDrawsNothingAgain() async throws {
        let url = folder.appending(path: "a.dng"), films = FilmThumbnails(delay: .milliseconds(1))
        try FileManager.default.copyItem(at: Sample.proRAW, to: url)
        await model.open(url, as: .file(url))
        await model.settle()
        func drawAll() async {
            films.update(from: model)
            await draw(Preset.examples)
            await films.settle()
        }
        await drawAll()
        let source = model.sourceID, drawn = (thumbnails.drawn, films.drawn)
        model.tried = Preset.examples[0].edits
        await model.settle()
        #expect(model.sourceID != source)
        await drawAll()
        #expect(thumbnails.drawn == drawn.0 && films.drawn == drawn.1, "\(drawn) \(thumbnails.drawn) \(films.drawn)")
        model.tried = nil
        await model.settle()
        #expect(model.sourceID == source)
        await drawAll()
        #expect(thumbnails.drawn == drawn.0 && films.drawn == drawn.1, "\(drawn) \(thumbnails.drawn) \(films.drawn)")
        model.apply(Preset.examples[0].edits)
        await model.settle()
        await drawAll()
        #expect(thumbnails.drawn == 2 * drawn.0 && films.drawn == 2 * drawn.1, "\(drawn) \(thumbnails.drawn) \(films.drawn)")
        // The original is read without film as well.
        let onFilm = model.sourceID
        for shows in [true, false] {
            model.showsOriginal = shows
            await model.settle()
            #expect((model.sourceID != onFilm) == shows)
            await drawAll()
            #expect(thumbnails.drawn == 2 * drawn.0 && films.drawn == 2 * drawn.1, "\(shows) \(drawn) \(thumbnails.drawn) \(films.drawn)")
        }
    }

    /// Only a ProRAW is read another way: the tab can be opened while a preset of the sidebar is looked at.
    @Test func otherPhotosAreDrawnDuringALook() async throws {
        try await open()
        model.tried = Preset.examples[0].edits
        await model.settle()
        await draw(Preset.examples)
        #expect(thumbnails.drawn == 8)
    }

    @Test func thumbnailsBelongToTheirPhoto() async throws {
        try await open()
        await draw(Preset.examples)
        try await open("b.png")
        thumbnails.update(from: model, presets: Preset.examples)
        #expect(thumbnails[Preset.examples[0].id] == nil)
        await thumbnails.settle()
        #expect(thumbnails[Preset.examples[0].id] != nil)
    }

    @Test func aPresetOnAFilmThatIsNotThereHasNone() async throws {
        try await open()
        var settings = EditSettings()
        (settings.film.isOn, settings.film.film) = (true, "kodak-aerochrome-2099")
        let preset = Preset(name: "From later", edits: EditCopy(settings, groups: EditGroup.look))
        await draw([preset])
        #expect(!preset.isUsable && thumbnails[preset.id] == nil && thumbnails.drawn == 0)
    }
}
