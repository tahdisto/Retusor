# Stage 4: Retouch, Presets and Copying Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Paint over a spot and it's gone, keep looks as presets, and carry edits from one photo to many in one step that can be taken back in one step.

**Architecture:** `Edits` gets strokes, the groups edits are copied by, and presets. A new module, `Retouch`, finds where a painted place can be copied from and lays the finished pixels into a second, healed copy of the decoded photo, so that nothing after decoding has to know about strokes. `Editor` gets the tool, and `EditTransfer`, which writes copied edits and presets to any number of photos. The app gets a tab, a brush on the canvas, and presets in the sidebar.

**Tech Stack:** Swift 6, SwiftUI, AppKit, Metal, `DispatchQueue.concurrentPerform` with SIMD for the search, Swift Testing.

**Spec:** [2026-12-24-photo-editor-design.md](../specs/2026-12-24-photo-editor-design.md), sections 6, 7, 9 and 13.

## Global Constraints

- Everything in the earlier plans' [Global Constraints](2026-12-24-stage-1-core.md#global-constraints) still holds: originals are never written to, American spelling, English interface, no third-party libraries, no network of our own.
- A retouch stroke up to 200 px across is on screen ≤ 300 ms after the brush is lifted, on a 24 MP photo on an M4 Pro. Sliders stay ≤ 16 ms while strokes are worked out. The targets of stages 1 to 3 stay met.
- Edits are settings, not pixels: the `.retusor` file holds strokes and where their texture came from. `EditDocument.currentFormat` becomes 5, once for the whole stage.
- The same photo and the same strokes give the same pixels: on the canvas, in a file, in a thumbnail, after reopening, on any number of threads.
- Crop and retouching are never part of a preset, and are off in Copy Edits… until chosen.
- Tests use temporary folders, synthetic pictures and `StubLibrary`. Live checks in Apple Photos use items of their own.
- `T` stands for `swift test --package-path Packages/RetusorKit`, `B` for the build command in `AGENTS.md`. Paths beginning with `Sources/` and `Tests/` are inside `Packages/RetusorKit`.

## Review Focus

- A photo is opened while a paste onto hundreds of others runs, or some of them were edited since: nobody's later work may be lost, and the message has to say what was left alone (Task 8).
- A stroke is painted and the person at once undoes it, paints on, steps to the next photo, exports or quits: no stroke is lost, none turns up on another photo, no file goes out without it (Tasks 4 and 5).
- A photo with many strokes is opened, shown in the grid and exported: it looks the same everywhere, and its spots don't flash up first (Tasks 3 and 4).
- A spot in the light part of an HDR photo: the lamp's glow must go from the gain map too, or it still shines in HDR and on film (Task 2).
- Keys: ⌘C and ⌘V in a number field are for text, Delete and the brackets are for the brush only on the canvas, ⌘Z in the grid never changes a photo that isn't in the folder on screen (Tasks 6 and 9).

## What was measured before planning

Prototypes outside the repository on an M4 Pro, macOS 27.3.1, optimized builds, on synthetic pictures and the three open samples.

| Question | Result | Decision |
| --- | --- | --- |
| A new stroke of 20, 50, 100, 200, 400, 1,000 px on 24 MP | 19, 17, 20, 29, 30, 88 ms median, worst 91 | On the CPU, in Swift; the search is 5 times faster on the GPU, but isn't needed |
| A wire of 12 × 1,500 px | Level 121 ms, slanting 272 ms, worst 280 | Pieces of 128 px, each with its own source |
| 50 strokes again | Searching anew 1.5 s; from kept sources 43 ms, side by side 7 ms | A stroke keeps its sources |
| Same bits | All cores, one thread, and from kept sources: equal for 40 strokes, some overlapping or over the edge | No seed, nothing to store but offsets |
| A horizon through the spot | The fork's PatchMatch bends it by 7 px on average, the full search by 0.1 px, worst 1.3 | Full search, no PatchMatch |
| Contrast copied from light 1.3 stops brighter | Linear 3.4 times too strong, gamma 1.4, log2(1 + 64x) about 1.05 | Compared and blended in stops |
| HDR brightness under a spot | 0.85 stops off with the gain map left alone, 0.49 when it's copied too | Gain maps are healed from the same source |
| The same code without optimization | 100 times slower: 154 s instead of 1.4 for 40 strokes | The module is always built with `-O` |
| 18 places on the samples, by eye | Clean: seams, tree line, boats, a leaf, litter in grass. Traces: a thick branch in the sky, 400 px of grass. Fails: a large spot where shore, water and trees meet | Said openly in the report; paint again over what's left |
| A healed copy of the whole photo | 16 ms at 24 MP, 22 ms at 48 MP for a new one with all mipmaps; frames are bit-identical to a photo decoded with those pixels | A new immutable copy for each change |
| Patching one copy in place | 0.25 ms, but an export or a thumbnail under way would read half-changed pixels | Not now; the way out if memory is short |
| A stage of its own that lays patches over | Up to 3.4 GB while zooming at 48 MP, and wrong by up to 0.77 where local luminance and the gain map read the photo directly | Rejected |
| Memory of the copy | 283 MB at 24 MP, 556 MB at 48 MP, once more for a moment at each stroke | Accepted; stated in the spec |
| An exposure drag while copies are made without a pause | p95 10.7 ms instead of 8.0 at 24 MP | Sliders stay free |
| A stroke painted on a cropped, turned, tilted, distorted picture | Lands within 0.11 px of where it was seen, at 10 geometries and 4 zooms; without a correction for right-angled crops 0.94 px off | `GeometryTransform.alignment` |
| Four tabs in the panel's least width, 290 pt | Fit with 21 pt to spare | One segmented control |
| A stroke in the file | A click 120 bytes, 3 s of freehand 1 KB; as a list of points 22 KB | Delta-coded string |
| Pasting onto 1, 100, 1,000 photos | 1.5 ms, 60 ms, 0.6 s on the internal disk | No question first, progress after 300 ms |
| A real thumbnail of an edited 24 MP HEIC | 0.32 s, one after another: 13 s for a screenful | First the embedded thumbnail with the edits drawn on it, 10 ms |
| A preset shown on the canvas | 28 ms; the first on a ProRAW 250 ms, as film needs another reading | Shown while the pointer rests on it |
| Kelvins from a RAW put on a HEIC as they are | Blue off by 1.26 times, with the slider at 0 | Converted to a shift |

## Rulings made while planning

The spec is updated with them in the same commit as this plan.

