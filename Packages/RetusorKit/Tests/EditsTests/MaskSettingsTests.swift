import CoreGraphics
import Foundation
import Testing
@testable import Edits

@Suite struct MaskSettingsTests {
    static let line = MaskShape.linear(MaskLine(full: CGPoint(x: 5000, y: 1000.5), none: CGPoint(x: 5000, y: 4000)))
    static let ellipse = MaskShape.radial(MaskEllipse(center: CGPoint(x: 3000, y: 2000), radii: CGSize(width: 900, height: 400), angle: 30, feather: 50))
    static func found(_ width: Int = 40, _ height: Int = 30) -> MaskShape { .found(FoundMask(kind: .person(2), size: PixelSize(width: width, height: height), weights: (0..<width * height).map { UInt8($0 % 251) })!) }

    private func stroke(erasing: Bool = false) -> MaskStroke { MaskStroke(points: [CGPoint(x: 10, y: 20), CGPoint(x: 14.5, y: 18)], diameter: 300, hardness: 40, isErasing: erasing) }

    private func masks(_ shapes: [MaskShape]) -> EditSettings {
        var settings = EditSettings()
        settings.masks.masks = shapes.enumerated().map { Mask(id: $0 + 1, shape: $1) }
        return settings
    }

    private func again(_ settings: EditSettings) throws -> EditSettings { try JSONDecoder().decode(EditSettings.self, from: JSONEncoder().encode(settings)) }

    @Test func masksComeBackAsTheyWere() throws {
        var settings = masks([.none, Self.line, Self.ellipse, Self.found()])
        settings.masks.masks[0].strokes = [stroke(), stroke(erasing: true)]
        settings.masks.masks[1].isInverted = true
        settings.masks.masks[2].isOn = false
        for (number, field) in MaskChanges.fields.enumerated() { settings.masks.masks[3].changes[keyPath: field.path] = field.range.lowerBound / 3 + Double(number) }
        #expect(settings.normalized() == settings)
        #expect(try again(settings) == settings)
    }

    @Test func untouchedEditsHaveNoMasks() throws {
        #expect(!String(decoding: try JSONEncoder().encode(EditSettings()), as: UTF8.self).contains("masks"))
        #expect(try JSONDecoder().decode(EditSettings.self, from: Data(#"{}"#.utf8)).masks.masks.isEmpty)
        #expect(!masks([.none]).isIdentity)
    }

    @Test func strokesStaySmall() throws {
        let freehand = (0..<600).map { CGPoint(x: 2000 + Double($0) * 8, y: 3000 + 900 * sin(Double($0) / 40) + 3 * sin(Double($0))) }
        let kept = MaskStroke(points: RetouchStroke.simplified(freehand, tolerance: 4), diameter: 400, hardness: 50)
        #expect(try JSONEncoder().encode(kept).count <= 1500)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        #expect(String(decoding: try encoder.encode(stroke()), as: UTF8.self) == #"{"diameter":300,"hardness":40,"path":"100 200 45 -20"}"#)
        #expect(String(decoding: try encoder.encode(stroke(erasing: true)), as: UTF8.self) == #"{"diameter":300,"erases":true,"hardness":40,"path":"100 200 45 -20"}"#)
    }

    @Test func damagedMasksAreMended() {
        var settings = masks((0..<12).map { _ in Self.line })
        settings.masks.masks[1] = Mask(id: 1, shape: Self.ellipse)
        settings.masks.masks[2].shape = .linear(MaskLine(full: CGPoint(x: Double.nan, y: 0), none: .zero))
        settings.masks.masks[3].shape = .radial(MaskEllipse(center: .zero, radii: .zero, angle: 0, feather: 0))
        settings.masks.masks[4].strokes = [stroke(), MaskStroke(points: [], diameter: 300, hardness: 0), MaskStroke(points: [.zero], diameter: .infinity, hardness: 0), MaskStroke(points: [.zero], diameter: 5, hardness: 400)]
        settings.masks.masks[4].changes.exposure = 90
        settings.masks.masks[4].changes.tint = .nan
        let mended = settings.normalized().masks
        #expect(mended.masks.map(\.id) == [1, 5, 6, 7, 8, 9, 10, 11])
        #expect(mended.masks[0].shape == Self.line)
        #expect(mended.masks[1].strokes == [stroke()] && mended.masks[1].changes.exposure == 5 && mended.masks[1].changes.tint == 0)
        #expect(mended.nextID == 12 && EditSettings().masks.nextID == 1)
    }

    /// The others stay as they are.
    @Test(arguments: ["\(Int.min) 0", "0 \(Int.max)", "10 20 \(Int.min) 5"])
    func aPlaceFarBeyondThePhotoIsNoStroke(path: String) {
        #expect(StrokePath.points(path) == nil)
    }

