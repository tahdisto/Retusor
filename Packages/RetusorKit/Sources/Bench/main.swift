import CoreImage
import Decode
import Editor
import Edits
import Engine
import Export
import Foundation
import Library
import Retouch
import TestSupport

// Measures what the spec sets targets for, and exits with 1 if one is missed. Run it on its own, in release:
// swift run --package-path Packages/RetusorKit -c release retusor-bench [name filter]

let filter = CommandLine.arguments.dropFirst().first
var missed = 0, measured = 0

@MainActor func milliseconds(_ body: @MainActor () async throws -> Void) async rethrows -> Double {
    let start = ContinuousClock.now
    try await body()
    return (ContinuousClock.now - start) / .milliseconds(1)
}

/// The 95th percentile has to be within `target`, in milliseconds. The first runs, which fill the caches, don't count.
@MainActor func measure(_ name: String, target: Double, runs: Int, warmUp: Int = 1, _ body: @MainActor (Int) async throws -> Void) async throws {
    if let filter, !name.localizedCaseInsensitiveContains(filter) { return }
    for run in 0..<warmUp { try await body(run) }
    var times: [Double] = []
    for run in 0..<runs { times.append(try await milliseconds { try await body(warmUp + run) }) }
    report(name, times: times, target: target)
}

@MainActor func report(_ name: String, times: [Double], target: Double) {
    measured += 1
    let times = times.sorted()
    let p95 = times[min(times.count - 1, Int((Double(times.count) * 0.95).rounded(.up)) - 1)], isMet = p95 <= target
    if !isMet { missed += 1 }
    print(name.padding(toLength: 46, withPad: " ", startingAt: 0), String(format: "median %8.2f   p95 %8.2f   target %6.0f   %@", times[times.count / 2], p95, target, isMet ? "ok" : "MISSED"))
}

/// Something like a photo: soft areas, edges of every size, a little noise, and a lamp.
func photo(_ size: PixelSize, lamp: Float) -> [Float16] {
    [Float16](unsafeUninitializedCapacity: size.width * size.height * 4) { buffer, used in
        nonisolated(unsafe) let pixels = buffer.baseAddress!
        DispatchQueue.concurrentPerform(iterations: size.height) { y in
            for x in 0..<size.width {
                let u = Float(x) / Float(size.width), v = Float(y) / Float(size.height), soft = 0.35 + 0.3 * sin(u * 7) * cos(v * 5)
                let blocks: Float = (x / 97 + y / 61) % 5 == 0 ? 0.25 : 0, fine = 0.05 * sin(Float(x) * 0.9) * sin(Float(y) * 0.7)
                var light = max(0.002, soft * (soft + blocks + fine) + (TestImages.noise(x, y) - 0.5) * 0.012)
                if (u - 0.7) * (u - 0.7) + (v - 0.3) * (v - 0.3) < 0.004 { light = lamp }
                let at = (y * size.width + x) * 4
                pixels[at] = Float16(light * (0.8 + 0.4 * u))
                pixels[at + 1] = Float16(light)
                pixels[at + 2] = Float16(light * (1.2 - 0.5 * v))
                pixels[at + 3] = 1
            }
        }
        used = size.width * size.height * 4
    }
}

func heic(_ size: PixelSize, at url: URL) throws {
    let linear = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)!, context = CIContext(options: [.workingFormat: CIFormat.RGBAh, .workingColorSpace: linear])
    func image(lamp: Float) -> CIImage {
        CIImage(bitmapData: photo(size, lamp: lamp).withUnsafeBytes { Data($0) }, bytesPerRow: size.width * 8, size: size.cgSize, format: .RGBAh, colorSpace: linear)
    }
    try context.writeHEIFRepresentation(of: image(lamp: 1), to: url, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.displayP3)!, options: [.hdrImage: image(lamp: 4)])
}

/// Every group at work.
var everything = EditSettings()
everything.light.contrast = 20
everything.light.highlights = -40
everything.light.shadows = 30
everything.color.whiteBalance = .relative(temperature: 10, tint: 5)
everything.color.vibrance = 20
everything.mixer.saturation[4] = 20
everything.curve.lights = 10
everything.grading.shadows.hue = 220
everything.grading.shadows.saturation = 20
everything.effects.texture = 20
everything.effects.clarity = 15
everything.effects.dehaze = 10
everything.effects.vignetteAmount = -20
everything.detail.sharpenAmount = 40
everything.detail.noiseLuminance = 30
everything.detail.noiseColor = 30