1. **One healing method, not two.** A stroke is copied from the place around it that fits best, and its tone is fitted to the edge. Long thin strokes are done in pieces of 128 px, each from its own place. The fork's PatchMatch fill is not ported: it bends straight lines, takes a second for 1,000 px, and leaves nothing small to remember. It did better on 400 px of grass, so it's the first thing to go back to if large areas disappoint.
2. **A stroke remembers its source.** The search runs once; repeating a stroke only copies. So it's the same in both readings of a ProRAW, after the lens profile is switched, and when an earlier stroke is deleted.
3. **Brush size is in points on the screen**, 4 to 200: zooming in paints finer. Hardness 0 to 100, 75 to begin with.
4. **Keys:** Q opens and leaves Retouch, [ and ] change the size, ⇧[ and ⇧] the hardness, H hides the marks, Delete deletes the selected stroke, ⌥← and ⌥→ go from stroke to stroke, Shift paints a straight line.
5. **No Done or Cancel** in Retouch: each stroke is an edit of its own, and one undo step.
6. **Strokes outside the crop** are kept and counted, not shown.
7. **The chosen groups replace the other photo's**, also where they're at their defaults: what comes out doesn't depend on what was done to it before.
8. **⌘C copies everything but crop and retouching**, white balance and exposure included. ⇧⌘C lets one choose. The copy is forgotten when the app quits: presets are for keeping.
9. **White balance is a group of its own**, apart from Color, so that a preset with vibrance doesn't undo it. HDR goes with Light.
10. **Retouch strokes are pasted only onto photos of the same shape**, scaled to their size, and look for sources there.
11. **⌘Z in the grid** takes back the last paste or preset made in the folder or album on screen, group by group: what was changed since then stays. It lasts until the app quits.
12. **Presets are in the sidebar**, under Folders, as the spec's sketch shows: they're for the grid too. Resting the pointer on one shows it on the photo. The eight examples are ordinary presets that can be changed and deleted.
13. **Retouching a Live Photo** changes its still only, and the tab says so.

## File Structure

```
Sources/
  Edits/
    RetouchSettings.swift   strokes, their sources, how they're saved
    EditGroup.swift         the parts edits are copied by
    EditCopy.swift          copied edits, and fitting them to another photo
    Preset.swift, ExamplePresets.swift
  Retouch/                  depends on Engine and Edits, knows no interface
    StrokeShape.swift       a stroke's coverage, box and pieces
    HealTone.swift          the scale patches are compared and blended in
    SourceSearch.swift      where a piece is best copied from
    Healing.swift           copying it, and fitting its tone
    Retoucher.swift         healed copies of photos, and what's kept of them
  Engine/SourceImage.swift  (extended) a version of a photo with other pixels
  Library/PresetStore.swift one file for each preset
  Editor/
    RetouchTool.swift       the brush, the marks, the selected stroke
    EditorModel+Retouch.swift  strokes on their way to the canvas
    EditTransfer.swift      copy, paste, presets on many photos, and taking it back
Retusor/
  Retouch/RetouchTab.swift, Canvas/RetouchOverlay.swift
  Presets/{PresetList,PresetSheet,CopySheet}.swift
  App/Message.swift         a passing message with a button
```

---

### Task 1: Strokes in the edits

**Files:**
- Create: `Sources/Edits/RetouchSettings.swift`, `Tests/EditsTests/RetouchSettingsTests.swift`
- Modify: `Sources/Edits/{EditSettings,GeometryTransform,EditHistory}.swift`, `Sources/Editor/EditSection.swift`, `Sources/Library/EditDocument.swift`, `Retusor/Edit/EditTab.swift` (its switch over the sections has no default)
- Test: `Tests/EditsTests/{EditHistoryTests,GeometryTransformTests}.swift`, `Tests/LibraryTests/EditStoreTests.swift`

**Interfaces:**
- Produces:

```swift
public struct RetouchStroke: Hashable, Sendable, Identifiable, Codable {
    public static let diameters: ClosedRange<Double> = 2...20000
    public let id: Int                 // its own among the photo's strokes
    public let points: [CGPoint]       // pixels of the upright photo before any crop, in tenths; one for a click
    public let diameter, hardness: Double     // pixels; 0…100
    public var sources: RetouchSources?       // nil until it was worked out
    public init(id: Int, points: [CGPoint], diameter: Double, hardness: Double, sources: RetouchSources? = nil)
    public var bounds: CGRect
    public static func simplified(_ points: [CGPoint], tolerance: Double) -> [CGPoint]     // Ramer–Douglas–Peucker, distance to the segment
}
/// Where a stroke is copied from. It has one piece, or many if it's long and thin. None: there was nothing to copy from.
public struct RetouchSources: Hashable, Sendable {
    public struct Piece: Hashable, Sendable { public var index, dx, dy: Int }
    public var side: Int                      // of a piece: 0 for one piece, otherwise 64 or 128
    public var pieces: [Piece]                // in the order they were healed
}
public struct RetouchSettings: SettingGroup { public var strokes: [RetouchStroke]; public var nextID: Int }
extension EditSettings { public var retouch: RetouchSettings }            // `forVideo` empties it
extension GeometryTransform {
    public var alignment: CGSize                                          // what the engine rounds off a right-angled crop
    public func photoPixels(at output: CGPoint) -> Double                 // photo pixels for one of the picture, there
}
extension EditHistory { public mutating func note(_ sources: RetouchSources, of stroke: RetouchStroke) }   // in every step, without a new one
```

- Two strokes are equal when `id`, `points`, `diameter` and `hardness` are: `sources` follow from these and the photo, so finding them isn't an edit. `==` and `hash(into:)` are written by hand and say so.
- In the file: `"retouch": { "strokes": [ { "diameter": 131.5, "from": "0 0 132 -40", "hardness": 75, "id": 1, "path": "23105 11450 45 -20" } ] }`. `path` is x y pairs in tenths, the first absolute, the others from the one before. `from` is the side, then index, dx, dy for each piece, and is left out until known.
- `EditSection.retouch` titled "Retouch"; `reset` empties the strokes.

- [ ] **Step 1: Failing tests**

```swift
@Test func whatIsReadBackIsEqual()              // 200 random strokes of 1 to 80 points; `sources` compared apart, as == leaves them out
@Test func aClickIsOneShortLine()               // (2310.52, 1145), 40, 75 → {"diameter":40,"hardness":75,"id":1,"path":"23105 11450"}
@Test func whatIsNotAPathIsRefused()            // "", "12", "1 2 3", "a b", "1.5 2", "99999999 1" throw DecodingError
@Test func badStrokesAndDoublesAreDropped()     // of six (same id twice, no points, NaN, diameter 0, hardness 200) one is left
@Test func fewerPointsStayWithinTheTolerance()  // circle of 721 points, radius 300, tolerance 1: < 80 left, none further than 1.0001
@Test func nonsenseSourcesAreLookedForAgain()   // side 7, index −1, offsets of a million: `sources` is nil after reading, the stroke stays
@Test func sourcesMakeNoOtherStroke()           // equal and same hash with and without; EditHistory.note adds no undo step and is there after undo and redo
@Test func aVideoIsNotRetouched()
@Test func alignmentIsOnlyForRightAngles()      // 0.5 for a crop at 100.5; zero once turned by 1°
@Test func anOlderFileOpensAndANewerIsLeftAlone()   // format 4 without `retouch` loads; saving writes 5
```

- [ ] **Step 2:** `T --filter "RetouchSettings|EditHistory|GeometryTransform|EditStore"`. Expected: FAIL, the types are missing.
- [ ] **Step 3:** Implement. `repair()` leaves the array alone when nothing is wrong, or every slider step would copy it.
- [ ] **Step 4:** Run again, and `B`. Expected: PASS, `BUILD SUCCEEDED`.
- [ ] **Step 5: Commit** `Keep retouch strokes with the edits`

