import CoreGraphics
import Edits
import Foundation
import Testing

@Suite struct EditCopyTests {
    private static let wide = PixelSize(width: 4032, height: 3024), tall = PixelSize(width: 3024, height: 4032), panorama = PixelSize(width: 6000, height: 2000)

    private static let half = FoundMask(kind: .subject, size: PixelSize(width: 8, height: 6), weights: (0..<48).map { $0 % 8 < 4 ? 255 : 0 })!

    private var everything: EditSettings {
        var s = EditSettings()
        s.light.exposure = 1; s.hdr = false; s.color.whiteBalance = .relative(temperature: 20, tint: 5); s.color.vibrance = 30; s.curve.lights = 10; s.mixer.hue[2] = 5
        s.grading.balance = 9; s.grading.shadows.saturation = 20; s.effects.clarity = 11; s.detail.sharpenAmount = 40; s.optics.distortion = 3
        s.film.isOn = true; s.film.film = "fuji-velvia-50"; s.halation.isOn = true; s.halation.scatter = 12; s.grain.isOn = true; s.grain.crystalSize = 2; s.geometry.angle = 2
        s.retouch.strokes = [RetouchStroke(id: 3, points: [CGPoint(x: 100, y: 200), CGPoint(x: 300, y: 200)], diameter: 60, hardness: 70, sources: RetouchSources(side: 0, pieces: [.init(index: 0, dx: 90, dy: 4)]))]
        s.masks.masks = [Mask(id: 1, shape: .linear(MaskLine(full: .zero, none: CGPoint(x: 0, y: 3000))))]
        s.cutout = Self.half
        return s
    }

    @Test func everyGroupIsTakenAndNothingElse() {
        for group in EditGroup.allCases {
            var taken = EditSettings()
            taken.take(group, from: everything)
            #expect(taken.differences(from: EditSettings()) == [group] && group.isSame(in: taken, everything), "\(group)")
        }
        var all = EditSettings()
        for group in EditGroup.allCases { all.take(group, from: everything) }
        #expect(all == everything)
    }

    @Test func theUsualCopyLeavesTheCropAndTheRetouching() {
        var target = EditSettings()
        target.geometry.angle = -7; target.light.contrast = 50; target.film.isOn = true
        let pasted = EditCopy(everything, groups: EditGroup.usual).applied(to: target, isRaw: false)
        #expect(pasted.geometry.angle == -7 && pasted.retouch.strokes.isEmpty && pasted.masks.masks.isEmpty && pasted.light == everything.light && pasted.film == everything.film && pasted.hdr == false)
        // What's as taken in the first is as taken in the other too.
        let plain = EditCopy(EditSettings(), groups: EditGroup.usual).applied(to: pasted, isRaw: false)
        #expect(plain.differences(from: EditSettings()) == [.crop])
    }

    @Test func kelvinsStayAmongRawPhotos() {
        var raw = EditSettings()
        raw.color.whiteBalance = .kelvin(temperature: 4000, tint: 10)
        let shift = WhiteBalance.relative(temperature: -96, tint: 3), copy = EditCopy(raw, groups: [.whiteBalance], shift: shift)
        #expect(copy.applied(to: EditSettings(), isRaw: true).color.whiteBalance == raw.color.whiteBalance)
        #expect(copy.applied(to: EditSettings(), isRaw: false).color.whiteBalance == shift)
        var other = EditSettings()
        other.color.whiteBalance = .relative(temperature: 5, tint: 0)
        #expect(EditCopy(raw, groups: [.whiteBalance]).applied(to: other, isRaw: false) == other)
        #expect(EditCopy(other, groups: [.whiteBalance]).applied(to: raw, isRaw: true).color.whiteBalance == other.color.whiteBalance)
    }

    @Test func theFormatGoesWithWhatUsesIt() {
        var source = EditSettings()
        source.film.format = .medium67; source.grain.isOn = true; source.halation.isOn = true
        let grain = EditCopy(source, groups: [.grain])
        #expect(grain.applied(to: EditSettings(), isRaw: false).film.format == .medium67)
        var onFilm = EditSettings()
        onFilm.film.isOn = true; onFilm.film.format = .half
        #expect(grain.applied(to: onFilm, isRaw: false).film.format == .half && grain.applied(to: onFilm, isRaw: false).film.isOn)
        var halo = EditSettings()
        halo.halation.isOn = true; halo.film.format = .sheet; halo.halation.baseThickness = 190
        #expect(grain.applied(to: halo, isRaw: false).film.format == .sheet)
        // The base follows the format, unless it was chosen.
        #expect(EditCopy(source, groups: [.film]).applied(to: halo, isRaw: false).halation.baseThickness == 100)
        halo.halation.baseThickness = 150
        #expect(EditCopy(source, groups: [.film]).applied(to: halo, isRaw: false).halation.baseThickness == 150)
    }

    private func pixels(_ geometry: GeometrySettings, _ size: PixelSize) -> CGRect { GeometryTransform(geometry, distortion: 0, source: size).crop }

    @Test func aCropKeepsItsShape() {
        var square = GeometrySettings()
        square.aspect = .ratio(width: 1, height: 1)
        square.setCrop(CGRect(x: 100, y: 200, width: 1512, height: 1512), frame: Self.wide)
        for size in [Self.tall, Self.panorama] {
            let crop = pixels(square.moved(from: Self.wide, to: size), size)
            #expect(abs(crop.width / crop.height - 1) < 0.002, "\(crop)")
            // Half as wide as the largest square, as it was.
            #expect(abs(crop.width / Double(min(size.width, size.height)) - 0.5) < 0.001)
        }
        #expect(square.moved(from: Self.wide, to: PixelSize(width: 2016, height: 1512)) == square)
    }

