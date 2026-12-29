import AppKit
import Edits
import Engine
import Testing
@testable import Editor

@Suite struct SliderTests {
    /// Every number in the settings has one slider, whose ends the settings accept and don't go beyond.
    @Test func everySliderCoversItsRange() {
        func paths<Group: SettingGroup>(_ group: WritableKeyPath<EditSettings, Group>) -> [WritableKeyPath<EditSettings, Double>] { Group.fields.map { group.appending(path: $0.path) } }
        let all = paths(\.light) + paths(\.color) + paths(\.curve) + paths(\.mixer) + paths(\.grading) + paths(\.effects) + paths(\.detail) + paths(\.optics) + paths(\.geometry)
            + paths(\.film) + paths(\.halation) + paths(\.grain)
        #expect(SliderList.all.count == all.count && Set(SliderList.all.map(\.path)) == Set(all))
        for item in SliderList.all {
            #expect(item.range.contains(item.initial) && EditSettings()[keyPath: item.path] == item.initial, "\(item.title)")
            #expect(!item.title.isEmpty && !item.help.isEmpty, "\(item.section) \(item.title)")
            for (value, expected) in [(item.range.lowerBound, item.range.lowerBound), (item.range.upperBound, item.range.upperBound),
                                      (item.range.lowerBound - 1, item.range.lowerBound), (item.range.upperBound + 1, item.range.upperBound)] {
                var settings = EditSettings()
                settings[keyPath: item.path] = value
                // Kept in order with its neighbors, which leaves it less room.
                guard !item.isOrdered else { continue }
                #expect(settings.normalized()[keyPath: item.path] == expected, "\(item.section) \(item.title) \(value)")
            }
        }
    }

