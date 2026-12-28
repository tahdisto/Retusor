import Edits
import Export
import Foundation
import Library
import Testing
@testable import Editor

@Suite struct BatchWordsTests {
    private func outcome(done: Int, _ left: [(String, Batch.Reason)] = [], untouched: Int = 0, wasCanceled: Bool = false) -> Batch.Outcome {
        var outcome = Batch.Outcome(job: .folder(URL(filePath: "/Out"), ExportOptions()))
        outcome.done = (0..<done).map { .photos("done \($0)") }
        for (name, reason) in left {
            outcome.left[.photos(name)] = reason
            outcome.names[.photos(name)] = name
        }
        (outcome.untouched, outcome.wasCanceled) = (untouched, wasCanceled)
        return outcome
    }

    @Test func whatIsSaid() {
        #expect(BatchWords.said(outcome(done: 24)) == "24 photos were exported.")
        #expect(BatchWords.said(outcome(done: 1)) == "1 photo was exported.")
        #expect(BatchWords.said(outcome(done: 22, [("IMG_9", .viewOnly), ("IMG_3", .viewOnly)])) == "22 of 24 photos were exported. IMG_3 and IMG_9 can only be viewed.")
        #expect(BatchWords.said(outcome(done: 1, [("IMG_3", .gone)])) == "1 of 2 photos was exported. IMG_3 isn't there anymore.")
        #expect(BatchWords.said(outcome(done: 0, [("IMG_3", .offline)])) == "Nothing was exported. IMG_3 is in iCloud and can't be downloaded now.")
        #expect(BatchWords.said(outcome(done: 3, [("IMG_3", .unanswered)])) == "3 of 4 photos were exported. IMG_3 was also edited elsewhere: open it to choose which edits to keep.")
        #expect(BatchWords.said(outcome(done: 3, [("IMG_3", .failed("This photo can't be opened. The file may be damaged."))])) == "3 of 4 photos were exported. IMG_3: This photo can't be opened. The file may be damaged.")
    }

    @Test func manyAreCounted() {
        let many = (0..<12).map { ("IMG_\($0)", Batch.Reason.gone) }
        #expect(BatchWords.said(outcome(done: 1000, many)) == "\(1000.formatted()) of \(1012.formatted()) photos were exported. IMG_0, IMG_1, IMG_2, IMG_3, IMG_4, and 7 more aren't there anymore.")
        // What couldn't be asked for its name is only counted.
        var nameless = outcome(done: 1, [("a", .gone), ("b", .gone)])
        nameless.names = [:]
        #expect(BatchWords.said(nameless) == "1 of 3 photos was exported. 2 photos aren't there anymore.")
        let three = ["b", "a", "c"].map { ($0, Batch.Reason.offline) }
        #expect(BatchWords.said(outcome(done: 1, three)) == "1 of 4 photos was exported. a, b, and c are in iCloud and can't be downloaded now.")
        // A few reasons are enough.
        let odd = (0..<5).map { ("IMG_\($0)", Batch.Reason.failed("Reason \($0).")) }
        #expect(BatchWords.said(outcome(done: 1, odd)) == "1 of 6 photos was exported. IMG_0: Reason 0. IMG_1: Reason 1. 3 more photos couldn't be exported.")
    }

    @Test func whyItStopped() {
        #expect(BatchWords.said(outcome(done: 2, untouched: 3, wasCanceled: true)) == "Canceled. 2 of 5 photos were exported.")
        #expect(BatchWords.said(outcome(done: 2, [("IMG_3", .noSpace)], untouched: 3)) == "2 of 6 photos were exported. There isn't enough space left on the disk.")
        #expect(BatchWords.said(outcome(done: 0, [("IMG_3", .folderGone("Out"))], untouched: 3)) == "Nothing was exported. The folder “Out” isn't there anymore.")
    }

