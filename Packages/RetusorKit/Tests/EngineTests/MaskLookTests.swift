import CoreGraphics
import Edits
import Foundation
import Metal
import TestSupport
import Testing
import simd
@testable import Engine

@Suite struct MaskLookTests {
    enum Kind: CaseIterable { case sdr, hdr, raw }

    private static let size = PixelSize(width: 320, height: 240)
    private static let sources = sources(size), small = sources(PixelSize(width: 80, height: 60))

    private static func sources(_ size: PixelSize) -> [Kind: SourceImage] {
        func pixel(_ x: Int, _ y: Int, _ top: Float) -> SIMD4<Float> {
            let u = Float(x) / Float(size.width - 1), v = Float(y) / Float(size.height - 1), n = TestImages.noise(x, y)
            // From black at the top to bright.
            let top = top * (0.002 + 0.998 * v * v)
            return SIMD4(top * u * (0.6 + 0.4 * n), top * v * (0.7 + 0.3 * sin(u * 30)), top * (1 - u) * (0.5 + 0.5 * n), 1)
        }
        return [.sdr: TestImages.source(size) { pixel($0, $1, 1) },
                .hdr: TestImages.source(size, headroom: 4, gain: { x, y in x > size.width * 5 / 8 ? 1 : Float(y) / Float(size.height - 1) }) { pixel($0, $1, 1) },
                .raw: TestImages.source(size, encoding: .sceneNeutral, headroom: 4, asShot: WhitePoint(temperature: 4300, tint: 8)) { pixel($0, $1, 3) }]
    }

    private func picture(_ kind: Kind, _ settings: EditSettings, isSmall: Bool = false, overlay: Overlay? = nil) async throws -> PixelBuffer {
        try await picture((isSmall ? Self.small : Self.sources)[kind]!, settings, peak: kind == .hdr ? 4 : 1, overlay: overlay)
    }

    private func picture(_ source: SourceImage, _ settings: EditSettings, peak: Double = 1, overlay: Overlay? = nil) async throws -> PixelBuffer {
        var settings = settings
        if peak > 1 { settings.hdr = true }
        var request = RenderRequest(settings: settings, region: CGRect(origin: .zero, size: source.size.cgSize), scale: 1, overlay: overlay)
        request.peak = peak
        request.caching = .none
        return try await Shared.renderer.render(request, source: source).read()
    }

    /// How far apart two pictures are, where brighter than white it's by their light.
    private func difference(_ a: PixelBuffer, _ b: PixelBuffer) -> Float {
        zip(a.values, b.values).reduce(0) { max($0, (abs($1.0 - $1.1) / simd_max($1.1, SIMD4(repeating: 1))).max()) }
    }

    /// Everything, which is what's left of nothing.
    private func over(_ id: Int = 1, _ change: (inout MaskChanges) -> Void) -> Mask {
        var mask = mask(id, strokes: [], change)
        mask.isInverted = true
        return mask
    }

    /// Full on the left, gone from the middle on.
    private func left(_ id: Int = 1, _ change: (inout MaskChanges) -> Void) -> Mask {
        mask(id, .linear(MaskLine(full: CGPoint(x: 2000, y: 0), none: CGPoint(x: 5000, y: 0))), change)
    }

    nonisolated(unsafe) private static let sliders: [(name: String, path: WritableKeyPath<MaskChanges, Double>, most: Double)] = [
        ("exposure", \.exposure, 5), ("contrast", \.contrast, 100), ("highlights", \.highlights, 100), ("shadows", \.shadows, 100), ("whites", \.whites, 100), ("blacks", \.blacks, 100),
        ("temperature", \.temperature, 100), ("tint", \.tint, 100), ("vibrance", \.vibrance, 100), ("saturation", \.saturation, 100), ("texture", \.texture, 100), ("clarity", \.clarity, 100),
        ("dehaze", \.dehaze, 100), ("sharpness", \.sharpness, 100),
    ]

    /// The same with the photo's own sliders.
    private func global(_ changes: MaskChanges) -> EditSettings {
        settings {
            $0.light.exposure = changes.exposure
            $0.light.contrast = changes.contrast
            $0.light.highlights = changes.highlights
            $0.light.shadows = changes.shadows
            $0.light.whites = changes.whites
            $0.light.blacks = changes.blacks
            if changes.temperature != 0 || changes.tint != 0 { $0.color.whiteBalance = .relative(temperature: changes.temperature, tint: changes.tint) }
            $0.color.vibrance = changes.vibrance
            $0.color.saturation = changes.saturation
            $0.effects.texture = changes.texture
            $0.effects.clarity = changes.clarity
            $0.effects.dehaze = changes.dehaze
            $0.detail.sharpenAmount = max(0, changes.sharpness)
        }
    }

