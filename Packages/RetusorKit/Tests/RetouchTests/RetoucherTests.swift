import CoreGraphics
import Edits
import Foundation
import TestSupport
import Testing
import os
@testable import Engine
@testable import Retouch

private let size = PixelSize(width: 401, height: 301)

/// Soft waves and noise, so that there's something to copy everywhere.
private func photo(_ size: PixelSize = size, gain: Bool = false) -> SourceImage {
    TestImages.source(size, headroom: gain ? 4 : 1, gain: gain ? { x, _ in Float(x) / Float(size.width) } : nil) { x, y in
        let wave = 0.4 + 0.2 * sin(Float(x) / 17) * cos(Float(y) / 11) + 0.1 * TestImages.noise(x, y)
        return SIMD4(wave, wave * 0.9, 0.3 + 0.3 * Float(y) / Float(size.height), 1)
    }
}
private func stroke(_ id: Int, _ x: Double, _ y: Double, _ diameter: Double = 20) -> RetouchStroke { RetouchStroke(id: id, points: [CGPoint(x: x, y: y)], diameter: diameter, hardness: 75) }
private func whole(_ image: SourceImage) -> [SIMD4<Float16>] { Healing.read(image.color, PixelBox(x0: 0, y0: 0, x1: image.size.width, y1: image.size.height)) }

@Suite struct RetoucherTests {
    private let retoucher = try! Retoucher(device: TestGPU.device)

    @Test func onlyTheStrokesPixelsChange() async throws {
        let photo = photo(), before = whole(photo), spot = stroke(1, 100, 80), box = StrokeCoverage.box(spot, in: size)
        let result = try await retoucher.retouched(photo, [spot]), after = result.source
        #expect(after.id != photo.id && after.photo == photo.id && after.untouched === photo && whole(photo) == before)
        #expect(result.strokes == [spot] && result.strokes[0].sources?.pieces.count == 1)
        let pixels = whole(after)
        #expect(pixels != before)
        for (index, pixel) in pixels.enumerated() where pixel != before[index] {
            #expect(PixelBox(x0: index % size.width, y0: index / size.width, x1: index % size.width + 1, y1: index / size.width + 1).meets(box))
        }
    }

    @Test func nothingIsWorkedOutTwice() async throws {
        let photo = photo(), a = stroke(1, 100, 80), b = stroke(2, 300, 200), c = stroke(3, 300, 60)
        let first = try await retoucher.retouched(photo, [a, b, c])
        #expect(await retoucher.counts.healed == 3)
        // Asked with sources or without.
        let fewer = try await retoucher.retouched(photo, Array(first.strokes.prefix(2))), again = try await retoucher.retouched(photo, [a, b, c])
        #expect(await retoucher.counts.healed == 3)
        #expect(await retoucher.counts.searched == 3)
        #expect(whole(first.source) == whole(again.source) && whole(fewer.source) != whole(first.source))
        #expect(again.strokes.map(\.sources) == first.strokes.map(\.sources))
        // Still held, it's the same one, so what was drawn from it holds as well.
        #expect(try await retoucher.retouched(photo, first.strokes).source === again.source)
        #expect(try await retoucher.retouched(photo, []).source === photo)
    }

    /// The second looks at what the first one left, the third at neither.
    @Test func aStrokeTakenAwayIsMissedOnlyByThoseThatSawIt() async throws {
        let photo = photo(), all = try await retoucher.retouched(photo, [stroke(1, 118, 80), stroke(2, 100, 80), stroke(3, 300, 200)]).strokes
        let without = try await retoucher.retouched(photo, Array(all.dropFirst())).source
        #expect(await retoucher.counts.healed == 4)
        #expect(await retoucher.counts.searched == 3)
        #expect(try await whole(Retoucher(device: TestGPU.device).retouched(photo, Array(all.dropFirst())).source) == whole(without))
    }

    @Test func knownSourcesAreNotLookedForAgain() async throws {
        let photo = photo(gain: true), first = try await retoucher.retouched(photo, [stroke(1, 118, 80), stroke(2, 100, 80, 30), stroke(3, 300, 200, 60)]), other = try Retoucher(device: TestGPU.device)
        let again = try await other.retouched(photo, first.strokes)
        #expect(await other.counts.searched == 0)
        #expect(await other.counts.healed == 3)
        #expect(whole(again.source) == whole(first.source))
        #expect(again.source.gain !== photo.gain && again.source.headroom == 4)
    }

