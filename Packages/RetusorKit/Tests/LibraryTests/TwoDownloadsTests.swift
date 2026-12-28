import Synchronization
import Testing
@testable import Library

struct TwoDownloadsTests {
    private func told(_ tell: (TwoDownloads) -> Void) -> [Double] {
        let shares = Mutex<[Double]>([])
        tell(TwoDownloads { share in shares.withLock { $0.append(share) } })
        return shares.withLock { $0 }
    }

    @Test func bothAreOne() {
        #expect(told { for share in [0, 0.5, 1] { $0.first(share) }; for share in [0, 0.5, 1] { $0.second(share) } } == [0, 0.25, 0.5, 0.5, 0.75, 1])
    }

    @Test func oneThatIsNotNeededTakesNoShare() {
        #expect(told { for share in [0, 0.5, 1] { $0.second(share) } } == [0, 0.5, 1])
    }
}
