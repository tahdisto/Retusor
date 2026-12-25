# Film profiles

`convert.py` makes three files, which are kept in the repository so that building the app needs no Python:

| File | What's in it |
| --- | --- |
| `Sources/Film/Resources/profiles.json` | 20 films and 8 papers: sensitivity, characteristic curves, dyes, base, granularity, sharpness, and where each came from |
| `Sources/Film/Resources/spectra.bin` | A spectrum for every chromaticity, the color matching functions, the enlarger's and the viewer's light |
| `Sources/TestSupport/Resources/reference.json` | What the source itself makes of 24 patches at −3…+3 stops, for the tests |

The data is from [spectral_film_lut](https://github.com/JanLohse/spectral_film_lut) by Jan Lohse, MIT, commit `dd6b3ff`:
manufacturers' datasheets, digitized. The script refuses any other commit and uses the source's own code to prepare them.

`origins` say how far to trust each group: `measured` is from the film's datasheet, `borrowed` from a related film's,
`estimated` was reconstructed or guessed by the source's author. Numbers that two stocks have in common count as borrowed,
whichever of the two they were measured on. Most negatives have the shape of Kodak 5207's granularity, at a level that was
published or guessed. That Tri-X's curves for 9 and 11 minutes stand for one and two stops of push is our estimate, and so
is `separation`. Papers have no `origins`; Supra and Portra Endura share their sensitivity and dyes, as do Crystal Archive
DPII and Super Type C.

## Running it

```sh
git clone https://github.com/JanLohse/spectral_film_lut /tmp/spectral_film_lut
git -C /tmp/spectral_film_lut checkout dd6b3ff2131c3c52ffabcc72196d71d73e717a2c
uv venv --python 3.13 /tmp/film-profiles
uv pip install --python /tmp/film-profiles/bin/python colour-science==0.4.7 numpy==2.4.6 scipy==1.17.1 numba==0.68.1 matplotlib==3.11.2
/tmp/film-profiles/bin/python tools/film-profiles/convert.py --source /tmp/spectral_film_lut --out .
```

The same input gives the same files, byte for byte.
