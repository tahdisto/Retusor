import Edits
import Film
import simd

/// What the film stages need worked out on the CPU, kept for as long as it's used: a slider moves only one of them.
final class FilmTables {
    private struct Recent<Key: Hashable, Value> {
        private var entries: [(key: Key, value: Value)] = []
        /// Enough for a thumbnail of every film besides the picture itself.
        private static var limit: Int { 32 }

        mutating func value(_ key: Key, _ make: () -> Value) -> Value {
            if let index = entries.firstIndex(where: { $0.key == key }) {
                let entry = entries.remove(at: index)
                entries.append(entry)
                return entry.value
            }
            let value = make()
            entries.append((key, value))
            if entries.count > Self.limit { entries.removeFirst() }
            return value
        }
    }

    private struct ExposureKey: Hashable { var film: String, exposure: Double }
    struct CurvesKey: Hashable { var film: String, push, separation: Double }
    private struct CrystalKey: Hashable { var film: String?, push, size, variation: Double }
    private struct PrintKey: Hashable { var paper: String?, settings: FilmSettings }

    private var exposures = Recent<ExposureKey, ExposureTable>()
    private var curves = Recent<CurvesKey, FilmCurves>()
    private var crystals = Recent<CrystalKey, CrystalModel>()
    private var prints = Recent<PrintKey, PrintSetup>()

    func exposure(_ emulsion: Emulsion, _ film: FilmProfile) -> ExposureTable {
        exposures.value(ExposureKey(film: film.id, exposure: emulsion.settings.exposure)) { ExposureTable(film, exposure: emulsion.settings.exposure) }
    }

    func curves(_ emulsion: Emulsion, _ film: FilmProfile) -> FilmCurves {
        curves.value(CurvesKey(film: film.id, push: emulsion.settings.push, separation: emulsion.settings.separation)) { FilmCurves(film, settings: emulsion.settings) }
    }

    func crystals(_ emulsion: Emulsion, _ grain: GrainSettings) -> CrystalModel {
        let push = emulsion.film == nil ? 0 : emulsion.settings.push
        return crystals.value(CrystalKey(film: emulsion.film?.id, push: push, size: grain.crystalSize, variation: grain.sizeVariation)) {
            CrystalModel(emulsion.film, push: push, settings: grain)
        }
    }

    func print(_ emulsion: Emulsion, _ film: FilmProfile) -> PrintSetup {
        prints.value(PrintKey(paper: emulsion.paper?.id, settings: emulsion.settings)) {
            PrintSetup(film, paper: emulsion.paper, curves: curves(emulsion, film), settings: emulsion.settings)
        }
    }
}

/// What the photo is exposed on in this render: a film, or an emulsion that changes no color or tone but still has halation
/// and grain.
struct Emulsion {
    let film: FilmProfile?
    /// Nil also for a slide on a light table.
    let paper: FilmProfile?
    let settings: FilmSettings
    let halation: HalationSettings?
    let grain: GrainSettings?
    /// Rendered pixels for each micrometer of the film.
    let pixelsPerMicrometer: Double

    init?(_ settings: EditSettings, source: PixelSize, scale: Double) {
        let catalog = FilmCatalog.shared, film = catalog.film(for: settings.film)
        halation = settings.halation.adjusts ? settings.halation : nil
        grain = settings.grain.adjusts ? settings.grain : nil
        guard film != nil || halation != nil || grain != nil else { return nil }
        self.film = film
        paper = film.flatMap { catalog.paper(for: settings.film, film: $0) }
        self.settings = settings.film
        pixelsPerMicrometer = settings.film.format.pixelsPerMicrometer(longSide: Double(source.longSide)) * scale
    }
}
