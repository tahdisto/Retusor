# Behavior and limits

What the [README](../README.md) doesn't say: what Retușor does in less common cases, and what it doesn't do.

## Edits

- They are kept beside the photo, in `IMG_0001.HEIC.retusor`. Where that can't be written, as on a locked card or while a disk
  is disconnected, they are kept inside the app and moved beside the photo once that's possible.
- They belong to a photo by its pixel size and capture date, not only by its name. If another photo has the name now, its
  edits aren't shown on it. Edits beside a photo are then renamed to `.retusor.bak`; those inside the app wait for their photo.
- A damaged edit file is renamed, never overwritten. A photo edited with a newer version of Retușor is view only.
- Undo reaches back to when the photo was opened, for every photo, until the app quits.
- If another app resizes a photo in place, the edits no longer count as that photo's.

## Opening and exporting

- A photo with an HDR gain map opens in HDR. Others don't, and each can be switched.
- HDR is written to HEIC and JPEG only. TIFF and PNG are without it.
- TIFF isn't compressed, which makes files a tenth larger and saves most of the time.
- A photo is never exported over its own file.
- Metadata that is only in XMP isn't carried over.

## Film

- With a film on, the picture is what the paper or the light table shows, so it isn't in HDR.
- The halo of a clipped lamp of a few pixels can be some 15% stronger or weaker in a zoomed-out view than at 100%.
- With crystals two to three times larger than the film's own, the deepest shadows of fast films get lighter.
- Prints have darker shadows than most color tables sold as film looks. That is the contrast of the paper in its datasheet.

## Folders

- A RAW and the camera's JPEG or HEIC of the same name are shown as one photo. A JPEG or HEIC
  exported from the RAW is offered as `IMG_0001 Edited`, so that it doesn't take the other one's name.
- A folder that is renamed or moved stays in the sidebar with its photos and edits. So does the one inside it that's on
  screen. One whose disk isn't connected is dimmed until that's back.

## Apple Photos

- Nothing changes in the library until a photo is saved with ⌘S. Until then its edits are kept inside the app.
- An edit made in Photos becomes part of the picture when Retușor saves over it, and can't be adjusted in Photos anymore.
  Revert to Original there still brings back the photo as it was taken.
- If a photo was edited here and elsewhere, Retușor asks which one stays.
- A Live Photo started from the original over another app's edit is saved as a new photo: Photos gives its video only with
  that edit in it.
- Loop, Bounce and Long Exposure can be edited and exported, but not saved to Photos.
- Shared albums and hidden photos aren't shown.
- Built without a signing certificate, the app has to be allowed to see Photos again after each build.

## Not tried yet

- 48 MP files and Live Photos straight from an iPhone 16 Pro or 17. No open samples of them were found.
