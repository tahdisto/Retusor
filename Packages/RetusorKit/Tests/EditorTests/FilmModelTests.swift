import CoreGraphics
import Decode
import Edits
import Engine
import Export
import Film
import Foundation
import Library
import Retouch
import TestSupport
import Testing
import UniformTypeIdentifiers
@testable import Editor

@MainActor @Suite struct FilmModelTests {
    private static let renderer = try! Renderer(device: TestGPU.device)
    private let folder: URL
    private let model: EditorModel

    init() throws {
        folder = try FixtureFiles.folder()
        model = EditorModel(renderer: Self.renderer, decoder: PhotoDecoder(device: TestGPU.device), store: EditStore(appData: folder.appending(path: "App")),
                            exporter: PhotoExporter(renderer: Self.renderer, device: TestGPU.device, retoucher: try! Retoucher(device: TestGPU.device)), folders: FolderAccess(storage: folder.appending(path: "folders.plist")))
        model.canvasSize = PixelSize(width: 640, height: 400)
    }

    private func open(_ name: String = "a.png") async throws -> URL {
        let url = folder.appending(path: name)
        try FixtureFiles.flat(at: url, type: .png, size: PixelSize(width: 600, height: 400), color: CGColor(colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!, components: [0.6, 0.4, 0.3, 1])!, space: CGColorSpace.sRGB)
        await model.open(url, as: .file(url))
        return url
    }

    @Test func choosingAFilmTurnsItOn() async throws {
        _ = try await open()
        model.choose(film: "kodak-gold-200")
        #expect(model.settings.film.isOn && model.settings.film.film == "kodak-gold-200" && model.canUndo)
        model.undo()
        #expect(model.settings.isIdentity && !model.canUndo)
    }

    @Test func aPaperThatDoesNotFitIsDropped() async throws {
        _ = try await open()
        model.choose(film: "kodak-portra-400")
        #expect(model.papers.count == 6)
        model.change { $0.film.paper = "fuji-crystal-archive-dpii" }
        model.choose(film: "kodak-gold-200")
        #expect(model.settings.film.paper == "fuji-crystal-archive-dpii")
        model.choose(film: "fuji-velvia-50")
        #expect(model.settings.film.paper == nil && model.papers.map(\.id) == ["kodak-ektachrome-radiance-iii"])
    }

    @Test func theBaseFollowsTheFormat() async throws {
        _ = try await open()
        model.choose(format: .sheet)
        #expect(model.settings.film.format == .sheet && model.settings.halation.baseThickness == 190)
        model.change { $0.halation.baseThickness = 130 }
        model.choose(format: .small)
        #expect(model.settings.halation.baseThickness == 130)
    }

    @Test func aModeledPushIsSaidToBe() async throws {
        _ = try await open()
        model.choose(film: "kodak-gold-200")
        #expect(model.filmNote == nil)
        model.change { $0.film.push = 1 }
        #expect(model.filmNote == "Nobody measured this film at this push, so its look is worked out from films that were.")
        model.choose(film: "kodak-portra-800")
        #expect(model.filmNote == nil)
    }

    @Test func anUnknownFilmShowsANoticeAndIsKept() async throws {
        let url = try await open()
        model.change { $0.film.isOn = true; $0.film.film = "agfa-optima" }
        await model.flush()
        await model.open(url, as: .file(url))
        #expect(model.notice == "This photo is on a film this version of Retușor doesn't have, so it's shown without it. The choice is kept.")
        #expect(!model.isOnFilm)
        model.change { $0.light.exposure = 1 }
        await model.flush()
        #expect(try String(contentsOf: url.appendingPathExtension("retusor"), encoding: .utf8).contains("agfa-optima"))
    }

    @Test func thereIsNoHDRWithFilm() async throws {
        let url = folder.appending(path: "hdr.heic")
        try FixtureFiles.gainMapPhoto(at: url, type: .heic)
        model.displayPeak = 4
        await model.open(url, as: .file(url))
        #expect(model.isHDR && model.isShownInHDR && !model.isOnFilm)
        model.choose(film: "kodak-portra-400")
        #expect(!model.isHDR && !model.isShownInHDR && model.isOnFilm)
        await model.settle()
        #expect(model.frame?.peak == 1)
        // The original is shown as it was.
        model.showsOriginal = true
        #expect(model.isShownInHDR)
        model.showsOriginal = false
        model.hiddenSections = [.film]
        #expect(model.isShownInHDR && !model.isHDR)
        model.hiddenSections = []
        model.setOn(.film, false)
        #expect(model.isHDR && model.isShownInHDR)
    }