    @Test func whatIsSaidOfSaves() {
        func saved(_ done: Int, _ left: [(String, Batch.Reason)] = [], untouched: Int = 0, unneeded: Int = 0, clear: Int = 0, wasCanceled: Bool = false) -> String {
            var outcome = outcome(done: done, left, untouched: untouched, wasCanceled: wasCanceled)
            (outcome.job, outcome.unneeded, outcome.clear) = (.photos, unneeded, clear)
            return BatchWords.said(outcome)
        }
        #expect(saved(24) == "24 photos were saved to Apple Photos.")
        #expect(saved(7, unneeded: 3) == "7 photos were saved to Apple Photos. 3 had nothing new to save.")
        #expect(saved(0, unneeded: 3) == "There was nothing new to save.")
        #expect(saved(7, unneeded: 3, clear: 2) == "7 photos were saved to Apple Photos. Photos shows 2 of them on white. 3 had nothing new to save.")
        #expect(saved(2, clear: 2) == "2 photos were saved to Apple Photos. Photos shows them on white.")
        #expect(saved(1, clear: 1) == "1 photo was saved to Apple Photos. Photos shows it on white.")
        #expect(saved(1, [("IMG_3", .editedElsewhere)]) == "1 of 2 photos was saved to Apple Photos. IMG_3 has edits from another app: open it to save yours over them. What wasn't saved is kept in Retușor.")
        #expect(saved(0, [("b", .editedElsewhere), ("a", .editedElsewhere)]) == "Nothing was saved to Apple Photos. a and b have edits from another app: open them to save yours over them. What wasn't saved is kept in Retușor.")
        #expect(saved(2, untouched: 3, wasCanceled: true) == "Canceled. 2 of 5 photos were saved to Apple Photos. What wasn't saved is kept in Retușor.")
        #expect(saved(1, (0..<4).map { ("IMG_\($0)", .failed("Reason \($0).")) }).contains("2 more photos couldn't be saved.") )
    }

    /// The window with what's said of them is about to close.
    @Test func whatIsAskedBeforeQuitting() {
        #expect(BatchWords.quitting(outcome(done: 24)) == nil && BatchWords.quitting(outcome(done: 2, untouched: 3)) == nil)
        #expect(BatchWords.quitting(outcome(done: 2, [("IMG_3", .gone)], untouched: 3)) == "1 photo wasn't exported. Quit anyway?")
        // Those after it had no chance.
        #expect(BatchWords.quitting(outcome(done: 2, [("IMG_3", .noSpace)], untouched: 3)) == "4 photos weren't exported. Quit anyway?")
        var saved = outcome(done: 0, [("a", .editedElsewhere), ("b", .offline)])
        saved.job = .photos
        #expect(BatchWords.quitting(saved) == "2 photos weren't saved to Apple Photos. Quit anyway?")
    }

    @Test func whatIsAskedAndShown() {
        #expect(BatchWords.waiting(17, isSaving: false) == "17 photos are still to be exported. Quit anyway?")
        #expect(BatchWords.waiting(1, isSaving: true) == "1 photo is still to be saved to Apple Photos. Quit anyway?")
        #expect(BatchWords.export(1) == "Export…" && BatchWords.export(1200) == "Export \(1200.formatted()) Photos…")
        #expect(BatchWords.save(0) == "Save to Photos" && BatchWords.save(24) == "Save 24 to Photos")
        #expect(BatchWords.question(24) == "Save the edits of 24 photos to Apple Photos?" && BatchWords.question(1) == "Save the edits of this photo to Apple Photos?")
        #expect(BatchWords.place(.init(done: 6, total: 24, name: "a", part: 0.5)) == "7 of 24")
        // Half of a photo's share is for its download, if there is one.
        #expect(Batch.Progress(done: 1, total: 4, name: "a", part: 0, download: 0.5).whole == 1.25 / 4 && Batch.Progress(done: 1, total: 4, name: "a", part: 0.5, download: 1).whole == 1.75 / 4)
        #expect(BatchWords.doing(.init(done: 0, total: 2, name: "a", part: 0)) == "a" && BatchWords.doing(.init(done: 0, total: 2, name: "a", part: 0, download: 0)) == "Downloading from iCloud")
        #expect(BatchWords.doing(.init(done: 0, total: 2, name: "a", part: 0, download: 1)) == "a" && BatchWords.doing(.init(done: 0, total: 2, name: "", part: 0)) == "")
        #expect(Batch.Progress(done: 6, total: 24, name: "a", part: 0.5).whole == 6.5 / 24 && Batch.Progress(done: 0, total: 0, name: "", part: 0).whole == 0)
    }
}