    private let busy = settings {
        $0.light.exposure = 0.4
        $0.light.shadows = 30
        $0.color.whiteBalance = .relative(temperature: 20, tint: 10)
        $0.color.vibrance = 30
        $0.effects.clarity = 20
        $0.effects.dehaze = 20
        $0.effects.vignetteAmount = -30
    }

    @Test(arguments: Kind.allCases) func outsideNothingChanges(_ kind: Kind) async throws {
        for (name, look) in [("plain", EditSettings()), ("busy", busy)] {
            let before = try await picture(kind, look)
            for slider in Self.sliders {
                var masked = look
                masked.masks.masks = [left { $0[keyPath: slider.path] = 0.8 * slider.most }]
                let after = try await picture(kind, masked)
                var changed = 0, off = 0
                for y in 0..<240 {
                    for x in 0..<160 where before[x, y] != after[x, y] { changed += 1 }
                    for x in 160..<320 where before[x, y] != after[x, y] { off += 1 }
                }
                #expect(changed > 1000 && off == 0, "\(slider.name) on \(name): \(changed) inside, \(off) outside")
            }
        }
    }

    @Test(arguments: Kind.allCases) func aMaskOverEverythingIsTheGlobalSlider(_ kind: Kind) async throws {
        for slider in Self.sliders { for part in [0.8, -0.6] where slider.name != "sharpness" || part > 0 {
            var changes = MaskChanges()
            changes[keyPath: slider.path] = part * slider.most * (slider.name == "exposure" ? 0.4 : 1)
            let one = try await picture(kind, settings { $0.masks.masks = [over { $0 = changes }] }), other = try await picture(kind, global(changes))
            let limit: Float = ["temperature", "tint"].contains(slider.name) ? 0.004 : 0.002
            #expect(difference(one, other) < limit, "\(slider.name) \(part): \(difference(one, other))")
        } }
        var all = MaskChanges()
        for (number, slider) in Self.sliders.enumerated() { all[keyPath: slider.path] = [0.3, -0.4, 0.5][number % 3] * slider.most * (number == 0 ? 0.4 : 1) }
        all.sharpness = 50
        #expect(difference(try await picture(kind, settings { $0.masks.masks = [over { $0 = all }] }), try await picture(kind, global(all))) < 0.004)
    }

    @Test func halfAWeightIsBetween() async throws {
        let half = FoundMask(kind: .subject, size: PixelSize(width: 8, height: 8), weights: [UInt8](repeating: 128, count: 64))!
        let gray = TestImages.source(PixelSize(width: 32, height: 32)) { _, _ in TestImages.gray(0.18) }
        let result = try await picture(gray, settings { $0.masks.masks = [mask(1, .found(half)) { $0.exposure = 2 }] })[16, 16]
        let one = try await picture(gray, settings { $0.light.exposure = 1 })[16, 16]
        #expect(abs(log2(result.y / one.y)) < 0.02)
    }

    @Test func theSumStaysInItsRange() async throws {
        let more = try await picture(.hdr, settings { $0.light.highlights = -80; $0.masks.masks = [over { $0.highlights = -80 }] })
        #expect(difference(more, try await picture(.hdr, settings { $0.light.highlights = -100 })) < 0.002)
        for kind in Kind.allCases { for slider in Self.sliders { for value in [-slider.most, slider.most] {
            // The photo's own sharpening goes to 150.
            let one = slider.name == "sharpness" && value > 0 ? try await picture(kind, settings { $0.detail.sharpenAmount = 150 }, isSmall: true)
                : try await picture(kind, settings { $0.masks.masks = [over { $0[keyPath: slider.path] = value }] }, isSmall: true)
            #expect(one.values.allSatisfy { $0.min() >= 0 && $0.max().isFinite })
            for count in [2, 8] {
                let many = try await picture(kind, settings { $0.masks.masks = (1...count).map { over($0) { $0[keyPath: slider.path] = value } } }, isSmall: true)
                #expect(difference(many, one) < 0.002, "\(count) of \(slider.name) at \(value) on \(kind)")
            }
        } } }
    }

