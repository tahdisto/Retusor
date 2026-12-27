import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Lets others work until it's so. False after half a minute: once something is broken, what a test waits for may never come. All
/// tests of this module share the main actor, so with a few hundred of them anything may take a while.
@MainActor func waits(until isSo: @MainActor () async -> Bool) async -> Bool {
    let end = ContinuousClock.now + .seconds(30)
    var looks = 0
    while ContinuousClock.now < end {
        if await isSo() { return true }
        looks += 1
        // Soon enough for what lasts only a moment, and no longer busy with waiting for what takes its time.
        if looks < 5000 { await Task.yield() } else { try? await Task.sleep(for: .milliseconds(5)) }
    }
    return false
}

/// A ProRAW, too large for the repository.
enum Sample {
    static let proRAW = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../../../Samples/iphone12pro-proraw.dng").standardizedFileURL
    static let raw = proRAW.deletingLastPathComponent().appending(path: "iphonexs-bayer.dng")
    static var hasRAW: Bool { FileManager.default.fileExists(atPath: raw.path(percentEncoded: false)) }
    static var hasProRAW: Bool { FileManager.default.fileExists(atPath: proRAW.path(percentEncoded: false)) }
}

/// Holds strokes back until it's opened.
actor Gate {
    private var isOpen = true
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private(set) var arrivals = 0
    func close() { isOpen = false }
    func open() { isOpen = true; waiting.forEach { $0.resume() }; waiting = [] }
    func pass() async { arrivals += 1; if !isOpen { await withCheckedContinuation { waiting.append($0) } } }
}

/// Dark gray with a white spot around 100, 100.
func spottedPhoto(at url: URL) {
    let context = CGContext(data: nil, width: 600, height: 400, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    context.setFillColor(CGColor(srgbRed: 0.2, green: 0.2, blue: 0.2, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: 600, height: 400))
    context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
    context.fillEllipse(in: CGRect(x: 90, y: 290, width: 20, height: 20))
    let file = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(file, context.makeImage()!, nil)
    CGImageDestinationFinalize(file)
}