    /// A spot must not be copied back from under a stroke that lies outside the ring.
    @Test func aSpotIsNotCopiedBackFromUnderAnotherStroke() async throws {
        var noise = Noise(4)
        let places = [200, 250, 300, 350, 400] as [Double]
        let photo = TestImages.source(PixelSize(width: 700, height: 500), encoding: .sceneNeutral) { x, y in
            if places.contains(where: { hypot(Double(x) + 0.5 - $0, Double(y) + 0.5 - 300) < 20 }) { return SIMD4(3, 0, 3, 1) }
            let value: Float = (y < 300 ? 0.5 : 0.12) + noise.next(-0.004, 0.004)
            return SIMD4(value, value, value, 1)
        }
        // Neither whole nor a little to the side: a dot has 1,250 pixels. A brush that touches the next one may keep a line of its edge.
        for diameter in [50.0, 52, 54, 56, 58, 60, 64] {
            let healed = whole(try await retoucher.retouched(photo, places.enumerated().map { stroke($0.offset + 1, $0.element, 300, diameter) }).source)
            #expect(healed.count { $0.x > 0.6 || $0.y < 0.08 } < 30, "\(diameter)")
        }
    }

    @Test func twoWhoAskAtOnceShareTheWork() async throws {
        await retoucher.hold { _ in try await Task.sleep(for: .milliseconds(50)) }
        let photo = photo(), strokes = [stroke(1, 100, 80), stroke(2, 300, 200)]
        async let one = retoucher.retouched(photo, strokes).source, two = retoucher.retouched(photo, strokes).source
        #expect(try await whole(one) == whole(two))
        #expect(await retoucher.counts.healed == 2)
        #expect(await retoucher.counts.versions == 1)
    }

    @Test func takesNoLongerThanItMay() async throws {
        await retoucher.hold { _ in try await Task.sleep(for: .milliseconds(60)) }
        let photo = photo(), strokes = (0..<5).map { stroke($0 + 1, 60 + Double($0) * 60, 80) }
        let some = try await retoucher.retouched(photo, strokes, within: .milliseconds(90)).strokes.count
        #expect((1..<5).contains(some))
        #expect(try await retoucher.retouched(photo, strokes, within: .zero).strokes.count == some + 1)
        #expect(try await retoucher.retouched(photo, strokes).strokes.count == 5)
    }

    /// A photo that's being opened can't wait for a stroke that takes long. What was begun goes on, for whoever asks next.
    @Test func aSlowStrokeIsNotWaitedFor() async throws {
        await retoucher.hold { stroke in if stroke.id == 2 { try await Task.sleep(for: .milliseconds(1200)) } }
        let photo = photo(), strokes = [stroke(1, 100, 80), stroke(2, 300, 200)]
        _ = try await retoucher.retouched(photo, [strokes[0]])
        let start = ContinuousClock.now, some = try await retoucher.retouched(photo, strokes, within: .milliseconds(100), waitsForOne: false)
        #expect(ContinuousClock.now - start < .milliseconds(1000) && some.strokes == [strokes[0]] && some.source !== photo)
        #expect(try await retoucher.retouched(photo, strokes).strokes.count == 2)
        #expect(await retoucher.counts.searched == 2)
    }

    /// Nobody wants it anymore: the wait ends at once, and soon the work does too.
    @Test func whoeverIsCancelledWaitsNoLonger() async throws {
        let stopped = OSAllocatedUnfairLock(initialState: false)
        await retoucher.hold { _ in do { try await Task.sleep(for: .seconds(20)) } catch { stopped.withLock { $0 = true }; throw error } }
        let photo = photo(), one = stroke(1, 100, 80), waiting = Task { try await retoucher.retouched(photo, [one]) }
        try await Task.sleep(for: .milliseconds(50))
        let start = ContinuousClock.now
        waiting.cancel()
        await #expect(throws: CancellationError.self) { _ = try await waiting.value }
        // The work itself would take twenty seconds.
        #expect(ContinuousClock.now - start < .seconds(2))
        try await Task.sleep(for: .milliseconds(900))
        #expect(stopped.withLock { $0 })
        await retoucher.hold(nil)
        #expect(try await retoucher.retouched(photo, [one]).strokes.count == 1)
    }