let device = TestGPU.device, renderer = try Renderer(device: device), decoder = PhotoDecoder(device: device), folder = try FixtureFiles.folder()
let canvas = PixelSize(width: 3024, height: 1964), large = PixelSize(width: 5712, height: 4284), largest = PixelSize(width: 8064, height: 6048)
let half = PixelSize(width: large.width / 2, height: large.height / 2)
let source = try SourceImage(device: device, size: large, pixels: photo(large, lamp: 1), gain: [Float16](repeating: 0.5, count: half.width * half.height), gainSize: half,
                             headroom: 4, encoding: .display)

/// The same photo on film, with halation and grain.
var onFilm = everything
onFilm.film.isOn = true
onFilm.halation.isOn = true
onFilm.grain.isOn = true

@MainActor func slider(_ name: String, target: Double, from start: EditSettings = everything, peak: Double = 1, _ move: (inout EditSettings, Double) -> Void) async throws {
    var settings = start
    try await measure("\(name) slider", target: target, runs: 200, warmUp: 10) { run in
        // Never the same value twice, or the answer would come from the cache.
        move(&settings, 0.1 + 0.8 * abs(sin(Double(run) * 0.7)) + Double(run) * 1e-4)
        let layout = Viewport().layout(canvas: canvas, output: renderer.outputSize(settings, source: source))
        var request = RenderRequest(settings: settings, region: layout.region, scale: min(1, layout.scale))
        request.peak = peak
        _ = try await renderer.render(request, source: source)
    }
}

print("\(device.name), canvas \(canvas.width) × \(canvas.height), photo \(large.width) × \(large.height); milliseconds")
try await slider("Light", target: 16) { $0.light.exposure = $1 }
try await slider("Color", target: 16) { $0.color.vibrance = $1 * 60 }
try await slider("Curve", target: 16) { $0.curve.highlights = $1 * 30 }
try await slider("Effects", target: 16) { $0.effects.clarity = $1 * 30 }
try await slider("Film exposure", target: 16, from: onFilm) { $0.film.exposure = $1 }
try await slider("Print", target: 16, from: onFilm) { $0.film.magenta = $1 * 20 }
try await slider("Halation", target: 16, from: onFilm) { $0.halation.scatter = $1 * 20 }
try await slider("Grain", target: 16, from: onFilm) { $0.grain.crystalSize = 0.5 + $1 }
try await slider("Light with film", target: 16, from: onFilm) { $0.light.exposure = $1 }
/// As it's on the Mac's own screen, with light up to four times white.
var inHDR = everything
inHDR.hdr = true
try await slider("Light in HDR", target: 16, from: inHDR, peak: 4) { $0.light.exposure = $1 }
try await slider("Effects in HDR", target: 16, from: inHDR, peak: 4) { $0.effects.clarity = $1 * 30 }
/// Gradients, ellipses and strokes over each other, each with changes of its own.
func masks(_ count: Int) -> MaskSettings {
    var settings = MaskSettings()
    settings.masks = (1...count).map { id in
        let place = Double(id) / Double(count)
        var mask = Mask(id: id, shape: id % 2 == 0 ? .linear(MaskLine(full: CGPoint(x: 10000 * place, y: 500), none: CGPoint(x: 9000 - 8000 * place, y: 7000)))
            : .radial(MaskEllipse(center: CGPoint(x: 10000 * place, y: 3500), radii: CGSize(width: 4000, height: 2500), angle: 30 * place, feather: 60)))
        mask.strokes = [MaskStroke(points: (0...20).map { CGPoint(x: 400 * Double($0) + 500, y: 1000 * Double(id % 7) + 300 * sin(Double($0))) }, diameter: 900, hardness: 40, isErasing: id % 3 == 0)]
        (mask.changes.exposure, mask.changes.shadows, mask.changes.temperature, mask.changes.saturation, mask.changes.clarity) = (0.4 - place, 20, 30 * place, 10, 15)
        return mask
    }
    return settings
}
func masked(_ start: EditSettings, _ count: Int) -> EditSettings {
    var settings = start
    settings.masks = masks(count)
    return settings
}
var grainOnly = everything
grainOnly.grain.isOn = true
func drag(_ settings: inout EditSettings, _ value: Double) { settings.masks.masks[1].shape = .linear(MaskLine(full: CGPoint(x: 2000 + 3000 * value, y: 500), none: CGPoint(x: 7000, y: 7000 * value))) }
try await slider("Mask light, 8 masks,", target: 16, from: masked(everything, 8)) { $0.masks.masks[3].changes.exposure = $1 }
try await slider("Mask light, 4 masks, with film,", target: 16, from: masked(onFilm, 4)) { $0.masks.masks[3].changes.exposure = $1 }
try await slider("Mask light, 8 masks, with film,", target: 20, from: masked(onFilm, 8)) { $0.masks.masks[3].changes.exposure = $1 }
try await slider("Mask light, 8 masks, with grain only,", target: 16, from: masked(grainOnly, 8)) { $0.masks.masks[3].changes.exposure = $1 }
try await slider("Dragging a gradient, 8 masks,", target: 16, from: masked(everything, 8), drag)
try await slider("Dragging a gradient, 8 masks, with film,", target: 20, from: masked(onFilm, 8), drag)
/// A stroke of 100 pieces that goes on, over 30 others.
var painted = masked(everything, 8)
painted.masks.masks[0].strokes = (0..<30).map { line in MaskStroke(points: (0..<10).map { CGPoint(x: 900 * Double($0), y: 200 * Double(line) + 100 * Double($0 % 2)) }, diameter: 700, hardness: 50) }
try await slider("Painting a mask, 100 pieces over 30 strokes,", target: 16, from: painted) { settings, value in
    let stroke = MaskStroke(points: (0..<101).map { CGPoint(x: 90 * Double($0), y: 3000 + 800 * sin(Double($0) / 8) + 100 * value) }, diameter: 800, hardness: 50)
    settings.masks.masks[0].strokes = Array(settings.masks.masks[0].strokes.prefix(30)) + [stroke]
}
try await slider("Noise", target: 50) { $0.detail.noiseLuminance = 30 + $1 * 30 }
try await slider("Perspective", target: 50) { $0.geometry.vertical = $1 * 20 }

