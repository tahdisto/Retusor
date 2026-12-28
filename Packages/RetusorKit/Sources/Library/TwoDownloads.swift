import Synchronization

/// Tells of two downloads, one after the other, as of one. Either may not be needed.
final class TwoDownloads: Sendable {
    private let progress: @Sendable (Double) -> Void
    private let hadFirst = Mutex(false)

    init(_ progress: @escaping @Sendable (Double) -> Void) { self.progress = progress }

    func first(_ share: Double) {
        hadFirst.withLock { $0 = true }
        progress(share / 2)
    }

    func second(_ share: Double) { progress(hadFirst.withLock { $0 } ? (1 + share) / 2 : share) }
}