    @Test func sectionsSwitchResetAndHide() async throws {
        _ = try await open()
        for section in EditSection.onFilm {
            model.setOn(section, true)
            #expect(model.isOn(section) && model.changedSections.contains(section), "\(section)")
            await model.settle()
            let with = try #require(model.frame).read()
            model.hiddenSections = [section]
            await model.settle()
            let without = try #require(model.frame).read()
            // Nothing in this photo is bright enough for a halo.
            if section != .halation { #expect(without.difference(from: with) > 0.005, "\(section)") }
            model.hiddenSections = []
            model.reset(section)
            #expect(!model.isOn(section) && model.settings.isIdentity, "\(section)")
        }
    }

    /// Compared with film, the original is what Photos shows, and not the same RAW without Apple's part of it. A file is
    /// written with film whatever is on screen.
    @Test(.enabled(if: Sample.hasProRAW, "Run scripts/fetch-samples.sh first.")) func theOriginalOfAProRAWLooksAsBefore() async throws {
        let url = folder.appending(path: "a.dng")
        try FileManager.default.copyItem(at: Sample.proRAW, to: url)
        await model.open(url, as: .file(url))
        await model.settle()
        let before = try #require(model.frame).read()
        model.choose(film: "kodak-portra-400")
        await model.settle()
        #expect(model.photo?.source.encoding == .sceneNeutral)
        let onFilm = try #require(model.frame).read()
        model.showsOriginal = true
        await model.settle()
        #expect(try #require(model.frame).read().difference(from: before) == 0)
        model.showsOriginal = false
        await model.settle()
        #expect(try #require(model.frame).read().difference(from: onFilm) == 0)

        model.hiddenSections = [.film]
        await model.settle()
        #expect(model.photo?.source.encoding == .sceneApple)
        let result = folder.appending(path: "result.png"), options = ExportOptions(format: .png, longSide: onFilm.size.longSide, profile: .displayP3)
        try await model.export(options, to: result, replacing: false)
        let file = try await Self.renderer.whole(PhotoDecoder(device: TestGPU.device).decode(result).source, EditSettings())
        func mean(_ picture: PixelBuffer) -> Float { picture.values.reduce(0) { $0 + $1.y } / Float(picture.values.count) }
        #expect(abs(mean(file) / mean(onFilm) - 1) < 0.02 && abs(mean(before) / mean(onFilm) - 1) > 0.1, "\(mean(file)) \(mean(onFilm)) \(mean(before))")
    }

    /// The phone underexposes to spare the sky and lightens the rest itself. Film gets the light the photo is seen in, and a
    /// thumbnail made before it was chosen is as light as the film turns out.
    @Test(.enabled(if: Sample.hasProRAW, "Run scripts/fetch-samples.sh first.")) func filmIsExposedAsThePhotoIsSeen() async throws {
        let url = folder.appending(path: "a.dng")
        try FileManager.default.copyItem(at: Sample.proRAW, to: url)
        await model.open(url, as: .file(url))
        let source = try #require(model.photo).source
        func stops(_ source: SourceImage, _ settings: EditSettings) async throws -> Double {
            let values = try await Self.renderer.whole(source, settings, scale: 0.05).values
            return values.reduce(0) { $0 + Double(log2(max($1.y, 0.002))) } / Double(values.count)
        }
        let before = try await stops(source, EditSettings())
        model.choose(film: "kodak-portra-400")
        await model.settle()
        let film = try await stops(#require(model.photo).source, model.settings), thumbnail = try await stops(source, model.settings)
        #expect(abs(film - before) < 0.6 && abs(film - thumbnail) < 0.3, "\(before) \(film) \(thumbnail)")
    }

    /// A choice taken back before the file was read for it.
    @Test(.enabled(if: Sample.hasProRAW, "Run scripts/fetch-samples.sh first."), arguments: [0, 40, 120]) func theLastChoiceWinsWhileAProRAWIsRead(milliseconds: Int) async throws {
        let url = folder.appending(path: "a.dng")
        try FileManager.default.copyItem(at: Sample.proRAW, to: url)
        await model.open(url, as: .file(url))
        await model.settle()
        let before = try #require(model.frame).read()
        model.choose(film: "kodak-portra-400")
        try await Task.sleep(for: .milliseconds(milliseconds))
        model.undo()
        await model.settle()
        #expect(model.photo?.source.encoding == .sceneApple)
        #expect(try #require(model.frame).read().difference(from: before) == 0)
        model.choose(film: "kodak-portra-400")
        await model.settle()
        model.showsOriginal = true
        try await Task.sleep(for: .milliseconds(milliseconds))
        model.showsOriginal = false
        await model.settle()
        #expect(model.photo?.source.encoding == .sceneNeutral)
    }

    /// Grain and halation go by the format too, and it's theirs as much as Film's.
    @Test func hidingOrResettingFilmLeavesTheFormatToGrain() async throws {
        _ = try await open()
        model.setOn(.grain, true)
        model.choose(format: .sheet)
        await model.settle()
        let grain = try #require(model.frame).read()
        model.choose(film: "kodak-portra-400")
        model.hiddenSections = [.film]
        await model.settle()
        #expect(try #require(model.frame).read().difference(from: grain) == 0)
        model.hiddenSections = []
        model.reset(.film)
        #expect(model.settings.film.format == .sheet && !model.settings.film.isOn && model.settings.halation.baseThickness == 190)
        #expect(!model.changedSections.contains(.halation) && !model.changedSections.contains(.film))
        // With nothing left that goes by it, it's as at first.
        model.reset(.grain)
        model.choose(film: "kodak-portra-400")
        model.reset(.film)
        #expect(model.settings.isIdentity)
        model.choose(format: .sheet)
        model.change { $0.halation.isOn = true; $0.halation.baseThickness = 60 }
        model.reset(.halation)
        #expect(model.settings.halation.baseThickness == 190)
    }

    @Test func anUnknownPaperShowsANoticeAndIsKept() async throws {
        let url = try await open()
        model.change { $0.film.isOn = true; $0.film.paper = "agfa-paper" }
        await model.flush()
        await model.open(url, as: .file(url))
        #expect(model.notice == "This photo is printed on a paper this version of Retușor doesn't have, so it's shown the film's usual way. The choice is kept.")
        #expect(model.paper?.id == "kodak-endura-premier" && model.settings.film.paper == "agfa-paper")
    }

    /// Color films can take two stops, Tri-X three.
    @Test func colorFilmsArePushedLess() async throws {
        _ = try await open()
        model.choose(film: "kodak-tri-x-400")
        #expect(model.pushRange == -1...3)
        model.change { $0.film.push = 3 }
        model.choose(film: "kodak-portra-800")
        #expect(model.pushRange == -1...2 && model.settings.film.push == 2 && model.filmNote == nil)
        model.change { $0.film.push = -1 }
        #expect(model.filmNote == "This film was measured pushed by up to 2 stops. Here its look is worked out from that.")
    }

    /// Whether it's a ProRAW is only known once it's open.
    @Test func aPlainRAWOnFilmIsReadOnce() async throws {
        let url = folder.appending(path: "a.dng")
        try FixtureFiles.bayerDNG(at: url)
        await model.open(url, as: .file(url))
        model.choose(film: "kodak-portra-400")
        await model.flush()
        await model.open(url, as: .file(url))
        await model.settle()
        let source = model.photo?.source.id
        model.change { $0.light.exposure = 0.5 }
        await model.settle()
        #expect(model.photo?.source.id == source && model.isOnFilm)
    }

    /// Moving a film's slider changes neither, so views that ask aren't told.
    @Test func whetherItIsOnFilmIsObservedAlone() async throws {
        _ = try await open()
        model.choose(film: "kodak-portra-400")
        nonisolated(unsafe) var told = 0
        withObservationTracking { _ = (model.isOnFilm, model.isHDR, model.paper?.id, model.papers.count) } onChange: { told += 1 }
        for step in 1...5 { model.change { $0.film.exposure = Double(step) / 10; $0.film.magenta = Double(step) } }
        #expect(told == 0)
        model.setOn(.film, false)
        #expect(told == 1)
    }

    @Test func thumbnailsBelongToTheirPhoto() async throws {
        _ = try await open()
        let thumbnails = FilmThumbnails(delay: .milliseconds(1))
        thumbnails.update(from: model)
        await thumbnails.settle()
        let drawn = thumbnails.drawn
        // Away and back with nothing changed.
        thumbnails.stop()
        thumbnails.update(from: model)
        await thumbnails.settle()
        #expect(thumbnails.drawn == drawn && thumbnails["kodak-portra-400"] != nil)
        thumbnails.stop()
        _ = try await open("b.png")
        thumbnails.update(from: model)
        #expect(thumbnails["kodak-portra-400"] == nil)
    }

    /// The lower half of the picture is half clear.
    @Test func whatIsClearIsAsLightAsTheRest() async throws {
        let url = folder.appending(path: "clear.png")
        try FixtureFiles.png16(at: url, alpha: true)
        await model.open(url, as: .file(url))
        await model.settle()
        let thumbnails = FilmThumbnails(delay: .milliseconds(1))
        thumbnails.update(from: model)
        await thumbnails.settle()
        let picture = try #require(thumbnails["kodak-portra-400"]), width = picture.width, height = picture.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.displayP3)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            .draw(picture, in: CGRect(x: 0, y: 0, width: width, height: height))
        let solid = pixels[(width / 2) * 4 + 1], clear = pixels[((height - 1) * width + width / 2) * 4 + 1]
        #expect(abs(Int(pixels[((height - 1) * width + width / 2) * 4 + 3]) - 128) < 4 && abs(Int(solid) - 2 * Int(clear)) < 12, "\(solid) \(clear)")
    }

    /// Tri-X can be pushed further than color films, which are shown as they'd be once chosen.
    @Test func thumbnailsArePushedAsFarAsTheFilmGoes() async throws {
        _ = try await open()
        await model.settle()
        func picture(_ id: String) async throws -> Data {
            let thumbnails = FilmThumbnails(delay: .milliseconds(1))
            thumbnails.update(from: model)
            await thumbnails.settle()
            return try #require(thumbnails[id]?.dataProvider?.data) as Data
        }
        model.choose(film: try #require(FilmCatalog.shared.films.first { $0.group == .bw }).id)
        model.change { $0.film.push = 3 }
        let before = try await picture("kodak-portra-400")
        model.choose(film: "kodak-portra-400")
        #expect(model.settings.film.push == 2)
        #expect(try await picture("kodak-portra-400") == before)
    }

    @Test func filmTilesHaveTheMasks() async throws {
        _ = try await open()
        await model.settle()
        let thumbnails = FilmThumbnails(delay: .milliseconds(1))
        func corners() async throws -> (Int, Int) {
            thumbnails.update(from: model)
            await thumbnails.settle()
            let picture = try #require(thumbnails["kodak-portra-400"]), width = picture.width, height = picture.height
            var pixels = [UInt8](repeating: 0, count: width * height * 4)
            CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.displayP3)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                .draw(picture, in: CGRect(x: 0, y: 0, width: width, height: height))
            return (Int(pixels[(3 * width + 3) * 4 + 1]), Int(pixels[((height - 4) * width + width - 4) * 4 + 1]))
        }
        let before = try await corners()
        model.change {
            var mask = Mask(id: 1, shape: .linear(MaskLine(full: CGPoint(x: 2000, y: 2000), none: CGPoint(x: 3500, y: 3500))))
            mask.changes.exposure = -2
            $0.masks.masks = [mask]
        }
        let after = try await corners()
        #expect(after.0 < before.0 - 20 && abs(after.1 - before.1) <= 1, "\(before) \(after)")
    }

    @Test(.timeLimit(.minutes(1))) func filmsDrawnBeforeTheyWereHiddenAreKept() async throws {
        _ = try await open()
        await model.settle()
        let thumbnails = FilmThumbnails(delay: .milliseconds(1))
        thumbnails.update(from: model)
        while thumbnails.drawn < 3 { try await Task.sleep(for: .milliseconds(1)) }
        thumbnails.stop()
        thumbnails.update(from: model)
        await thumbnails.settle()
        // The one that was being drawn doesn't count.
        #expect(thumbnails.drawn == FilmCatalog.shared.films.count && FilmCatalog.shared.films.allSatisfy { thumbnails[$0.id] != nil })
    }

    @Test func thumbnailsFollowTheSliders() async throws {
        _ = try await open()
        await model.settle()
        let thumbnails = FilmThumbnails(delay: .milliseconds(1))
        thumbnails.update(from: model)
        await thumbnails.settle()
        let first = try #require(thumbnails["kodak-portra-400"])
        #expect(FilmCatalog.shared.films.allSatisfy { thumbnails[$0.id] != nil } && max(first.width, first.height) == FilmThumbnails.side)
        let drawn = thumbnails.drawn
        // Nothing they show has changed.
        model.choose(film: "kodak-gold-200")
        model.change { $0.grain.isOn = true; $0.halation.isOn = true; $0.film.film = "fuji-velvia-50" }
        thumbnails.update(from: model)
        await thumbnails.settle()
        #expect(thumbnails.drawn == drawn)
        model.change { $0.light.exposure = -1 }
        thumbnails.update(from: model)
        await thumbnails.settle()
        #expect(thumbnails.drawn == drawn + 20 && thumbnails["kodak-portra-400"] !== first)
        // A choice of paper stays from film to film, so they're shown on it.
        model.choose(film: "kodak-portra-400")
        model.change { $0.film.paper = "fuji-crystal-archive-super-c" }
        thumbnails.update(from: model)
        await thumbnails.settle()
        #expect(thumbnails.drawn == drawn + 40)
        model.change { $0.film.paper = nil }
        thumbnails.update(from: model)
        await thumbnails.settle()
        #expect(thumbnails.drawn == drawn + 60)
        // Closed before it began.
        model.change { $0.light.exposure = 1 }
        thumbnails.update(from: model)
        thumbnails.stop()
        await thumbnails.settle()
        #expect(thumbnails.drawn == drawn + 60)
    }
}