    /// Beside each title is a mark that explains it.
    @Test func everySectionIsExplained() {
        for section in EditSection.allCases { #expect(section.help.hasSuffix(".") && section.help.count > 20 && section.help.count < 260, "\(section)") }
        #expect(Set(EditSection.allCases.map(\.help)).count == EditSection.allCases.count)
    }

    /// VoiceOver moves a slider a step at a time, both ways, however few steps it has.
    @Test func everySliderMovesOneStepAtATime() {
        for item in SliderList.all {
            let step = pow(10, -Double(item.decimals)), scale = SliderScale.linear
            for start in [item.range.lowerBound, item.initial, (item.range.lowerBound + item.range.upperBound) / 2, item.range.upperBound] {
                let up = scale.stepped(start, up: true, in: item.range, step: step), down = scale.stepped(start, up: false, in: item.range, step: step)
                #expect(up > start || start == item.range.upperBound, "\(item.section) \(item.title) \(start)")
                #expect(down < start || start == item.range.lowerBound, "\(item.section) \(item.title) \(start)")
                #expect(item.range.contains(up) && item.range.contains(down))
            }
        }
    }

    /// The same names as on the tab Edit, where the numbers are of the same kind.
    @Test func everyNumberOfAMaskHasASlider() {
        let all = [SliderList.maskLight, SliderList.maskColor, SliderList.maskEffects].flatMap(\.self)
        #expect(all.count == MaskChanges.fields.count && Set(all.map(\.path)) == Set(MaskChanges.fields.map(\.path)))
        for item in all {
            let field = MaskChanges.fields.first { $0.path == item.path }!
            #expect(item.range == field.range && field.initial == 0 && !item.title.isEmpty && !item.help.isEmpty, "\(item.title)")
        }
        #expect(SliderList.maskLight.map(\.title) == ["Exposure", "Contrast", "Highlights", "Shadows", "Whites", "Blacks"] && SliderList.maskLight[0].decimals == 2)
    }

    @Test func slidersAreFoundByTheirPath() {
        #expect(SliderList[\.light.exposure].title == "Exposure" && SliderList[\.light.exposure].decimals == 2)
        #expect(SliderList[\.mixer.hue[3]].title == "Greens" && SliderList[\.mixer.hue[3]].section == .mixer)
        #expect(SliderList[\.light.shadows].peek == .clipping(highlights: false, shadows: true))
        #expect(SliderList[\.detail.sharpenMasking].peek == .sharpenMask && SliderList[\.light.contrast].peek == nil)
    }

    @Test func colorTracksRunFromTheCoolOrMutedEndToTheWarmOrStrongEnd() throws {
        func ends(_ track: SliderTrack) throws -> (NSColor, NSColor) {
            let colors = try #require(track.colors)
            return (try #require(colors.first), try #require(colors.last))
        }
        let (cool, warm) = try ends(.temperature)
        #expect(cool.blueComponent > warm.blueComponent)
        let (green, mauve) = try ends(.tint)
        #expect(green.greenComponent > mauve.greenComponent)
        let (gray, red) = try ends(.chroma)
        #expect(abs(gray.redComponent - gray.greenComponent) < 0.05 && red.redComponent > red.greenComponent + 0.4)
        let greens = try #require(SliderTrack.luminance(120).colors?.last?.usingColorSpace(.sRGB))
        #expect(greens.greenComponent > greens.redComponent && greens.greenComponent > greens.blueComponent)
        #expect(SliderTrack.plain.colors == nil)
    }

    /// A press puts the knob's center under the pointer: the ends of the track are the ends of the range, and the
    /// middle is the middle.
    @Test func aPointOnTheTrackStandsForTheValueUnderIt() {
        #expect(SliderGeometry.fraction(atX: 0, width: 200) == 0 && SliderGeometry.fraction(atX: 200, width: 200) == 1)
        #expect(abs(SliderGeometry.fraction(atX: 100, width: 200) - 0.5) < 0.001)
        for fraction in [0.0, 0.3, 1.0] {
            #expect(abs(SliderGeometry.fraction(atX: SliderGeometry.knobCenter(fraction: fraction, width: 200), width: 200) - fraction) < 0.001)
        }
    }

    /// The fill ends at the knob's center, but is empty at the minimum and full at the maximum.
    @Test func theFillFollowsTheKnobAndReachesBothEnds() {
        #expect(SliderGeometry.fillWidth(fraction: 0, width: 200) == 0 && SliderGeometry.fillWidth(fraction: 1, width: 200) == 200)
        #expect(abs(SliderGeometry.fillWidth(fraction: 0.5, width: 200) - SliderGeometry.knobCenter(fraction: 0.5, width: 200)) < 0.001)
        // Rising throughout, with no jump where the ramps meet the knob.
        let widths = stride(from: 0.0, through: 1.0, by: 0.001).map { SliderGeometry.fillWidth(fraction: $0, width: 200) }
        #expect(zip(widths, widths.dropFirst()).allSatisfy { $1 >= $0 && $1 - $0 < 1 })
    }

    @Test func scalesGoThereAndBack() {
        #expect(SliderScale.linear.fraction(of: 0, in: -100...100) == 0.5 && SliderScale.linear.value(at: 0.25, in: -100...100) == -50)
        for scale in [SliderScale.linear, .mired] {
            for value in [2000.0, 3200, 5500, 6500, 10000, 50000] {
                #expect(abs(scale.value(at: scale.fraction(of: value, in: WhiteBalance.kelvinRange), in: WhiteBalance.kelvinRange) - value) < 0.01)
            }
        }
        // Most of the track is for the light one meets, not for 20,000 K and up.
        let daylight = SliderScale.mired.fraction(of: 5500, in: WhiteBalance.kelvinRange)
        #expect(daylight > 0.4 && daylight < 0.75 && SliderScale.mired.fraction(of: .nan, in: 0...1) == 0)
    }

    @Test func whiteBalanceShowsKelvinForRAWAndAScaleForOthers() {
        let raw = WhiteBalanceScale(.original, asShot: WhitePoint(temperature: 4800, tint: 12))
        #expect(raw.isKelvin && raw.temperature == 4800 && raw.tint == 12 && raw.temperatureRange == WhiteBalance.kelvinRange)
        #expect(raw.with(temperature: 5600) == .kelvin(temperature: 5600, tint: 12) && raw.with(tint: -5) == .kelvin(temperature: 4800, tint: -5))
        #expect(WhiteBalanceScale(.kelvin(temperature: 3000, tint: 7), asShot: WhitePoint(temperature: 4800, tint: 12)).temperature == 3000)
        // A shift, pasted from a HEIC, is shown as the kelvins it comes to.
        let light = WhitePoint(temperature: 5200, tint: 6), pasted = WhiteBalanceScale(WhiteBalanceMath.shift(.kelvin(temperature: 6200, tint: 10), asShot: light), asShot: light)
        #expect(pasted.isKelvin && abs(pasted.temperature - 6200) < 1 && abs(pasted.tint - 10) < 0.1)
        let other = WhiteBalanceScale(.original, asShot: nil)
        #expect(!other.isKelvin && other.temperature == 0 && other.tint == 0 && other.temperatureRange == -100...100 && other.tintRange == -100...100)
        #expect(other.with(temperature: 20) == .relative(temperature: 20, tint: 0))
        #expect(WhiteBalanceScale(.relative(temperature: 20, tint: 5), asShot: nil).with(tint: 9) == .relative(temperature: 20, tint: 9))
    }
}
