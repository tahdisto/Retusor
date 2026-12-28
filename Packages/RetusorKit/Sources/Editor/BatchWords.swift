import Foundation
import Library

/// What's said of many photos, while the batch goes through them and after that.
public enum BatchWords {
    /// Names listed for one reason, and reasons that concern only a photo or two.
    private static let names = 5, reasons = 2

    /// The commands' names, for as many as are selected. "Photos to Photos" would be too much of it.
    public static func export(_ count: Int) -> String { count > 1 ? "Export \(count.formatted()) Photos…" : "Export…" }
    public static func save(_ count: Int) -> String { count > 1 ? "Save \(count.formatted()) to Photos" : "Save to Photos" }

    public static func question(_ count: Int) -> String { "Save the edits of \(count == 1 ? "this photo" : "\(count.formatted()) photos") to Apple Photos?" }

    public static func place(_ progress: Batch.Progress) -> String { "\(min(progress.done + 1, progress.total).formatted()) of \(progress.total.formatted())" }

    /// The name of the photo under way, unless it isn't here yet.
    public static func doing(_ progress: Batch.Progress) -> String { progress.isDownloading ? "Downloading from iCloud" : progress.name }

    /// Asked before the app quits.
    public static func waiting(_ count: Int, isSaving: Bool) -> String {
        "\(count.formatted()) \(count == 1 ? "photo is" : "photos are") still to be \(isSaving ? "saved to Apple Photos" : "exported"). Quit anyway?"
    }

    /// Asked before the app quits, of photos that couldn't be done. Nil if there are none.
    public static func quitting(_ outcome: Batch.Outcome) -> String? {
        guard !outcome.left.isEmpty else { return nil }
        let count = outcome.left.count + (outcome.left.values.contains(where: \.stopsAll) ? outcome.untouched : 0)
        return "\(count.formatted()) \(count == 1 ? "photo wasn't" : "photos weren't") \(outcome.job == .photos ? "saved to Apple Photos" : "exported"). Quit anyway?"
    }

    public static func said(_ outcome: Batch.Outcome) -> String {
        let done = outcome.done.count, total = done + outcome.left.count + outcome.untouched, isSaving = outcome.job == .photos
        if isSaving, total == 0 { return "There was nothing new to save." }
        var words = outcome.wasCanceled ? ["Canceled."] : []
        let what = isSaving ? "saved to Apple Photos" : "exported"
        if done == 0 {
            words.append("Nothing was \(what).")
        } else {
            words.append("\(done == total ? done.formatted() : "\(done.formatted()) of \(total.formatted())") \(total == 1 ? "photo" : "photos") \(done == 1 ? "was" : "were") \(what).")
        }
        if outcome.clear > 0, isSaving { words.append("Photos shows \(outcome.clear < done ? "\(outcome.clear.formatted()) of them" : done == 1 ? "it" : "them") on white.") }
        words += left(outcome)
        if outcome.unneeded > 0, isSaving { words.append("\(outcome.unneeded.formatted()) had nothing new to save.") }
        if done < total, isSaving { words.append("What wasn't saved is kept in Retușor.") }
        return words.joined(separator: " ")
    }

    private static func left(_ outcome: Batch.Outcome) -> [String] {
        let groups = Dictionary(grouping: outcome.left.keys) { outcome.left[$0]! }
        func who(_ reason: Batch.Reason) -> String { list(groups[reason]!, outcome.names) }
        func isOne(_ reason: Batch.Reason) -> Bool { groups[reason]!.count == 1 }
        var words: [String] = []
        if groups[.viewOnly] != nil { words.append("\(who(.viewOnly)) can only be viewed.") }
        if groups[.unanswered] != nil { words.append("\(who(.unanswered)) \(isOne(.unanswered) ? "was also edited elsewhere: open it" : "were also edited elsewhere: open them") to choose which edits to keep.") }
        if groups[.editedElsewhere] != nil { words.append("\(who(.editedElsewhere)) \(isOne(.editedElsewhere) ? "has edits from another app: open it" : "have edits from another app: open them") to save yours over them.") }
        if groups[.gone] != nil { words.append("\(who(.gone)) \(isOne(.gone) ? "isn't" : "aren't") there anymore.") }
        if groups[.offline] != nil { words.append("\(who(.offline)) \(isOne(.offline) ? "is" : "are") in iCloud and can't be downloaded now.") }
        let failed = groups.compactMap { reason, photos in if case .failed(let why) = reason { (why, who(reason), photos.count) } else { nil } }.sorted { $0.1.localizedStandardCompare($1.1) == .orderedAscending }
        words += failed.prefix(reasons).map { "\($0.1): \($0.0)" }
        let more = failed.dropFirst(reasons).reduce(0) { $0 + $1.2 }
        if more > 0 { words.append("\(more.formatted()) more \(more == 1 ? "photo" : "photos") couldn't be \(outcome.job == .photos ? "saved" : "exported").") }
        // Of these there's only one, as it ends there.
        if groups[.noSpace] != nil { words.append("There isn't enough space left on the disk.") }
        for case .folderGone(let name) in groups.keys { words.append("The folder “\(name)” isn't there anymore.") }
        return words
    }

    /// "a, b, and 3 more".
    private static func list(_ photos: [PhotoID], _ names: [PhotoID: String]) -> String {
        let known = photos.compactMap { names[$0] }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }.prefix(Self.names)
        let others = photos.count - known.count
        if known.isEmpty { return others == 1 ? "1 photo" : "\(others.formatted()) photos" }
        return (known + (others > 0 ? ["\(others.formatted()) more"] : [])).formatted(.list(type: .and).locale(Locale(identifier: "en_US")))
    }
}
