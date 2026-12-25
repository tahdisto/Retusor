<img src="docs/images/icon.png" width="128" alt="">

# Retușor

A photo editor for macOS: open a photo, develop it, export it. Built for iPhone photos (HEIC, JPEG, PNG, ProRAW and
plain RAW), with film emulation, halation and grain modeled on how film works rather than laid over the picture.

It needs macOS 27 and a Mac with Apple silicon. The original photo is never changed: edits are kept in a small file
beside it, `IMG_0001.HEIC.retusor`.

## Status

Work goes in four stages, each with its own plan in [docs/superpowers/plans](docs/superpowers/plans):

1. Engine, Edit and Crop tabs, edits file, export (in progress)
2. Film, halation, grain
3. Folders and Apple Photos
4. Retouch, presets, copying edits

The design is in [docs/superpowers/specs](docs/superpowers/specs).

## Building

Open `Retusor.xcodeproj` and run the **Retusor** scheme, or:

```sh
xcodebuild -project Retusor.xcodeproj -scheme Retusor -destination 'platform=macOS' -derivedDataPath build build
```

Everything but the interface lives in the `Packages/RetusorKit` package, tested from the command line:

```sh
swift test --package-path Packages/RetusorKit
```

## Origin

Retușor started as a fork of [Compositor](https://github.com/robbietilton/Compositor), a layered image editor, and
keeps its sliders, panels and crop tool. Both are under the MIT license: see [LICENSE](LICENSE) and
[THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md).