### Task 2: Healing one stroke

**Files:**
- Create: `Sources/Retouch/{StrokeShape,HealTone,SourceSearch,Healing}.swift`, `Tests/RetouchTests/{HealingTests,HealToneTests}.swift`
- Modify: `Package.swift`

**Interfaces:**
- Consumes: `RetouchStroke`, `RetouchSources` (Task 1), `SourceImage` (its textures are `.shared` with mipmaps, so the CPU reads them with `getBytes`).
- Produces:

```swift
.target(name: "Retouch", dependencies: ["Engine", "Edits"], swiftSettings: [.unsafeFlags(["-O"])])     // Package.swift, with RetouchTests

struct PixelBox: Hashable, Sendable { var x0, y0, x1, y1: Int }
struct HealedPatch: @unchecked Sendable {        // finished pixels, already mixed along the brush's soft edge
    let box: PixelBox; let color: [SIMD4<Float16>]
    let gainBox: PixelBox?; let gain: [Float16]?; let colorGain: [SIMD4<Float16>]?     // in pixels of the gain map
}
enum Healing {
    /// What repeating the stroke looks at in the photo as earlier strokes left it.
    static func reads(_ stroke: RetouchStroke, in size: PixelSize) -> PixelBox
    /// `photo` as decoded, for sources. `below`: earlier patches, whose places are met but never copied from.
    /// Looks for sources only if the stroke has none, or if a piece of them lies outside the photo; then `below` has to be all
    /// earlier strokes, as a search looks far beyond the ring. Nil when there's nothing to copy from.
    static func heal(_ stroke: RetouchStroke, in photo: SourceImage, below: [(stroke: RetouchStroke, patch: HealedPatch)]) -> (patch: HealedPatch, sources: RetouchSources)?
}
```

How it works, as tried in the prototype:

- **Tone.** Everything is compared and blended as `log2(1 + 64 x)`, straight below zero, without a limit above white.
- **Coverage** comes from the distance to the line, never from dabs: full inside `hardness`, a smooth step to the edge.
- **Shape.** One piece; when longer than 128 px and than 4 times its thickness, pieces of 128 px. If nothing fits, pieces of 64 px. If still nothing, nil.
- **Search.** A ring around the piece, its longer side / 6 but 5 to 14 px, is compared with every offset within 3 times its size. It starts where the piece is at most 48 px across, keeps 160 candidates and refines them to full size; pieces over 256 px are searched at half size, over 512 px at a quarter. Counted are differences of tone, hue and of small steps, how busy the place is, and distance; a place that holds something conspicuous, or a twin of what was painted over, costs extra.
- **Copy.** The difference along the ring is spread smoothly over the piece. Rare differences, such as a twig that crosses the edge, count little. Real pixels are copied, so the photo's noise goes on.
- **Order.** A stroke meets what earlier strokes left, but its sources come from the photo as decoded and never from under another stroke.
- **Edges.** At the photo's edge the ring is open. Alpha never changes; pixels below 0.999 alpha are neither met nor copied.
- **Gain maps** are copied from the same offset scaled to the map, fitted in stops with a ring of 3 px. The hole is every map pixel within one of the spot.

- [ ] **Step 1: Failing tests**, on synthetic pictures

```swift
@Test func theSameEveryTime()                 // 40 seeded strokes, some overlapping or over the edge: twice, in one thread, and from kept sources: equal bit for bit
@Test func aHorizonStaysLevel()               // slopes 0, 0.05, 0.3, spots of 24 to 144 px: off by ≤ 0.3 px on average, ≤ 2 px at worst
@Test func aSeamGoesOn()                      // a 10 px dark line under 70 × 135 px: the darkest pixel of each row within 2 px of it
@Test func theNoiseGoesOn()                   // at 0.01, 0.2 and 4 times white: deviation inside / around 0.9…1.15, mean off by < 0.03 stops
@Test func brighterLightKeepsItsContrast()    // copied from 1.3 stops brighter, at 0.18 and 3: contrast 0.9…1.2 of the true one, nothing clipped at 1
@Test func aTwigIsNotSmearedIn()              // a dark 6 px line crosses the edge: 4 px inside no pixel off by > 0.02
@Test func edgesAndCornersAreHealed()         // on the left edge, in a corner, at the top: ≤ 0.02 from the known scene
@Test func dotsInARowAreNotCopied()           // five, 50 px apart, healed one after another: ≤ 0.02
@Test func overlappingStrokesFinishTheJob()   // three over touching dots: ≤ 0.02
@Test func clearPixelsStayClear()             // every alpha value unchanged, pixels with alpha 0 bit for bit
@Test func shapesArePiecesOrOne()             // a disc of 200 px 1; 12 × 1,500 px 12 to 17; 248 × 94 px 1
@Test func nothingToCopyFrom()                // over the whole photo nil; over most of it pieces of 64
@Test func theGainMapIsHealedToo()            // half-size map, one and three channels: within 0.1 stops under the spot, unchanged 2 map pixels away
@Test func toneGoesThereAndBack()             // −0.01…20 within 1e-5
```

- [ ] **Step 2:** `T --filter Heal`. Expected: FAIL, the module is missing.
- [ ] **Step 3:** Implement. The search runs on all cores with `concurrentPerform` and gives the same bits as on one. No maths library calls: their last digit may differ between systems.
- [ ] **Step 4:** `T --filter Heal` and `B`. Expected: PASS within 10 s in a debug build, `BUILD SUCCEEDED`.
- [ ] **Step 5: Commit** `Heal a painted spot from the best place around it`

### Task 3: A healed copy of the photo

**Files:**
- Create: `Sources/Retouch/Retoucher.swift`, `Tests/RetouchTests/RetoucherTests.swift`
- Modify: `Sources/Engine/{SourceImage,Renderer}.swift`

**Interfaces:**
- Consumes: `Healing.heal` (Task 2), `RetouchStroke` (Task 1).
- Produces:

```swift
// In the class SourceImage:
public let untouched: SourceImage?              // nil for a photo as decoded; held strongly
public var photo: UUID                          // the same for every version of a photo
public init(retouching other: SourceImage, color: MTLTexture, gain: MTLTexture?, colorGain: MTLTexture?)      // the other values are copied
public actor Retoucher {
    public init(device: MTLDevice) throws
    public struct Result: Sendable { public let source: SourceImage; public let strokes: [RetouchStroke] }   // those laid so far, with their sources
    /// No strokes give the photo itself. With `limit`, those already known and at least one more, then as many as fit in the time.
    public func retouched(_ photo: SourceImage, _ strokes: [RetouchStroke], within limit: Duration? = nil) async throws -> Result
    private(set) var searched, healed, versions: Int                                       // for tests
    var beforeHealing: (@Sendable (RetouchStroke) async throws -> Void)?                   // for tests: holds a stroke back, or fails it
}
```