    /// Sharpness taken away takes from the photo's, and never blurs.
    @Test func lessSharpnessOnlyTakesAway() async throws {
        let plain = try await picture(.sdr, EditSettings()), less = over { $0.sharpness = -100 }
        #expect(difference(try await picture(.sdr, settings { $0.masks.masks = [less] }), plain) == 0)
        #expect(difference(try await picture(.sdr, settings { $0.detail.sharpenAmount = 80; $0.masks.masks = [less] }), plain) < 0.001)
        let half = try await picture(.sdr, settings { $0.detail.sharpenAmount = 80; $0.masks.masks = [over { $0.sharpness = -40 }] })
        #expect(difference(half, try await picture(.sdr, settings { $0.detail.sharpenAmount = 40 })) < 0.002)
    }

    /// The numbers that are worked out for each pixel are those the whole photo goes by.
    @Test func theShaderCountsAsSwiftDoes() throws {
        let shaders = URL(filePath: #filePath).appending(path: "../../../Sources/Engine/Shaders").standardizedFileURL
        let headers = try ["Common.h", "Tones.h", "MaskedTone.h"].map { try String(contentsOf: shaders.appending(path: $0), encoding: .utf8) }.joined(separator: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false).filter { !$0.hasPrefix("#include \"") && !$0.hasPrefix("#pragma once") }.joined(separator: "\n")
        let library = try TestGPU.device.makeLibrary(source: headers + """

        kernel void counted(constant Masked &m [[buffer(0)]], device float2 *result [[buffer(1)]], uint index [[thread_position_in_grid]]) {
            ToneUniforms t = {};
            takeLight(t, held(float4x4(0), m), m);
            result[index] = float2(t.gainWeight, brightestWhite(t, m));
        }
        """, options: nil)
        let pipeline = try TestGPU.device.makeComputePipelineState(function: library.makeFunction(name: "counted")!), queue = TestGPU.device.makeCommandQueue()!
        let result = TestGPU.device.makeBuffer(length: 8, options: .storageModeShared)!
        for number in 0..<200 {
            func random(_ seed: Int) -> Double { Double(TestImages.noise(number, seed)) * 2 - 1 }
            let kind = Kind.allCases[number % 3], source = Self.sources[kind]!
            var look = settings { $0.light.exposure = 3 * random(1); $0.light.contrast = 100 * random(2); $0.light.highlights = 100 * random(3); $0.light.shadows = 100 * random(4)
                $0.light.whites = 100 * random(5); $0.light.blacks = 100 * random(6) }
            look.hdr = random(7) > 0
            var request = RenderRequest(settings: look, region: CGRect(x: 0, y: 0, width: 10, height: 10), scale: 1)
            request.peak = 1 + 4 * abs(random(8))
            let plan = try RenderPlan(request, source: source), commands = queue.makeCommandBuffer()!, encoder = commands.makeComputeCommandEncoder()!
            encoder.setComputePipelineState(pipeline)
            withUnsafeBytes(of: MaskedTone.Uniforms(plan)) { encoder.setBytes($0.baseAddress!, length: MemoryLayout<MaskedTone.Uniforms>.stride, index: 0) }
            encoder.setBuffer(result, offset: 0, index: 1)
            encoder.dispatchThreads(MTLSize(width: 1, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 1, height: 1, depth: 1))
            encoder.endEncoding()
            commands.commit()
            commands.waitUntilCompleted()
            let counted = result.contents().load(as: SIMD2<Float>.self)
            let share = ToneCurves.gainWeight(look.light, source: source, peak: plan.peak), white = ToneCurves.brightestWhite(look.light, source: source, peak: plan.peak)
            #expect(abs(Double(counted.x) - share) < 0.001 && abs(Double(counted.y) / white - 1) < 0.001, "\(kind) \(number): \(counted), \(share) \(white)")
        }
    }

    /// Without a film the light is developed after them.
    @Test(arguments: Kind.allCases) func grainAndHalationKeepTheLight(_ kind: Kind) async throws {
        for emulsion in 0..<3 { for stops in [2.0, -2] {
            let look = settings { $0.grain.isOn = emulsion != 1; $0.halation.isOn = emulsion != 0 }
            var masked = look, plain = look
            masked.masks.masks = [over { $0.exposure = stops; $0.highlights = -50 }]
            (plain.light.exposure, plain.light.highlights) = (stops, -50)
            let one = try await picture(kind, masked), other = try await picture(kind, plain)
            #expect(difference(one, other) < 0.004, "\(emulsion) \(stops): \(difference(one, other))")
        } }
    }

    @Test func masksAddUp() async throws {
        let one = left(1) { $0.exposure = 1.3; $0.saturation = 40; $0.temperature = 30 }
        let other = mask(2, .radial(MaskEllipse(center: CGPoint(x: 4000, y: 3000), radii: CGSize(width: 3000, height: 2000), angle: 20, feather: 60))) { $0.exposure = -0.7; $0.clarity = 50; $0.tint = -30 }
        let third = over(3) { $0.shadows = 33 }
        let first = try await picture(.hdr, settings { $0.masks.masks = [one, other, third] })
        #expect(try await picture(.hdr, settings { $0.masks.masks = [third, one, other] }).values == first.values)
    }

    @Test func aBrightMaskDoesntDarkenTheRest() async throws {
        let white = TestImages.source(Self.size) { x, _ in TestImages.gray(x > 250 ? 1 : 0.2) }
        let result = try await picture(white, settings { $0.masks.masks = [left { $0.exposure = 4 }] }), plain = try await picture(white, EditSettings())
        #expect(result[300, 100].y == 1 && result[200, 100] == plain[200, 100])
        #expect(result[20, 100].y > 0.8)
    }

    @Test func lightComesBackFromTheGainMap() async throws {
        let lamps = TestImages.source(Self.size, headroom: 4, gain: { _, y in y < 120 ? 1 : 2 }) { _, _ in TestImages.gray(1) }
        let plain = try await picture(lamps, EditSettings()), result = try await picture(lamps, settings { $0.masks.masks = [left { $0.highlights = -100 }] })
        #expect(plain[20, 40] == plain[20, 200] && result[20, 200].y - result[20, 40].y >= 0.05)
        #expect((160..<320).allSatisfy { result[$0, 40] == plain[$0, 40] && result[$0, 200] == plain[$0, 200] })
    }

    @Test(arguments: Kind.allCases) func masksActBeforeFilm(_ kind: Kind) async throws {
        let look = settings { $0.film.isOn = true }
        var masked = look, plain = look
        masked.masks.masks = [over { $0.exposure = 0.8; $0.contrast = 30; $0.saturation = -30 }]
        (plain.light.exposure, plain.light.contrast, plain.color.saturation) = (0.8, 30, -30)
        #expect(difference(try await picture(kind, masked), try await picture(kind, plain)) < 0.004)
    }

    @Test func theOverlayShowsTheMask() async throws {
        let red = SIMD3<Float>(0.6274, 0.0691, 0.0164)
        var look = busy
        look.masks.masks = [left { $0.exposure = 1 }, mask(2, .linear(MaskLine(full: CGPoint(x: 8000, y: 0), none: CGPoint(x: 5000, y: 0)))) { _ in }]
        look.masks.masks[1].isOn = false
        let plain = try await picture(.sdr, look)
        for (id, full, none) in [(1, 20, 300), (2, 300, 20)] {
            let shown = try await picture(.sdr, look, overlay: .mask(id))
            for y in stride(from: 0, to: 240, by: 7) {
                let before = plain[full, y], after = shown[full, y]
                #expect(simd_distance(SIMD3(after.x, after.y, after.z), (SIMD3(before.x, before.y, before.z) + red) / 2) < 0.002)
                #expect(simd_distance(shown[none, y], plain[none, y]) < 0.001)
            }
        }
        // One that isn't there shows nothing.
        #expect(try await picture(.sdr, look, overlay: .mask(7)).values == plain.values)
    }

    /// The small balances in between are those of the sliders in between.
    @Test func shiftsBetweenTheTablesPoints() async throws {
        for (temperature, tint) in [(33.0, -47.0), (-91, 88), (97, 99), (-3, 1)] { for kind in Kind.allCases {
            let one = try await picture(kind, settings { $0.masks.masks = [over { $0.temperature = temperature; $0.tint = tint }] })
            let other = try await picture(kind, settings { $0.color.whiteBalance = .relative(temperature: temperature, tint: tint) })
            #expect(difference(one, other) < 0.004, "\(temperature) \(tint) \(kind): \(difference(one, other))")
        } }
    }
}
