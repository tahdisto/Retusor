"""Turns the datasheets digitized in spectral_film_lut into Retușor's film profiles.

    python convert.py --source <checkout of spectral_film_lut> --out <this repository>

The arithmetic that prepares a datasheet is the project's own (`FilmSpectral`), not a copy of it. See README.md.
"""

import argparse
import json
import subprocess
import sys
import warnings
from pathlib import Path

COMMIT = "dd6b3ff2131c3c52ffabcc72196d71d73e717a2c"
RESOURCES = "Packages/RetusorKit/Sources/Film/Resources"
REFERENCE = "Packages/RetusorKit/Sources/TestSupport/Resources"

# identifier, name in the app, group, the source's names by push. The first is the film at its own speed.
FILMS = [
    ("kodak-portra-160", "Portra 160", "negative", {0: "KODAK_PORTRA_160"}),
    ("kodak-portra-400", "Portra 400", "negative", {0: "KODAK_PORTRA_400"}),
    ("kodak-portra-800", "Portra 800", "negative",
     {0: "KODAK_PORTRA_800", 1: "KODAK_PORTRA_800_AT_1600", 2: "KODAK_PORTRA_800_AT_3200"}),
    ("kodak-ektar-100", "Ektar 100", "negative", {0: "KODAK_EKTAR_100"}),
    ("kodak-gold-200", "Gold 200", "negative", {0: "KODAK_GOLD_200"}),
    ("kodak-ultramax-400", "UltraMax 400", "negative", {0: "KODAK_ULTRAMAX_400"}),
    ("kodak-vericolor-iii", "Vericolor III", "negative", {0: "KODAK_VERICOLOR_III"}),
    ("fuji-superia-xtra-400", "Superia X-TRA 400", "negative", {0: "FUJI_SUPERIA_XTRA_400"}),
    ("fuji-superia-reala", "Superia Reala", "negative", {0: "FUJI_SUPERIA_REALA"}),
    ("fuji-pro-160c", "Pro 160C", "negative", {0: "FUJI_PRO_160C"}),
    ("fuji-pro-160s", "Pro 160S", "negative", {0: "FUJI_PRO_160S"}),
    ("fuji-pro-400h", "Pro 400H", "negative", {0: "FUJI_PRO_400H"}),
    ("fuji-c200", "C200", "negative", {0: "FUJI_C200"}),
    ("fuji-natura-1600", "Natura 1600", "negative", {0: "FUJI_NATURA_1600"}),
    ("agfa-vista-100", "Vista 100", "negative", {0: "AGFA_VISTA_100"}),
    ("fuji-velvia-50", "Velvia 50", "slide", {0: "FUJI_VELVIA_50"}),
    ("fuji-provia-100f", "Provia 100F", "slide", {0: "FUJI_PROVIA_100F"}),
    ("kodak-ektachrome-100d", "Ektachrome 100D", "slide", {0: "KODAK_EKTACHROME_100D"}),
    ("kodak-kodachrome-64", "Kodachrome 64", "slide", {0: "KODACHROME_64"}),
    # Kodak's curves are by minutes in the developer. That 9 and 11 of them are one and two stops is our estimate.
    ("kodak-tri-x-400", "Tri-X 400", "bw",
     {0: "KODAK_TRI_X_400", 1: "KODAK_TRI_X_400_DEV_9", 2: "KODAK_TRI_X_400_DEV_11"}),
]
# The same for papers, by grade for the black-and-white one.
PAPERS = [
    ("kodak-endura-premier", "Endura Premier", "negative", {0: "KODAK_ENDURA_PREMIER"}),
    ("kodak-supra-endura", "Supra Endura", "negative", {0: "KODAK_SUPRA_ENDURA"}),
    ("kodak-portra-endura", "Portra Endura", "negative", {0: "KODAK_PORTRA_ENDURA"}),
    ("fuji-crystal-archive-dpii", "Crystal Archive DPII", "negative", {0: "FUJI_CA_DPII"}),
    ("fuji-crystal-archive-pdii", "Crystal Archive PDII", "negative", {0: "FUJI_CA_PRO_PDII"}),
    ("fuji-crystal-archive-super-c", "Crystal Archive Super Type C", "negative", {0: "FUJI_CA_SUPER_C"}),
    ("kodak-ektachrome-radiance-iii", "Ektachrome Radiance III", "slide", {0: "KODAK_EKTACHROME_RADIANCE_III"}),
    ("kodak-polymax-fine-art", "Polymax Fine-Art", "bw",
     {-1: "KODAK_POLYMAX_GRADE_MINUS_1"} | {g: f"KODAK_POLYMAX_GRADE_{g}" for g in range(6)}),
]
EXPOSURES = range(-3, 4)
# How strongly the layers hold each other back. Makers don't publish it, and the source takes 0.5 for every film, which leaves
# negatives alike and slides pale. These are ours, set so that films differ in saturation as they do in other emulations and
# in a test of real films: docs/samples.md says which. Films that aren't here keep 0.5.
SEPARATION = {
    "kodak-portra-160": 0.3, "kodak-portra-400": 0.3, "kodak-ultramax-400": 0.7,
    "kodak-vericolor-iii": 0.25, "fuji-pro-160s": 0.25, "fuji-pro-160c": 0.25, "fuji-pro-400h": 0.25, "fuji-c200": 0.25,
    "fuji-superia-reala": 0.25, "fuji-superia-xtra-400": 0.25, "fuji-natura-1600": 0.25, "agfa-vista-100": 0.25,
    "fuji-velvia-50": 1.5, "kodak-kodachrome-64": 0.8, "fuji-provia-100f": 1.1, "kodak-ektachrome-100d": 0.7,
}