    /// Those that don't meet are repeated at the same time.
    @Test func sideBySideIsTheSameAsInOrder() async throws {
        let large = PixelSize(width: 1600, height: 1200), photo = photo(large), strokes = (0..<50).map { stroke($0 + 1, 80 + Double($0 % 10) * 155, 120 + Double($0 / 10) * 230, 20 + Double($0 % 7) * 9) }
        let known = try await retoucher.retouched(photo, strokes), many = try Retoucher(device: TestGPU.device)
        var done: [(stroke: RetouchStroke, patch: HealedPatch)] = [], pixels = whole(photo)
        for stroke in known.strokes {
            let patch = try #require(try Healing.heal(stroke, in: photo, below: done)).patch
            done.append((stroke, patch))
            patch.put(into: &pixels, width: large.width)
        }
        #expect(try await whole(many.retouched(photo, known.strokes).source) == pixels)
    }

    @Test func aStrokeWithNothingToCopyLeavesThePhoto() async throws {
        let photo = photo(), result = try await retoucher.retouched(photo, [stroke(1, 200, 150, 1500)])
        #expect(result.source === photo && result.strokes[0].sources?.pieces.isEmpty == true)
        // It isn't looked for again, and the next one is laid.
        let next = try await retoucher.retouched(photo, result.strokes + [stroke(2, 100, 80)])
        #expect(await retoucher.counts.searched == 2)
        #expect(next.source !== photo && next.strokes.count == 2)
    }

    @Test func aFailureIsNotKept() async throws {
        struct Broken: Error {}
        let photo = photo()
        await retoucher.hold { _ in throw Broken() }
        await #expect(throws: Broken.self) { _ = try await retoucher.retouched(photo, [stroke(1, 100, 80)]) }
        await retoucher.hold(nil)
        #expect(try await retoucher.retouched(photo, [stroke(1, 100, 80)]).source !== photo)
    }

    @Test func whatIsKeptGoesWithThePhoto() async throws {
        var first: SourceImage? = photo()
        _ = try await retoucher.retouched(first!, [stroke(1, 100, 80)])
        let other = photo()
        _ = try await retoucher.retouched(other, [stroke(1, 100, 80)])
        #expect(await retoucher.photos == 2)
        first = nil
        // Not only once another photo has strokes.
        _ = try await retoucher.retouched(photo(), [])
        #expect(await retoucher.photos == 1)
    }

    /// As if the photo had been decoded without the spot: also what's worked out from all of it.
    @Test func looksLikeAPhotoThatHadThosePixels() async throws {
        let renderer = try Renderer(device: TestGPU.device), photo = photo(), healed = try await retoucher.retouched(photo, [stroke(1, 100, 80, 60), stroke(2, 300, 200, 45)]).source
        let numbers = whole(healed).flatMap { [$0.x, $0.y, $0.z, $0.w] }, born = try SourceImage(device: TestGPU.device, size: size, pixels: numbers, encoding: .display)
        var settings = EditSettings()
        (settings.effects.clarity, settings.light.shadows, settings.detail.noiseLuminance, settings.geometry.vertical) = (40, 50, 40, 10)
        for scale in [1, 0.4] { #expect(try await renderer.whole(healed, settings, scale: scale).difference(from: renderer.whole(born, settings, scale: scale)) == 0) }
    }

    /// It's measured on the busiest parts of the photo, and those may be painted over.
    @Test func theLensCorrectionStaysAsItWas() async throws {
        let large = PixelSize(width: 900, height: 700)
        let photo = TestImages.source(large) { x, y in
            // Red is drawn a little larger than green.
            func tone(_ x: Float, _ y: Float) -> Float { 0.4 + 0.3 * sin(x / 3.1) * sin(y / 2.7) }
            let cx = Float(x) - 450, cy = Float(y) - 350
            return SIMD4(tone(cx * 0.998, cy * 0.998), tone(cx, cy), tone(cx, cy), 1)
        }
        let strokes = (0..<12).map { stroke($0 + 1, 60 + Double($0 % 6) * 150, $0 < 6 ? 60 : 640, 90) }, healed = try await retoucher.retouched(photo, strokes).source
        var settings = EditSettings()
        settings.optics.removeChromaticAberration = true
        let fresh = try Renderer(device: TestGPU.device), used = try Renderer(device: TestGPU.device)
        #expect(ChromaticAberration.measure(healed) != ChromaticAberration.measure(photo))
        _ = try await used.whole(photo, settings)
        #expect(try await fresh.whole(healed, settings).difference(from: used.whole(healed, settings)) == 0)
    }
}
