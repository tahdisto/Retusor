import Edits
import Foundation
import Library
import Testing
@testable import Editor

@Suite struct TransferWordsTests {
    private func ids(_ range: Range<Int>) -> [PhotoID] { range.map { .file(URL(filePath: "/\($0).heic")) } }

    @Test func whatWasPasted() {
        var outcome = EditTransfer.Outcome(changed: ids(0..<117))
        #expect(TransferWords.pasted(outcome) == "Edits pasted onto 117 photos.")
        for (id, reason) in zip(ids(200..<203), [EditTransfer.Reason.viewOnly, .viewOnly, .unanswered]) { outcome.left[id] = reason }
        #expect(TransferWords.pasted(outcome) == "Edits pasted onto 117 photos. 3 were left as they were: 2 can only be viewed, 1 was also edited elsewhere.")
        outcome.withoutStrokes = ids(0..<3)
        outcome.shownLater = ids(0..<1)
        #expect(TransferWords.pasted(outcome).hasSuffix("elsewhere. Retouching was left out on 3 photos of another shape. 1 photo shows the new edits once it's opened."))
        #expect(TransferWords.pasted(.init(changed: ids(0..<1), damaged: ids(0..<1))) == "Edits pasted onto 1 photo. The old edits of 1 photo were damaged and are kept as a .bak file.")
        #expect(TransferWords.pasted(.init(changed: ids(0..<2)), preset: "Summer") == "“Summer” applied to 2 photos.")
    }

    @Test func whatWasNot() {
        #expect(TransferWords.pasted(.init()) == "The edits are the same there already.")
        #expect(TransferWords.pasted(.init(left: [ids(0..<1)[0]: .gone])) == "Nothing was changed. 1 photo was left as it was: 1 isn't there anymore.")
        let all: [PhotoID: EditTransfer.Reason] = Dictionary(uniqueKeysWithValues: zip(ids(0..<3), [.offline, .failed("The disk is full."), .failed("The disk is full.")]))
        #expect(TransferWords.pasted(.init(left: all)) == "Nothing was changed. 3 were left as they were: 1 is in iCloud and can't be reached now, 2 couldn't be saved. The disk is full.")
    }

    @Test func whatWasTakenBack() {
        #expect(TransferWords.takenBack(.init(changed: ids(0..<120))) == "Edits taken back on 120 photos.")
        #expect(TransferWords.takenBack(.init(changed: ids(0..<120), keptSome: ids(0..<2))) == "Edits taken back on 120 photos. What was changed since on 2 of them stays.")
        #expect(TransferWords.takenBack(.init(keptSome: ids(0..<1))) == "There was nothing left to take back.")
        #expect(TransferWords.takenBack(.init()) == "There was nothing left to take back.")
        #expect(TransferWords.takenBack(.init(changed: ids(0..<3)), isAgain: true) == "Edits applied again to 3 photos.")
    }

    @Test func whatWasReverted() {
        func outcome(_ changed: Range<Int>, left: [PhotoID: EditTransfer.Reason] = [:], keptSome: Range<Int> = 0..<0, savedBefore: Range<Int> = 0..<0) -> EditTransfer.Outcome {
            var outcome = EditTransfer.Outcome(changed: ids(changed), left: left, keptSome: ids(keptSome), isRevert: true)
            outcome.savedBefore = ids(savedBefore)
            return outcome
        }
        #expect(TransferWords.reverted(outcome(0..<1)) == "1 photo reverted to its original.")
        #expect(TransferWords.reverted(outcome(0..<12, left: [ids(20..<21)[0]: .viewOnly])) == "12 photos reverted to their originals. 1 photo was left as it was: 1 can only be viewed.")
        #expect(TransferWords.reverted(outcome(0..<0)) == "There were no edits made in Retușor to revert.")
        #expect(TransferWords.reverted(outcome(0..<0, left: [ids(0..<1)[0]: .gone])) == "Nothing was changed. 1 photo was left as it was: 1 isn't there anymore.")
        #expect(TransferWords.reverted(outcome(0..<3, savedBefore: 0..<1)) == "3 photos reverted to their originals. Apple Photos keeps the edits of 1 photo until it's saved there.")
        #expect(TransferWords.reverted(outcome(0..<3, savedBefore: 0..<2)) == "3 photos reverted to their originals. Apple Photos keeps the edits of 2 photos until they're saved there.")
        // Taken back, the edits are there again.
        #expect(TransferWords.takenBack(outcome(0..<3)) == "Edits restored on 3 photos.")
        #expect(TransferWords.takenBack(outcome(0..<3, keptSome: 0..<1)) == "Edits restored on 3 photos. What was changed since on 1 of them stays.")
        #expect(TransferWords.takenBack(outcome(0..<1), isAgain: true) == "1 photo reverted to its original.")
    }