- A version is new shared textures: level 0 copied, finished patches blitted in, all mipmaps made, awaited before it's handed out, on a command queue of its own.
- Strokes with known sources that don't touch are repeated side by side, the others in order; textures are written from one thread. A stroke with nothing to copy from gets empty `sources` and leaves the photo as it is.
- A stroke without sources is given **all** earlier strokes, or it could copy a removed spot back from under one of them. Its patch is then kept under the sources that were found. A later request without sources finds those already found for that stroke after the same earlier ones.
- Patches are kept by stroke, its sources, and the numbers of the earlier patches whose written box meets its ring. They live as long as their decoded photo, held weakly, and at most 256 MB of them that are in no current list.
- `Renderer`: `aberrations` keyed by `source.photo` and measured on `source.untouched ?? source`, or each stroke costs 15 ms and a reopened photo gets another correction. Nothing else in the engine changes.

- [ ] **Step 1: Failing tests**

```swift
@Test func onlyTheStrokesPixelsChange()                    // 401 × 301, one stroke of 20: all changes inside its box; the decoded photo is bit-identical; other id, same photo
@Test func nothingIsWorkedOutTwice()                       // a, b, c: healed 3; then a, b and again a, b, c: still 3, same pixels; no strokes: the photo itself
@Test func aStrokeTakenAwayIsMissedOnlyByThoseThatSawIt()  // healed 3 → 4, pixels as from a fresh Retoucher given the two
@Test func knownSourcesAreNotLookedForAgain()              // strokes with sources: searched 0, pixels as the first time
@Test func twoWhoAskAtOnceShareTheWork()                   // healed 2, versions 1
@Test func takesNoLongerThanItMay()                        // five slow strokes: within 100 ms fewer than five; within 0 one more; without a limit five
@Test func whatIsKeptGoesWithThePhoto()
@Test func sideBySideIsTheSameAsInOrder()                  // 50 strokes with known sources: equal bit for bit
@Test func looksLikeAPhotoThatHadThosePixels()             // clarity 40, shadows 50, noise 40, vertical 10, scales 1 and 0.4: difference exactly 0
@Test func theLensCorrectionStaysAsItWas()                 // red scaled by 1.001, strokes over the busiest tiles, where it's measured: same frame whether they were there first or came later
@Test func aSpotIsNotCopiedBackFromUnderAnotherStroke()     // five magenta dots 50 px apart on a horizon, one stroke each: ≤ 0.02 from the known scene
```

- [ ] **Step 2:** `T --filter Retoucher`. Expected: FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** `T`. Expected: PASS.
- [ ] **Step 5: Commit** `Lay healed patches into a copy of the photo`

### Task 4: Strokes on the canvas, in files and in thumbnails

**Files:**
- Create: `Sources/Editor/EditorModel+Retouch.swift`, `Tests/EditorTests/RetouchModelTests.swift` (`@Suite(.serialized)`)
- Modify: `Sources/Editor/{EditorModel,EditorModel+Library,EditedThumbnails,FilmThumbnails}.swift`, `Sources/Export/PhotoExporter.swift`, `Sources/Bench/main.swift`, `Package.swift` (`Export` and `Editor`, their tests and the product get `Retouch`), `Retusor/App/AppState.swift`, `Retusor/Film/FilmGrid.swift`
- The changed initializers reach `EditorModelTests`, `FilmModelTests`, `LibraryModelTests`, `PhotoBrowserTests`, `CropToolTests`, `SampleTests`, `VideoLookTests` too
- Test: `Tests/ExportTests/PhotoExporterTests.swift`, `Tests/EditorTests/{EditedThumbnailsTests,LibraryModelTests}.swift`

**Interfaces:**
- Produces:

```swift
PhotoExporter.init(renderer: Renderer, device: MTLDevice, retoucher: Retoucher)
PhotoExporter.retoucher: Retoucher                          // public nonisolated let; the model uses the exporter's
EditedThumbnails.init(renderer: Renderer, decoder: PhotoDecoder, retoucher: Retoucher)
extension EditorModel {
    public internal(set) var strokesInWork: Set<Int>        // from the brush being lifted until a frame with the patch is on screen
    public var finishedSource: SourceImage?                 // with the strokes: for auto white balance and film thumbnails
    var shownSource: SourceImage?                           // by `shownSettings`: without them for Show Original and a hidden section
    public internal(set) var sourceID: UUID?                // observed; changes with each version
}
```

- A stroke enters the settings and the history when the brush is lifted. A loop of its own, apart from drawing, works strokes out in order; sliders and more strokes go on over the last version. New strokes are gathered up to 250 ms and shown together. Found sources go into the history with `note` and are saved: as they make no other settings, noting them sets `isDirty` itself. Sources that were loaded are noted into a history that's brought back.
- A pass whose strokes are no longer the first ones of the settings is dropped. Undone meanwhile, a stroke is never shown, but stays known for redo.
- `load` awaits `retouched(within: .milliseconds(250))` between decoding and the first full frame, so spots don't flash up. Known sources take a few milliseconds; the limit is for strokes that were pasted or left unfinished. `decodeAgain` awaits all strokes of the new reading before it takes the place of the old one.
- `export`, `EditedThumbnails.picture` and with them Save to Photos call the retoucher themselves, from the settings they're given: no caller can forget it.
- A stroke with nothing to copy from says so when it's painted, not at every opening: “There's nothing left around this stroke to restore it from. Paint a smaller part at a time.”
- Leaving a photo stops after the stroke being worked out. Its strokes are saved without sources and are looked for on the next opening.
- `saveToPhotos` takes the photo and its settings at once, as now. Inside its task it calls the retoucher itself and puts the strokes it gives back, with their sources, into what's rendered and what's stored. It never waits for the canvas: a frame may never come, with Retouch hidden or another photo open.
- When another photo is open by then, it writes the edits that wait in the app only if they're still the ones left on closing. Something may have been pasted onto the photo since.
- A stroke that fails leaves `strokesInWork`, with a notice, and isn't tried again until the strokes change.
- `FilmThumbnails` leaves strokes out of its key and shows `finishedSource`; `FilmGrid` watches `sourceID`.

- [ ] **Step 1: Failing tests**

```swift
@Test func paintingUndoingAndLookingAtTheOriginal()     // white spot on dark gray: < 0.1 after the stroke; > 0.9 with Show Original, hidden, and after undo; < 0.1 after redo; decodes 1, healed 1
@Test func slidersGoOnWhileAStrokeIsWorkedOut()         // held by `beforeHealing`: 5 slider steps give at least 3 frames, strokesInWork == [1]
@Test func undoneBeforeItIsThere()                      // a hook records every published frame: none has it; redo shows it
@Test func aStrokeThatFailsIsToldOfOnce()                // out of strokesInWork, one notice, the photo as before; the next stroke is worked out
@Test func onToTheNextPhotoAndBack()                    // two strokes pending, another photo opens untouched; back again, the first full frame has both
@Test func aStrokeIsDoneOnceItIsOnScreen()              // in strokesInWork until a frame made of its version is published
@Test func filesAndThumbnailsHaveTheStrokes()           // exported while pending: < 0.1 at the spot, at full and at half size; the thumbnail too, healed 1
@Test func proRawKeepsItsSourcesOnFilm()                // needs Samples: film on, off, on: searched 1, decodes 2, no frame shows the spot
@Test func aLivePhotosVideoIsNotRetouched()             // difference 0 with and without a stroke
@Test func theLibraryHoldsTheSources()                  // StubLibrary, saved right after painting: also with Retouch hidden, and when the next photo is opened at once; stored strokes have sources, nothing is unsaved
@Test func whatWasPastedDuringASaveIsKept()             // ⌘S, on to the next photo, edits written to the first before the save writes its own: they stay
@Test func theEyedropperReadsWhatIsShown()
```