    @Test func aDamagedPictureTakesOnlyItsMask() throws {
        let text = String(decoding: try JSONEncoder().encode(masks([Self.line, Self.found()])), as: UTF8.self)
        guard case .found(let picture) = Self.found() else { return }
        let cut = picture.data.prefix(picture.data.count / 2).base64EncodedString().replacing("/", with: "\\/"), whole = picture.data.base64EncodedString().replacing("/", with: "\\/")
        #expect(text.contains(whole))
        #expect(try JSONDecoder().decode(EditSettings.self, from: Data(text.replacing(whole, with: cut).utf8)).masks.masks.map(\.id) == [1])
        #expect(try JSONDecoder().decode(EditSettings.self, from: Data(text.replacing(#""width":40"#, with: #""width":41"#).utf8)).masks.masks.map(\.id) == [1])
    }

    @Test func invertingTwiceChangesNothing() {
        var mask = Mask(id: 1, shape: Self.line)
        mask.strokes = [stroke(), stroke(erasing: true)]
        let before = mask
        mask.invert()
        #expect(mask.isInverted && mask.strokes.map(\.isErasing) == [true, false] && mask.shape == before.shape)
        mask.invert()
        #expect(mask == before)
    }

    @Test(arguments: [0, 1, 2]) func aFoundMaskIsKeptWithoutLoss(_ kind: Int) throws {
        let size = PixelSize(width: 1536, height: 1152)
        var state: UInt32 = 7
        let weights = (0..<size.width * size.height).map { index -> UInt8 in
            state = state &* 1_664_525 &+ 1_013_904_223
            return kind == 0 ? UInt8(state >> 24) : kind == 1 ? 255 : index % 1536 < 700 ? 0 : 255
        }
        let mask = try #require(FoundMask(kind: .subject, size: size, weights: weights))
        #expect(mask.weights() == weights)
        #expect(FoundMask(kind: .subject, size: size, weights: weights.dropLast()) == nil && FoundMask(kind: .subject, size: PixelSize(width: 0, height: 0), weights: []) == nil)
    }

    /// The settings are gone over at every step of every slider.
    @Test func manyFoundMasksDontSlowASlider() throws {
        let size = PixelSize(width: 1536, height: 1152), settings = masks((0..<8).map { number in .found(FoundMask(kind: .subject, size: size, weights: (0..<size.width * size.height).map { UInt8(truncatingIfNeeded: ($0 / 9 + number) % 256) })!) })
        let start = ContinuousClock.now
        for _ in 0..<100 { _ = settings.normalized() }
        #expect((ContinuousClock.now - start) / 100 < .milliseconds(1))
    }

    @Test func aVideoHasNoMasks() { #expect(masks([Self.line]).forVideo.masks.masks.isEmpty) }

    // MARK: Copying

    private static let wide = PixelSize(width: 4000, height: 3000), larger = PixelSize(width: 8000, height: 6000), tall = PixelSize(width: 3000, height: 4000)

    private func copy(_ shapes: [MaskShape], size: PixelSize? = wide) -> EditCopy { EditCopy(masks(shapes), groups: [.masks], size: size) }

    @Test func masksGoOntoTheSameShapeOnly() {
        let both = copy([Self.line, Self.ellipse]), old = masks([Self.ellipse])
        #expect(both.leavesMasksOut(on: Self.larger) == .none && both.applied(to: old, isRaw: false, size: Self.larger).masks == both.settings.masks)
        #expect(both.leavesMasksOut(on: Self.tall) == .all && both.applied(to: old, isRaw: false, size: Self.tall).masks == old.masks)
        #expect(both.leavesMasksOut(on: nil) == .all && copy([Self.line], size: nil).leavesMasksOut(on: Self.wide) == .all)
        #expect(copy([]).leavesMasksOut(on: Self.tall) == .none && copy([]).applied(to: old, isRaw: false, size: Self.tall).masks.masks.isEmpty)
    }

    /// Whoever was found is elsewhere on another photo.
    @Test func foundMasksStayWhereTheyWereFound() {
        let old = masks([Self.ellipse]), mixed = copy([Self.found(), Self.line]), alone = copy([Self.found()])
        #expect(mixed.leavesMasksOut(on: Self.larger) == .found && mixed.applied(to: old, isRaw: false, size: Self.larger).masks.masks.map(\.shape) == [Self.line])
        #expect(alone.leavesMasksOut(on: Self.larger) == .found && alone.applied(to: old, isRaw: false, size: Self.larger).masks == old.masks)
        #expect(mixed.leavesMasksOut(on: Self.tall) == .all)
    }

    @Test func copyLeavesMasksUntilChosen() {
        #expect(!EditGroup.usual.contains(.masks) && !EditGroup.inPresets.contains(.masks) && !EditGroup.look.contains(.masks))
        #expect(EditGroup.masks.isChanged(in: masks([Self.line])) && EditSettings().differences(from: masks([Self.line])) == [.masks])
        #expect(EditCopy(masks([Self.line]), groups: EditGroup.usual).isEmpty)
    }
}
