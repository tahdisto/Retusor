import Foundation
import Testing
@testable import Edits

@Suite struct EditSettingsTests {
    @Test func encodesOnlyChangedGroupsButInFull() throws {
        var settings = EditSettings()
        settings.light.exposure = 1
        let data = try JSONEncoder().encode(settings)
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(Set(json.keys) == ["light"])
        #expect((json["light"] as? [String: Any])?.count == 6)
        #expect(try JSONDecoder().decode(EditSettings.self, from: data) == settings)
    }

    @Test func everyGroupSurvivesSaving() throws {
        var settings = EditSettings()
        settings.color.whiteBalance = .kelvin(temperature: 4300, tint: 12)
        settings.curve.rgb = [CurvePoint(x: 0, y: 0), CurvePoint(x: 0.4, y: 0.6), CurvePoint(x: 1, y: 1)]
        settings.mixer.hue[3] = 25
        settings.grading.shadows.hue = 210
        settings.effects.clarity = -30
        settings.detail.sharpenAmount = 140
        settings.optics.lensProfile = false
        settings.geometry.angle = 2.5
        settings.film.isOn = true
        settings.film.film = "fuji-velvia-50"
        settings.film.format = .medium67
        settings.film.compensates = false
        settings.film.paper = "kodak-radiance-iii"
        settings.film.magenta = -10
        settings.halation.isOn = true
        settings.halation.scatter = 12
        settings.grain.isOn = true
        settings.grain.dyeCloud = 9
        let data = try JSONEncoder().encode(settings)
        #expect(try JSONDecoder().decode(EditSettings.self, from: data) == settings)
    }

    @Test func normalizedClampsAndRepairs() {
        var settings = EditSettings()
        settings.light.exposure = 99
        settings.light.contrast = .nan
        settings.mixer.hue = [1]
        settings.detail.sharpenRadius = .infinity
        settings.color.whiteBalance = .kelvin(temperature: 100, tint: .nan)
        settings.optics.purpleHueLow = 320
        settings.optics.purpleHueHigh = 280
        let normal = settings.normalized()
        #expect(normal.light.exposure == 5)
        #expect(normal.light.contrast == 0)
        #expect(normal.mixer.hue == [1, 0, 0, 0, 0, 0, 0, 0])
        #expect(normal.detail.sharpenRadius == 10)
        #expect(normal.color.whiteBalance == .kelvin(temperature: 2000, tint: 0))
        #expect(normal.optics.purpleHueLow == 280 && normal.optics.purpleHueHigh == 320)
    }

    @Test func aRadiusWithoutAnAmountAdjustsNothing() {
        var settings = EditSettings()
        settings.detail.sharpenRadius = 60
        settings.effects.vignetteMidpoint = 20
        settings.optics.purpleHueLow = 200
        #expect(!settings.isIdentity)
        #expect(!settings.detail.adjustsSharpening && !settings.effects.adjusts && !settings.optics.defringes)
    }
}

@Suite struct HDRSettingTests {
    @Test func theChoiceIsSavedOnlyWhenMade() throws {
        var settings = EditSettings()
        let untouched = String(decoding: try JSONEncoder().encode(settings), as: UTF8.self)
        #expect(settings.hdr == nil && !untouched.contains("hdr"))
        settings.hdr = false
        #expect(!settings.isIdentity && settings.normalized().hdr == false)
        #expect(try JSONDecoder().decode(EditSettings.self, from: JSONEncoder().encode(settings)) == settings)
    }

    /// Wherever they come from: a file beside the photo, a preset, or what Apple Photos keeps.
    @Test func whatIsReadIsRepaired() throws {
        let written = try JSONEncoder().encode(EditSettings.changed { $0.light.exposure = 1; $0.mixer.hue[0] = 5 })
        var values = try #require(try JSONSerialization.jsonObject(with: written) as? [String: [String: Any]])
        values["light"]?["exposure"] = 900
        values["mixer"]?["hue"] = [5]
        let settings = try JSONDecoder().decode(EditSettings.self, from: JSONSerialization.data(withJSONObject: values))
        #expect(settings == settings.normalized() && settings.mixer.hue.count == 8 && settings.mixer.hue[0] == 5 && settings.light.exposure < 900)
    }

    @Test func theCutoutIsKept() throws {
        var settings = EditSettings()
        #expect(try String(decoding: JSONEncoder().encode(settings), as: UTF8.self) == "{}")
        settings.cutout = FoundMask(kind: .subject, size: PixelSize(width: 4, height: 2), weights: [0, 255, 255, 0, 0, 128, 255, 0])
        settings.light.exposure = 1
        #expect(!settings.isIdentity && settings.normalized() == settings)
        let data = try JSONEncoder().encode(settings)
        #expect(try JSONDecoder().decode(EditSettings.self, from: data) == settings)
        // The subject moves away in a video.
        #expect(settings.forVideo.cutout == nil && settings.forVideo.light.exposure == 1)
        // Damaged, it takes nothing else with it.
        let broken = String(decoding: data, as: UTF8.self).replacing(#""width":4"#, with: #""width":5"#)
        #expect(broken != String(decoding: data, as: UTF8.self))
        let read = try JSONDecoder().decode(EditSettings.self, from: Data(broken.utf8))
        #expect(read.cutout == nil && read.light.exposure == 1)
    }
}

private extension EditSettings {
    static func changed(_ change: (inout Self) -> Void) -> Self {
        var settings = Self()
        change(&settings)
        return settings
    }
}