- [ ] **Step 2:** `T --filter "RetouchModel|PhotoExporter|EditedThumbnails|LibraryModel"`. Expected: FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** `T`, `B`. Expected: PASS, `BUILD SUCCEEDED`.
- [ ] **Step 5:** Benchmark lines: `Retouch stroke 200 px` from change to frame, 24 MP, 20 strokes, target 300 ms; `Light slider while strokes are worked out`, 16 ms; `50 known strokes laid`, 60 ms; `HEIC 24 MP with 20 strokes, final`, 500 ms as without. Expected: `ok`.
- [ ] **Step 6: Commit** `Show strokes on the canvas, in files and in thumbnails`

### Task 5: The brush

**Files:**
- Create: `Sources/Editor/RetouchTool.swift`, `Tests/EditorTests/{RetouchToolTests,PaintedPlaceTests}.swift`
- Modify: `Sources/Editor/{Shortcuts,SliderGeometry,Viewport}.swift`, `Tests/EditorTests/ShortcutTests.swift`

**Interfaces:**
- Produces:

```swift
@MainActor @Observable public final class RetouchTool {
    public struct Brush: Codable, Equatable, Sendable { public static let sizes = 4.0...200.0; public var size = 25.0, hardness = 75.0 }   // clamps itself
    public struct Mark: Identifiable, Equatable, Sendable { public let id, number: Int; public let place: CGPoint }
    public init(model: EditorModel)
    public var brush: Brush; public var keep: (Brush) -> Void
    public var pixelsPerPoint: Double; public var showsMarks: Bool
    public private(set) var isOpen: Bool; public private(set) var selected, hovered: Int?; public var isPainting: Bool
    public func open(); public func close()
    public func press(at: CGPoint, reach: Double, isStraight: Bool) -> Bool
    public func drag(to: CGPoint, isStraight: Bool); public func release(); @discardableResult public func cancelStroke() -> Bool
    public func hover(at: CGPoint?, reach: Double)
    public var marks: [Mark]; public var outside: Int                     // strokes with nothing inside the crop
    public func select(_ id: Int?); public func step(by: Int); @discardableResult public func deleteSelected() -> Bool
    public func outline(at: CGPoint) -> (edge: [CGPoint], core: [CGPoint])?     // an oval where perspective makes it one
    public var washes: [CGPath]; public var outlined: CGPath?             // painted and still in work; selected or hovered
}
CanvasKey: retouch, smaller, larger, softer, harder, marks, delete        // brackets by key position
```

- Movement under 3 pt is a click. Settings change once, on release: one stroke is one undo step; so is a deletion and Reset.
- With Shift the stroke is a straight line at any angle; Shift-click goes on from the end of the last stroke.
- Points are simplified to half a screen point, at most 4 % of the brush.
- A mark is at the stroke's middle, or at its nearest part inside the crop. A click within reach of a mark selects it, a drag paints over it, clicking again takes the next one there. A fresh stroke has no mark until the pointer leaves it.
- Selection and an unfinished stroke belong to one `model.visit`. A photo that's view only takes no press.

- [ ] **Step 1: Failing tests**

```swift
@Test(arguments: geometries) func aStrokeLandsWhereItWasSeen(_ settings: GeometrySettings)
// 10 geometries (turns, flips, crops, perspective to 100/100, distortion ±100, all together), fit, 50 %, 100 %, 300 %, through the real Renderer: every stored point ≤ 0.2 px off
@Test func aClickIsOnePointAndOneStep()           // also with 3 px of tremor; a drag through 4 places keeps 3 corners
@Test func shiftDrawsAStraightLine()              // any path gives 2 points; Shift-click starts at the last stroke's end, and only at the click once that is undone
@Test func theBrushKeepsItsSizeOnTheScreen()      // 10 pt: 20 photo px at 100 %, 10 px at 200 % on a 2× screen
@Test func marksAreClickedAndPaintedOver()        // click selects, drag paints, repeated clicks go through marks in one place, hidden marks let clicks through
@Test func aCropHidesMarksAndKeepsStrokes()       // 2 strokes, 1 mark, outside == 1
@Test func steppingBringsAMarkOnScreen()          // at 800 % the next mark is inside the canvas
@Test func nothingIsTakenAlongToAnotherPhoto()
@Test func aViewOnlyPhotoTakesNoPress()
@Test func theSizeStepsByAPartOfItself()          // 4 to 200 in 21 presses, each step < 1.3 ×
@Test func bracketsWorkByPosition()               // key codes 33 and 30 with Russian, German and French characters; nil with ⌘ or ⌥; Delete by 51 and 117
```

- [ ] **Step 2:** `T --filter "RetouchTool|PaintedPlace|Shortcut"`. Expected: FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** `T`. Expected: PASS.
- [ ] **Step 5: Commit** `Paint strokes on the photo as it's seen`

### Task 6: The Retouch tab

**Files:**
- Create: `Retusor/Retouch/RetouchTab.swift`, `Retusor/Canvas/RetouchOverlay.swift`
- Modify: `Retusor/App/{AppState,MainWindow,AppCommands,RetusorApp}.swift`, `Retusor/Canvas/{CanvasView,PhotoCanvas}.swift`, `Retusor/Crop/CropTab.swift`, `Sources/Editor/SliderList.swift`

**Interfaces:**
- Consumes: `RetouchTool`, `EditorModel.strokesInWork`.
- `PanelTab` gets `retouch`; `beforeCrop` becomes `beforeTool` and remembers only Edit or Film; `leaveCrop()` becomes `leaveTool()`. The brush is kept in `UserDefaults` under `brush`.

What's in the tab, below the histogram: **Brush** with Size (logarithmic), Hardness and one line of help; **Strokes** with their number, Previous, Next, Delete and Show Marks, with Reset and the eye as other sections have them.

| Where | Text |
| --- | --- |
| Help | Paint over a spot, and it's restored from what's around it. Hold Shift for a straight line. |
| For a Live Photo | Only the still of a Live Photo is retouched, not its video. |
| Number | Nothing painted over yet · 1 stroke · 12 strokes, 2 outside the crop · Stroke 3 of 12 |
| Size, on hover | How wide the brush is on the screen. Zoom in to paint more finely. ([ and ]) |
| Hardness, on hover | How much of the brush restores the photo fully, before it fades out toward the edge. (⇧[ and ⇧]) |

