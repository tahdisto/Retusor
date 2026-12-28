import CoreGraphics
import CryptoKit
import Edits
import Foundation
import ImageIO
import UniformTypeIdentifiers
import os

/// Thumbnails that took a while to make, in the app's caches folder. Each is named after everything it depends on, so none
/// ever has to be thrown away for being wrong.
public final class ThumbnailCache: Sendable {
    /// Goes up when the same photo with the same edits gives another picture than before.
    private static let version = 2

    let folder: URL
    private let limit: Int
    private let queue = DispatchQueue(label: "local.retusor.thumbnails", qos: .utility)
    private let written = OSAllocatedUnfairLock(initialState: 0)

    /// `limit` is in bytes.
    public init(folder: URL, limit: Int = 2 << 30) { (self.folder, self.limit) = (folder, limit) }

    /// `edits` is what `EditStore.version` says.
    public static func key(_ item: PhotoItem, edits: String?) -> String {
        let identity = switch item.id {
        case .file(let url): "file " + url.standardizedFileURL.path(percentEncoded: false)
        case .photos(let id): "photos " + id
        }
        return SHA256.hash(data: Data([String(version), identity, item.version, edits ?? ""].joined(separator: "|").utf8)).map { String(format: "%02x", $0) }.joined()
    }

    public func read(_ key: String) -> ThumbnailPicture? {
        let url = place(key)
        guard let data = try? Data(contentsOf: url), let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil), let picture = ThumbnailReader.picture(image, isDraft: false) else { return nil }
        queue.async {
            // The oldest go first, and this one is in use. Once a day is enough to know.
            var url = url, values = URLResourceValues()
            guard let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, date.timeIntervalSinceNow < -86_400 else { return }
            values.contentModificationDate = .now
            try? url.setResourceValues(values)
        }
        return picture
    }

    /// In the background. It isn't a loss if that fails.
    public func write(_ picture: ThumbnailPicture, _ key: String) {
        queue.async { [self] in
            guard let data = Self.jpeg(picture) else { return }
            let url = place(key)
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard (try? data.write(to: url, options: .atomic)) != nil else { return }
            let isTime = written.withLock { written in
                written += data.count
                guard written > 100_000_000 else { return false }
                written = 0
                return true
            }
            if isTime { removeOldest() }
        }
    }

    /// To be called at launch.
    public func trim() { queue.async { [self] in removeOldest() } }

    /// Waits for what has been asked for, for tests.
    func settle() { queue.sync {} }

    private func removeOldest() {
        let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey, .contentModificationDateKey, .isRegularFileKey]
        var all: [(url: URL, size: Int, date: Date)] = []
        for case let url as URL in FileManager.default.enumerator(at: folder, includingPropertiesForKeys: Array(keys)) ?? .init() {
            guard let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true else { continue }
            all.append((url, values.totalFileAllocatedSize ?? 0, values.contentModificationDate ?? .distantPast))
        }
        var size = all.reduce(0) { $0 + $1.size }
        guard size > limit else { return }
        // A little more than needed, so that it isn't needed again at once.
        for file in all.sorted(by: { $0.date < $1.date }) where size > limit / 10 * 9 {
            if (try? FileManager.default.removeItem(at: file.url)) != nil { size -= file.size }
        }
    }

    private func place(_ key: String) -> URL { folder.appending(path: "\(key.prefix(2))/\(key).jpg", directoryHint: .notDirectory) }

    private static func jpeg(_ picture: ThumbnailPicture) -> Data? {
        let surface = picture.surface
        surface.lock(options: .readOnly, seed: nil)
        defer { surface.unlock(options: .readOnly, seed: nil) }
        let data = NSMutableData()
        guard let canvas = CGContext(data: surface.baseAddress, width: surface.width, height: surface.height, bitsPerComponent: 8, bytesPerRow: surface.bytesPerRow,
                                     space: CGColorSpace(name: CGColorSpace.displayP3)!, bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
              let image = canvas.makeImage(), let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}
