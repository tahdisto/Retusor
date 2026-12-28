# Notes for AI agents

Retușor is a macOS photo editor written in Swift (SwiftUI and AppKit) and Metal. The name on screen is `Retușor`; in
code, paths and identifiers it is `Retusor`.

- Design: [docs/superpowers/specs](docs/superpowers/specs). Plans: [docs/superpowers/plans](docs/superpowers/plans).
- Build: `xcodebuild -project Retusor.xcodeproj -scheme Retusor -destination 'platform=macOS' -derivedDataPath build build`.
- Tests: `swift test --package-path Packages/RetusorKit`. Logic belongs in the package, where it is tested without a
  window; the app target holds views only.
- Module boundaries: `Edits` knows no Metal, `Film` turns datasheets into numbers for the shaders, `Engine` knows no files,
  `Decode` turns files into `SourceImage`, `Retouch` turns a `SourceImage` with strokes into another one, `Subjects`
  finds masks in a picture and knows neither files nor Metal, `Library` and `Export` know no interface.
- Only `ApplePhotos.swift` imports Photos, and only the app makes one: tests use `StubLibrary`, as the system ends a process
  that asks for the library without saying what for. Callbacks of Photos belong in the package, never in the app target,
  where everything is on the main actor by default.
- The user's photos in Apple Photos are never edited or deleted while developing. Live checks add items of their own.
- Film data is made by [tools/film-profiles](tools/film-profiles), never edited by hand. Halation and grain follow from
  physical parameters: no textures, no glow, no "strength".
- The app icon's layers are drawn by [tools/app-icon](tools/app-icon), the light and the dark ones from one drawing.
- The window of the disk image is drawn and laid out by [tools/disk-image](tools/disk-image), for `scripts/package.sh`.
- Pixels are linear Rec.2020 in 16-bit floats from decoding to the screen. Highlights brighter than white are kept.
- The original photo is never written to. Tests use synthetic images in temporary folders.
- Match the surrounding code: its naming, its comment style and density.
- American spelling in code, comments and UI ("color", not "colour"). The interface is in English only.
- A change to what the `.retusor` file holds means a new `EditDocument.currentFormat`.