- The pointer is a small system cursor with two rings in shape layers, white on 60 % black: on any color one of the two has a contrast of at least 3.4 : 1. What's painted has a light fill and an outline until its patch is on screen.
- Space is still the hand, scrolling and pinching still move and zoom, both ignored while painting. The arrows still go from photo to photo, with the brush in hand. Esc drops the stroke being painted, then the selection, then leaves the tab. Return leaves it.
- Image menu: Retouch (Q), Retouching Brush ▸, Retouching Strokes ▸ with everything the keys do. Delete, Esc, ⌥← and ⌥→ work on the canvas only and aren't shown as key equivalents there: they'd be taken from text fields, where they delete and go word by word.
- The marks are buttons to VoiceOver, "Stroke 3", with the action Delete.
- The first click into an inactive window only brings it forward.

- [ ] **Step 1:** Implement.
- [ ] **Step 2:** `B`. Expected: `BUILD SUCCEEDED`, no new warnings.
- [ ] **Step 3:** Live, on a copy of an open sample in the app's own container: paint out a spot, a wire and a leaf; undo and redo; select, delete, step with ⌥→; [ held down; Delete while a number is typed; crop, then come back; `\`; the pointer over the panel, the zoom control and a notice; light and dark theme; the least window. Expected: as described above; pictures go into the ledger.
- [ ] **Step 4: Commit** `Add the Retouch tab`

### Task 7: Edits that can be carried over

