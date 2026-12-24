import CoreGraphics
import Foundation

public enum CropHandle: CaseIterable, Sendable {
    case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left
    /// The crop itself, dragged as a whole.
    case inside

    /// Which way the handle pulls the crop's edges: −1 the left or top one, 1 the right or bottom one, 0 neither.
    public var pull: (x: Double, y: Double) {
        switch self {
        case .topLeft: (-1, -1)
        case .top: (0, -1)
        case .topRight: (1, -1)
        case .right: (1, 0)
        case .bottomRight: (1, 1)
        case .bottom: (0, 1)
        case .bottomLeft: (-1, 1)
        case .left: (-1, 0)
        case .inside: (0, 0)
        }
    }
}

/// One drag of the crop's frame, from press to release. Everything is in frame pixels.
public struct CropInteraction {
    public static let minimumSide = 32.0

    private let crop: CGRect
    private let handle: CropHandle
    private let start: CGPoint
    private let aspect: Double?
    private let transform: GeometryTransform

    public init(crop: CGRect, handle: CropHandle, start: CGPoint, aspect: Double?, transform: GeometryTransform) {
        self.crop = crop
        self.handle = handle
        self.start = start
        self.aspect = aspect
        self.transform = transform
    }

    /// The crop with the pointer at `point`. `symmetric` keeps its center where it was. It stops where the photo ends,
    /// each way on its own, so a drag along an edge slides.
    public func dragged(to point: CGPoint, symmetric: Bool) -> CGRect {
        let dx = point.x - start.x, dy = point.y - start.y
        if handle == .inside {
            let across = furthest(from: crop) { crop.offsetBy(dx: dx * $0, dy: 0) }
            return furthest(from: across) { across.offsetBy(dx: 0, dy: dy * $0) }
        }
        if aspect != nil {
            return furthest(from: resized(dx: 0, dy: 0, symmetric: symmetric)) { resized(dx: dx * $0, dy: dy * $0, symmetric: symmetric) }
        }
        var reached = 0.0
        _ = furthest(from: crop) { t in resized(dx: dx * t, dy: 0, symmetric: symmetric) } reached: { reached = $0 }
        let across = dx * reached
        return furthest(from: resized(dx: across, dy: 0, symmetric: symmetric)) { resized(dx: across, dy: dy * $0, symmetric: symmetric) }
    }

    private func resized(dx: Double, dy: Double, symmetric: Bool) -> CGRect {
        let pull = handle.pull, times = symmetric ? 2.0 : 1.0
        let smallest = min(Self.minimumSide, crop.width, crop.height)
        var width = max(smallest, crop.width + pull.x * dx * times), height = max(smallest, crop.height + pull.y * dy * times)
        if let aspect {
            // A corner follows whichever way it was pulled further; an edge brings the other two along.
            if pull.x != 0 && (pull.y == 0 || width / crop.width >= height / crop.height) { height = width / aspect } else { width = height * aspect }
        }
        // The edges that stay: the center when symmetric, or where the handle doesn't pull.
        let x = symmetric || pull.x == 0 ? crop.midX - width / 2 : pull.x > 0 ? crop.minX : crop.maxX - width
        let y = symmetric || pull.y == 0 ? crop.midY - height / 2 : pull.y > 0 ? crop.minY : crop.maxY - height
        return CGRect(x: x, y: y, width: width, height: height)
    }

    /// The furthest of `rect(0…1)` that still shows no empty corners.
    private func furthest(from fallback: CGRect, _ rect: (Double) -> CGRect, reached: (Double) -> Void = { _ in }) -> CGRect {
        if transform.contains(rect(1)) { reached(1); return rect(1) }
        var low = 0.0, high = 1.0
        for _ in 0..<24 {
            let middle = (low + high) / 2
            if transform.contains(rect(middle)) { low = middle } else { high = middle }
        }
        reached(low)
        let result = rect(low)
        return transform.contains(result) ? result : fallback
    }
}

extension CropAspect {
    /// "4:5", "2.39:1", "2,5 : 1". Nil for anything that isn't two positive numbers.
    public init?(_ text: String) {
        let parts = text.split(separator: ":", omittingEmptySubsequences: false).map {
            Double($0.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: "."))
        }
        guard parts.count == 2, let width = parts[0], let height = parts[1],
              width.isFinite, height.isFinite, width > 0, height > 0, (0.001...1000).contains(width / height) else { return nil }
        self = .ratio(width: width, height: height)
    }
}