    @Test func whatOfItWasLeftOut() {
        #expect(TransferWords.pasted(.init(changed: ids(0..<3), withoutStrokes: ids(0..<1), withoutMasks: ids(0..<2))) ==
            "Edits pasted onto 3 photos. Masks were left out on 2 photos of another shape. Retouching was left out on 1 photo of another shape.")
        #expect(TransferWords.pasted(.init(changed: ids(0..<3), withoutFound: ids(0..<3))) == "Edits pasted onto 3 photos. Found subjects and people were left out, as they are elsewhere on another photo.")
        var settings = EditSettings()
        let size = PixelSize(width: 400, height: 300), tall = PixelSize(width: 300, height: 400)
        func leftOut(on size: PixelSize) -> String? { TransferWords.leftOut(EditCopy(settings, groups: [.masks, .retouch], size: PixelSize(width: 400, height: 300)), on: size) }
        #expect(leftOut(on: tall) == nil)
        settings.masks.masks = [Mask(id: 1, shape: .linear(MaskLine(full: .zero, none: CGPoint(x: 0, y: 900))))]
        #expect(leftOut(on: size) == nil && leftOut(on: tall) == "Masks were left out, as this photo has another shape.")
        settings.retouch.strokes = [RetouchStroke(id: 1, points: [.zero], diameter: 9, hardness: 50)]
        #expect(leftOut(on: tall) == "Masks and retouching were left out, as this photo has another shape.")
        settings.masks.masks = []
        #expect(leftOut(on: tall) == "Retouching was left out, as this photo has another shape.")
        settings.masks.masks = [Mask(id: 1, shape: .found(FoundMask(kind: .people, size: PixelSize(width: 2, height: 1), weights: [0, 9])!))]
        #expect(leftOut(on: size) == TransferWords.foundOnly)
    }

    @Test func whatWasCopied() {
        #expect(TransferWords.copied(.copied, name: "IMG_0012.HEIC") == "Edits of IMG_0012.HEIC copied.")
        #expect(TransferWords.copied(.copied, name: nil) == "Edits copied.")
        #expect(TransferWords.copied(.nothing, name: "a") == "This photo has no edits to copy.")
        #expect(TransferWords.copied(.copiedForRawOnly, name: "a.DNG") == "Edits of a.DNG copied. Its white balance goes only onto RAW files. To take it along to others, open the photo and copy from there.")
        #expect(TransferWords.copied(.onlyPlaces, name: "a") == "Only the crop, masks or retouching were changed here. Press ⇧⌘C to copy those.")
    }

    @Test func switchingHDRIsTold() {
        #expect(TransferWords.hdr(true, .init(changed: ids(0..<12))) == "HDR turned on for 12 photos.")
        #expect(TransferWords.hdr(false, .init(changed: ids(0..<1), left: [ids(5..<6)[0]: .onFilm])) == "HDR turned off for 1 photo. 1 photo was left as it was: 1 is on film, which has no HDR.")
        #expect(TransferWords.hdr(false, .init()) == "HDR is off there already.")
        #expect(TransferWords.hdr(true, .init(left: [ids(0..<1)[0]: .onFilm, ids(1..<2)[0]: .onFilm])) == "Nothing was changed. 2 were left as they were: 2 are on film, which has no HDR.")
        #expect(TransferWords.hdr(true, .init(changed: ids(0..<2), shownLater: ids(0..<1))) == "HDR turned on for 2 photos.")
    }
}