    @Test func aWideCropOfAWidePhotoIsTallOnATallOne() {
        var wide = GeometrySettings()
        wide.aspect = .ratio(width: 16, height: 9)
        var crop = pixels(wide.moved(from: Self.wide, to: Self.tall), Self.tall)
        #expect(abs(crop.height / crop.width - 16.0 / 9) < 0.01 && abs(crop.height - 4032) < 1)
        wide.setCrop(CGRect(x: 0, y: 378, width: 4032, height: 2268), frame: Self.wide)
        crop = pixels(wide.moved(from: Self.wide, to: Self.tall), Self.tall)
        #expect(abs(crop.height / crop.width - 16.0 / 9) < 0.01 && abs(crop.height - 4032) < 1)
        // One that stood across the photo stands on the tall one as well.
        var portrait = GeometrySettings()
        portrait.aspect = .ratio(width: 4, height: 5)
        crop = pixels(portrait.moved(from: Self.wide, to: Self.tall), Self.tall)
        #expect(abs(crop.width / crop.height - 0.8) < 0.01)
    }

    @Test func undoingLeavesWhatCameLater() {
        var before = EditSettings(), pasted = before
        before.light.exposure = 0.5
        pasted = EditCopy(everything, groups: EditGroup.usual).applied(to: before, isRaw: false)
        #expect(pasted.undoing(from: before, to: pasted) == before)
        var later = pasted
        later.light.exposure = 2
        let back = later.undoing(from: before, to: pasted)
        #expect(back.light.exposure == 2 && !back.film.isOn && back.differences(from: before) == [.light])
        #expect(before.undoing(from: before, to: pasted) == before)
    }

    @Test func strokesGoOnlyToTheSameShape() throws {
        let copy = EditCopy(everything, groups: [.retouch], size: Self.wide), larger = PixelSize(width: 5712, height: 4284)
        var target = EditSettings()
        target.retouch.strokes = [RetouchStroke(id: 7, points: [CGPoint(x: 5, y: 5)], diameter: 10, hardness: 100)]
        let stroke = try #require(copy.applied(to: target, isRaw: false, size: larger).retouch.strokes.first)
        // Found anew on that photo, and told apart from the strokes that were there.
        #expect(stroke.id == 8 && stroke.sources == nil && stroke.hardness == 70 && stroke.diameter == 85)
        #expect(stroke.points == [CGPoint(x: 141.7, y: 283.3), CGPoint(x: 425, y: 283.3)])
        #expect(!copy.leavesStrokesOut(on: larger) && copy.leavesStrokesOut(on: Self.tall) && copy.leavesStrokesOut(on: nil))
        for size in [Self.tall, nil] { #expect(copy.applied(to: target, isRaw: false, size: size) == target) }
        // None at all are none anywhere.
        // Dust on a large photo is still dust on a small one.
        var dusty = EditSettings()
        dusty.retouch.strokes = [RetouchStroke(id: 1, points: [CGPoint(x: 500, y: 500)], diameter: 3, hardness: 75)]
        #expect(EditCopy(dusty, groups: [.retouch], size: PixelSize(width: 8064, height: 6048)).applied(to: EditSettings(), isRaw: false, size: PixelSize(width: 4032, height: 3024)).retouch.strokes.first?.diameter == 2)

        let none = EditCopy(EditSettings(), groups: [.retouch], size: Self.wide)
        #expect(none.applied(to: target, isRaw: false, size: Self.tall).retouch.strokes.isEmpty && !none.leavesStrokesOut(on: Self.tall))
    }

    @Test func itIsReadBackAsItWas() throws {
        let copy = EditCopy(everything, groups: [.film, .whiteBalance], shift: .relative(temperature: 5, tint: 1))
        let data = try JSONEncoder().encode(copy)
        #expect(try JSONDecoder().decode(EditCopy.self, from: data) == copy)
        #expect(!String(decoding: data, as: UTF8.self).contains("4032"))
    }

    @Test func namesOfPresetsAreCleaned() {
        #expect(Preset.cleaned("  a/b\nc  ") == "a/b c" && Preset.cleaned(" \n ").isEmpty && Preset.cleaned(String(repeating: "x", count: 500)).count == 100)
        #expect(Preset(name: "Summer", edits: EditCopy(everything, groups: [.film])).hasName(" summer "))
    }

    /// What was found in one photo is nowhere near the same place in another.
    @Test func theBackgroundIsOfOnePhoto() {
        #expect(!EditGroup.usual.contains(.background) && !EditGroup.inPresets.contains(.background) && EditGroup.copied == EditGroup.allCases.filter { $0 != .background })
        var target = EditSettings()
        let copy = EditCopy(everything, groups: Set(EditGroup.allCases), size: Self.wide)
        #expect(copy.applied(to: target, isRaw: false, size: Self.wide).cutout == nil)
        target.cutout = FoundMask(kind: .subject, size: PixelSize(width: 2, height: 1), weights: [255, 0])
        #expect(copy.applied(to: target, isRaw: false, size: Self.wide).cutout == target.cutout)
    }
}
