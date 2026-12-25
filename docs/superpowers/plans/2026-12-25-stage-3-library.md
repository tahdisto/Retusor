# Stage 3: Library Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Browse folders on disk and Apple Photos in a grid, step through photos with a filmstrip, and save edits to Photos, with Live Photos staying live.

**Architecture:** `Library` gets everything about where photos come from: listing folders, watching them, thumbnails, and a protocol in front of PhotoKit with one real adapter. `Editor` gets a `PhotoBrowser` that shows folders and albums through one index-based list, and the rules for which edits win. The app target gets a sidebar, a grid and a filmstrip around the canvas and panel it has. The video of a Live Photo goes through the engine frame by frame, in `Export`.

**Tech Stack:** Swift 6.4, SwiftUI, AppKit (`NSCollectionView`), PhotoKit, FSEvents, ImageIO, AVFoundation, Metal, Swift Testing.

**Spec:** [2026-12-24-photo-editor-design.md](../specs/2026-12-24-photo-editor-design.md), sections 6, 7 (Speed), 9, 12 and 13.

## Global Constraints

- Everything in the first plan's [Global Constraints](2026-12-24-stage-1-core.md#global-constraints) still holds: originals are never written to, American spelling, English interface, no third-party code, no network of our own.
- The Photos library changes only on Save to Photos and Save as New Photo.
- Tests use temporary folders, synthetic files and a stub of the library. No test creates `ApplePhotos` or touches `PHPhotoLibrary`: the test process has no usage text, so the system would end it.
- Nothing that belongs to the user in Photos is edited or deleted while developing. The live checks use new test items made from open samples and synthetic files; their identifiers go into the ledger and only those are removed.
- The app stays ad hoc signed **[user's decision, 2026-12-25]**: no certificate, no Apple ID. macOS asks for access to Photos again after a build.
- PhotoKit callbacks and frame blocks live in the package, never in the app target. There everything is `@MainActor` by default, and a callback on Photos' own queue would end the process (measured with a stand-in).
- Speed on the M4 Pro: a grid of 2,000 photos scrolls without dropped frames; main-thread work per scroll step ≤ 8.3 ms; the targets of stages 1 and 2 stay met while thumbnails are made.
- `T` stands for `swift test --package-path Packages/RetusorKit`, `B` for the build command in `AGENTS.md`. Paths beginning with `Sources/` and `Tests/` are inside `Packages/RetusorKit`.

## Review Focus

- A photo already edited with Retușor in Photos is opened, reset and closed before saving: on reopening, the reset must still be there (Task 9).
- A photo is changed on the iPhone while its edits here are unsaved: nothing may be lost without a question, and the app's own save must not count as such a change (Tasks 9 and 11).
- A folder is renamed, its disk is pulled out, or a file is still being copied while it's on screen: no wrong photo opens, edits go to the right place, a half-copied file is tried again (Tasks 3 and 5).
- ⌘Z, Export or a key pressed in the grid must not change a photo nobody sees (Task 6).
- Saving to Photos fails halfway, or the person says no to the system's question: the library stays as it was, the edits stay here (Tasks 11 and 13).

## What was measured before planning

Prototypes outside the repository, on the user's Mac, 2026-12-25, on synthetic files and the three open samples. Another investigator then tried to refute the answers. No PhotoKit call was run: that needs the person's permission.

| Question | Result | Decision |
| --- | --- | --- |
| Grid of 2,000, main-thread work per scroll step | Median 0.3 to 1.3 ms, worst 5.7 ms, in a window never shown | `NSCollectionView`, compositional layout |
| 50,000 photos | A list by index and a snapshot are both fast; a snapshot also has to read every identifier | One index-based list for folders and Photos |
| Thumbnail of a 24 MP HEIC | Embedded: 2 ms. Decoded: 60 to 70 ms, at most 23 a second however many threads | Embedded first; HEIC decodes on a queue of their own, two at a time |
| List, choose, pair and sort a folder | 2,000 files: 21 ms. 20,000: 244 ms | Plain `FileManager`, off the main thread |
| Capture dates of 2,000 HEICs | 0.3 s, about 0.6 s from a fresh disk | Show at once, sort once more when they're read; keep them in a cache |
| Noticing a change in a folder | FSEvents: 11 ms, but blind to a renamed root and a pulled disk. File presenter: 1.07 s | FSEvents, and a descriptor on each root |
| A saved folder after an ad hoc rebuild | The bookmark still resolves | No certificate needed for folders; a failure asks for the folder again |
| Opening a 24 MP HEIC | 0.25 to 0.31 s | Neighbors are not kept decoded: 270 MB each and slower for the wanted one |
| Five photos opened 100 ms apart | The last takes 0.8 s, as unwanted decodes still run | Decode once the keys have rested for 150 ms, and check again before decoding |
| Panel closed and opened within 200 ms | The second change is lost while the first is animated | No animation of the panel and of the modes |
| Live Photo, 3 s of video and a 24 MP still, with film, halation and grain | 1.2 to 2.3 s, worst 2.6 s | Both halves are rendered by our engine |
| The still that Apple's Live Photo path writes | An 8-bit JPEG without HDR, always | We write the still over it; whether Photos takes it is the first live check of Task 13 |
| Grain that changes on every video frame | The encoder leaves 1.1 of 5.6 levels; every second frame keeps 2.1 to 2.5 | A new pattern 15 times a second |

## Rulings made while planning

The spec is updated with them in the same commit as this plan.

1. **Order of photos.** Folders: capture date, newest first, or name as in Finder; one choice for all folders. Recents and Favorites: newest first. Albums: the person's own order. Photos can't sort by name.
2. **RAW pairs.** One RAW and any JPEG, HEIC or HEIF of the same name in one folder are one item. Two RAWs of one name are not paired. A HEIC and MOV from a Live Photo in a folder is an ordinary photo; the video is ignored.
3. **Exports beside a RAW** are called `IMG_1 Edited.jpg`. With the present name, `IMG_1.jpg`, the export would vanish into the RAW's item.
4. **Space** opens a photo from the grid and stays the hand while a photo is open; Esc goes back. Photos and Photomator also close with Space.
5. **The Open button** leaves the toolbar for the sidebar's + menu, the File menu and the empty screen. The toolbar gets Back and, in the grid, Sort.
6. **Save to Photos** (⌘S) writes HEIC where Photos allows it, otherwise the type it asks for: full size, quality 0.9, Display P3, all metadata and location, whatever the export options are. A switch in Settings must not strip the location from the library's copy.
7. **What counts as edited elsewhere:** only a person's edit. The camera's own automatic adjustments don't.
8. **Loops, Bounces and Long Exposures** can be edited and exported, not saved to Photos.
9. **Shared albums and hidden photos** aren't shown.
10. **The video of a Live Photo** gets the same look without noise reduction and chromatic aberration removal, and is SDR, as Apple's path makes it.
11. **Saving over an edit made in Photos** says once that this edit becomes part of the picture.
12. **A photo that was renamed** outside the app isn't followed, as the spec says. If the open photo's file goes, the picture stays, with a message, and export works from memory.

## File Structure

```
Sources/
  Edits/EditMark.swift, LibraryOrigin.swift      what's kept about a photo's state in the library
  Library/
    PhotoItem.swift        an item of a list, its marks, the list protocol and its updates
    PhotoTypes.swift       which files are photos
    FolderLister.swift     one folder → items: types, pairs, marks, order
    PhotoHeader.swift      date, size and HDR of a file, and the cache of them
    FolderAccess.swift     (extended) the sidebar's folders and their state
    FolderWatcher.swift    changes on disk
    ThumbnailReader.swift  embedded and decoded thumbnails as surfaces
    ThumbnailCache.swift   on disk, 2 GB
    ThumbnailLoader.swift  queues, memory cache, cancelling
    PhotoLibrary.swift     the protocol in front of Apple Photos
    ApplePhotos.swift      the only file that imports Photos
  Editor/
    PhotoBrowser.swift     source, list, selection, current photo
    EditedThumbnails.swift thumbnails of photos with edits
    LibraryEdits.swift     which edits win
    EditorModel+Library.swift  opening from and saving to Photos
  Export/
    VideoLook.swift        edits on the frames of a video
    LivePhotoFile.swift    a finished video without Apple's path, for a new photo
Retusor/
  Browser/{Sidebar,PhotoGrid,PhotoCell,Filmstrip,EmptyStates}.swift
```

---

### Task 1: The panel keeps the person's choice

**Files:** Modify: `Retusor/App/{MainWindow,AppState}.swift`

`showsPanel` in `MainWindow` decides in its setter with a condition captured when the body was drawn. When Photo Only is turned on, the system reports the panel as closed while the captured condition still allows it, and the person's choice is overwritten.

- [ ] **Step 1:** Move the condition, `staysOpen` included, to `AppState` as `var hasPanel: Bool`, read live by the setter: `if state.hasPanel, new != state.showsPanel { state.showsPanel = new }`. Add `.transaction(value:) { $0.disablesAnimations = true }` for the panel and for `photoOnly`.
- [ ] **Step 2:** `B`. Expected: `BUILD SUCCEEDED`.
- [ ] **Step 3:** Live, with the local driver as in stages 1 and 2 (`Retusor/LocalDriver.m`, never committed): F, F within 200 ms with the panel open, and with it closed. Expected: the panel is as before each time.
- [ ] **Step 4: Commit** `Keep the panel as it was after Photo Only`

### Task 2: Folders as lists of photos

**Files:**
- Create: `Sources/Library/{PhotoItem,PhotoTypes,FolderLister,PhotoHeader}.swift`
- Modify: `Sources/Export/ExportOptions.swift`, `Retusor/App/AppState.swift` (uses `PhotoTypes`), `Package.swift` (`LibraryTests` gets `TestSupport`, `retusor-bench` gets `Library`)
- Test: `Tests/LibraryTests/{FolderListerTests,PhotoHeaderTests}.swift`, `Tests/ExportTests/ExportOptionsTests.swift`

**Interfaces:**
- Produces:

```swift
public struct PhotoMarks: OptionSet, Hashable, Sendable { edited, hdr, live, raw, paired, inCloud }
public struct PhotoItem: Identifiable, Hashable, Sendable {
    public var id: PhotoID
    public var name: String?           // nil for Photos until opened: reading it costs a fetch
    public var size: PixelSize?        // upright
    public var taken: Date?            // for files without one: when the file was changed
    public var marks: PhotoMarks
    public var others: [URL]           // the JPEG or HEIC of a RAW
    public var version: String         // changes when the picture would: identifier, size, date of the file
}
public protocol PhotoList: Sendable { var count: Int { get }; subscript(index: Int) -> PhotoItem { get }; func index(of id: PhotoID) -> Int? }
public struct ListUpdate: Sendable {   // steps nil: show the whole list anew
    public struct Steps: Sendable { public var removed, inserted, changed: IndexSet }   // removed counts in the old list, the others in the new one
    public var list: any PhotoList; public var steps: Steps?
}
public enum PhotoSort: String, CaseIterable, Codable, Sendable { case taken, name }
public enum PhotoTypes { public static let all: [UTType]; public static func isPhoto(_ name: String) -> Bool; public static func isRaw(_ name: String) -> Bool }
public struct FolderListing: Sendable { public var photos: [PhotoItem]; public var folders: [URL] }
public actor FolderLister {
    public init(cache: URL)            // the app's caches folder
    public func list(_ folder: URL, sort: PhotoSort) throws -> FolderListing          // at once, with the dates known so far
    public func headers(of listing: FolderListing, in folder: URL) async -> FolderListing   // reads what's missing, 8 at a time
    public static func update(from old: [PhotoItem], to new: [PhotoItem]) -> ListUpdate     // reordered, or over 200 steps: steps nil
}
public struct PhotoHeader: Codable, Equatable, Sendable { public var taken: Date?; public var size: PixelSize?; public var isHDR: Bool; public static func read(_ url: URL) -> PhotoHeader? }
```

Listing asks for directory, regular file, package, modification date, size and file identifier, and skips hidden files, packages and symbolic links. It never asks for the iCloud keys, which make it ten times slower: `lstat` and `SF_DATALESS` say whether a file is on the disk, and one that isn't gets `inCloud` and isn't read. Header reads run on a dispatch queue of their own with `IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES` off. The header cache is one JSON file per folder; an entry holds while identifier, size and date are the same. Dates are parsed by hand with `timegm`.

- [ ] **Step 1: Write the tests**

```swift
@Test func onlyPhotosAreListed()            // HEIC, JPEG, PNG, TIFF, WebP, DNG, CR3 in; .retusor, .retusor.bak, .mov, .aae, .part, hidden, a package, a link out
@Test func aRawAndItsJPEGAreOneItem()       // IMG_1.DNG + img_1.jpg + IMG_1.HEIC: id is the DNG, two others, marks raw and paired
@Test func twoRawsOfOneNameStayApart()      // IMG_1.DNG + IMG_1.CR3 + IMG_1.JPG: three items
@Test func namesSortAsInFinder()            // IMG_2 before IMG_10, "é" composed and decomposed next to each other
@Test func datesSortNewestFirst()           // EXIF date, with and without offset; without EXIF the file's date; equal dates by name
@Test func theListIsThereBeforeTheDates()   // list() has all items, headers() the final order
@Test func knownHeadersAreNotReadAgain()    // second run reads 0 files; one replaced file is read again; one renamed is not
@Test func aHalfCopiedPhotoIsTriedAgain()   // truncated header: listed without size; once the file is whole, read
@Test func editedPhotosAreMarked()          // IMG_1.HEIC.retusor beside it
@Test func updatesSayWhatChanged()          // one added, one removed, one changed; reordering gives steps nil
@Test func hdrIsFoundInTheHeader()          // synthetic HEIC with a gain map: true; without: false
@Test func aRawsExportHasANameOfItsOwn()    // IMG_1.DNG as JPEG -> "IMG_1 Edited.jpg"; IMG_1.HEIC as JPEG -> "IMG_1.jpg"
```

- [ ] **Step 2:** `T --filter 'FolderLister|PhotoHeader|ExportOptions'`. Expected: FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** The same command. Expected: PASS. `B`. Expected: `BUILD SUCCEEDED`.
- [ ] **Step 5:** Add 2,000 files to the benchmark (`list`, `headers`). Expected: ≤ 60 ms and ≤ 1 s.
- [ ] **Step 6: Commit** `List the photos of a folder`

### Task 3: Folders that stay in the sidebar

**Files:**
- Create: `Sources/Library/FolderWatcher.swift`
- Modify: `Sources/Library/FolderAccess.swift`
- Test: `Tests/LibraryTests/{FolderAccessTests,FolderWatcherTests}.swift`

**Interfaces:**
- Produces:

```swift
public struct SavedFolder: Identifiable, Hashable, Sendable {
    public enum State: Hashable, Sendable { case ready, offline(volume: String), missing, needsAccess }
    public let id: UUID; public let url: URL; public let state: State; public var name: String { get }
}
extension FolderAccess {
    public func add(_ folder: URL) throws -> UUID       // a folder that's there already gives its id
    public func savedFolders() -> [SavedFolder]         // checks each and follows those that moved
    public func locate(_ id: UUID, at folder: URL) throws
    public func forget(_ id: UUID) throws               // its access stays until the app quits: the open photo may be in it
}
public final class FolderWatcher: Sendable {
    public enum Change: Hashable, Sendable { case contents(URL), everything(URL), root(URL) }
    public init(_ roots: [URL], since: FSEventStreamEventId = FSEventStreamEventId(kFSEventStreamEventIdSinceNow)); public var lastEvent: FSEventStreamEventId { get }
    public let changes: AsyncStream<Set<Change>>     // ends when the watcher goes
}
```

The sidebar's folders are kept apart from the bookmarks that only allow edits beside a photo, in a new **optional** field, or an older list would fail to load and be lost. Bookmarks are resolved with `.withSecurityScope`, `.withoutUI` and `.withoutMounting` everywhere: without the last, looking at a folder can mount a disk. If one resolves to another path, access starts anew there and the bookmark is saved again. If it doesn't resolve: the volume isn't mounted → `offline`; no such file, or in a Trash → `missing`; anything else → `needsAccess`. The folder's file identifier is saved too: a bookmark looks at the path first, so another folder that now has the old name would be taken for it. Then the state is `missing`.

The watcher is one FSEvents stream over all roots (latency 0.2 s, `NoDefer`, `WatchRoot`) and an `O_EVTONLY` descriptor on each root for rename, delete and revoke. Paths are compared in canonical form. Made again, it starts from the last event seen, so that nothing between the two is missed.

- [ ] **Step 1: Write the tests**

```swift
@Test func anOlderListStillLoads()          // a plist without `folders`: bookmarks and asked kept, no folders
@Test func foldersAreThereAfterARestart()   // a second FolderAccess on the same storage, in the order they were added
@Test func aRenamedFolderIsFollowed()       // new name and path, same id, state ready
@Test func aDeletedFolderIsMissing()        // still listed; locate() makes it ready
@Test func aBrokenBookmarkNeedsAccess()     // random bytes: needsAccess, not missing
@Test func anotherFolderOfThatNameIsNotIt()  // renamed, and a new one made in its place: missing
@Test func addingTwiceKeepsOne()
@Test func aNewFileIsNoticed()              // within 2 s, .contents(folder), also in a subfolder
@Test func aRenamedRootIsNoticed()          // .root
@Test func theStreamEndsWithTheWatcher()    // the loop over `changes` returns within 1 s
```

- [ ] **Step 2:** `T --filter 'FolderAccess|FolderWatcher'`. Expected: FAIL.
- [ ] **Step 3:** Implement. The prototype handed on from planning left the stream open in `deinit`; `finish()` belongs there.
- [ ] **Step 4:** The same command. Expected: PASS.
- [ ] **Step 5: Commit** `Remember and watch folders`

### Task 4: Thumbnails

**Files:**
- Create: `Sources/Library/{ThumbnailReader,ThumbnailCache,ThumbnailLoader}.swift`
- Modify: `Sources/Library/EditStore.swift`
- Test: `Tests/LibraryTests/{ThumbnailTests,EditStoreTests}.swift`

**Interfaces:**
- Consumes: `PhotoItem` (Task 2)
- Produces:

```swift
public struct ThumbnailPicture: @unchecked Sendable { public let surface: IOSurface; public let size: PixelSize; public let isDraft: Bool }
public enum ThumbnailReader {
    public static let side = 512, leastEmbedded = 320      // pixels
    public static func embedded(_ url: URL) -> ThumbnailPicture?      // isDraft when under leastEmbedded or of another shape than the photo
    public static func decoded(_ url: URL) -> ThumbnailPicture?
    public static func picture(_ image: CGImage, isDraft: Bool) -> ThumbnailPicture?     // Display P3, 8 bits, with its color space on the surface
}
public actor ThumbnailCache {
    public init(folder: URL, limit: Int = 2 << 30)
    public func read(_ key: String) -> ThumbnailPicture?; public func write(_ picture: ThumbnailPicture, _ key: String); public func trim()
    public static func key(_ item: PhotoItem, edits: String?) -> String      // SHA-256 of a cache version, id, item.version and the edits file's size and date
}
@MainActor public final class ThumbnailLoader {
    public init(cache: ThumbnailCache, store: EditStore)
    public func picture(_ item: PhotoItem) -> ThumbnailPicture?                 // from memory, 256 MB
    public func load(_ item: PhotoItem, _ show: @escaping @MainActor (ThumbnailPicture) -> Void)   // may call twice: a draft, then the good one
    public func cancel(_ id: PhotoID)
    public func replace(_ item: PhotoItem, with picture: ThumbnailPicture)      // memory now, disk after
    public var isOpeningPhoto: Bool                                              // holds back HEIC decodes and edited photos
    public var edited: (@Sendable (PhotoItem) async -> ThumbnailPicture?)?       // Task 8
}
extension EditStore {
    public func peek(_ photo: PhotoID) -> EditDocument?         // renames and changes nothing, unlike load
    public func version(_ photo: PhotoID) -> String?            // size and date of the file that would be read; nil without edits
    public func edited(among photos: [PhotoID]) -> Set<PhotoID> // looks through the app's folder once
}
```

Embedded thumbnails are asked for with both `CreateThumbnailFromImageIfAbsent` and `…Always` written out as false; left out, ImageIO decodes the whole photo. DNGs use the preview in the file. A thumbnail with a headroom above 1 is asked for again with `kCGImageSourceDecodeToSDR`. HEIC decodes go on a queue two wide, everything else on one four wide, cached and embedded ones first, as `Operation`s: ImageIO blocks, and must not hold up Swift's own threads. Decoded pictures go to disk as JPEG, quality 0.8; good embedded ones don't. A hit older than a day gets a new date; at launch and after every 100 MB the oldest go until 1.8 GB is left.

- [ ] **Step 1: Write the tests**

```swift
@Test func aGoodEmbeddedThumbnailIsUsed()      // HEIC and JPEG with one of 416 px: not a draft, nothing decoded, nothing on disk
@Test func aSmallOneIsReplaced()               // 160 px: a draft first, then 512 px on the long side
@Test func aFileWithoutOneGivesNil()           // embedded() nil; decoded() 512 px
@Test func thumbnailsAreUpright()              // all 8 orientations
@Test func colorsAreRight()                    // P3 red, sRGB red and an HDR (PQ) picture: within 3 of 255 of ImageIO's own SDR rendering
@Test func aChangedPhotoGetsANewThumbnail()    // same name, other contents: other key; changed edits: other key
@Test func theOldestGoFirst()                  // limit 1 MB, 40 files: under 0.9 MB after trim, the newest kept
@Test func cancelledPhotosAreNotDecoded()      // 200 asked for, 190 cancelled at once: at most 14 decoded
@Test func decodesWaitWhileAPhotoOpens()       // isOpeningPhoto: embedded ones arrive, HEIC decodes only afterwards
@Test func peekingChangesNothing()             // damaged file, newer format, another photo's edits: nil, and the file is still there under its name
@Test func editsInsideTheAppAreFound()         // edited(among:) for a read-only folder and for .photos
```

- [ ] **Step 2:** `T --filter 'Thumbnail|EditStore'`. Expected: FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** The same command. Expected: PASS.
- [ ] **Step 5: Commit** `Make and keep thumbnails`

### Task 5: The browser's model

**Files:**
- Create: `Sources/Editor/PhotoBrowser.swift`
- Modify: `Sources/Editor/EditorModel.swift` (`moved(to:)`), `Sources/Library/EditStore.swift`
- Test: `Tests/EditorTests/PhotoBrowserTests.swift`

**Interfaces:**
- Consumes: Tasks 2 to 4
- Produces:

```swift
public enum BrowserSource: Hashable, Sendable { case folder(URL), recents, favorites, album(String) }
@MainActor @Observable public final class PhotoBrowser {
    public enum State: Equatable { case nothingAdded, reading, photos, empty, unavailable(SavedFolder) }     // Task 10 adds the library's own
    public init(folders: FolderAccess, lister: FolderLister, store: EditStore)
    public private(set) var savedFolders: [SavedFolder]
    public private(set) var source: BrowserSource?; public private(set) var state: State
    public private(set) var list: any PhotoList
    public func updates() -> AsyncStream<ListUpdate>        // a stream for each caller, which begins with the whole list
    public var sort: PhotoSort                              // kept in UserDefaults
    public var selection: IndexSet
    public private(set) var current: PhotoID?               // the open one, or the last selected
    public func addFolder(_ url: URL) async; public func locateFolder(_ id: UUID, at url: URL) async; public func removeFolder(_ id: UUID) async
    public func subfolders(of url: URL) async -> [URL]
    public func show(_ source: BrowserSource) async
    public func select(_ id: PhotoID); public func step(by offset: Int) -> PhotoItem?       // nil at the ends
    public func refresh() async                             // when the app becomes active, a disk is mounted or unmounted
    public func editsChanged(_ id: PhotoID) async           // its mark
    public var photoMoved: ((_ from: URL, _ to: URL) -> Void)?     // the current one, when its folder is found at a new place
}
```

Changes are collected for 100 ms and only what is shown or expanded is listed again, at most twice a second. After an update, selection and `current` are found again by identifier, and after a folder has moved by name. `EditorModel.moved(to:)` then takes the new URL over if it's the same file, and edits kept inside the app move to the new key. If the current photo is gone, the next one is selected, not opened. The folder shown last is shown again after a restart.

- [ ] **Step 1: Write the tests**

```swift
@Test func aFolderIsShown()                    // 3 photos, state .photos; empty folder: .empty; no folders: .nothingAdded
@Test func aNewPhotoAppears()                  // written while shown: in the list within 2 s, the selection stays on the same photo
@Test func aDeletedCurrentPhotoGivesTheNext()
@Test func aVanishedFolderSaysSo()             // .unavailable; back after locateFolder
@Test func aRenamedFolderStaysOnScreen()       // same photos, new URLs, current photo found again by name
@Test func editsFollowTheFolder()              // edit, rename the folder, edit, open at the new path: both are there
@Test func gridAndFilmstripBothHearOfChanges()  // two readers, every update to each
@Test func steppingStopsAtTheEnds()
@Test func sortingKeepsTheSelection()
@Test func aSlowFolderDoesNotReplaceANewerOne() // show(A), show(B) at once: B's photos stay
@Test func ourOwnWritesAreQuiet()              // saving edits: one item changed, no reload
@Test func theLastFolderComesBack()            // new browser, same defaults
```

- [ ] **Step 2:** `T --filter PhotoBrowser`. Expected: FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** The same command. Expected: PASS.
- [ ] **Step 5: Commit** `Add the browser's model`

### Task 6: Sidebar and grid

**Files:**
- Create: `Retusor/Browser/{Sidebar,PhotoGrid,PhotoCell,EmptyStates}.swift`
- Modify: `Retusor/App/{MainWindow,AppState,AppCommands,RetusorApp,WelcomeView}.swift`, `Retusor/Canvas/CanvasView.swift`, `Sources/Editor/Shortcuts.swift`

```
┌─(sidebar)────┬ Trip 12 · 1,204 photos ─────────────── [Sort v] ┐
│ PHOTOS       │ ┌─────┐ ┌─────┐ ┌─────┐ ┌─────┐ ┌─────┐         │
│  Recents     │ │     │ │     │ │#####│ │     │ │     │         │
│  Favorites   │ │  e  │ │ HDR │ │#### │ │ RAW │ │     │         │
│  Albums >    │ └─────┘ └─────┘ └─────┘ └─────┘ └─────┘         │
│ FOLDERS   (+)│                                                 │
│  > Trip 12   │   e: edited   #: selected                       │
└──────────────┴─────────────────────────────────────────────────┘
```

- **Window:** `NavigationSplitView` with the sidebar (180 to 320, ideal 220) and a `ZStack` of the canvas and the grid, both kept alive; the panel stays an inspector of the detail. `AppState.mode` is `.grid` or `.photo`. The hidden grid is `isHidden`, not transparent, or it would keep the keys. In the grid the canvas stops its HDR timer and asks for an ordinary screen. On each switch the keyboard goes to the visible one. In Photo Only the sidebar's toggle is removed as well, or the toolbar stays.
- **Grid:** `NSCollectionView`, compositional layout, columns of about 164 pt, the data by index from `PhotoBrowser.list`. `.ignoresSafeArea(edges: .vertical)`; AppKit sets the insets itself. The picture is a layer with the thumbnail's surface, trilinear, `preferredDynamicRange` standard. Marks at the bottom: a symbol for edited and Live, the words HDR and RAW. The selection is a 3 pt accent border, gray in an inactive window. A cell that leaves the screen cancels its loading and lets go of its picture.
- **Sidebar:** Folders with a tree loaded as it is expanded, + with Add Folder… and Open…, and for each folder Show in Finder and Remove from Sidebar. The Photos section comes in Task 10, Presets in stage 4: neither is shown before.
- **States:** nothing added ("No Photos Yet", Add Folder…, Open…), empty folder, vanished folder ("“Trip 12” Isn't There", Locate…, Remove from Sidebar), disk not connected, permission needed again (Allow…). A spinner only after 300 ms.
- **Keys in the grid:** arrows, ⇧ arrows, ⌘A as the system has them, ⇧⌘A deselects; Space, Return and double click open. Space held down to open doesn't turn into the hand until it is let go of. `CanvasKey` gets `previous` and `next`. None of these plain keys is a menu shortcut: a menu would take them from text fields.
- **`AppState.canEdit`** (a photo is open, on screen and no sheet) takes the place of `model.phase == .ready` in every command, toolbar item and key.
- **Opening one photo** from Finder, Open… or a drop goes straight to it, as now. If its folder is open to the app, that folder's photos are around it. The JPEG of a RAW pair opens as itself, and stepping goes on from the pair: `index(of:)` finds an item by its other files too. A dropped folder is added to the sidebar.
- **Accessibility:** the grid is "Photos"; each cell an image with one label ("IMG_0001, March 3, 2026, edited, HDR") and an Open action.

- [ ] **Step 1:** Tests in `Tests/EditorTests/ShortcutTests.swift` for the two new keys on Latin and Cyrillic layouts. Expected: FAIL, then PASS.
- [ ] **Step 2:** Build the window, the grid and the sidebar.
- [ ] **Step 3:** `B` and `T`. Expected: `BUILD SUCCEEDED`, no new warnings, all tests pass.
- [ ] **Step 4:** Live, on a folder of 2,000 synthetic files: add it, open a photo with Space and with a double click, edit, Esc; the thumbnail's mark is there, the grid stands where it stood; ⌘Z, ⇧⌘E, R and ⌘] in the grid change nothing; F, F; one photo from Finder; rename the folder in Finder, delete it, bring it back; light and dark; the smallest window.
- [ ] **Step 5:** Live: quit, build again, start. Expected: the folder opens without being asked for. If not, `needsAccess` shows and Allow… brings it back.
- [ ] **Step 6: Commit** `Browse folders in a grid`

### Task 7: Filmstrip and stepping

**Files:**
- Create: `Retusor/Browser/Filmstrip.swift`
- Modify: `Sources/Editor/EditorModel.swift`, `Sources/Decode/PhotoDecoder.swift`, `Retusor/App/{MainWindow,AppState,AppCommands}.swift`
- Test: `Tests/EditorTests/EditorModelTests.swift`

**Interfaces:**
- Produces: `EditorModel.open(_ url: URL, as id: PhotoID, first: ThumbnailPicture? = nil) async` (with `first`, the preview in the file isn't read), `EditorModel.isFileGone: Bool`

The filmstrip is 88 pt of glass in the canvas's bottom safe area, so Fit leaves room for it, and the zoom control stands above it. It uses the grid's cell and loader in a horizontal layout and keeps the open photo in the middle. Left and right arrows step, not in Crop, in a sheet or while a control has the keyboard. The thumbnail is on the canvas at once; decoding starts when the keys have rested for 150 ms. The decoder checks for cancelling before it starts, so photos passed by aren't decoded. If the open photo's file is gone or its disk isn't connected, edits go to the app's folder, never beside the old name, and quitting doesn't complain; they move back when the file can be reached.

- [ ] **Step 1: Write the tests**

```swift
@Test func theThumbnailIsShownFirst()          // preview set before the first await; decoder.preview not called
@Test func photosPassedByAreNotDecoded()       // five opens 50 ms apart: one decode, the last photo ready
@Test func editsAreSavedWhileStepping()        // a change, then a step within 100 ms: the first photo's file holds it
@Test func aDeletedPhotoStaysOnScreen()        // file removed: isFileGone, edits inside the app and none beside the old name, export works; the file back: the edits too
@Test func aReplacedPhotoIsReadAgain()         // atomic save by "another app": decoded again, edits kept when size and date are the same
```

- [ ] **Step 2:** `T --filter EditorModel`. Expected: FAIL.
- [ ] **Step 3:** Implement the model, then the filmstrip, Back, Next Photo, Previous Photo and Show Filmstrip (⌥S) in the View menu.
- [ ] **Step 4:** `T`, `B`. Expected: PASS, `BUILD SUCCEEDED`.
- [ ] **Step 5:** Live: hold the right arrow over 50 photos; no empty canvas, the last one sharp within 0.6 s of letting go; Esc leaves a photo that is still loading or failed.
- [ ] **Step 6: Commit** `Step through photos with a filmstrip`

### Task 8: Thumbnails of edited photos

**Files:**
- Create: `Sources/Editor/EditedThumbnails.swift`
- Modify: `Sources/Editor/EditorModel.swift`, `Sources/Bench/main.swift`
- Test: `Tests/EditorTests/EditedThumbnailsTests.swift`

**Interfaces:**
- Consumes: `ThumbnailLoader.edited`, `EditStore.peek`
- Produces:

```swift
extension DecodeOptions { static func needed(for document: EditDocument, format: PhotoFormat?) -> DecodeOptions }   // what EditorModel decides now, in one place
public actor EditedThumbnails {
    public init(renderer: Renderer, decoder: PhotoDecoder)       // a pair of its own, so the open photo's caches stay
    public func picture(_ url: URL, _ document: EditDocument) async -> ThumbnailPicture?
    public func picture(_ photo: DecodedPhoto, _ document: EditDocument) async -> ThumbnailPicture?   // of the open photo, already decoded
}
```

One photo at a time at `.utility`, held back while a photo opens. Until it's there, the unedited thumbnail shows. On leaving a photo with changed edits its thumbnail is made from what's in memory and put in place after the edits are written.

- [ ] **Step 1: Write the tests**

```swift
@Test func editsShowInTheThumbnail()           // exposure +2, a crop, Tri-X: brighter, other shape, gray
@Test func itMatchesTheExport()                // against a 512 px export: mean difference <= 2 of 255
@Test func proRawOnFilmIsReadForFilm()         // options.localToneMap false
@Test func damagedEditsGiveTheUneditedOne()    // and the file is still there
@Test func theOpenPhotosPictureIsMadeFromMemory()   // no decode
```

- [ ] **Step 2:** `T --filter EditedThumbnails`. Expected: FAIL.
- [ ] **Step 3:** Implement; add to the benchmark: slider and opening of a 24 MP HEIC while thumbnails are made.
- [ ] **Step 4:** `T`, the benchmark. Expected: PASS; slider p95 ≤ 16 ms, opening ≤ 500 ms.
- [ ] **Step 5:** Live, Release build, 2,000 synthetic files, a tenth of them edited: scroll the grid and the filmstrip under the `Animation Hitches` template of `xctrace`, once from an empty cache and once from a full one. Expected: no hitches from our process. If there are any, report them; the target isn't changed quietly.
- [ ] **Step 6: Commit** `Show edits in thumbnails`

### Task 9: Edits of library photos, on a stub

**Files:**
- Create: `Sources/Edits/{EditMark,LibraryOrigin}.swift`, `Sources/Library/PhotoLibrary.swift`, `Sources/Editor/{LibraryEdits,EditorModel+Library}.swift`, `Sources/TestSupport/StubLibrary.swift`
- Modify: `Sources/Library/{EditDocument,EditStore}.swift`, `Sources/Editor/EditorModel.swift`, `Package.swift` (`TestSupport` gets `Library`)
- Test: `Tests/LibraryTests/EditStoreTests.swift`, `Tests/EditorTests/{LibraryEditsTests,LibraryModelTests}.swift`

**Interfaces:**
- Produces:

```swift
public struct EditMark: Codable, Hashable, Sendable { public var date: Date?; public var format: String?; public func isSame(as other: Self) -> Bool }   // same format, dates within 1 s
public enum EditBase: String, Codable, Sendable { case current, underOurs, taken }   // the pixels the library shows; those under our own last edit; the file as it was taken
public struct LibraryOrigin: Codable, Equatable, Sendable { public var base: EditBase; public var mark: EditMark; public var revision: UUID? }   // revision: of the save begun last
// EditDocument.currentFormat = 4: public var origin: LibraryOrigin?
public struct StoredEdits: Codable, Equatable, Sendable { public static let format = "local.retusor.edits"; public var revision: UUID; public var base: EditBase; public var document: EditDocument }   // base: what the settings belong to, to be opened with the same
public enum LibraryAccess: Equatable, Sendable { case notAsked, allowed, limited, denied, restricted }
public enum PhotoLibraryError: Error, Equatable { case noAccess, gone, readOnly, offline, declined, changedElsewhere, noSpace, unavailable, failed(String) }
public struct LibraryAlbum: Hashable, Identifiable, Sendable { public var id, title: String; public var children: [LibraryAlbum]? }   // children: a folder of albums
public struct LibraryPhoto: Sendable { public var item: PhotoItem; public var mark: EditMark; public var isEditedByPerson, canSave, isLive: Bool }
public struct OpenedPhoto: Sendable {
    public enum Edits: Equatable, Sendable { case none, ours(StoredEdits), newer(Int), foreign }
    public var photo: LibraryPhoto; public var file: URL; public var name: String; public var edits: Edits
}
public protocol PhotoLibrary: Sendable {
    var access: LibraryAccess { get }
    func requestAccess() async -> LibraryAccess
    func albums() -> AsyncStream<[LibraryAlbum]>
    func photos(in source: LibrarySource) -> AsyncStream<ListUpdate>                    // enum LibrarySource { recents, favorites, album(String) }
    func photo(_ id: String) async -> LibraryPhoto?
    func changes(of id: String) -> AsyncStream<LibraryPhoto?>
    func thumbnail(of id: String, side: Int) -> AsyncStream<ThumbnailPicture>
    func open(_ id: String, base: EditBase, into folder: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> OpenedPhoto
    func save(_ save: PhotoSave, to id: String, progress: @escaping @Sendable (Double) -> Void) async throws -> LibraryPhoto
    func video(of id: String, into folder: URL) async throws -> URL                     // of a Live Photo, as it was taken
    func add(photo: URL, video: URL?, like id: String?) async throws -> String         // a new item; date and place of `id`
}
public struct PhotoSave: Sendable {
    public struct Frame: @unchecked Sendable { public var image: CIImage; public var seconds, scale: Double }    // scale: next to the still
    public enum Content: Sendable {
        case still(@Sendable (URL, UTType) async throws -> Void)
        case live(size: PixelSize, frame: @Sendable (Frame) throws -> CIImage, still: @Sendable (URL, UTType, _ identifier: String) async throws -> Void)
    }
    public var edits: StoredEdits; public var base: EditBase; public var expected: EditMark; public var content: Content     // any other mark in the library: .changedElsewhere
}
public enum LibraryEdits {
    public enum Choice: Equatable, Sendable { case none, unsaved(EditDocument), saved(StoredEdits), viewOnly, ask }
    public static func choose(unsaved: LoadedEdits, library: OpenedPhoto.Edits, mark: EditMark) -> Choice
}
```

| Unsaved here | In the library | What opens |
| --- | --- | --- |
| no | nothing, or another app's edit | no edits, over the current appearance |
| no | ours | those, over the pixels they belong to |
| no | ours, of a newer format | view only |
| yes, its mark is the library's | anything | the unsaved ones, over the base they were made on |
| yes, its revision is the library's, same settings | ours | the library's: the save went through, only tidying up was missed |
| yes, its revision is the library's, other settings | ours | the unsaved ones, over the same pixels, with the library's mark: they were made during the save |
| yes, without an origin (stages 1 and 2) | no edit by a person | the unsaved ones, over the current appearance |
| yes, anything else | anything | a question: Keep Mine, or Use the Version in Photos |
| damaged, unreadable or of a newer format | anything | as for files: a message, view only for the last two |

- **What settings belong to.** Settings are applied to the pixels they were made on and never to a picture that already contains them. "What was under the last edit" is that only when the last edit is ours: an edit made in Photos on top of ours most likely sits on our finished picture. So Start from Original, and Keep Mine when the last edit isn't ours, use the file as it was taken (`PHAssetResourceManager`, `.photo`, or the RAW of a pair), and `StoredEdits.base` says so for the next opening.
- **Keep Mine** writes the unsaved edits again at once, with that base and the mark the person was asked about. A later change in the library asks again.
- **While the question is open** the library's current appearance shows and nothing can be changed or saved. Leaving or quitting keeps the edits here as they are, and it's asked again next time.
- **Start from Original** with unsaved edits asks first (Start Over, Cancel). Undo history is kept for a photo and its base, and dropped after Use the Version in Photos.
- **A reset** while the library holds edits of ours writes a document without edits instead of removing the file, or on reopening the library's edits would come back.
- **The picture file** copied into the caches folder goes when the next photo is open and no save needs it, and all such files at launch. Unsaved edits in Application Support are never removed by this.

- [ ] **Step 1: Write the tests**

```swift
@Test func formatThreeStillOpens()             // origin nil; saved again as 4
@Test func everyRowOfTheTable()                // choose(), one case per row, parameterized
@Test func editsAreNeverAppliedTwice()         // stub keeps the pixels under each edit: save here, edit in "Photos", Keep Mine, save, reopen: once
@Test func aChangeAfterKeepMineAsksAgain()     // also after a restart; without one, no second question
@Test func nothingChangesWhileAsked()          // change() has no effect, leaving keeps the edits
@Test func unsavedEditsSurviveARestart()       // the copied picture is gone, the edits aren't
@Test func historyStaysWithItsBase()
@Test func marksIgnoreFractionsOfASecond()
@Test func aResetOfSavedEditsIsKept()          // library ours, reset, close, open: no edits, canUndo false; without edits in the library the file goes
@Test func editsComeBackOverTheOriginal()      // stub: opened with the pixels under ours, settings equal
@Test func startFromOriginalKeepsItsBase()     // edits, close, open: base .taken again
@Test func aChangeElsewhereAsks()              // unsaved edits and a new mark while open: conflict set; without unsaved edits: the new version opens
@Test func aFavoriteIsNotAnEdit()              // the item changes, the mark doesn't: nothing happens
@Test func aSlowDownloadIsDropped()            // open A (stub waits), open B: B is open, A's download was cancelled
@Test func aNewerFormatIsViewOnly()
```

- [ ] **Step 2:** `T --filter 'EditStore|LibraryEdits|LibraryModel'`. Expected: FAIL.
- [ ] **Step 3:** Implement. `EditorModel` gets `open(library id: String, base: EditBase = .current, first: ThumbnailPicture? = nil) async`, `downloadProgress: Double?`, `conflict: Bool`, `keepMine() async`, `useLibraryVersion() async`, `startFromOriginal() async`.
- [ ] **Step 4:** `T`. Expected: PASS.
- [ ] **Step 5: Commit** `Keep edits of library photos apart from the library`

### Task 10: Apple Photos, reading

**Files:**
- Create: `Sources/Library/ApplePhotos.swift`
- Modify: `Config/Retusor.entitlements` (`com.apple.security.personal-information.photos-library`), `Retusor.xcodeproj` (`INFOPLIST_KEY_NSPhotoLibraryUsageDescription = "Retușor shows your photos and saves your edits to them."`), `Sources/Library/ThumbnailLoader.swift`, `Sources/Editor/PhotoBrowser.swift`, `Retusor/Browser/{Sidebar,PhotoGrid,EmptyStates}.swift`, `Retusor/Photos/PhotosPicker.swift`, `Retusor/App/AppState.swift`
- Test: `Tests/EditorTests/PhotoBrowserTests.swift` (on the stub)

**Interfaces:**
- Consumes: `PhotoLibrary` (Task 9)
- Produces: `public final class ApplePhotos: PhotoLibrary`; `PhotoBrowser.init` takes `library: any PhotoLibrary`; `PhotoBrowser.State` gets `askAccess`, `noAccess(canChange: Bool)`; `PhotoBrowser.albums`, `allowAccess() async`

- Access is asked for only by the Allow Access… button in the Photos section, and read again when the app becomes active. Denied: an explanation, Open System Settings, and Open from Photos… (the system's picker needs no access). Limited: Recents without albums, with a line of explanation. Folders work in every case.
- Recents is `.smartAlbumUserLibrary`, images only, newest first. A fetch result is never made into an array. Fetches run off the main thread.
- Thumbnails come from `PHCachingImageManager` with the network off, opportunistic, fast resize, one square target. A stream ends at the first result that isn't degraded, even an empty one, and on cancelling, since the callback may never come. `ThumbnailLoader.init` takes the library and sends `.photos` items to it. Thumbnails of library photos with unsaved edits are made only from the open photo in memory and kept on disk; without one there, the library's shows: scrolling must not start downloads. `PhotoItem.version` is the identifier and the date of the edit, not the modification date, which changes with Favorite.
- Opening: `requestContentEditingInput`, network on, no display-size image. The handler says yes only to our own data in a format we know. `.taken` doesn't go through it: the file comes from `PHAssetResourceManager`. The RAW of a RAW+JPEG pair is asked for with `originalResourceChoice = .raw`, never for others: that is an error. The file is copied into the app's cache at once.
- With access, a photo chosen in the picker is opened by its identifier through the same way. Without it nobody can tell what's in the library, so a photo this app has saved before (Task 11's list) opens for viewing only, with an Allow Access… button. This is the ordinary case after each build.
- `save`, `video` and `add` throw `.readOnly` until Tasks 11 and 13.

- [ ] **Step 1: Write the tests**

```swift
@Test func theLibraryIsNotTouchedBeforeAccess()    // stub counts calls: only `access`
@Test func denyingLeavesFoldersWorking()
@Test func anAlbumIsShownAndFollowed()             // stub inserts and removes; selection stays
@Test func aPhotoSavedBeforeIsViewOnlyWithoutAccess()
@Test func aDeletedPhotoThatIsOpenStays()          // message, export works, no Save to Photos
@Test func fiftyThousandPhotosAreNotRead()         // stub counts subscripts: under 200 to show the first screen
```

- [ ] **Step 2:** `T --filter PhotoBrowser`. Expected: FAIL.
- [ ] **Step 3:** Implement. **Step 4:** `T`, `B`. Expected: PASS, `BUILD SUCCEEDED`.
- [ ] **Step 5:** Live. The user presses Allow in the system's own question. Then: Recents, Favorites and albums show; scrolling; opening a photo reads it and changes nothing. No screenshot of the user's photos is taken or kept; the driver reports counts and states only.
- [ ] **Step 6: Commit** `Browse Apple Photos`

### Task 11: Save to Photos

**Files:**
- Modify: `Sources/Library/{ApplePhotos,EditStore}.swift`, `Retusor/App/RetusorApp.swift`, `Sources/Editor/EditorModel+Library.swift`, `Sources/Export/PhotoExporter.swift`, `Retusor/App/{AppState,AppCommands,MainWindow}.swift`
- Test: `Tests/EditorTests/LibraryModelTests.swift`, `Tests/ExportTests/PhotoExporterTests.swift`

**Interfaces:**
- Produces: `EditorModel.canSaveToPhotos: Bool`, `EditorModel.saveToPhotos() async`, `EditorModel.saveProgress: Double?`, `ExportOptions.library(_ type: UTType) -> ExportOptions` (ruling 6), `NoticeBanner` with an optional button

Order: flush; take a new revision and write it with the unsaved edits; ask for a fresh editing input; compare the mark with `expected`; render; hand over with `PHAdjustmentData` (`local.retusor.edits`, the format's number, JSON of `StoredEdits`), comparing the mark once more inside the change block, right before the output is set. If it differs, nothing is set and the result is `.changedElsewhere`. Then the unsaved edits are removed if they are still the ones that were saved; otherwise they stay and take the mark that `save` returned.

- **A save holds its own** photo, document, base and picture file, whatever is open by then. Changes the library reports for that photo while it runs are ignored; afterwards its mark is compared once with the one returned.
- `EditStore.remove(_ photo: PhotoID, ifStill document: EditDocument) throws -> Bool` compares and removes in one step.
- Quitting waits for a save, with Cancel.
- `canPerform(.content)` is checked first: without it PhotoKit raises an exception Swift can't catch.
- A photo whose edits were reset is saved without edits, only if the library holds ours.
- The first save over another app's edit says once that it becomes part of the picture and can't be adjusted there anymore; after Start from Original, that it is replaced.
- The app keeps the identifiers of photos it has saved in a small file in Application Support, for Task 10's picker without access.
- `ApplePhotos.add` is written here for one still, for the live check.

- [ ] **Step 1: Write the tests**

```swift
@Test func aSaveRemovesTheUnsavedEdits()       // the store has none, the stub has ours, reopening gives the same settings
@Test func changesDuringASaveStay()            // edited while the stub waits, then a new model opens the photo: the newer settings, no question
@Test func aSaveGoesOnWithoutItsPhoto()        // another photo opened meanwhile, and the first one again before it ends: right pixels, right edits
@Test func ourOwnSaveIsNoChangeElsewhere()     // the stub reports the change before save returns: no question, no reload
@Test func aChangeWhileRenderingAsks()         // the stub's mark changes during rendering: .changedElsewhere, the library as before
@Test func proRawOnFilmIsSavedAfterSteppingOn()   // its file is read again during the save
@Test func sayingNoChangesNothing()            // .declined: edits here, no message, the library as before
@Test func aFailedSaveKeepsTheEdits()          // .noSpace, .offline, .failed: a message in words, edits here
@Test func aCrashAfterTheSaveIsNoConflict()    // revision written, copy still there: the library's opens, no question
@Test func aChangeJustBeforeSavingAsks()       // .changedElsewhere
@Test func readOnlyPhotosCannotBeSaved()       // canSaveToPhotos false; also for Loops, and Live Photos until Task 13
@Test func aResetIsSavedOnlyOverOurs()
@Test func theLibrarysCopyKeepsTheLocation()   // with location switched off in the export options
```

- [ ] **Step 2:** `T --filter 'LibraryModel|PhotoExporter'`. Expected: FAIL.
- [ ] **Step 3:** Implement. **Step 4:** `T`, `B`. Expected: PASS, `BUILD SUCCEEDED`.
- [ ] **Step 5:** Live, on test items only. The driver adds copies of `apple-hdr.heic` and `iphone12pro-proraw.dng` as new photos and writes their identifiers into the ledger. For each: edit, Save to Photos, quit, open again. Expected: the settings come back over the original pixels, Photos shows the edit and HDR, Revert to Original in Photos brings back the first file (compared by checksum), an edit made in Photos meanwhile asks, and after Keep Mine, a save and a reopening the settings are applied once. Note whether macOS asks on every save.
- [ ] **Step 6: Commit** `Save edits to Apple Photos`

### Task 12: The look on video frames

**Files:**
- Create: `Sources/Export/VideoLook.swift`
- Modify: `Sources/Engine/{RenderRequest.swift,Stages/RenderStage.swift,Stages/LookStage.swift}`, `Sources/Decode/PhotoDecoder.swift`, `Sources/Edits/EditSettings.swift`
- Test: `Tests/EngineTests/DetailScaleTests.swift`, `Tests/ExportTests/VideoLookTests.swift`

**Interfaces:**
- Produces:

```swift
// RenderRequest: public var detailScale = 1.0      // of the frame next to the photo, for sizes given in the photo's pixels
extension EditSettings { public var forVideo: EditSettings { get } }        // no noise reduction, no aberration removal, hdr false
public final class FrameDecoder: Sendable { public init(device: MTLDevice); public func source(_ image: CIImage, asShot: WhitePoint?) throws -> SourceImage }   // Decode
public final class VideoLook: Sendable {
    public static let grainRate = 15.0                                       // new patterns a second
    public init(renderer: Renderer, device: MTLDevice, photo: DecodedPhoto, settings: EditSettings, seed: UInt32) throws
    public let stillSize: PixelSize
    public func render(_ frame: CIImage, seconds: Double, scale: Double) async throws -> CIImage
    public func blocking(_ frame: CIImage, seconds: Double, scale: Double) throws -> CIImage     // for Apple's block; from a task it hangs for good
}
```

`blocking` starts a detached task and waits on a semaphore. The renderer's texture is copied before it's handed to Core Image, which reads it later. A frame whose shape differs from the still's by more than 1% is first cut to it around the center; every result is clamped and cut to `ceil(stillSize × scale)`, or the encoder fills what's left with green. The renderer is a second one, so the open photo's caches stay.

- [ ] **Step 1: Write the tests**

```swift
@Test func detailScaleOneChangesNothing()      // every stage's output identical to before
@Test func sharpeningFollowsTheScale()         // on a third-size frame: change within 20% of the full-size one, reduced
@Test func aCropLandsInTheSamePlace()          // crop, angle, perspective, quarter turn, flip: a lamp within 0.002 of the width
@Test func aWiderVideoHasNoEmptyEdges()        // 16:9 frame, 4:3 still: no pixel left unwritten
@Test func filmLooksTheSame()                  // same scene, still and frame, on Portra 400: mean ΔE2000 <= 1.5
@Test func untouchedFramesStayUntouched()      // within 1 of 255
@Test func grainChangesFifteenTimesASecond()   // frames 0 and 1 at 30 fps the same pattern, 2 another
@Test func blockingWorksFromAQueue()           // 48 calls from DispatchQueue.global(): all done within 10 s
```

- [ ] **Step 2:** `T --filter 'DetailScale|VideoLook'`. Expected: FAIL.
- [ ] **Step 3:** Implement. **Step 4:** `T`. Expected: PASS. Add a 1920 × 1440 frame with film, halation and grain to the benchmark. Expected: ≤ 16 ms.
- [ ] **Step 5: Commit** `Put the photo's look on video frames`

### Task 13: Live Photos stay live

**Files:**
- Create: `Sources/Export/LivePhotoFile.swift`
- Modify: `Sources/Library/ApplePhotos.swift`, `Sources/Export/PhotoExporter.swift` (`livePhotoIdentifier: String? = nil`), `Sources/Editor/EditorModel+Library.swift`, `Retusor/App/{AppState,AppCommands}.swift`
- Test: `Tests/ExportTests/LivePhotoFileTests.swift`, `Tests/EditorTests/LibraryModelTests.swift`

**Interfaces:**
- Produces: `LivePhotoFile.write(video: URL, look: VideoLook, identifier: String, to: URL, progress:) async throws` (HEVC, with sound, the metadata track and the location), `EditorModel.saveAsNewPhoto() async`

`PHLivePhotoEditingContext` writes both halves, given a flat picture of exactly `stillSize` for the still, since it takes the video's size from it. Then the exporter writes our HEIC over `renderedContentURL(for: .heic)`, which was asked for once and before saving, with the identifier the context put into its own still (MakerApple `17`). The identifier goes in while the file is written: added later, ImageIO drops the gain map. If the exporter fails, nothing is handed to Photos, or a gray picture would be saved. The rules of Task 11 for a running save hold here too. Frame blocks are `@Sendable` and written in the package.

If this way fails, a notice offers Save as New Photo; nothing is duplicated without that. The new photo is made without Apple's context, from `LivePhotoFile` and our HEIC, with the date and place of the first.

- [ ] **Step 1: Look before building.** Write only `livePhotoIdentifier`, `add` for a pair, the call of Apple's context, and `FixtureFiles.livePhoto` (`Sources/TestSupport/FixtureFiles.swift`: HEIC and MOV with sound and a metadata track). Then live, on a test item: a synthetic HEIC and MOV pair, added as a new Live Photo. Save it with the stand-in still overwritten by our HEIC. Expected: Photos shows a Live Photo that plays, in HDR. Record the outcome as a ruling. If Photos refuses, take the context's own still (SDR, 8 bits), tell the user, and correct ruling and spec.
- [ ] **Step 2: Write the tests**

```swift
@Test func theIdentifierGoesInWithTheGainMap()     // key 17 and the other maker keys, headroom > 1, HEIC and JPEG
@Test func theNewVideoIsWhole()                    // same length ±1 frame, sound, metadata track, location, identifier
@Test func bothHalvesHaveTheLook()                 // Tri-X: no color in either
@Test func aFailedStillSavesNothing()              // stub: exporter throws, the library as before, edits here
@Test func cancellingStopsTheVideo()               // within 1 s, nothing saved
@Test func theOfferIsMadeAfterAFailure()           // .failed: notice with Save as New Photo; .declined: none
```

- [ ] **Step 3:** `T --filter 'LivePhoto|LibraryModel'`. Expected: FAIL.
- [ ] **Step 4:** Implement, with progress and Cancel. **Step 5:** `T`, `B`. Expected: PASS, `BUILD SUCCEEDED`.
- [ ] **Step 6:** Live, on the test item: film with halation and a crop, save, play in Photos, open again, revert; then Save as New Photo. Expected: live in both cases, 3 s of video within 5 s.
- [ ] **Step 7: Commit** `Keep Live Photos live`

### Task 14: The whole stage

**Files:** Modify: `README.md`, `docs/samples.md`, the spec where something turned out otherwise

- [ ] **Step 1:** Live, everything together on 2,000 files and in Photos: both themes, the smallest window, full screen (Esc goes to the grid, not out of full screen), no access, a disk image pulled out while a photo on it is open and edited.
- [ ] **Step 2:** The accessibility tree: every cell, sidebar row and button has a name; the hidden mode isn't in it.
- [ ] **Step 3:** `T`, `B`, the benchmark. Expected: all pass, all targets met. The README gets the numbers, a new picture with a folder of samples, and stage 3 as done.
- [ ] **Step 4:** Remove the test items: exactly the identifiers in the ledger, by the app's own request. macOS asks, and the user confirms. They stay in Recently Deleted for 30 days.
- [ ] **Step 5:** Remove the local driver, build again, look for it in the binary. **Step 6: Commit** `Finish the library`

## Final review

One independent review of the whole branch: code, conformance to the spec and this plan with its Review Focus, consistency of the design and Apple's guidelines, and above all whether anything could change or lose a photo in the library or on disk. One fix pass, tests first.

## What only real photos will show

- Whether iPhone HEICs carry a thumbnail of 320 px or more. If they don't, the first look at a folder takes seconds a screen; after that it comes from the cache.
- Real Live Photos: size and shape of the video against the still, HDR video, uneven frame times. Apple's own path is known to fail on some.
- How 15 grain patterns a second look in motion.
- 48 MP files, network disks, files iCloud took off the disk, and a very large library.
