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
    private struct CrystalKey: Hashable { var film: String?, push: Double, settings: GrainSettings }
    private struct ToneKey: Hashable { var print: PrintKey?, crystals: CrystalKey, share: Double }
    private struct PrintKey: Hashable { var paper: String?, settings: FilmSettings }

    private var exposures = Recent<ExposureKey, ExposureTable>()
    private var curves = Recent<CurvesKey, FilmCurves>()
    private var crystals = Recent<CrystalKey, CrystalModel>()
    private struct SizesKey: Hashable { var film: String?, push: Double }
    private var sizes = Recent<SizesKey, CrystalSizes>()
    private var tones = Recent<ToneKey, GrainTone>()
    private var prints = Recent<PrintKey, PrintSetup>()
    private struct KernelKey: Hashable { var settings: HalationSettings, micrometersPerPixel: Double }
    private var kernels = Recent<KernelKey, [SIMD3<Float>]>()

    func exposure(_ emulsion: Emulsion, _ film: FilmProfile) -> ExposureTable {
        exposures.value(ExposureKey(film: film.id, exposure: emulsion.settings.exposure)) { ExposureTable(film, exposure: emulsion.settings.exposure) }
    }

    func kernel(_ model: HalationModel, _ settings: HalationSettings, micrometersPerPixel: Double) -> [SIMD3<Float>] {
        kernels.value(KernelKey(settings: settings, micrometersPerPixel: micrometersPerPixel)) { model.kernel(micrometersPerPixel: micrometersPerPixel) }
    }

    func curves(_ emulsion: Emulsion, _ film: FilmProfile) -> FilmCurves {
        curves.value(CurvesKey(film: film.id, push: emulsion.settings.push, separation: emulsion.settings.separation)) { FilmCurves(film, settings: emulsion.settings) }
    }

    func crystals(_ emulsion: Emulsion, _ grain: GrainSettings) -> CrystalModel {
        let key = crystalKey(emulsion, grain)
        return crystals.value(key) {
            CrystalModel(sizes.value(SizesKey(film: key.film, push: key.push)) { CrystalSizes(emulsion.film, push: key.push) }, settings: grain)
        }
    }

    private func crystalKey(_ emulsion: Emulsion, _ grain: GrainSettings) -> CrystalKey {
        CrystalKey(film: emulsion.film?.id, push: emulsion.film == nil ? 0 : emulsion.settings.push, settings: grain)
    }

    /// `share` is what's left on a pixel of a square micrometer's variance.
    func tone(_ emulsion: Emulsion, _ grain: GrainSettings, share: Double) -> GrainTone {
        let key = ToneKey(print: emulsion.film == nil ? nil : printKey(emulsion), crystals: crystalKey(emulsion, grain), share: share)
        return tones.value(key) {
            let model = crystals(emulsion, grain)
            guard let film = emulsion.film else { return GrainTone(model, share: share) }
            return GrainTone(curves(emulsion, film), print: print(emulsion, film), crystals: model, share: share)
        }
    }

    private func printKey(_ emulsion: Emulsion) -> PrintKey { PrintKey(paper: emulsion.paper?.id, settings: emulsion.settings) }

    func print(_ emulsion: Emulsion, _ film: FilmProfile) -> PrintSetup {
        prints.value(printKey(emulsion)) {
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
        paper = film.flatMap { catalog.paper(settings.film.paper, for: $0) }
        self.settings = settings.film
        pixelsPerMicrometer = settings.film.format.pixelsPerMicrometer(longSide: Double(source.longSide)) * scale
    }
}
