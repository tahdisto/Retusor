<img src="docs/images/icon.png" width="128" alt="">

# Retușor

A native photo editor for macOS, made for iPhone photos. Open a photo, develop it, export it. The original is never
changed: edits are kept in a small file beside it, `IMG_0001.HEIC.retusor`.

![Retușor with a ProRAW photo of a lake open](docs/images/window.jpg)

It needs macOS 27 and a Mac with Apple silicon.

## What it does

- **Opens** HEIC, JPEG, PNG, TIFF, WebP, ProRAW and other RAW files, from disk or from Apple Photos.
- **HDR**, switched on or off for each photo. The screen shows as much of it as it can, and HEIC and JPEG files keep it.
- **Light and color:** exposure and tones, white balance in kelvins for RAW, curves, an eight-color mixer, color grading.
- **Effects and detail:** texture, clarity, dehaze, vignette, sharpening, noise reduction, lens corrections.
- **Crop:** aspect ratios, rotation, straightening, perspective, and guides that straighten the photo by its walls.
- **Export** to JPEG, HEIC, TIFF and PNG with metadata and location kept, unless they're switched off.

Film emulation, halation and grain, modeled on how film works rather than laid over the picture, come next.

## Status

Work goes in four stages, each with its own plan in [docs/superpowers/plans](docs/superpowers/plans). The design is in
[docs/superpowers/specs](docs/superpowers/specs).

1. Engine, Edit and Crop tabs, edits file, HDR, export (done)
2. Film, halation, grain
3. Folders, writing back to Apple Photos, Live Photos
4. Retouch, presets, copying edits

## Speed

The engine is written in Metal and works in linear Rec.2020 with 16-bit floats from the file to the screen.

On an M4 Pro, in milliseconds, for a 24 MP photo in a 3024 × 1964 view. Ten runs of `retusor-bench`, with macOS scanning
files in the background:

| | Typical | Slowest | Target |
| --- | ---: | ---: | ---: |
| Light, color or effects slider | 2.6 | 3.5 | 16 |
| Curve | 0.5 | 0.7 | 16 |
| Noise reduction slider | 10.3 | 12.4 | 50 |
| Perspective slider | 6.2 | 7.8 | 50 |
| HEIC, 24 MP: first image | 76 | 102 | 100 |
| HEIC, 24 MP: full quality | 215 | 375 | 500 |
| ProRAW, 12 MP: first image | 74 | 78 | 100 |
| ProRAW, 12 MP: full quality | 111 | 116 | 2000 |
| RAW, 48 MP: full quality | 103 | 116 | 2000 |
| Export to JPEG, 24 MP, every tool in use | 202 | 220 | 3000 |

"Typical" is the middle run's median, "slowest" the worst run's 95th percentile. The first image of a HEIC went 1–2 ms over its
target in two of the ten runs.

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
[THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md). The photo in the picture above is from
[raw.pixls.us](https://raw.pixls.us), CC0.
