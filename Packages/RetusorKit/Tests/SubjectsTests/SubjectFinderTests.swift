import CoreGraphics
import CoreVideo
import Edits
import Foundation
import ImageIO
import Testing
@testable import Subjects

@Suite struct SubjectFinderTests {
    private static let sample = URL(filePath: #filePath).appending(path: "../../../../../Samples/iphonexs-bayer.dng").standardizedFileURL

    /// What Vision hands over: one number for each pixel.
    private func buffer(_ size: PixelSize, _ weight: (Int, Int) -> Float) -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, size.width, size.height, kCVPixelFormatType_OneComponent32Float, nil, &buffer)
        CVPixelBufferLockBaseAddress(buffer!, [])
        let start = CVPixelBufferGetBaseAddress(buffer!)!, rowBytes = CVPixelBufferGetBytesPerRow(buffer!)
        for y in 0..<size.height { for x in 0..<size.width { start.storeBytes(of: weight(x, y), toByteOffset: y * rowBytes + x * 4, as: Float.self) } }
        CVPixelBufferUnlockBaseAddress(buffer!, [])
        return buffer!
    }

    private func gradient() -> CGImage {
        let context = CGContext(data: nil, width: 800, height: 600, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        let colors = [CGColor(red: 0.5, green: 0.6, blue: 0.7, alpha: 1), CGColor(red: 0.6, green: 0.7, blue: 0.8, alpha: 1)] as CFArray
        context.drawLinearGradient(CGGradient(colorsSpace: nil, colors: colors, locations: nil)!, start: .zero, end: CGPoint(x: 0, y: 600), options: [])
        return context.makeImage()!
    }

    @Test func nothingInAPlainPicture() async throws {
        let finder = SubjectFinder(), picture = gradient()
        #expect(try await finder.subjects(in: picture).isEmpty)
        #expect(try await finder.people(in: picture).isEmpty)
    }

    /// Bounds in units, of which the long side has 10,000, from the top left.
    @Test func masksAreInThePhotosPlace() throws {
        let buffer = buffer(PixelSize(width: 600, height: 800)) { x, y in (60..<180).contains(x) && (80..<400).contains(y) ? 1 : 0 }
        let found = try #require(SubjectFinder.found(buffer, kind: .person(2), id: 2)), weights = try #require(found.mask.weights())
        #expect(found.id == 2 && found.mask.kind == .person(2) && found.mask.size == PixelSize(width: 600, height: 800))
        #expect(abs(found.bounds.minX - 750) < 15 && abs(found.bounds.minY - 1000) < 15 && abs(found.bounds.maxX - 2250) < 15 && abs(found.bounds.maxY - 5000) < 15, "\(found.bounds)")
        #expect(weights[200 * 600 + 100] == 255 && weights[200 * 600 + 500] == 0 && weights[700 * 600 + 100] == 0)
        // A trace isn't a subject.
        #expect(SubjectFinder.found(self.buffer(PixelSize(width: 60, height: 80)) { _, _ in 0.2 }, kind: .subject, id: 0) == nil)
    }

    @Test func halvesStayHalves() throws {
        let found = try #require(SubjectFinder.found(buffer(PixelSize(width: 64, height: 64)) { x, _ in x < 32 ? 0.5 : 1 }, kind: .subject, id: 0)), weights = try #require(found.mask.weights())
        #expect((127...128).contains(weights[32 * 64 + 10]) && weights[32 * 64 + 50] == 255)
    }

    @Test func keptAt1536() throws {
        let found = try #require(SubjectFinder.found(buffer(PixelSize(width: 4032, height: 3024)) { x, y in x < 2016 ? 1 : 0 }, kind: .subject, id: 0)), weights = try #require(found.mask.weights())
        #expect(found.mask.size == PixelSize(width: 1536, height: 1152))
        #expect(weights[600 * 1536 + 760] == 255 && weights[600 * 1536 + 776] == 0 && abs(found.bounds.width - 5000) < 10)
    }

    @Test(.enabled(if: FileManager.default.fileExists(atPath: sample.path(percentEncoded: false)), "Run scripts/fetch-samples.sh first."))
    func theSampleHasItsSubject() async throws {
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 2048, kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary
        let picture = try #require(CGImageSourceCreateWithURL(Self.sample as CFURL, nil).flatMap { CGImageSourceCreateThumbnailAtIndex($0, 0, options) })
        let found = try await SubjectFinder().subjects(in: picture), one = try #require(found.first), weights = try #require(one.mask.weights())
        let share = Double(weights.reduce(0) { $0 + Int($1) }) / Double(weights.count * 255)
        #expect(found.count == 1 && one.mask.kind == .subject && (0.4...0.75).contains(share), "\(share)")
        #expect(max(one.mask.size.width, one.mask.size.height) == 1536)
        #expect(try await SubjectFinder().subjects(in: picture).first?.mask == one.mask)
        #expect(try await SubjectFinder().people(in: picture).isEmpty)
    }

    @Test func canceledItStops() async throws {
        let picture = gradient(), task = Task {
            while !Task.isCancelled { await Task.yield() }
            return try await SubjectFinder().subjects(in: picture)
        }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    /// Counted from the left, however Vision lists them.
    @Test func peopleGoFromLeftToRight() throws {
        func person(_ x: Int) -> CVPixelBuffer { buffer(PixelSize(width: 100, height: 50)) { u, _ in (x..<x + 10).contains(u) ? 1 : 0 } }
        let people = SubjectFinder.people([person(70), person(10), buffer(PixelSize(width: 100, height: 50)) { _, _ in 0 }, person(40)])
        #expect(people.map(\.mask.kind) == [.person(0), .person(1), .person(2)] && people.map(\.id) == [0, 1, 2])
        #expect(people.map(\.bounds.minX) == people.map(\.bounds.minX).sorted() && Set(people.map(\.bounds.minX)).count == 3)
    }
}