def main():
    arguments = argparse.ArgumentParser()
    arguments.add_argument("--source", type=Path, required=True)
    arguments.add_argument("--out", type=Path, required=True)
    options = arguments.parse_args()
    found = subprocess.run(["git", "-C", options.source, "rev-parse", "HEAD"], capture_output=True, text=True).stdout.strip()
    if found != COMMIT:
        sys.exit(f"The source is at {found or 'no commit'}, not at {COMMIT}.")
    changed = subprocess.run(["git", "-C", options.source, "status", "--porcelain", "--untracked-files=no"], capture_output=True, text=True).stdout.strip()
    if changed:
        sys.exit(f"The source has changes of its own:\n{changed}")
    warnings.filterwarnings("ignore")
    sys.path.insert(0, str(options.source / "src"))
    Converter().run(options.out)


class Converter:
    def __init__(self):
        import numpy
        import spectral_film_lut
        from spectral_film_lut.core import color_processing, densiometry, xy_lut
        from spectral_film_lut.film_spectral import FilmSpectral

        self.np, self.data, self.xy = numpy, spectral_film_lut, xy_lut
        self.color, self.densiometry, self.make = color_processing, densiometry, FilmSpectral
        self.worst_sharpness = 0.0

    def film(self, name):
        return self.make(getattr(self.data, name))

    def run(self, out):
        resources, reference = out / RESOURCES, out / REFERENCE
        resources.mkdir(parents=True, exist_ok=True)
        reference.mkdir(parents=True, exist_ok=True)
        profiles = {"films": [self.profile(*film, is_film=True) for film in FILMS],
                    "papers": [self.profile(*paper, is_film=False) for paper in PAPERS]}
        self.write(resources / "profiles.json", profiles)
        (resources / "spectra.bin").write_bytes(self.spectra())
        self.write(reference / "reference.json", self.reference())
        print(f"{len(FILMS)} films, {len(PAPERS)} papers; worst sharpness error {self.worst_sharpness:.3f}")
        for file in (resources / "profiles.json", resources / "spectra.bin", reference / "reference.json"):
            print(f"{file.name}: {file.stat().st_size // 1024} KB")

    @staticmethod
    def write(file, value):
        file.write_text(json.dumps(value, separators=(",", ":"), ensure_ascii=False, allow_nan=False) + "\n", encoding="utf-8")

    def numbers(self, values, digits=5):
        """Lists of short numbers, by layer first."""
        values = self.np.asarray(values, dtype=float)
        if values.ndim > 1:
            return [self.numbers(row, digits) for row in values]
        return [float(f"{value:.{digits}g}") for value in values]

    # Profiles

    def profile(self, identifier, name, group, variants, is_film):
        np = self.np
        first = self.film(variants[0])
        raw = getattr(self.data, variants[0])
        is_bw = first.density_measure == "bw"
        result = {
            "id": identifier, "name": name, "maker": first.manufacturer.replace("Fujifilm", "Fuji"), "group": group,
            "sensitivity": self.numbers(first.sensitivity.T),
            "dyes": self.numbers(first.spectral_density.T),
            "gamma": self.numbers([first.gamma])[0],
            "curves": [self.curve(at, self.film(variant), first if is_film else None) for at, variant in variants.items()],
        }
        if not is_film:
            return result
        result["iso"] = first.iso
        result["separation"] = SEPARATION.get(identifier, 0.5)
        if not is_bw:
            # Takes apart what the densitometer saw of each dye in the other two.
            result["unmixing"] = self.numbers(np.linalg.inv(self.color.CDD_TO_CID @ first._crosstalk_matrix))
        result["sharpness"] = [self.sharpness(*curve) for curve in first.mtf] * (1 if is_bw or len(first.mtf) == 3 else 3)
        text = Path(sys.modules[self.module(variants[0])].__file__).read_text(encoding="utf-8")

        def origin(field):
            return "borrowed" if self.is_shared(raw, field) else "measured"

        result["origins"] = {
            "sensitivity": origin("log_sensitivity"), "curves": origin("sensiometric_curve"),
            "dyes": "measured" if is_bw or raw.spectral_density is not None else "estimated",
            # The source says of some levels that they're guessed.
            "granularity": "estimated" if "# guessed" in text else origin("rms_curve"),
            "sharpness": origin("mtf"),
        }
        return result

    def module(self, variant):
        value = getattr(self.data, variant)
        return next(name for name, module in sys.modules.items()
                    if name.startswith("spectral_film_lut.data.") and name.count(".") == 3
                    and any(item is value for item in vars(module).values()))

    def is_shared(self, raw, field):
        """Whether another stock has the very same numbers, which no two datasheets do. The source doesn't always say so."""
        own = self.module(next(name for name, value in vars(self.data).items() if value is raw))
        for name, other in vars(self.data).items():
            if not name.isupper() or getattr(other, field, None) is None or self.module(name) == own:
                continue
            if getattr(other, field) == getattr(raw, field):
                return True
        return False

    def curve(self, at, film, normal):
        np = self.np
        log_exposure, density = film.sensiometric_curve[0], film.sensiometric_curve[1:]
        places = np.linspace(log_exposure[0], log_exposure[-1], 256)
        result = {
            "at": at,
            "logExposure": self.numbers([places[0], places[-1]], 7),
            "density": self.numbers([np.interp(places, log_exposure, layer) for layer in density]),
            "baseDensity": self.numbers(film.d_min_sd),
            "logReference": self.numbers(film.log_H_ref, 7),
        }
        # The source repeats the film's usual granularity for pushes nobody measured. The app works those out.
        if normal is not None and (at == 0 or film.rms != normal.rms):
            most = max(float(layer.max()) for layer in density)
            densities = np.linspace(0, most, 64)
            sigma = [np.interp(densities, film.grain_curve[0], layer) for layer in film.grain_curve[1:]]
            # Nothing measured at a density doesn't mean there's no grain.
            sigma = [np.maximum(layer, layer[layer > 0].min()) for layer in sigma]
            result["granularity"] = {"density": self.numbers([0, most], 7), "sigma": self.numbers(sigma)}
        return result

    def sharpness(self, log_frequency, contrast):
        """(1 + a)·(w·G(s1) + (1 − w)·G(s2)) − a·G(s3), sigmas in micrometers, from 5 to 80 cycles a millimeter."""
        from scipy.optimize import least_squares

        np = self.np
        frequency = np.linspace(5, 80, 76)
        target = np.interp(np.log1p(frequency), log_frequency, contrast)

        def bell(sigma):
            return np.exp(-2 * (np.pi * frequency * sigma / 1000) ** 2)

        def error(p):
            return (1 + p[0]) * (p[1] * bell(p[2]) + (1 - p[1]) * bell(p[3])) - p[0] * bell(p[4]) - target

        starts = ([0.1, 0.5, 2, 5, 20], [0.2, 0.6, 1.5, 6, 30], [0.3, 0.4, 3, 8, 14])
        fits = [least_squares(error, start, bounds=([0, 0, 0, 1, 8], [1, 1, 8, 20, 60])) for start in starts]
        best = min(fits, key=lambda fit: fit.cost)
        self.worst_sharpness = max(self.worst_sharpness, float(np.abs(best.fun).max()))
        return dict(zip(("a", "w", "s1", "s2", "s3"), self.numbers(best.x), strict=True))

    # Spectra

    def viewing_light(self):
        return self.xy.apply_2d_lut(self.color.CCT_to_XYZ(6504), self.xy.get_spectrum_lut())

    def spectra(self):
        """Little-endian Float32: spectra by chromaticity, 33 x · 33 y · 41; color matching functions, 41 · 3; the
        printer's red, green and blue light, 41 · 3; the light prints are looked at in, 41."""
        parts = [self.xy.get_spectrum_lut(), self.xy.XYZ_CMFS, self.densiometry.PRINTER_LIGHTS, self.viewing_light()]
        sizes = [self.np.asarray(part).size for part in parts]
        assert sizes == [33 * 33 * 41, 123, 123, 41], sizes
        assert all(self.np.isfinite(part).all() for part in parts)
        return b"".join(self.np.asarray(part, dtype="<f4").tobytes() for part in parts)

    # The reference

    def reference(self):
        patches = self.color.COLORCHECKER_2005.reshape(1, -1, 3).astype(self.np.float32)
        by_id = {identifier: variants for identifier, _, _, variants in FILMS + PAPERS}
        pairs = []
        for identifier, _, group, _ in FILMS:
            if group == "slide":
                pairs += [(identifier, None), (identifier, "kodak-ektachrome-radiance-iii")]
            elif group == "bw":
                pairs += [(identifier, "kodak-polymax-fine-art")]
            else:
                pairs += [(identifier, "kodak-endura-premier")]
        pairs += [("kodak-portra-400", identifier) for identifier, _, group, _ in PAPERS[1:] if group == "negative"]
        results = []
        for film_id, paper_id in pairs:
            film = self.film(by_id[film_id][0])
            paper = self.film(by_id[paper_id].get(2) or by_id[paper_id][0]) if paper_id else None
            for couplers in (0.5, 0.0):
                densities, pictures = [], []
                for exposure in EXPOSURES:
                    density = film.input_transform(patches, exp_comp=exposure, exp_kelvin=6504, dye_inhibition=couplers, color_masking=couplers)
                    densities.append(density.copy())
                    pictures.append(self.picture(film, paper, density, couplers))
                results.append({
                    "film": film_id, "paper": paper_id, "couplers": couplers,
                    "densities": self.numbers(self.np.concatenate(densities).reshape(-1, densities[0].shape[-1])),
                    "xyz": self.numbers(self.np.concatenate(pictures).reshape(-1, 3)),
                })
        return {"exposures": list(EXPOSURES), "patches": self.numbers(patches.reshape(-1, 3), 7), "results": results}

    def picture(self, film, paper, density, couplers):
        couplers = {"color_masking": couplers, "dye_inhibition": couplers}
        if paper is None:
            result, _ = film.project(density, projector_kelvin=6504, white_comp=True, white_balance=1, **couplers)
        else:
            printed = film.print_to(density, paper, **couplers)
            result, _ = paper.project(printed, projector_kelvin=6504, white_comp=True, **couplers)
        result = self.np.asarray(result)
        if result.shape[-1] == 1:
            white = self.np.asarray(self.color.CCT_to_XYZ(6504))
            result = result * (white / white[1])
        return result


if __name__ == "__main__":
    main()