let heicURL = folder.appending(path: "large.heic"), rawURL = folder.appending(path: "largest.dng")
try heic(large, at: heicURL)
try FixtureFiles.bayerDNG(at: rawURL, levels: (0..<64).map { Double($0) / 63 }, size: largest)
try await measure("HEIC 24 MP, first image", target: 100, runs: 10) { _ in _ = try await decoder.preview(heicURL, maxPixel: 2048) }
try await measure("HEIC 24 MP, final", target: 500, runs: 10) { _ in _ = try await decoder.decode(heicURL) }
// Made up, it has no preview in it, so the first image is the final one.
try await measure("RAW 48 MP, final", target: 2000, runs: 5) { _ in _ = try await decoder.decode(rawURL) }

let proRAW = URL(filePath: #filePath).appending(path: "../../../../../Samples/iphone12pro-proraw.dng").standardizedFileURL
if FileManager.default.fileExists(atPath: proRAW.path(percentEncoded: false)) {
    try await measure("iPhone ProRAW 12 MP, first image", target: 100, runs: 10) { _ in _ = try await decoder.preview(proRAW, maxPixel: 2048) }
    try await measure("iPhone ProRAW 12 MP, final", target: 2000, runs: 5) { _ in _ = try await decoder.decode(proRAW) }
} else {
    print("No iPhone ProRAW to measure: run scripts/fetch-samples.sh first.")
}

let decoded = try await decoder.decode(heicURL), retoucher = try Retoucher(device: device), exporter = PhotoExporter(renderer: renderer, device: device, retoucher: retoucher)
try await measure("Export JPEG 24 MP, every group", target: 3000, runs: 5) { _ in
    try await exporter.export(decoded, settings: everything, options: ExportOptions(), to: folder.appending(path: "out.jpg"), replacing: true)
}
try await measure("Export JPEG 24 MP with film", target: 3000, runs: 5) { _ in
    try await exporter.export(decoded, settings: onFilm, options: ExportOptions(), to: folder.appending(path: "film.jpg"), replacing: true)
}

/// Twenty spots all over the photo, and as many more as there's need for.
func spot(_ number: Int, _ diameter: Double = 60) -> RetouchStroke {
    RetouchStroke(id: number + 1, points: [CGPoint(x: 400 + number * 997 % (large.width - 800), y: 400 + number * 613 % (large.height - 800))], diameter: diameter, hardness: 70)
}
if filter.map({ "Retouch stroke 200 px, Retouch a wire across 24 MP, Light, strokes worked out beside it, 50 known strokes laid, HEIC 24 MP with 20 strokes, final, 5 known wires laid".localizedCaseInsensitiveContains($0) }) ?? true {
    let photo = decoded.source, twenty = try await retoucher.retouched(photo, (0..<20).map { spot($0) }).strokes
    let model = EditorModel(renderer: try Renderer(device: device), decoder: decoder, store: EditStore(appData: folder.appending(path: "Edits")), exporter: exporter, folders: FolderAccess(storage: folder.appending(path: "Folders.plist")))
    model.canvasSize = canvas
    await model.open(heicURL, as: .file(heicURL))
    model.change { $0.retouch.strokes = twenty }
    while !model.strokesInWork.isEmpty { await Task.yield() }
    // Until it's on screen, over twenty others.
    try await measure("Retouch stroke 200 px", target: 300, runs: 20) { run in
        model.change { $0.retouch.strokes = twenty + [spot(run + 40, 200)] }
        while !model.strokesInWork.isEmpty { await Task.yield() }
    }
    /// From one end of the photo to the other, each a little lower.
    func wire(_ number: Int) -> RetouchStroke { RetouchStroke(id: number + 1, points: [CGPoint(x: 200, y: 200 + number * 60), CGPoint(x: 5500, y: 3400 + number * 60)], diameter: 30, hardness: 70) }
    try await measure("Retouch a wire across 24 MP", target: 1000, runs: 5) { run in _ = try await Retoucher(device: device).retouched(photo, [wire(run)]) }
    let wires = try await retoucher.retouched(photo, (0..<5).map(wire)).strokes
    try await measure("5 known wires laid", target: 500, runs: 5) { _ in _ = try await Retoucher(device: device).retouched(photo, wires) }
    let working = Task.detached {
        var number = 0
        while !Task.isCancelled { number += 1; _ = try? await retoucher.retouched(photo, twenty + [spot(number + 100, 200)]) }
    }
    try await slider("Light, strokes worked out beside it,", target: 16) { $0.light.exposure = $1 }
    working.cancel()
    await working.value
    let fifty = try await retoucher.retouched(photo, (0..<50).map { spot($0) }).strokes
    try await measure("50 known strokes laid", target: 60, runs: 10) { _ in _ = try await Retoucher(device: device).retouched(photo, fifty) }
    try await measure("HEIC 24 MP with 20 strokes, final", target: 500, runs: 10) { _ in _ = try await Retoucher(device: device).retouched(decoder.decode(heicURL).source, twenty) }
}

// Copies share their contents on disk, so this takes no room.
let many = folder.appending(path: "Many", directoryHint: .isDirectory), headers = folder.appending(path: "Headers", directoryHint: .isDirectory)
try FileManager.default.createDirectory(at: many, withIntermediateDirectories: true)
for number in 0..<2000 { try FileManager.default.copyItem(at: heicURL, to: many.appending(path: "IMG_\(number).HEIC")) }
try await measure("Folder of 2,000 HEIC, list", target: 60, runs: 10) { _ in _ = try await FolderLister(cache: headers).list(many, sort: .name) }
try await measure("Folder of 2,000 HEIC, headers", target: 1000, runs: 5) { _ in
    try? FileManager.default.removeItem(at: headers)
    let lister = FolderLister(cache: headers)
    _ = await lister.headers(of: try await lister.list(many, sort: .taken), in: many)
}

if filter.map({ "Edits pasted onto 100 photos, Edits pasted onto 1,000 photos".localizedCaseInsensitiveContains($0) }) ?? true {
    let model = EditorModel(renderer: try Renderer(device: device), decoder: decoder, store: EditStore(appData: folder.appending(path: "Edits")), exporter: exporter, folders: FolderAccess(storage: folder.appending(path: "Folders.plist")))
    let transfer = EditTransfer(model: model), copy = EditCopy(onFilm, groups: EditGroup.usual), all = try await FolderLister(cache: headers).list(many, sort: .name).photos
    for (count, target) in [(100, 200.0), (1000, 1500)] {
        // Taken back in between, so that every run writes them all.
        var times: [Double] = []
        for _ in 0..<6 {
            times.append(await milliseconds { _ = await transfer.apply(copy, title: "Paste Edits", to: Array(all.prefix(count)), in: nil) })
            _ = await transfer.undo(in: nil)
        }
        report("Edits pasted onto \(count.formatted()) photos", times: Array(times.dropFirst()), target: target)
    }
}

let look = try exporter.videoLook(decoded, settings: onFilm, seed: 1), videoFrame = CIImage(contentsOf: heicURL)!.transformed(by: CGAffineTransform(scaleX: 1920.0 / 5712, y: 1440.0 / 4284)).cropped(to: CGRect(x: 0, y: 0, width: 1920, height: 1440))
let still = CIContext().createCGImage(videoFrame, from: videoFrame.extent)!, frameImage = CIImage(cgImage: still)
try await measure("Frame of a Live Photo's video, with film", target: 16, runs: 60, warmUp: 5) { run in _ = try await look.render(frameImage, seconds: Double(run) / 30, scale: 1920.0 / 5712) }

let batchNames = "Batch of 20 HEIC 24 MP with film, each, Light, a batch beside it, slider"
if filter.map({ batchNames.localizedCaseInsensitiveContains($0) }) ?? true {
    let store = EditStore(appData: folder.appending(path: "BatchEdits")), out = folder.appending(path: "Out", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
    let model = EditorModel(renderer: try Renderer(device: device), decoder: decoder, store: store, exporter: exporter, folders: FolderAccess(storage: folder.appending(path: "BatchFolders.plist")))
    let own = PhotoExporter(renderer: try Renderer(device: device), device: device, retoucher: try Retoucher(device: device))
    let batch = Batch(model: model, exporter: own, decoder: PhotoDecoder(device: device), copies: folder.appending(path: "BatchCopies"))
    var items: [PhotoItem] = []
    for number in 0..<20 {
        let url = folder.appending(path: "batch \(number).heic")
        try FileManager.default.copyItem(at: heicURL, to: url)
        var document = EditDocument(seed: UInt32(number))
        document.settings = onFilm
        try await store.save(document, for: .file(url))
        items.append(PhotoItem(id: .file(url), name: url.lastPathComponent))
    }
    var times: [Double] = []
    for _ in 0..<2 { times.append(await milliseconds { _ = await batch.run(.folder(out, ExportOptions()), items) } / Double(items.count)) }
    report("Batch of 20 HEIC 24 MP with film, each", times: times, target: 700)
    let running = Task { while !Task.isCancelled { _ = await batch.run(.folder(out, ExportOptions()), items) } }
    try await slider("Light, a batch beside it,", target: 33) { $0.light.exposure = $1 }
    running.cancel()
    batch.cancel()
    _ = await running.value
}

/// What the open photo feels while thumbnails of edited ones are made beside it.
let beside = EditedThumbnails(renderer: try Renderer(device: device), decoder: PhotoDecoder(device: device), retoucher: retoucher), working = Task.detached {
    while !Task.isCancelled { _ = await beside.picture(heicURL, { var document = EditDocument(seed: 1); document.settings.light.exposure = 0.3; return document }()) }
}
try await slider("Light, thumbnails made beside it,", target: 16) { $0.light.exposure = $1 }
try await measure("HEIC 24 MP, final, thumbnails beside it", target: 500, runs: 10) { _ in _ = try await decoder.decode(heicURL) }
working.cancel()
_ = await working.value

try? FileManager.default.removeItem(at: folder)
if let filter, measured == 0 {
    print("Nothing is called “\(filter)”.")
    exit(2)
}
print(missed == 0 ? "All targets met." : "\(missed) missed.")
exit(missed == 0 ? 0 : 1)
