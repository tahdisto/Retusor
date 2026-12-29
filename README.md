<p align="left"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/icon-dark.png"><img src="docs/images/icon.png" width="108" alt="Retușor icon"></picture></p>

# Retușor

Retușor is a native photo editor for the Mac, made for photos from the iPhone. Go through your folders and Apple Photos, develop a photo, then export it or save it back. The original is never changed.

What sets it apart is film. The Film tab isn't a set of filters: the photo is exposed on a film, developed and printed on photographic paper, step by step, with halation and grain that come from the film's physical properties.

It's free and open source, so you can download the Xcode project and add, remove or modify any feature to fit your workflow.

![Retușor with a photo of a lake on Fujicolor Natura 1600, folders and presets on the left, and the Film tab with the same presets and the films on the right](docs/images/window.jpg)

## Installation

1. Download the disk image (`.dmg`) from the [latest release](https://github.com/tahdisto/Retusor/releases/latest) and open it.
2. Drag **Retusor** onto **Applications**, then eject the disk.
3. Open Retusor from your Applications folder, not from the disk. The first time, macOS says it can't check the app, because it isn't notarized by Apple. Click **Done**.
4. Within an hour, go to **System Settings → Privacy & Security**, scroll down to **Security** and click **Open Anyway**. Confirm with your password, then open the app.

macOS asks again after each new version, and so does the app for access to your photos. It needs macOS 27.0 or later on a Mac with Apple silicon.

You can also build Retușor from source, see [Building](#building).

## Features

### Library
- Folders on your disk and Apple Photos side by side: Recents, Favorites and albums
- A grid and a filmstrip whose thumbnails show your edits; arrow keys go from photo to photo
- Folders follow what happens on the disk, also when they're renamed or their disk is disconnected
- A RAW and its JPEG or HEIC are shown as one photo
- Save to Photos (⌘S) keeps the settings with the finished photo, to go on from next time, for one photo or all that are selected. Photos can always revert to the original
- Live Photos stay live, with the same look on the still and on the video

![A folder in the grid, its photos with different presets](docs/images/grid.jpg)

### Light and color
- Exposure, contrast, highlights, shadows, whites and blacks
- White balance with an eyedropper and Auto, in kelvins for RAW; vibrance and saturation
- Curves: a parametric one, and point curves for RGB and for each channel
- A mixer with the hue, saturation and luminance of eight colors
- Color grading with wheels for shadows, midtones and highlights
- A histogram whose triangles light up when highlights or shadows are clipped, and mark where on the photo
- An ⓘ beside every tool says what it does. Settings can hide them

### Film
- 15 color negatives, 4 slide films and Tri-X from Kodak, Fuji and Agfa, each with a preview of your own photo
- Half frame, 35 mm, 6 × 4.5, 6 × 7 and 4 × 5 in; exposure, and push or pull in development
- Color prints on six papers, slides on a light table or printed, black-and-white on graded paper, with print exposure and color filters
- Halation: light goes through the film, comes back from behind and exposes it again. The ring's size comes from the thickness of the base, its red from the order of the layers
- Grain: crystals of three sizes, counted for each pixel. Exposure decides how many of them develop
- Halation and grain also work without a film

### Masks
- Light, color, texture, clarity, dehaze and sharpness for a part of the photo: a linear or a radial gradient, a brush, the subject or each person, found on your Mac
- The brush with its eraser corrects any mask, and every mask can be inverted. Up to eight on a photo
- Masks keep their place when the photo is cropped, turned or straightened, and the film sees their light

![The Masks tab: a linear gradient darkens the sky, a radial one brightens the grass, with its handles on the photo](docs/images/masks.jpg)

### Remove Background
- One button leaves only the subject, and brings the background back (⇧⌘K). PNG and TIFF files stay transparent

### Retouch
- Paint over a spot, a wire or a leaf, and it's restored from the best place around it, with its light fitted to the edge
- Every stroke stays a setting: select it by its mark, delete it, undo it, or hide all of them to compare
- The brush keeps its size on the screen, so zooming in paints more finely. Shift draws a straight line
- Strokes go along with film, HDR, export and Apple Photos

### Presets and copying
- Copy the edits of one photo (⌘C) and paste them onto another, or onto hundreds selected in the grid. One undo takes it all back, and leaves what you changed since
- ⇧⌘C asks which groups to copy, from white balance to grain
- Revert to Original in a photo's right-click menu takes all edits off the selected photos, in one step you can undo
- Presets as thumbnails of your photo on the Film tab, and by name in the sidebar: rest the pointer on one to see it on the photo, click to apply it. Eight looks on film come along, and any photo's look can be saved as another

### Effects, detail and optics
- Texture, clarity, dehaze and vignette
- Sharpening with a mask, and noise reduction for luminance and color
- Lens profiles, distortion and chromatic aberration

### Crop
- Aspect ratios, also your own, rotation, flipping and straightening
- Vertical and horizontal perspective, and guides you draw along walls to straighten the photo

### HDR
- Switched on or off with a button over the photo, or for all photos selected in the grid
- Shown as bright as the screen can
- HEIC and JPEG files keep it

### Files
- Opens HEIC, JPEG, PNG, TIFF, WebP, ProRAW and other RAW files
- Exports JPEG, HEIC, TIFF (16-bit) and PNG, with quality, size and color profile: sRGB, Display P3 or Adobe RGB
- Exports many photos at once, each with its own edits, to a folder where nothing is ever replaced. You can go on editing meanwhile
- Metadata and location are kept, unless you switch them off
- Edits are saved by themselves in a small file beside the photo, `IMG_0001.HEIC.retusor`

### Workspace
- Follows Apple's Liquid Glass design, in light and dark
- Hold `\` to see the original, press F for the photo alone, R to crop, Q to retouch and M for masks
- Undo and redo for every photo until you quit

## Tech stack

![Swift 6](https://img.shields.io/badge/Swift%206-F05138?logo=swift&logoColor=white)
![SwiftUI](https://img.shields.io/badge/SwiftUI-0A84FF?logo=swift&logoColor=white)
![AppKit](https://img.shields.io/badge/AppKit-5E5CE6?logo=apple&logoColor=white)
![Metal](https://img.shields.io/badge/Metal-6E6E73?logo=apple&logoColor=white)
![Core Image](https://img.shields.io/badge/Core%20Image-BF5AF2?logo=apple&logoColor=white)
![PhotoKit](https://img.shields.io/badge/PhotoKit-FF9F0A?logo=apple&logoColor=white)
![AVFoundation](https://img.shields.io/badge/AVFoundation-30B0C7?logo=apple&logoColor=white)
![Xcode 27](https://img.shields.io/badge/Xcode%2027-147EFB?logo=xcode&logoColor=white)
![Python](https://img.shields.io/badge/Python-3776AB?logo=python&logoColor=white)
![macOS 27](https://img.shields.io/badge/macOS%2027-1D1D1F?logo=macos&logoColor=white)

- **Swift 6**, with **SwiftUI** for the window, the panels and the sliders, and **AppKit** for the canvas, the grid and the filmstrip
- **Metal**: an engine of its own, in linear Rec.2020 with 16-bit floats from the file to the screen. Each slider redraws a 24 MP photo in under 16 ms on an M4 Pro
- **Core Image** and **Image I/O** for reading RAW and HDR gain maps and for writing files, **Vision** for finding subjects and people
- **PhotoKit** for Apple Photos, **AVFoundation** for the video of Live Photos
- **Swift Package Manager** and **Swift Testing**: everything but the interface is in the `RetusorKit` package, with about 900 tests
- **Python** for [tools/film-profiles](tools/film-profiles), which turns digitized datasheets into the film profiles
- No third-party libraries. The app runs in the sandbox

`RetusorKit` is made of modules that know as little as possible of each other:

| Module | What it does |
| --- | --- |
| `Edits` | Settings, history and the format of the edits file |
| `Film` | Films and papers: from datasheets to numbers for the shaders |
| `Engine` | The Metal renderer and its shaders |
| `Decode` | Photo files into pictures for the engine |
| `Retouch` | Painted strokes: where to copy from, and fitting it in |
| `Subjects` | Subjects and people in a photo, as masks |
| `Library` | Folders, thumbnails, Apple Photos, saved edits and presets |
| `Export` | Finished photos and the video of Live Photos |
| `Editor` | What the window shows and does, without the window |

## Requirements

- macOS 27.0 or later on a Mac with Apple silicon
- Xcode 27 or later (to build from source)

## Building

Open `Retusor.xcodeproj` and run the **Retusor** scheme. `scripts/package.sh` builds the disk image that's offered for download.

The tests run from the command line. Some use real iPhone photos, which `scripts/fetch-samples.sh` downloads (see [docs/samples.md](docs/samples.md)).

```sh
swift test --package-path Packages/RetusorKit
```

## License

MIT — see [LICENSE](LICENSE).

Retușor started as a fork of [Compositor](https://github.com/robbietilton/Compositor) (MIT). The films' datasheets were digitized by [spectral_film_lut](https://github.com/JanLohse/spectral_film_lut) (MIT); what datasheets don't say, such as the strength of halation, is estimated. See [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md). The photos in the pictures above are from [raw.pixls.us](https://raw.pixls.us) (CC0) and [apple-hdr-heic](https://github.com/johncf/apple-hdr-heic) (MIT).
