# Retușor: a photo editor with film emulation

Date: 2026-12-24
Status: approved by the user on 2026-12-24. Masks and batch export were added for version 0.8 and approved on 2026-12-28; Remove Background was asked for the same day.

Markers in the text: **[user's decision]** — the choice was made in conversation; **[my decision]** — proposed by me, can be changed before work starts. Everything without a marker follows from these decisions.

## 1. Why

We need a fast native photo editor for macOS for personal use: an analog of Lightroom in purpose and of Photomator in feel, with a separate "Film" tool. The tool must model the passage of light through a negative and printing on photographic paper, not apply a ready-made color filter. The reference for how it works is Dehancer.

It is made for photos from iPhone 16 Pro and iPhone 17, mostly HEIC. JPEG, PNG and RAW from iPhone are fully supported, and so are Live Photos **[user's decision]**.

The base is a fork of `tahdisto/Compositor` (a Photoshop analog, MIT). Only what relates to photo processing remains of it.

### Success looks like this

- You open a folder or a Photos album, pick a photo, and edit without delays.
- You turn on Portra 400 printed on Endura: overexposure rolls off softly into the paper, a reddish halo appears around bright lights, grain is built from the crystals of the emulsion rather than lying on top.
- Edits from one frame are transferred to others in two clicks.
- Originals are always untouched.

### What must not happen (a failure, even if it technically works)

- The film feels like a LUT on top of a finished picture, and grain and halation feel like an overlaid texture and glow.
- A slider lags behind the hand.
- The app damages an original or changes the Photos library without asking.

## 2. Scope

### In the first version

- A browser of folders on disk and the Apple Photos library **[user's decision]**
- Basic adjustments: light, color, curves, color mixer, tonal color grading, effects, sharpening, noise, optics, perspective, crop
- The "Film" tool (Film): film emulation, halation, grain. Halation and grain are modeled from the physical parameters of the emulsion and base, not applied as a filter **[user's decision]**
- Film for photos and printing on photographic paper **[user's decision]**
- Retouching: removal of spots and small objects **[user's decision]**
- Presets, copying and pasting edits **[user's decision]**
- Export of a single photo: JPEG, HEIC, TIFF 16-bit, PNG

### Added in version 0.8

- Masks: a brush, linear and radial gradients, the subject and people found by macOS **[user's decision, 2026-12-28]**
- Export of several photos to a folder, and saving the edits of several photos to Apple Photos **[user's decision, 2026-12-28]**
- Remove Background, with a button of its own and the system's libraries **[user's decision, 2026-12-28]**

### Not included

- Layers, layer masks, selections, painting with color, text, shapes, GIF, video, PSD, `.comp` projects, MCP
- Masks by color, by brightness and of the sky. The user did not choose them; macOS finds no sky in ordinary photos
- A Lightroom-style catalog: import into a database, ratings, flags, search
- Motion picture film and print film in the selection list. The profile converter will support them, they will not appear in the interface **[my decision]**
- An "effect strength" slider for film as a whole: mixing a developed frame with an undeveloped one is physically meaningless **[my decision]**
- LUT import (`.cube`), scratches, dust, gate weave
- App Store, auto-updates, signing for distribution

## 3. Constraints

- **Platform:** macOS 27.0+, Apple silicon only **[my decision]**. There is no reason to support old systems. It is built with Xcode 27.3.
- **Stack:** Swift, SwiftUI, AppKit where control is needed (canvas, thumbnail grid), Metal. The app has no third-party dependencies.
- **Licenses:** the fork is under MIT, `spectral_film_lut` is under MIT. Their notices are kept in `LICENSE` and `THIRD-PARTY-NOTICES.md`. The code and data of `spektrafilm` (GPL-3.0, CC BY-SA) are not used: do not copy and do not port.
- **Network:** the app itself makes no network requests. Two exceptions are performed by the system: downloading originals from iCloud Photos and Apple's RAW decoder models, the second only when the user presses a button. Updates via Sparkle must be removed: they currently point to the feed of the original Compositor, and the app would update itself into it.
- **Sandbox** stays enabled **[my decision]**. The user grants access to folders through the system dialog, the app remembers it with bookmarks. Entitlements are needed to read and write selected folders and for the photo library. The fork's exceptions for ChatGPT, Claude, Sparkle and the network are removed.
- **Signing:** the app is signed locally, without a certificate or an Apple ID. macOS asks for access to Photos again after a build, which is fine: builds are rare **[user's decision, 2026-12-25]**.

## 4. Approaches considered

| Approach | For | Against |
| --- | --- | --- |
| **A. Own core on Metal** — chosen | Linear light from RAW to screen, full control over the stage cache and multi-pass effects | The most new code |
| B. Core Image with custom shaders | Less code, the system tiles large files and manages color itself | Weak control over the cache; halation and grain run into speed limits |
| C. Extend the fork's engine | Fast first build | Processing runs on the CPU over the developed picture: ~530 ms on 24 MP with Shadows and Clarity by the author's measurements; highlights are clipped before the film |

**A was chosen [user's decision]:** our own core on Metal; panels, retouching and export are taken from the fork. Core Image remains in two places: the system RAW decoder and reading/writing files.

For the film itself there were also two paths:

- **One ready-made LUT per "film + paper" pair.** Simple, but halation before development and grain in negative density are impossible. That is just a filter. Rejected.
- **A chain of stages with spectral computation.** Chosen. The spectral integrals are collapsed into tables between the spatial stages, so only pointwise operations and blurs remain on the GPU.

## 5. What we take from the fork

Starting point: commit `17e0b7f`.

| What we take | How |
| --- | --- |
| Camera Raw panels: sliders, colored tracks, curves, mixer, color wheels, histogram, clipping indicators | Appearance and behavior are kept, the binding changes from `EditorSession` to the new edit model |
| Camera Raw settings models | Ranges and default values are kept |
| Crop: frame, aspect ratios, snapping, perspective guides | Geometry without being tied to layers |
| Retouching: `HealPixels.c` | Its idea is kept, copying from the best place nearby and fitting the tone; written anew for floating point |
| RAW detection, as-shot white balance, JPEG, TIFF and PNG encoding | Almost unchanged |
| Sliders, number entry by dragging, keyboard shortcuts | As is, extra commands are removed |
| Tests for everything listed | Moved together with the code |

Everything else is deleted, including `CompositorMCP`, `libwebp`, Sparkle, release scripts, the update feed and the fork's CI. WebP files still open using system facilities.

Slider formulas are written anew for linear light, so the same numbers will not give the same result as in the fork. The target is the character of the action, not a pixel match.

**Copying [my decision]:** the fork's history is preserved, work goes on in the `photo-editor` branch, removal of the excess is done in separate commits. This specification already lies in the folder, so the repository is pulled into the existing folder without overwriting it. Nothing is pushed to GitHub without the user's request.

**Name [user's decision]:** Retușor. In code, paths and the file extension — `Retusor` without diacritics, identifier `local.retusor.app`. The project folder on disk is not renamed.

## 6. Interface

The reference is Photomator: dark, calm, the photo takes the main place. One window.

```
┌──────────────┬──────────────────────────────────────┬──────────────────┐
│ PHOTOS       │                                      │ Edit Masks Film  │
│  Recents     │                                      │ Crop Retouch     │
│  Favorites   │                                      ├──────────────────┤
│  Albums ▸    │                                      │ histogram        │
│              │              photo                   │ ▾ Light          │
│ FOLDERS      │                                      │   Exposure  ──●─ │
│  ▸ Trip 12   │                                      │   Contrast  ●─── │
│  + Add…      │                                      │ ▸ Color          │
│              ├──────────────────────────────────────┤ ▸ Curve          │
│ PRESETS      │ ▢ ▢ ▣ ▢ ▢ ▢ ▢   filmstrip            │ ▸ …              │
└──────────────┴──────────────────────────────────────┴──────────────────┘
```

- **Liquid Glass [user's decision, 2026-12-24]:** the window follows Apple's guidelines for macOS 27.
  - Glass is only for what floats over the photo: the toolbar, the panel, the zoom control, notices. Inside the panel, buttons are glass too, and a slider's knob turns to glass while it's held **[user's decision, 2026-12-25]**; the histogram and the curve are not.
  - The system's own toolbar, inspector, sheets and popovers are used, without backgrounds of ours.
  - The photo lies under the toolbar and the panel. Fitted to the window, it takes the part they leave free; enlarged, it runs underneath.
  - The toolbar holds icons, and HDR in letters, with one prominent button, Export. Everything in it is also in the menus.
- **Two center modes:** a thumbnail grid and a single frame with a filmstrip. Space, Return or a double click opens a frame, Esc returns to the grid. With a photo open, Space stays the hand **[my decision]**. The arrows step from photo to photo. In the grid nothing can change a photo that isn't on screen.
- **Viewing:** fit to window, 100%, smooth zoom, the `\` key shows the original while held.
- **Panels are hidden** with keys; `F` leaves only the photo on screen.
- **Hints [user's decision, 2026-12-29]:** a small ⓘ beside every tool, and beside the rows of the export sheets and Settings, says what the tool does when pointed at, also while the tool is off. The text appears beside the panel, so it covers none of the tools and doesn't take the keyboard. Show Hints in Settings removes the marks and the hints. Tooltips that name a button without a title or give its key stay **[my decision]**. VoiceOver reads the text with the tool, whether the marks are shown or not.
- **Language [user's decision]:** English only. No translation or string catalogs are made.
- **Undo:** each photo has its own edit history within a session. One slider drag is one step.

### The Edit tab (Edit)

| Section | Contents |
| --- | --- |
| Light | HDR switch, exposure, contrast, highlights, shadows, whites, blacks |
| Color | white balance (Kelvin and tint for RAW, a relative scale for other formats), eyedropper, auto, vibrance, saturation |
| Curve | parametric and point: combined, R, G, B |
| Mixer | 8 colors: hue, saturation, luminance |
| Color grading | shadows, midtones, highlights, balance |
| Effects | texture, clarity, dehaze, vignette |
| Detail | sharpening (amount, radius, masking), luminance and color noise |
| Optics | lens profile, if the file has one, chromatic aberration, defringe, distortion |

For iPhone photos, sharpening and noise reduction are zero by default: the phone has already done both.

Camera calibration, Point Color and Glow are removed. Grain and halation move to the "Film" tab.

### The Film tab (Film)

At the top are the presets as thumbnails of the current frame, three in a row, with a button that saves one **[user's decision, 2026-12-29]**. They are the same presets as in the sidebar and work the same way.

The three sections below are enabled independently. If film is off, halation and grain are computed on a neutral virtual emulsion: the physics is the same, but the color and tone of the photo do not change.

1. **Film**
   - film selection: a grid of thumbnails with the current frame, one group at a time: Negative, Slide, B&W
   - Format: Half Frame, 35mm (default), 6×4.5, 6×7, 4×5
   - Exposure: −3…+3 EV, with a Compensate in Print toggle (on)
   - Push/Pull: −1…+2 stops, up to +3 for B&W
   - Color Separation: the strength of interlayer effects, each film has its own default value
   - **Print:** Paper, Print Exposure ±2 EV, color head C/M/Y ±50 CC; for B&W paper — Grade −1…5. The sliders go by the picture **[my decision]**: up is a lighter print, and more of the color named
2. **Halation** — parameters of the film, not of a glow:
   - Anti-Halation Layer: how much the layer absorbs reflected light, from "as on this film" to completely removed
   - Base Thickness: thickness of the base in micrometers, sets the halo radius; by default taken from the format
   - Emulsion Scatter: light scattering inside the emulsion, in micrometers
   - Layer Penetration: how deep the reflected light reaches, shifts the halo from red to orange
   - Highlight Recovery: by how many stops to restore brightness to sources clipped by the camera, 0…8, 3 by default. Only the halo gets this light, not the picture itself
3. **Grain** — parameters of the emulsion, not of noise:
   - Crystal Size: crystal size relative to the film data, ×0.5…×3
   - Size Variation: spread of sizes
   - Dye Cloud: diameter of the dye cloud around a crystal, in micrometers

   There is no separate "grain strength" slider: visibility follows from crystal size, frame format, exposure and development, as in reality.

A slide is shown by default as viewed by transmitted light. Of the papers, only reversal paper is available for it: ordinary paper is designed for a negative and would give an inversion.

### The Crop tab (Crop)

Crop with aspect ratios, rotation, horizon straightening, flipping, vertical and horizontal perspective, guides.

The whole frame is shown and the crop stays inside it: what perspective pushes out of the frame can't be cropped back in **[my decision]**.

### The Masks tab (Masks)

A mask is a part of the photo with changes of its own: light, color, texture, clarity, dehaze and sharpness, added to those of the Edit tab.

**[my decisions, 2026-12-28]**
- A mask is one shape, a linear gradient, an ellipse, the subject, people or nothing, and strokes of the brush over it, which add or erase. At most eight on a photo.
- Outside a mask nothing changes that could be seen. A mask over the whole photo gives what the same sliders on the Edit tab give. Where masks lie over each other their changes add up, no further than a slider goes.
- Inverting turns the mask into its opposite; what is painted afterwards still adds.
- Masks stay on the same thing in the photo when it's cropped, turned or straightened.
- The subject and people are found on the Mac, without the network. What was found is kept with the edits, so another version of macOS doesn't change an old photo. Its edge can be corrected with the brush.
- People who stand so close that macOS can't tell them apart are offered as one choice, all of them.
- A red wash shows the mask while it's painted or dragged, while it changes nothing yet, and when it's switched on.
- Curve, mixer, color grading, film, halation and grain have no masks. On film, masks change the light the film gets.
- The tab says that only the still of a Live Photo is changed by masks.
- Keys: M opens and leaves the tab, O shows the wash, X changes between brush and eraser, `[` and `]` change the size, with Shift the hardness, Delete deletes the selected mask.
- With five tabs the panel is at least 340 points wide.

### Remove Background

A button in the toolbar and an item in the Image menu, `⇧⌘K` as in Preview. macOS finds the subject on the Mac, as for masks; everything else becomes clear. The same button brings the background back.

**[my decisions, 2026-12-28]**
- What was found is kept with the edits: it can be undone, stays when the photo is opened again and goes with the crop. It belongs to one photo and is neither copied nor part of presets.
- The subject is cut out at the very end, so light, film and halation on it are as they were with the background there.
- Clear is shown as squares on the canvas and is transparent in PNG and TIFF files. In JPEG, HEIC, thumbnails and Apple Photos it is white, and the export sheet says which.
- The histogram counts what is left.
- The video of a Live Photo keeps its background.
- A pixel at the edge is part subject and part background, so it has some of the old background's color. It gets the color the subject has beside it, from pixels at least 80% subject, as far around as the mask is soft. Where nothing near is that solid, as in thin hair, it keeps its own.
- The edge is as macOS finds it and can't be corrected by hand. When no subject is found, a message says so and nothing changes.

### The Retouch tab (Retouch)

One brush: size and hardness. Paint over a spot and it is restored from its surroundings. Each stroke is a separate point on the photo, it can be selected and deleted, and is one undo step. There is no Done or Cancel.

**[my decisions, 2026-12-26]**
- The painted place is copied from the place around it that fits best, and its tone is fitted to its edge. Long thin strokes are done in pieces, each from its own place.
- A stroke remembers where its texture came from. Repeating it on opening, in a thumbnail or in a file only copies, and gives the same pixels every time.
- The brush's size is in points on the screen, 4 to 200: zooming in paints finer. Shift paints a straight line.
- Strokes outside the crop are kept and counted, not shown.
- The tab says that only the still of a Live Photo is retouched.
- Keys: Q opens and leaves the tab, `[` and `]` change the size, with Shift the hardness, H hides the marks, Delete deletes the selected stroke, Option with the arrows goes from stroke to stroke.

## 7. Processing pipeline

Working space: linear Rec.2020, 16-bit floating point, highlights brighter than white are not clipped.

```
 1 Decoding        HEIC, JPEG, PNG or RAW → linear light
 2 Retouch         patches in original coordinates
 3 Noise           reduction on source pixels
 4 Geometry        manual distortion, perspective, rotation, crop
 5 Light & color   white balance, exposure, tones, mixer, vibrance   ┐ with the changes
 6 Effects         texture, clarity, dehaze, sharpening, vignette    ┘ inside masks
 7 Halation        in linear light, before development
 8 Film            layer exposure → crystal development (grain) → print
   or neutral development on a virtual emulsion
 9 Finish          curve, color grading, removing the background
10 Output          screen or file profile
```

### Rules

- **Full support** means: all tools, including film, halation and grain, the edit file, export and saving to Photos.

| Format | What is taken into account |
| --- | --- |
| HEIC (primary) | 12, 24 and 48 MP, HDR gain map, Display P3 |
| JPEG | gain map, if present ("Most Compatible" mode), any embedded profile |
| PNG | 8 and 16 bits, transparency is kept when exporting to PNG, white is placed underneath for JPEG and HEIC |
| ProRAW (iPhone 16 Pro) | DNG 12 and 48 MP, JPEG Lossless, JPEG XL Lossless and Lossy compression |
| Ordinary RAW | DNG from third-party cameras on iPhone, including on models without ProRAW, such as iPhone 17 |

- **HEIC, JPEG and PNG** are converted to linear light according to their profile. With HDR off the gain map is not applied to an unedited photo, which looks like an ordinary SDR version. It is blended in when film or halation is on, or gradually, as "Highlights" and exposure are lowered, without a jump at zero.
- **HDR [user's decision, 2026-12-25]** is a switch in the Light section, for each photo, saved with its edits. A photo with a gain map opens with it on, as on the iPhone; any other opens with it off **[my decision]**.
  - On screen the map is applied as far as the screen can go above white at the moment, as ISO 21496-1 describes. The last stages (curve, grading) give brighter light what they give white, and its extra brightness back.
  - HEIC and JPEG are exported with the ordinary picture and a gain map, which has a channel for each color so that bright colored lights stay as they were. TIFF and PNG get the ordinary picture.
  - With film on there is no HDR **[my decision]**: paper and a slide on a light table have a white of their own. The switch is dimmed, the setting is kept. Halation and grain without film leave HDR as it is.
  - The same switch is a button in the toolbar, seen from every tab, and an item in the Image menu. The button says "HDR", as there's no symbol for it, and is gray when it's on: blue is for Export **[user's decision, 2026-12-29]**.
  - For all photos selected in the grid it's in the right-click menu and the Image menu, as "Turn On" and "Turn Off": what they're at now is in their edits, which a menu can't wait for. It's one step that can be undone. Photos on film are left as they are, and a message says so **[user's decision, 2026-12-29]**.
  - The "HDR" mark on a thumbnail follows the edits: it goes when HDR is turned off or the photo is put on film. The library can't tell it of a photo in Apple Photos: there it's known while the edits here have HDR switched on, and of a photo saved there from here, until the app quits or it's edited elsewhere **[2026-12-29]**.
  - ProRAW shows no HDR until it is switched on. Then its lights are taken from the system's extended rendering, and the tones under white stay as they were.
- **The gain map is the basis of film for HEIC.** It holds the brightness of lights and sky that the SDR version clipped. If there is no map (PNG, old JPEG), the brightness of clipped sources is set by the Highlight Recovery parameter.
- **RAW** is decoded by the system into linear light: without a tone curve, without gamut compression, preserving highlight headroom. ProRAW without film opens looking similar to its appearance in Photos, with the tone map and the tone curve from the file. With film, both are removed, and the film is exposed so that the photo is as light as Photos shows it **[my decision]**: the phone underexposes to spare the sky.
- **A file that was cut short** while it was copied opens with a message, as far as it goes: the system itself calls such a file complete.
- **RAW from other cameras** opens if macOS supports it, but nothing is specifically tuned for it.
- **The decoder version** is the newest available for the file and is remembered in the edits. If it needs an Apple model that is not on disk, the previous version is used, and the app offers a download button.
- **The lens profile** is applied by the decoder, before retouching, and only as "on/off". Switching decodes the frame again and recomputes the patches in their previous places. No profile in the file — no toggle.
- **Retouched places** are laid into a second copy of the decoded photo, so nothing after decoding has to know about them. The copy takes 283 MB for 24 MP and 556 MB for 48 MP while a photo with strokes is open.
- **White balance** is computed in the core, without decoding again. If on real photos the difference from the decoder is visible to the eye, after the slider is released the frame is decoded again with the exact value.
- **Immutability:** HEIC, JPEG, PNG and TIFF without edits are displayed and exported with a deviation of no more than 1/255 per channel. Neutral development is applied only to RAW.
- **Film for HEIC, JPEG and PNG:** before stage 7 the camera tone curve is approximately removed, otherwise contrast would stack twice. iPhone local processing cannot be fully undone, so film from RAW will be more accurate.
- **Neutral development** for RAW: an S-curve with a soft roll-off into white, middle gray stays in place.
- When film is on, the tone curve is set by the film and paper, and neutral development is not applied.
- **Masks** are worked out for each rendered pixel from its place on the photo, so they are the same on the canvas, in tiles of a file and in a thumbnail. All of them are applied in the one pass of light and color.
- **The histogram and the clipping marks** of an HDR photo are those of the photo itself, as bright as a file can have it, and not of what the screen can show at the moment **[2026-12-28]**. Red, green and blue are drawn on one scale, as light brighter than white, all of it at the right end, isn't the same share of each **[2026-12-29]**.

### Speed

Speed is tuned for an M4 Pro **[user's decision, 2026-12-24]**.

- Only the visible area is rendered, at screen resolution. At 100% — the visible portion with a margin for blurs.
- The result of each stage is cached by the values of its settings. Moving a slider recomputes only the stages after it. Everything from white balance to the neutral development is one stage and, unless something needs a blur, one pass of the GPU: reading and writing the picture costs more than the arithmetic.
- If three frames in a row do not fit the budget, half resolution is allowed while dragging, with a final pass after release.

| Operation (24 MP HEIC, canvas 3024×1964, M4 Pro) | Target |
| --- | --- |
| Light, color, film, halation, grain, curve: slider → frame, p95 | ≤ 16 ms |
| The same inside a mask, painting a mask and dragging a gradient, p95: with eight masks, on film with four / on film with eight | ≤ 16 ms / ≤ 20 ms |
| Noise, perspective: slider → frame, p95 | ≤ 50 ms |
| Retouch stroke up to 200 px | ≤ 300 ms |
| Open HEIC 24 MP: first image / final | ≤ 100 ms / ≤ 500 ms |
| Open ProRAW 48 MP: first image / final | ≤ 100 ms / ≤ 2 s |
| Export JPEG with film, grain, halation | ≤ 3 s |
| Batch export with film, each photo | ≤ 0.7 s |
| Light slider while a batch is exported, p95 | ≤ 33 ms |
| Scrolling a grid of 2,000 frames | no dropped frames |

These are targets, not measurements. They are checked by an automated speed test on a Release build; if a target is unreachable, a report about it goes to the user rather than the target being silently changed.

## 8. Film engine

### Data source

`JanLohse/spectral_film_lut`, commit `dd6b3ff`, MIT license: digitized manufacturer datasheets.

A Python script (`tools/film-profiles/`) converts the data once into the app's compact profiles. The finished profiles are stored in the repository, Python is not needed to build the app. The converter uses the data processing of the project itself (`FilmSpectral`) rather than repeating it.

A film profile contains: the spectral sensitivity of the three layers, characteristic curves, dye density spectra, base density, granularity curve, sharpness curve (MTF), ISO, type, strength of interlayer effects. Each group of data has its origin stated: `measured`, `borrowed` or `estimated`.

### How accurate the data is

| Data | State |
| --- | --- |
| Sensitivity and characteristic curves | Digitized from datasheets |
| Dye spectra of color negatives | Datasheets have no separate layer spectra, they are reconstructed from the combined spectrum |
| Granularity of color negatives | The curve shape is taken from the Kodak 5207 motion picture film (except Agfa Vista 100). The level for Kodak films is estimated by the author of the data, for Fuji it is mostly from datasheets. The estimate for Portra 400, 3.7, agrees with its published Print Grain Index on 135 (37 at 4.4×), so the levels are taken as they are |
| Granularity of slides and Tri-X | Level from datasheets; for Velvia, Provia and Kodachrome the curve shape is taken from Ektachrome 100D |
| Interlayer effects | Manufacturers do not publish them. The model is ported from `spectral_film_lut`, it has two quantities: dye inhibition and color masking |
| Base thickness | From datasheets: for Portra 400 0.10 mm for 135 and 120, 0.19 mm for sheet film (the 2010 edition states 0.13 mm for 135) |
| Anti-halation layer | Not in datasheets, the absorption is estimated: a density of 0.35, which lets 3% of the light that enters the base return, against 58% without the layer |

Consequence: the character of the films will be recognizable, but there will be no 1:1 match with Dehancer or a real scan. Dehancer measures prints, we have no such measurements.

### Films and papers in the list

- **Color negative (15):** Kodak Portra 160, 400, 800; Ektar 100; Gold 200; UltraMax 400; Vericolor III; Fuji Superia X-TRA 400, Superia Reala, Pro 160C, Pro 160S, Pro 400H, C200, Natura 1600; Agfa Vista 100
- **Slide (4):** Fuji Velvia 50, Provia 100F; Kodak Ektachrome 100D, Kodachrome 64
- **B&W (1):** Kodak Tri-X 400
- **Color paper (6):** Kodak Endura Premier (default), Supra Endura, Portra Endura; Fuji Crystal Archive DPII, PDII, Super Type C
- **B&W paper:** Kodak Polymax Fine-Art, contrast −1…5
- **Reversal paper, for slides (1):** Kodak Ektachrome Radiance III

The interface offers only the papers compatible with the selected film.

### Stages

1. **Layer exposure.** The pixel color is reconstructed into a spectrum and integrated with the sensitivity of each layer. On the GPU this is a two-dimensional table over chromaticity.
2. **Halation.** The path of light is computed, not a glow around bright places:
   - light passes through the emulsion, scatters, enters the base and reflects off its back side;
   - the reflected fraction depends on the angle and the refractive index: past the critical angle light is reflected entirely, so a real halo looks like a ring;
   - the radius follows from the base thickness (for 0.10 mm — about 150–180 µm on the film, according to the refractive index of the base) and is converted to pixels through the frame format;
   - on the way there and back the light is attenuated by the anti-halation layer;
   - the returned light exposes the red layer first, it is closest to the base, then the green one. Hence the red and orange color, it is not set by hand.

   From these parameters a spread function is computed for each layer, the GPU convolves the exposure with it. Evenly lit areas keep their exposure: the published sensitivity already includes the light that returns. There is no brightness threshold: the halo is visible around bright sources by itself, because they are far brighter than everything else.
3. **Film sharpness.** MTF from the profile, also in micrometers. The part that makes edges crisper is held to a third of a stop: applied without a limit it leaves black lines beside the sun.
4. **Development.** Logarithm of exposure → characteristic curves → densities of the three layers, with interlayer inhibition and color masking per the `spectral_film_lut` model. Both quantities are 0.5, as in the source's interface, except the inhibition of films that this left too much alike or too pale. Theirs is set against other emulations and a test of real films, from 0.25 for Fuji's negatives to 0.7 for UltraMax and 1.5 for Velvia; `SEPARATION` in `convert.py` has them all **[my decision]**. All are `estimated`. The "color separation" slider controls the inhibition: its middle is the film's own, its end twice that, but no more than 1.6, past which colors fall apart. Push/Pull means shot at another speed and developed to match: middle gray stays, contrast and grain change **[my decision]**. It uses real curves where they exist (Portra 800 at 1600 and 3200, Tri-X with different development times). For the other films it is modeled by what the measured ones do, ×1.2 contrast a stop, and the interface marks this.
5. **Grain.** It arises from development itself rather than being added after it:
   - each color layer has three groups of crystals: large sensitive ones, medium and small. Their sizes are fixed, the share of the density each group makes follows exposure: with fixed shares the model misses the datasheets by up to 55%, with changing ones it meets them;
   - from the area of a pixel on the film it is known how many crystals of each group fall on it;
   - exposure and the characteristic curve give the probability of development, the number of developed crystals is random;
   - each developed crystal produces a dye cloud of a given diameter, which extends into neighboring pixels;
   - the layer density is the sum of these clouds, and it is this that gets printed.

   Crystal sizes are fitted so that the granularity matches the profile data in a 48 µm aperture. The behavior emerges by itself: grain is coarser in the shadows of a negative, finer on 6×7 than on 35 mm, push amplifies it, it is weaker in a downscaled view. At high magnification, when a pixel is smaller than a cloud, crystals are computed individually.

   The clouds spread the crystals, not the picture: the film's sharpness was measured with the clouds in it.

   The pattern is tied to the coordinates of the uncropped frame and a fixed random number of the photo: it does not crawl when scrolling, the 100% view matches the export. The app has no ready-made grain textures. The basis is published models: the Nutting formula and the Boolean model (Newson et al., 2017).
6. **Print.** Enlarger light passes through the negative and the color head, exposes the paper, the paper develops along its curves. The print balance is fitted so that 18% gray prints neutral; with exposure compensation — also when over- or underexposed.
7. **Viewing.** The reflectance spectrum of the paper or the transmission spectrum of the slide → color.

Stages 6–7 contain no spatial operations, so they collapse into tables: from the film's density to the light on the paper, the paper's own curve, and from the paper's density to color. They are recomputed when the film, paper or print settings change and must fit within the slider budget.

**Without film** the same physics runs on a virtual neutral emulsion: the photo is converted to density, developed with crystals and converted back. With zero halation and infinitely fine grain the result equals the source.

### Accuracy check

- The reference is `spectral_film_lut` itself. A script saves its result for the 24 ColorChecker patches at exposures −3…+3 EV for each film on the default paper (slides — by transmitted light and on Radiance III) and for Portra 400 on all color papers, Tri-X — on Polymax. Grain, halation and MTF are off, the interlayer quantities are 0.5 and 0.5, and also 0 and 0.
- Requirement: mean ΔE2000 ≤ 0.5, maximum ≤ 1.5.
- 18% gray at default settings prints with |a\*| and |b\*| ≤ 1 (color films; for slides the deviation of the film itself is preserved).
- Grain: on a flat field, the measured root-mean-square deviation in a 48 µm aperture differs from the profile by no more than 10%.
- Grain: while a pixel is noticeably larger than a dye cloud, doubling its size halves the deviation; when the format changes it varies with the frame area, the mean density does not shift.
- Halation: the ring radius on a point source matches the one calculated from the base thickness (±5%), the amount of light is conserved.
- The character of the films is compared with openly available scans, with other film emulations and with published tests of real films. The user asked for this instead of judging it themselves.

## 9. Storing edits

Edits are a set of settings, not pixels. The original is never changed.

### Files on disk

- A file `IMG_0001.HEIC.retusor` is created next to the photo: JSON with the format version, engine version, full values of the settings of changed groups, retouch strokes, masks, the subject left without its background and a random number for the grain pattern.
- **Stability of appearance [my decision]:** values are saved in full, so new default values do not change old edits. But if a formula itself is improved, old photos may change slightly: previous shader versions are not kept. For a personal app this is cheaper than maintaining all engine versions.
- Writing is automatic: 0.5 s after the last change, when switching photos and on quit. The write is atomic.
- The file appears only after the first edit and is deleted on a full reset.
- A file next to the photo requires access to the folder. When a single file is opened, the app offers once to grant access to its folder. Without access, on a read-only disk and for photos from Photos, edits are stored in the app's data, and the interface shows this. As soon as access appears, they move into a file next to the photo.
- A damaged edit file is not overwritten: it is renamed to `.retusor.bak`, the photo opens without edits with a message.
- A file of a newer, unknown version opens for viewing only. So does one that can't be read at the moment, such as a file iCloud has taken off the disk: writing would replace edits nobody has seen.
- The file also remembers the photo's pixel size and capture date **[my decision]**. If another photo now has the name, it opens without the edits, which are renamed to `.retusor.bak`, with a message. Edits kept in the app's own folder wait there for their photo instead: another card may have one by the same name. They also hold the photo's path, so that they go along when its folder is renamed.
- If a photo is renamed outside the app, the edits are not found automatically.

### Apple Photos

- While work is in progress, edits are kept in the app's data.
- They get into the library only on the Save to Photos command **[my decision]**: the finished frame plus the settings, to continue later. Reverting to the original is the standard one, by means of Photos.
- **Several photos at once [user's decision, 2026-12-28]:** the app asks once, then saves them one after another. Photos without unsaved edits are skipped. One that was edited in another app, or waits for an answer, is left alone and named **[my decision]**.
- Photos keeps up to 2,097,152 bytes of settings with a photo and refuses more. Edits that would be larger, which takes thousands of long strokes, are not sent; a message says so and nothing changes in the library **[found 2026-12-28]**.
- Saved as HEIC where Photos takes it, full size, quality 0.9, with all metadata, whatever the export options are **[my decision]**.
- **The photo has already been edited in Photos or another app [my decision]:** the current appearance opens, as in the library itself. The Start from Original button takes the source file, including RAW; before saving such a variant the app warns that the previous edits will be replaced. The camera's own automatic adjustments don't count as edits.
- **Divergence:** if a photo was changed in the library after the last save, and the app has unsaved edits, the app asks which to keep. Without unsaved edits the library wins.
- **Live Photo [my decision]:** they stay live. Edits are applied to both the still frame and the video, this is the path Apple provides for. Retouching acts only on the still frame. If the path fails, the app offers to save a new photo, and the source one is not touched. Apple's path always writes the still without HDR, so the app writes its own over it, which Photos accepts (checked on macOS 27.3, 2026-12-26). The video is SDR and gets no noise reduction. Loops, Bounces and Long Exposures are exported only.
- Originals from iCloud are downloaded on opening, with an indicator.
- No access to the library: the section shows an explanation and a settings button, folders keep working. The app asks for access only when a button for it is pressed.
- Recents and Favorites are sorted by date, newest first, albums as the user arranged them. Shared albums and hidden photos are not shown.

### Folders

- Subfolders are shown as a tree, changes on disk are picked up automatically.
- RAW supported by macOS, JPEG, HEIC, TIFF, PNG, WebP are shown. A RAW with a JPEG or HEIC of the same name is one item, the RAW is edited. Exports of a RAW are therefore called `IMG_1 Edited.jpg`.
- Sorting by capture date, newest first, or by name.
- A folder that moved is followed. One that vanished, or whose disk is not connected, stays in the sidebar, dimmed, until the user removes it.
- A thumbnail is first taken from the file, for frames with edits it is rendered. The thumbnail cache is limited to 2 GB.

### Presets and copying

- A preset is a named set of settings. When saving, groups are selected: light, color, curve, mixer, color grading, effects, detail, film, halation, grain. Crop, masks and retouching are not part of presets.
- `⌘C` copies a photo's edits, `⌘V` pastes onto one or several selected ones. `⇧⌘C` opens group selection; by default crop, masks and retouching are off.
- Pasting onto several photos is undone in one action.
- Several example presets with films are shipped.

**[my decisions, 2026-12-26]**
- The chosen groups replace those of the other photo, also where they are at their defaults. White balance is a group of its own, apart from Color; HDR goes with Light. A preset holds neither optics, crop nor retouching.
- A white balance in kelvins stays one between RAW files. On other photos it becomes the same shift from the light the photo was taken in.
- Retouch strokes are pasted only onto photos of the same shape, and look for their sources there.
- Masks are pasted only onto photos of the same shape, and found subjects and people never, as they are elsewhere there; a message says so **[2026-12-28]**.
- The copy is forgotten when the app quits; presets are for keeping.
- Revert to Original, in a photo's right-click menu and for those selected in the grid also in the Edit menu, takes all edits away, with crop, retouching, masks and a removed background. It's one step that can be undone, and the original file is never touched. What's saved in Apple Photos stays there until the photo is saved again, and a message says so; edits made by other apps are left alone **[2026-12-28]**.
- Undo in the grid takes back the last paste, preset, HDR switch or revert made in the folder or album on screen, group by group: what was changed since stays. It lasts until the app quits.
- Photos that can only be viewed, or were also edited elsewhere and wait for an answer, are left alone, and a message says how many. For Apple Photos the edits stay in the app until Save to Photos.
- Presets are in the sidebar under Folders, by name, and on the Film tab as pictures of the open photo. Resting the pointer on one shows it on the photo without changing anything. The examples are ordinary presets that can be changed and deleted.

## 10. Export

A single photo: format, quality, long-side size, profile (sRGB, Display P3, Adobe RGB), capture metadata. By default all of it is kept, including geolocation; both the metadata as a whole and geolocation separately can be turned off in settings **[user's decision]**. The picture is rendered at the file's size with the same shaders as the view, so a smaller file looks like the preview. An existing file is not overwritten without asking.

**Several photos [user's decision, 2026-12-28]** selected in the grid go to one folder with the same options, or to Apple Photos (section 9). A photo that has to be downloaded first says so in the progress, and its download counts as half of its share **[my decision]**.

**[my decisions, 2026-12-28]**
- They are written one after another in the order of the grid, while the app goes on being used. Each goes out with its edits as they are when its turn comes.
- A name in use gets a number, `IMG_0001-2.jpg`; no file is ever replaced.
- A photo that can't be exported is left out, and named at the end with the reason. Without space or without the folder the export stops.
- Canceled, it keeps the finished files and leaves no half of one. Quitting asks first.
- How far it is stands in the toolbar, where it covers no photo, with the photo's name and a button to cancel. What's said at the end stays until it's closed, whatever else is said, as the person may be elsewhere by then. Quitting asks first, and once more if photos couldn't be done.
- The folder used last is offered again as long as it can be reached.

## 11. Code structure

| Module | Responsible for | Knows nothing about |
| --- | --- | --- |
| `Engine` | Metal, pipeline stages, cache, rendering of a region and of the full frame | files, interface |
| `Film` | profiles, spectral tables, parameters of the film stages | files, interface |
| `Edits` | settings model, versions, history, presets, copying | Metal |
| `Library` | folders, Photos, thumbnails, edit files | interface |
| `Retouch` | strokes and patch computation | interface |
| `Subjects` | finding the subject and people in a picture | files, interface, Metal |
| `Export` | encoding and metadata | interface |
| `UI` | window, panels, canvas, grid | engine internals |

Engine input: source + settings + region and scale. Output: a texture. The view, thumbnails, export and saving to Photos use one and the same call.

## 12. Checks

- **Formats:** each row of the format table opens, can be edited, exports; color, rotation and metadata are checked.
- **Engine:** each stage on synthetic data; neutral settings change nothing; the 100% view matches the export.
- **Film:** the reference from section 8.
- **Edits:** write and read, damaged file, unknown version, read-only disk.
- **Library:** temporary folders and a Photos stub.
- **Speed:** the targets from section 7.
- **Live:** each stage of work ends with launching the app and checking on openly available samples.

**Data safety during development:** tests do not touch real photos or the library. Writing to Photos is checked only on test items that the app itself adds to the library, made from open samples and synthetic files, and removes afterwards; the user's own photos are never edited **[user's decision, 2026-12-25: the photos are to be found without them]**.

### Samples

The user provides no examples of their own, the data is taken from open sources **[user's decision]**. The files live outside the repository, the source, author and license are recorded in the list.

| Source | What it gives | License |
| --- | --- | --- |
| raw.pixls.us | ProRAW from iPhone 12 Pro (12 MP, 28 MB), ordinary RAW from iPhone SE, 8 and XS | CC0 |
| Poly Haven | Night and day scenes with true linear brightness: a reference for halation and highlights, also used to assemble test 24 MP HEIC files with a gain map | CC0 |
| `johncf/apple-hdr-heic` | A real small HEIC with an Apple gain map | MIT |
| Wikimedia Commons | Scans of Portra 800 and Ektar 100 for comparison by eye; the other films are searched for separately | CC0, CC BY, CC BY-SA |
| Kodak and Fuji datasheets | Base thickness, Print Grain Index | numbers only |

**Known gap:** no open originals from iPhone 16 Pro and 17 could be found. Reading their HEIC and 48 MP ProRAW (including with JPEG XL compression) will be confirmed only on the user's first photos.

## 13. Order of work

After each stage the app builds, runs and is useful by itself. A plan is written for each stage separately.

| Stage | Result | Done when |
| --- | --- | --- |
| **1. Core** | Copy of the fork, cleanup, engine, "Edit" and "Crop" tabs, opening a file and picking a photo from Photos through the system window (without library access), edit file, export | All settings work on HEIC, JPEG, PNG and both kinds of RAW from iPhone, speed targets are checked |
| **2. Film** | Profile converter, film, halation, grain, "Film" tab | The reference, grain and halation checks pass, the user has looked at the result |
| **3. Library** | Folders, Photos, grid, filmstrip, thumbnails | 2,000 frames scroll smoothly, an edit is saved to Photos, opens again, a Live Photo stays live |
| **4. Retouching and presets** | Brush, presets, copying | Edits are transferred to selected frames, retouching meets the target |
| **Version 0.8** | Masks, export and saving of several photos | Masks keep their place and meet the targets, a batch never overwrites or loses anything |

## 14. Left to the implementer's discretion

Exact slider formulas; structure of shaders, textures and cache; table sizes; the shape of the neutral curve; a way to compute the spread function and crystals quickly on the GPU, provided the physical parameters and the checks of section 8 are respected; porting the retouching algorithm; keyboard shortcuts not named here; visual design in the spirit of Photomator; the format of internal profiles.