**Files:**
- Create: `Sources/Edits/{EditGroup,EditCopy}.swift`, `Sources/Engine/WhiteBalanceMath+Copy.swift`, `Tests/EditsTests/EditCopyTests.swift`, `Tests/EngineTests/WhiteBalanceCopyTests.swift`
- Modify: `Sources/Edits/EditHistory.swift`, `Sources/Engine/WhiteBalanceMath.swift` (`relativeReach` isn't private anymore), `Sources/Editor/{WhiteBalanceScale,EditorModel}.swift`

**Interfaces:**
- Produces:

```swift
public enum EditGroup: String, CaseIterable, Codable, Sendable {     // written to files by these names
    case light, whiteBalance, color, curve, mixer, grading, effects, detail, optics, film, halation, grain, crop, retouch
    public static let usual: Set<Self>       // all but crop and retouch
    public static let inPresets: [Self]      // all but optics, crop and retouch
    public static let look: Set<Self>        // color, curve, mixer, grading, effects, film, halation, grain
    public var title: String
    public func isChanged(in settings: EditSettings) -> Bool
}
extension EditSettings {
    public mutating func take(_ group: EditGroup, from other: Self)
    public func differences(from other: Self) -> Set<EditGroup>
    public func undoing(from before: Self, to after: Self) -> Self   // only groups that are still as `after` has them go back
}
public struct EditCopy: Codable, Hashable, Sendable {
    public var groups: Set<EditGroup>
    public private(set) var settings: EditSettings
    public var shift: WhiteBalance?          // of a balance in kelvins, from the light the photo was taken in
    public var size: PixelSize?              // of its photo, upright; not in files
    public init(_ settings: EditSettings, groups: Set<EditGroup>, shift: WhiteBalance? = nil, size: PixelSize? = nil)
    public func applied(to settings: EditSettings, isRaw: Bool, size: PixelSize?) -> EditSettings
}
WhiteBalanceMath.shift(_ balance: WhiteBalance, asShot: WhitePoint) -> WhiteBalance
WhiteBalanceMath.white(_ balance: WhiteBalance, asShot: WhitePoint) -> WhitePoint
EditHistory.go(to: EditSettings)             // an undo or redo if that leads there, otherwise a new step
EditorModel.copy(_ groups: Set<EditGroup>) -> EditCopy?;  EditorModel.apply(_ copy: EditCopy)
```

- Kelvins stay kelvins between RAW files; other photos get the shift. If the light isn't known, the target's balance stays.
- The film's format goes along with halation or grain alone only if the target uses it for nothing else.
- On a photo of another shape the crop keeps its own shape, and is turned when a wide one meets a tall photo.
- Strokes go only to a photo whose sides have the same ratio within 1 %, scaled, without their sources, with new numbers. Where the size isn't known they're left out, and the crop isn't fitted: Apple Photos tells only the finished size of a photo that has our crop in it.
- `EditorModel.apply` shows sections again that were hidden with the eye.

- [ ] **Step 1: Failing tests**

```swift
@Test func everyGroupIsTakenAndNothingElse()        // for each group: differences == [it]; all of them give the source
@Test func theUsualCopyLeavesCropAndRetouching()    // an unedited copy resets everything but these
@Test func kelvinsStayAmongRawPhotos()
@Test func aShiftDoesWhatTheKelvinsDid()            // as shot 5200 K: matrices differ by < 1e-4; the slider shows the kelvins within 1 K
@Test func theFormatGoesWithWhatUsesIt()            // grain from 6 × 7 to a plain photo, not to one on film; base 190 → 100, a chosen 150 stays
@Test func cropsKeepTheirShape()                    // square stays square on 3:4 and 3:1; 16:9 becomes 9:16 on a tall photo; 4:5 stays
@Test func strokesGoOnlyToTheSameShape()            // 4032 × 3024 → 5712 × 4284: scaled by 1.4167, no sources; → 3024 × 4032: none, and the target's own stay
@Test func onlyWhatIsUnchangedSinceGoesBack()
```

- [ ] **Step 2:** `T --filter "EditCopy|WhiteBalanceCopy|EditHistory"`. Expected: FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** `T`. Expected: PASS.
- [ ] **Step 5: Commit** `Copy edits by groups and fit them to another photo`

### Task 8: Pasting onto many photos

**Files:**
- Create: `Sources/Editor/EditTransfer.swift`, `Tests/EditorTests/EditTransferTests.swift`
- Modify: `Sources/Editor/{EditorModel,EditorModel+Library,PhotoBrowser,EditedThumbnails}.swift`, `Sources/Library/{PhotoLibrary,ApplePhotos,ThumbnailLoader}.swift`, `Sources/Decode/PhotoDecoder.swift`, `Sources/TestSupport/StubLibrary.swift`, `Tests/EditorTests/PhotoBrowserTests.swift` (`FedLibrary`)

**Interfaces:**
- Produces:

```swift
@MainActor @Observable public final class EditTransfer {
    public enum Reason: Hashable, Sendable { case viewOnly, unanswered, gone, offline, failed(String) }
    public struct Outcome: Sendable {
        public var changed: [PhotoID]; public var left: [PhotoID: Reason]
        public var keptSome, withoutStrokes, damaged: [PhotoID]     // changed since; of another shape; whose old file is now .bak
    }
    public private(set) var copied: EditCopy?; public private(set) var progress: Double?
    public init(model: EditorModel)
    public func copy(_ edits: EditCopy); public func copy(from item: PhotoItem, _ groups: Set<EditGroup>) async -> Bool
    public func apply(_ edits: EditCopy, title: String, to items: [PhotoItem], in source: BrowserSource?) async -> Outcome
    public func undo(in source: BrowserSource?) async -> Outcome?; public func redo(in source: BrowserSource?) async -> Outcome?
    public func undoTitle(in source: BrowserSource?) -> String?; public func redoTitle(in source: BrowserSource?) -> String?
    public func folderMoved(from old: URL, to new: URL); public func finish() async      // before quitting
}
PhotoLibrary.edits(of id: String) async throws -> (photo: LibraryPhoto, edits: OpenedPhoto.Edits)     // downloads nothing
PhotoBrowser.editsChanged(_ ids: [PhotoID]) async                                                     // one list update for all, beside the one for a single photo
PhotoDecoder.asShot(of url: URL) async -> WhitePoint?                                                 // of a RAW, without decoding it: 34 to 53 ms
```

- One paste or undo at a time, 64 photos in a batch, off the main thread. For each: its stamp, `EditStore.load`, the change, `EditStore.save`.
- **The open photo comes first**, in one go on the main actor and through its model, only if `openID` is still it and it isn't being left. One that's opening is waited for before the step begins, never during it. One that's being opened behind the grid is let go of.
- **Opening a photo waits** for a step that's under way before it reads the edits, both from files and from Apple Photos. Measured in the prototype without this: a photo opened 10 ms into a paste onto 400 others got their edits, and one of the 400 opened after 2 ms showed its old ones and then wrote them back.
- Left alone and counted: view only, newer, unreadable, unanswered "edited elsewhere", gone, and photos whose edits in Apple Photos can't be read without a network. A damaged file is kept as `.bak`, as on opening. A photo iCloud has taken off the disk is changed without being read. An edits file it has taken off counts as `offline`: waiting for the download would hold up everything else, autosave included.
- For Apple Photos the rules of `LibraryEdits.choose` decide, exactly as on opening. Edits stay in the app until ⌘S.
- A step holds, for each photo, the document before and after. Taking back works group by group with `undoing`. It writes nothing beside a photo that's gone. Redo gives the same grain.
- A photo opened after the paste has the step in its own undo as well.
- Thumbnails of files: except for RAW, the first draft of an edited photo is the embedded thumbnail with the edits drawn on it, without strokes. The real one follows for cells on screen.
- Thumbnails of Apple Photos have the edits drawn on the library's, and stay so until the photo is opened. A photo with saved edits of ours keeps its old one, as those are in it already; the message says that it shows the new edits once it's opened.

- [ ] **Step 1:** Find out first whether the adjustment data of our own edits can be read with the network off: a small sandboxed app outside the repository, on a test item it adds and removes itself, with the user allowing access. If not, such photos count as `offline` while there's no network.
- [ ] **Step 2: Failing tests**

```swift
@Test func anotherPhotoOpenedMeanwhileIsNotTouched()  // 400 photos, another one opened after 10 ms: nothing of the paste in it, the open one before has it
@Test func onePhotoOpenedMeanwhileHasThePaste()       // one of them opened after 2 ms: opens with the pasted edits, a slider step keeps them
@Test func manyAreChangedAndTakenBackInOneStep()     // 5 photos, one with edits: undo removes 4 files and restores the fifth with its seed and angle; redo gives the same seeds; from another folder undo is nil
@Test func whatWasEditedSinceStays()                 // exposure set after the paste stays and is in keptSome, film goes
@Test func thePhotosOwnHistoryHasTheStepToo()
@Test func theOpenPhotoIsChangedThroughItsModel()    // one undo step; nothing beside it is overwritten
@Test func aPhotoThatIsStillOpeningIsWaitedFor()
@Test func aMovedFolderIsFollowed()
@Test func aPhotoThatIsGoneGetsNoFile()
@Test func editsNobodyCanReadAreLeftAlone()          // a newer file stays byte for byte, a damaged one is .bak and the paste goes on
@Test func libraryPhotosAreEditedInTheApp()          // plain, ours, foreign, unanswered, newer, gone: no open and no save reaches the library
@Test func aPasteWhileItIsBeingSavedStays()          // StubLibrary hooks: afterwards it's there as unsaved edits
@Test func aPhotoInICloudIsNotRead()
@Test func aDraftHasTheEdits()                       // the first picture of a pasted photo is never the unedited one
```

- [ ] **Step 3:** `T --filter "EditTransfer|Thumbnail"`. Expected: FAIL.
- [ ] **Step 4:** Implement.
- [ ] **Step 5:** `T`, and benchmark lines: paste onto 100 photos ≤ 200 ms, onto 1,000 ≤ 1,500 ms. Expected: PASS, `ok`.
- [ ] **Step 6: Commit** `Paste edits onto many photos and take them back at once`

### Task 9: ⌘C and ⌘V

**Files:**
- Create: `Retusor/Presets/CopySheet.swift`, `Retusor/App/Message.swift`
- Modify: `Retusor/App/{AppState,AppCommands,MainWindow,RetusorApp}.swift`, `Retusor/Browser/PhotoGrid.swift`

| Menu | Items |
| --- | --- |
| Edit | Undo ⌘Z ("Undo Paste Edits" in the grid), Redo ⇧⌘Z, Cut ⌘X, Copy ⌘C, Copy Edits… ⇧⌘C, Paste ⌘V, Select All ⌘A, Deselect All ⇧⌘A, Reset All Edits |
| Grid and filmstrip, right click | Copy Edits, Paste Edits, Apply Preset ▸, Show in Finder |

- Cut, Copy, Paste and Select All go to the first responder first, and only if nobody takes them they're for edits: that way they're the text's in every field, also in the system's Save panel. Cut is off where there's no text.
- In a photo they're for that photo. In the grid Copy takes the photo selected last and names it, Paste goes to the whole selection. In the filmstrip's menu they're for the photo clicked, without opening it.
- `CopySheet` counts in `AppState.hasSheet`, as every sheet does, or ⌘Z and the plain keys would reach the photo under it.
- Copying from a photo without edits keeps the earlier copy and says so.
- The message goes by itself after 6 s, or stays while the pointer is on it. It isn't `model.notice`, which goes when a photo is opened.

| When | Text |
| --- | --- |
| Copied | Edits of IMG_0012.HEIC copied |
| Nothing to copy | This photo has no edits to copy. |
| Only crop or retouching | Only the crop or the retouching was changed here. Press ⇧⌘C to copy those. |
| Nothing copied yet | No edits copied yet. Select an edited photo and press ⌘C. |
| Pasted | Edits pasted onto 117 photos. 3 were left as they were: 2 can only be viewed, 1 was also edited elsewhere. [Undo] |
| Another shape | Retouching was left out on 3 photos of another shape. |
| Taken back | Edits taken back on 120 photos. What was changed since on 2 of them stays. |
| Sheet | Copy Edits · The chosen groups replace those of the other photo. A group with nothing changed resets it there. · All, None, Cancel, Copy |

- [ ] **Step 1:** Implement. Quitting waits for `transfer.finish()`, and then for `model.flush()`.
- [ ] **Step 2:** `B`. Expected: `BUILD SUCCEEDED`.
- [ ] **Step 3:** Live, on copies of samples: copy and paste in a photo, from photo to photo, onto 12 selected, undo in the grid and in the photo; ⌘C, ⌘V, ⌘A and ⌘Z in a number field and in the Save panel; the sheet; the menu in the filmstrip; a folder that's read-only. Expected: as described, thumbnails follow at once.
- [ ] **Step 4: Commit** `Copy and paste edits with the usual keys`

### Task 10: Presets

**Files:**
- Create: `Sources/Edits/{Preset,ExamplePresets}.swift`, `Sources/Library/PresetStore.swift`, `Tests/LibraryTests/PresetStoreTests.swift`, `Tests/FilmTests/ExamplePresetTests.swift`

**Interfaces:**
- Produces:

```swift
public struct Preset: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID; public private(set) var name: String; public var note: String?; public var edits: EditCopy
    public mutating func rename(_ name: String)          // one line, trimmed, 100 characters
    public func isApplied(to settings: EditSettings, isRaw: Bool) -> Bool
    public static let examples: [Preset]                 // with identifiers that never change
}
public actor PresetStore {
    public struct Contents: Sendable { public var presets: [Preset]; public var newer: [String]; public var damaged: [URL] }
    public init(folder: URL)
    public func load(examples: [Preset]) throws -> Contents      // writes the examples only when the folder isn't there yet
    public func save(_ preset: Preset) throws; public func remove(_ id: UUID) throws
}
```

- One file each, `<UUID>.retusorpreset` in Application Support/Retusor/Presets: `{"format": 5, "preset": {"id", "name", "note", "edits": {"groups", "settings", "shift"}}}`. A damaged one becomes `.bak` and is told of once. Examples that were deleted stay deleted. One from a newer version, or with a film this one doesn't have, is listed dimmed.
- Sorted by name as Finder does. Names are unique, whatever their case.

The examples hold the eight look groups, with film, halation and grain on. What isn't named is at its default.

| Name | Film and values | For |
| --- | --- | --- |
| Soft Portrait | Portra 400, 6 × 7, exposure +1, paper Portra Endura | people in soft light |
| Summer Print | Gold 200, exposure +0.5, yellow 3 | holidays and sun |
| Airy Pastel | Pro 160S, 6 × 4.5, exposure +1.5, print exposure +0.35 | weddings, snow, beaches |
| Deep Landscape | Velvia 50, 4 × 5, base 190 µm, exposure −0.3, separation 75, vibrance 15 | skies, forests, sunsets |
| Sixties Slide | Kodachrome 64, separation 75, vibrance 15, highlights hue 45 saturation 12, vignette −12 feather 80 | travel, old towns |
| City Night | Natura 1600, anti-halation 10, highlight recovery 4 | lamps and shop windows after dark |
| Classic B&W | Tri-X 400, 6 × 7, grade 2 | everything: soft grays, fine grain |
| Grainy Street | Tri-X 400, half frame, push +1, grade 3, clarity 15, vignette −15 feather 70 | streets and concerts |

- [ ] **Step 1: Failing tests**

```swift
@Test func presetsComeBackInOrder()                    // names with a slash, an emoji and 200 characters; 9, 10, a/b, b
@Test func examplesComeOnce()                          // deleted ones don't return with the next start
@Test func aNewerOneIsListedAndADamagedOneKept()       // format 99; .bak, told of once
@Test func everyExampleCanBeShown()                    // film and paper are in FilmCatalog, values are normalized
@Test func oneAfterAnotherGivesTheLast()               // all eight in turn equal the last alone
```

- [ ] **Step 2:** `T --filter Preset`. Expected: FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** `T`. Expected: PASS.
- [ ] **Step 5: Commit** `Keep presets, and bring eight along`

### Task 11: Presets in the sidebar

**Files:**
- Create: `Retusor/Presets/{PresetList,PresetSheet}.swift`
- Modify: `Retusor/Browser/{Sidebar,PhotoGrid}.swift`, `Retusor/App/{AppState,AppCommands,MainWindow}.swift`, `Sources/Editor/EditorModel.swift`
- Test: `Tests/EditorTests/EditorModelTests.swift`

**Interfaces:**
- Produces: `EditorModel.tried: EditCopy?`, put over the settings by `shownSettings`, `isShownInHDR` and what follows from film. While something is tried no section is hidden. It ends with any change, on closing, in the grid, when the sidebar goes, and when the app isn't in front.

- A section under Folders: their names, and a checkmark when every group in one matches the photo. Clicking applies it: to the photo, or to the selection through `EditTransfer`. No small pictures: resting on a name shows it on the photo itself.
- With a photo open, resting on a preset for 150 ms shows it on the canvas; leaving it brings the photo back. Nothing is written, and there's no undo step.
- `+` and ⇧⌘P: Save as Preset…. Right click: Rename…, Delete. Deleting says so with Undo. Saving under a name that's taken replaces that preset, which is also how one is updated.
- Both sheets count in `AppState.hasSheet`.
- The sheet: a name, and the groups. Checked are the eight look groups, and Light and Detail if changed. White Balance never by itself. A name that's taken turns Save into Replace.
- Image ▸ Apply Preset ▸ has them all, in the grid too. The rows are buttons to VoiceOver, with their note as the hint.

- [ ] **Step 1: Failing tests**

```swift
@Test func tryingChangesNothing()                 // one more frame, no undo step, no file, not in an export
@Test func aTriedFilmIsNotInHDR()
@Test func triedFilmIsSeenWithFilmHidden()
@Test func anUndoEndsTheTrying()
@Test func anotherPhotoIsNotTriedOn()             // `tried` is nil after open
```

- [ ] **Step 2:** `T --filter EditorModel`. Expected: FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** `T`, `B`. Expected: PASS, `BUILD SUCCEEDED`.
- [ ] **Step 5:** Live: rest on each preset, apply, undo, save under the name “Quiet Harbor [1]”, replace, rename, delete and bring back, apply to 12 selected; the sidebar at 180 and 320 pt; light and dark theme. Expected: as described.
- [ ] **Step 6: Commit** `Show presets in the sidebar and on the photo`

### Task 12: Checks, README, spec

- [ ] **Step 1:** `T`; the benchmark, five runs on a quiet Mac. Expected: PASS, all `ok`. A target that's missed goes into the report with its number, and isn't changed.
- [ ] **Step 2:** Live in Apple Photos, on test items the app adds, their identifiers in the ledger: retouch a HEIC, a ProRAW and a Live Photo, save, reopen, revert; The user allows access and confirms the deletion. Expected: strokes come back over the untouched picture, the Live Photo's video is as before, the items are gone at the end.
- [ ] **Step 3:** Look at healed places on the samples at 100 % and 200 %: a spot in the sky, a leaf, a wire across a building, the horizon, the photo's edge, a lamp in HDR. Pictures go into the ledger.
- [ ] **Step 4:** README: Retouch, presets and copying under Features, the module `Retouch` in the table, new pictures if the window changed. `AGENTS.md`: `Retouch` in the module boundaries. The spec's stage table: done.
- [ ] **Step 5:** Remove the test driver and test traces, build clean. Commit `Describe retouching and presets in the README`.
- [ ] **Step 6:** One independent review of the whole branch, correctness, consistency of the design and Apple's guidelines. Fix what it finds, tests first.
