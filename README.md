<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/icon-dark.png">
  <img src="docs/images/icon.png" width="128" alt="">
</picture>

# Retușor

A native photo editor for macOS, made for iPhone photos. Go through your folders and Apple Photos, develop a photo, export
it or save it back. The original is never changed: edits are kept in a small file beside it, `IMG_0001.HEIC.retusor`.

![Retușor with a ProRAW photo of a lake on Kodak Gold 200](docs/images/window.jpg)

It needs macOS 27 and a Mac with Apple silicon.

## What it does

- **Opens** HEIC, JPEG, PNG, TIFF, WebP, ProRAW and other RAW files, from disk or from Apple Photos.
- **Browses** folders and Apple Photos in a grid, and goes from photo to photo with the arrows and a filmstrip. Thumbnails
  show your edits, and folders follow what happens on the disk. A RAW and its JPEG are one photo.
- **Saves to Apple Photos** with ⌘S: the finished photo together with its settings, to go on from next time. Live Photos stay
  live, with the same look on the still and on the video. Photos can always revert to the original.
- **HDR**, switched on or off for each photo. The screen shows as much of it as it can, and HEIC and JPEG files keep it.
- **Light and color:** exposure and tones, white balance in kelvins for RAW, curves, an eight-color mixer, color grading.
- **Effects and detail:** texture, clarity, dehaze, vignette, sharpening, noise reduction, lens corrections.
- **Crop:** aspect ratios, rotation, straightening, perspective, and guides that straighten the photo by its walls.
- **Export** to JPEG, HEIC, TIFF and PNG with metadata and location kept, unless they're switched off.

![A folder in the grid, with photos on different films](docs/images/grid.jpg)

## Film

The Film tab isn't a set of filters. The photo is exposed on a film and printed, step by step, from the makers' datasheets:

- **15 color negatives, 4 slide films and Tri-X**, with their own sensitivity, curves and sharpness, pushed or pulled, on
  35 mm and four other formats. Negatives are printed on six papers, slides seen on a light table or printed too.
- **Halation** follows the light through the film: into the base, back from behind and into the layers again. The ring's size
  comes from the base's thickness, its red from the order of the layers.
- **Grain** is counted: each pixel has large, medium and small crystals, and exposure decides how many develop. Their sizes
  come from the film's granularity.

Halation and grain also work without a film. The datasheets were digitized by
[spectral_film_lut](https://github.com/JanLohse/spectral_film_lut); on the same settings, prints differ from its own by
CIEDE2000 1.2 at most. Not everything is in a datasheet: the dyes of negatives are reconstructed, the granularity of most
films is a related film's or an estimate, how saturated each film is was set against other emulations and a test of real
films, and how strong halation is was set by eye. The profiles say which is which.

## Status

Work goes in four stages, each with its own plan in [docs/superpowers/plans](docs/superpowers/plans). The design is in
[docs/superpowers/specs](docs/superpowers/specs). What it does in less common cases, and what it doesn't do, is in
[docs/behavior-and-limits.md](docs/behavior-and-limits.md).

1. Engine, Edit and Crop tabs, edits file, HDR, export (done)
2. Film, halation, grain (done)
3. Folders, writing back to Apple Photos, Live Photos (done)
4. Retouch, presets, copying edits

## Speed

The engine is written in Metal and works in linear Rec.2020 with 16-bit floats from the file to the screen.

On an M4 Pro, in milliseconds, for a 24 MP photo in a 3024 × 1964 view. Five runs of `retusor-bench`:

| | Typical | Slowest | Target |
| --- | ---: | ---: | ---: |
| Light, color or effects slider | 2.6 | 3.0 | 16 |
| Curve slider | 0.5 | 0.7 | 16 |
| Film or halation slider | 13.2 | 14.0 | 16 |
| Grain slider | 8.4 | 9.2 | 16 |
| Print slider | 6.8 | 7.1 | 16 |
| Light slider with film, halation and grain on | 10.9 | 12.9 | 16 |
| Light slider while thumbnails are made beside it | 2.7 | 4.7 | 16 |
| Noise reduction slider | 10.4 | 11.8 | 50 |
| Perspective slider | 6.3 | 7.6 | 50 |
| HEIC, 24 MP: first image | 69 | 98 | 100 |
| HEIC, 24 MP: full quality | 229 | 321 | 500 |
| ProRAW, 12 MP: first image | 75 | 95 | 100 |
| ProRAW, 12 MP: full quality | 113 | 123 | 2000 |
| RAW, 48 MP: full quality | 105 | 115 | 2000 |
| Folder of 2,000 HEIC: listed | 30 | 34 | 60 |
| Folder of 2,000 HEIC: dates and sizes read, the first time | 476 | 523 | 1000 |
| Export to JPEG, 24 MP, every tool of Edit in use | 202 | 223 | 3000 |
| The same with film, halation and grain | 382 | 392 | 3000 |
| Saving a Live Photo: each frame of its video, with film | 14.7 | 16.2 | 16 |

"Typical" is the middle run's median, "slowest" the worst run's 95th percentile. While macOS scans files in the background,
the first image of a HEIC can take a few milliseconds more than its target. The frame of a video was over its
target in one run of five, by 0.2 ms; nobody waits for a single one.

## Building

Open `Retusor.xcodeproj` in Xcode 27 and run the **Retusor** scheme, or:

```sh
xcodebuild -project Retusor.xcodeproj -scheme Retusor -destination 'platform=macOS' -derivedDataPath build build
```

Everything but the interface lives in the `Packages/RetusorKit` package, tested from the command line. Some tests use
real iPhone photos, which `scripts/fetch-samples.sh` downloads (see [docs/samples.md](docs/samples.md)).

```sh
swift test --package-path Packages/RetusorKit
swift run --package-path Packages/RetusorKit -c release retusor-bench
```

## Origin

Retușor started as a fork of [Compositor](https://github.com/robbietilton/Compositor), a layered image editor, and
keeps some of its controls and crop math. Both are under the MIT license: see [LICENSE](LICENSE) and
[THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md). The photos in the pictures above are
from [raw.pixls.us](https://raw.pixls.us), CC0, and [apple-hdr-heic](https://github.com/johncf/apple-hdr-heic), MIT.
