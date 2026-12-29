import Edits
import Foundation

/// What's said after edits were copied, pasted onto many photos, or taken back.
public enum TransferWords {
    public static let nothingCopied = "No edits copied yet. Select an edited photo and press ⌘C."
    public static let viewOnly = "This photo can only be viewed, so its edits stay as they are."
    public static let foundOnly = "Found subjects and people were left out, as they are elsewhere on another photo."

    /// Of a paste onto the photo on screen. Nil if all of it went there.
    public static func leftOut(_ copy: EditCopy, on size: PixelSize?) -> String? {
        let strokes = copy.leavesStrokesOut(on: size), masks = copy.leavesMasksOut(on: size)
        let what = strokes && masks == .all ? "Masks and retouching were" : strokes ? "Retouching was" : masks == .all ? "Masks were" : nil
        let words = [what.map { "\($0) left out, as this photo has another shape." }, masks == .found ? foundOnly : nil].compactMap(\.self)
        return words.isEmpty ? nil : words.joined(separator: " ")
    }

    public static func copied(_ result: EditTransfer.Copying, name: String?) -> String {
        switch result {
        case .copied: name.map { "Edits of \($0) copied." } ?? "Edits copied."
        case .copiedForRawOnly: copied(.copied, name: name) + " Its white balance goes only onto RAW files. To take it along to others, open the photo and copy from there."
        case .nothing: "This photo has no edits to copy."
        case .unreadable(let reason): "This photo's edits can't be copied. \(why(reason))"
        case .onlyPlaces: "Only the crop, masks or retouching were changed here. Press ⇧⌘C to copy those."
        }
    }

    private static func why(_ reason: EditTransfer.Reason) -> String {
        switch reason {
        case .viewOnly: "They were made with a newer version of Retușor."
        case .unanswered: "It was also edited elsewhere. Open it to choose which edits to keep."
        case .gone: "It isn't there anymore."
        case .offline: "It's in iCloud and can't be reached now."
        case .onFilm: "It's on film, which has no HDR."
        case .failed(let words): words
        }
    }

    public static func pasted(_ outcome: EditTransfer.Outcome, preset: String? = nil, isAgain: Bool = false) -> String {
        var words: [String] = []
        if !outcome.changed.isEmpty {
            let count = photos(outcome.changed.count)
            words.append(isAgain ? "Edits applied again to \(count)." : preset.map { "“\($0)” applied to \(count)." } ?? "Edits pasted onto \(count).")
        } else {
            words.append(outcome.left.isEmpty ? "The edits are the same there already." : "Nothing was changed.")
        }
        words += left(outcome)
        if !outcome.withoutMasks.isEmpty { words.append("Masks were left out on \(photos(outcome.withoutMasks.count)) of another shape.") }
        if !outcome.withoutFound.isEmpty { words.append(foundOnly) }
        if !outcome.withoutStrokes.isEmpty { words.append("Retouching was left out on \(photos(outcome.withoutStrokes.count)) of another shape.") }
        if !outcome.shownLater.isEmpty { words.append("\(photos(outcome.shownLater.count)) \(outcome.shownLater.count == 1 ? "shows the new edits once it's opened" : "show the new edits once they're opened").") }
        return (words + damaged(outcome)).joined(separator: " ")
    }

    private static func damaged(_ outcome: EditTransfer.Outcome) -> [String] {
        outcome.damaged.isEmpty ? [] : ["The old edits of \(photos(outcome.damaged.count)) were damaged and are kept as \(outcome.damaged.count == 1 ? "a .bak file" : ".bak files")."]
    }

    public static func hdr(_ isOn: Bool, _ outcome: EditTransfer.Outcome) -> String {
        let word = isOn ? "on" : "off"
        let first = !outcome.changed.isEmpty ? "HDR turned \(word) for \(photos(outcome.changed.count))." : outcome.left.isEmpty ? "HDR is \(word) there already." : "Nothing was changed."
        return ([first] + left(outcome) + damaged(outcome)).joined(separator: " ")
    }

    public static func reverted(_ outcome: EditTransfer.Outcome) -> String {
        guard !outcome.changed.isEmpty else { return ([outcome.left.isEmpty ? "There were no edits made in Retușor to revert." : "Nothing was changed."] + left(outcome)).joined(separator: " ") }
        var words = ["\(photos(outcome.changed.count)) reverted to \(outcome.changed.count == 1 ? "its original" : "their originals")."] + left(outcome)
        if !outcome.savedBefore.isEmpty { words.append("Apple Photos keeps the edits of \(photos(outcome.savedBefore.count)) until \(outcome.savedBefore.count == 1 ? "it's" : "they're") saved there.") }
        return words.joined(separator: " ")
    }

    /// `isAgain`: done once more after it was taken back.
    public static func takenBack(_ outcome: EditTransfer.Outcome, isAgain: Bool = false) -> String {
        if isAgain { return outcome.isRevert ? reverted(outcome) : pasted(outcome, isAgain: true) }
        guard !outcome.changed.isEmpty else { return ([outcome.left.isEmpty ? "There was nothing left to take back." : "Nothing was taken back."] + left(outcome)).joined(separator: " ") }
        var words = ["Edits \(outcome.isRevert ? "restored" : "taken back") on \(photos(outcome.changed.count))."] + left(outcome)
        if !outcome.keptSome.isEmpty { words.append("What was changed since on \(outcome.keptSome.count.formatted()) of them stays.") }
        return words.joined(separator: " ")
    }

    private static func photos(_ count: Int) -> String { count == 1 ? "1 photo" : "\(count.formatted()) photos" }

    private static func left(_ outcome: EditTransfer.Outcome) -> [String] {
        guard !outcome.left.isEmpty else { return [] }
        var counts = (viewOnly: 0, unanswered: 0, gone: 0, offline: 0, onFilm: 0, failed: 0), why: String?
        for reason in outcome.left.values {
            switch reason {
            case .viewOnly: counts.viewOnly += 1
            case .unanswered: counts.unanswered += 1
            case .gone: counts.gone += 1
            case .offline: counts.offline += 1
            case .onFilm: counts.onFilm += 1
            case .failed(let words): (counts.failed, why) = (counts.failed + 1, words)
            }
        }
        let parts = [(counts.viewOnly, "can only be viewed", "can only be viewed"), (counts.unanswered, "was also edited elsewhere", "were also edited elsewhere"), (counts.gone, "isn't there anymore", "aren't there anymore"),
                     (counts.offline, "is in iCloud and can't be reached now", "are in iCloud and can't be reached now"), (counts.onFilm, "is on film, which has no HDR", "are on film, which has no HDR"), (counts.failed, "couldn't be saved", "couldn't be saved")]
            .filter { $0.0 > 0 }.map { "\($0.0.formatted()) \($0.0 == 1 ? $0.1 : $0.2)" }
        let count = outcome.left.count
        return ["\(count == 1 ? "1 photo was left as it was" : "\(count.formatted()) were left as they were"): \(parts.joined(separator: ", "))."] + [why].compactMap(\.self)
    }
}
