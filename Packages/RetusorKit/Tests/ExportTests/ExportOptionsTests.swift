import Edits
import Export
import Foundation
import Testing
import UniformTypeIdentifiers

@Suite struct ExportOptionsTests {
    /// Whatever was chosen for files: the library's copy must not lose its place because of it.
    @Test func theLibrarysCopyKeepsEverything() {
        for (type, format) in [(UTType.heic, ExportOptions.Format.heic), (.jpeg, .jpeg), (.png, .jpeg)] {
            let options = ExportOptions.library(type)
            #expect(options.format == format && options.quality == 0.9 && options.longSide == nil && options.profile == .displayP3 && options.keepsMetadata && options.keepsLocation)
        }
    }

    @Test func theLongSideSetsTheSizeButNeverEnlarges() {
        let photo = PixelSize(width: 4032, height: 3024)
        #expect(ExportOptions().size(of: photo) == photo)
        #expect(ExportOptions(longSide: 2048).size(of: photo) == PixelSize(width: 2048, height: 1536))
        #expect(ExportOptions(longSide: 2048).size(of: PixelSize(width: 3024, height: 4032)) == PixelSize(width: 1536, height: 2048))
        #expect(ExportOptions(longSide: 9000).size(of: photo) == photo && ExportOptions(longSide: 0).size(of: photo) == photo)
        #expect(ExportOptions(longSide: 10).size(of: PixelSize(width: 4000, height: 3)) == PixelSize(width: 10, height: 1))
    }

    @Test func filesAreNamedAfterThePhoto() {
        #expect(ExportOptions(format: .jpeg).fileName(for: "IMG_0001.HEIC") == "IMG_0001.jpg")
        #expect(ExportOptions(format: .tiff).fileName(for: "trip.day 2.dng") == "trip.day 2.tiff")
        // A JPEG or HEIC of a RAW's name would be taken for the camera's own.
        #expect(ExportOptions(format: .jpeg).fileName(for: "IMG_1.DNG") == "IMG_1 Edited.jpg")
        #expect(ExportOptions(format: .heic).fileName(for: "IMG_1.cr3") == "IMG_1 Edited.heic")
        #expect(ExportOptions(format: .png).fileName(for: "scan") == "scan.png")
    }

    /// The photo itself is never written to, so its own name would only lead to a refusal.
    @Test func thePhotosOwnNameIsNotOffered() {
        #expect(ExportOptions(format: .heic).fileName(for: "IMG_0001.HEIC") == "IMG_0001 Edited.heic")
        #expect(ExportOptions(format: .jpeg).fileName(for: "a.JPG") == "a Edited.jpg")
        #expect(ExportOptions(format: .jpeg).fileName(for: "a.jpeg") == "a.jpg")
    }

    @Test func choicesComeBackAsTheyWereSaved() throws {
        let options = ExportOptions(format: .heic, quality: 0.5, longSide: 1080, profile: .sRGB, keepsMetadata: true, keepsLocation: false)
        #expect(try JSONDecoder().decode(ExportOptions.self, from: JSONEncoder().encode(options)) == options)
        #expect(ExportOptions().keepsMetadata && ExportOptions().keepsLocation)
    }

    @Test func aNameInUseGetsANumber() {
        func free(_ name: String, _ taken: Set<String>) -> String { ExportOptions.freeName(name) { taken.contains($0) } }
        #expect(free("a.jpg", []) == "a.jpg" && free("a.jpg", ["a.jpg"]) == "a-2.jpg" && free("a.jpg", ["a.jpg", "a-2.jpg"]) == "a-3.jpg")
        #expect(free("IMG 1.b Edited.heic", ["IMG 1.b Edited.heic"]) == "IMG 1.b Edited-2.heic")
    }
}
