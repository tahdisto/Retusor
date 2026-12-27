import CoreGraphics
import Foundation
import simd

/// Where each pixel of the finished picture comes from in the photo.
///
/// From the photo out: quarter turns and flips give the *frame*; perspective, then the turn by `angle`, happen around
/// its center; the crop is cut from the result, in frame pixels. The lens's distortion lies under all of it.
public struct GeometryTransform: Equatable, Sendable {
    /// The photo's size after quarter turns.
    public let frame: PixelSize
    /// In frame pixels, always inside the photo.
    public private(set) var crop: CGRect
    /// How far a point moves along its radius to find its source: by this part of the radius squared, 1 at the corners.
    public let distortionK: Float

    private let source: PixelSize
    /// Uncropped picture to photo with the distortion taken out, and back.
    private let toSource: simd_double3x3
    private let fromSource: simd_double3x3
    /// Uncropped picture to frame, and back: perspective and the turn alone.
    private let toFrame: simd_double3x3
    private let fromFrame: simd_double3x3

    /// How far the sliders' ends reach.
    private static let perspectiveReach = 0.35
    private static let distortionReach = 0.18

    public init(_ geometry: GeometrySettings, distortion: Double, source: PixelSize) {
        self.init(uncropped: geometry, distortion: distortion, source: source)
        let geometry = geometry.normalized()
        let aspect: Double? = if case .ratio(let across, let down) = geometry.aspect { across / down } else { nil }
        if let saved = geometry.crop {
            let width = Double(frame.width), height = Double(frame.height)
            crop = repaired(CGRect(x: saved.minX * width, y: saved.minY * height,
                                   width: saved.width * width, height: saved.height * height))
        } else if aspect != nil || !contains(crop) {
            crop = largestCrop(aspect: aspect)
        }
    }

    /// The whole frame, empty corners included, for drawing guides and solving for them.
    public init(uncropped geometry: GeometrySettings, distortion: Double = 0, source: PixelSize) {
        let geometry = geometry.normalized()
        let frame = geometry.quarterTurns % 2 == 1 ? PixelSize(width: source.height, height: source.width) : source
        self.source = source
        self.frame = frame
        distortionK = Float(-max(-100, min(100, distortion.isFinite ? distortion : 0)) / 100 * Self.distortionReach)

        let width = Double(frame.width), height = Double(frame.height)
        let turn: simd_double3x3 = switch geometry.quarterTurns {
        case 1: Self.rows([0, -1, Double(source.height)], [1, 0, 0])
        case 2: Self.rows([-1, 0, Double(source.width)], [0, -1, Double(source.height)])
        case 3: Self.rows([0, 1, 0], [-1, 0, Double(source.width)])
        default: matrix_identity_double3x3
        }
        let flip = Self.rows(geometry.flippedHorizontally ? [-1, 0, width] : [1, 0, 0],
                             geometry.flippedVertically ? [0, -1, height] : [0, 1, 0])
        let toCenter = Self.rows([1, 0, -width / 2], [0, 1, -height / 2])
        let fromCenter = Self.rows([1, 0, width / 2], [0, 1, height / 2])
        let perspective = Self.rows([1, 0, 0], [0, 1, 0],
                                    [geometry.horizontal / 100 * Self.perspectiveReach / (width / 2),
                                     geometry.vertical / 100 * Self.perspectiveReach / (height / 2), 1])
        let radians = geometry.angle * .pi / 180
        let rotation = Self.rows([cos(radians), -sin(radians), 0], [sin(radians), cos(radians), 0])
        fromFrame = fromCenter * rotation * perspective * toCenter
        toFrame = fromFrame.inverse
        fromSource = fromFrame * flip * turn
        toSource = fromSource.inverse

        crop = CGRect(x: 0, y: 0, width: width, height: height)
    }

    private static func rows(_ a: SIMD3<Double>, _ b: SIMD3<Double>, _ c: SIMD3<Double> = [0, 0, 1]) -> simd_double3x3 {
        simd_double3x3(rows: [a, b, c])
    }

    public var outputSize: PixelSize {
        PixelSize(width: max(1, Int(crop.width.rounded())), height: max(1, Int(crop.height.rounded())))
    }

    /// Whether pixels of the picture line up with the photo's: nothing but quarter turns, flips and a crop.
    public var isRightAngled: Bool { distortionK == 0 && fromFrame == matrix_identity_double3x3 }

    /// Output pixels to photo pixels with the distortion taken out, for the shader.
    public var matrix: simd_float3x3 {
        let result = toSource * Self.rows([1, 0, crop.minX], [0, 1, crop.minY])
        return simd_float3x3(SIMD3<Float>(result.columns.0), SIMD3<Float>(result.columns.1), SIMD3<Float>(result.columns.2))
    }

    // MARK: Points

    public func sourcePoint(_ output: CGPoint) -> CGPoint {
        picturePointInSource(CGPoint(x: output.x + crop.minX, y: output.y + crop.minY)) ?? CGPoint(x: -1e9, y: -1e9)
    }

    public func outputPoint(_ source: CGPoint) -> CGPoint {
        output(Self.apply(fromSource, undistorted(SIMD2(source.x, source.y))))
    }

    /// How far to the left and up the engine takes a right-angled picture shown at full size or larger, to start a crop that
    /// begins between two pixels at one of them. In the photo's pixels, less than one.
    public var alignment: CGSize {
        guard isRightAngled else { return .zero }
        let corner = sourcePoint(.zero)
        return CGSize(width: corner.x - corner.x.rounded(.down), height: corner.y - corner.y.rounded(.down))
    }

    /// How many of the photo's pixels lie along one of the finished picture's, there. Perspective makes it another number in
    /// every place, and in every direction: this is the side of a square with the same area.
    public func photoPixels(at output: CGPoint) -> Double {
        let left = sourcePoint(CGPoint(x: output.x - 0.5, y: output.y)), right = sourcePoint(CGPoint(x: output.x + 0.5, y: output.y))
        let above = sourcePoint(CGPoint(x: output.x, y: output.y - 0.5)), below = sourcePoint(CGPoint(x: output.x, y: output.y + 0.5))
        return sqrt(abs((right.x - left.x) * (below.y - above.y) - (right.y - left.y) * (below.x - above.x)))
    }

    /// A point of the finished picture as 0…1 across the frame: where a perspective guide is kept.
    public func guidePoint(_ output: CGPoint) -> CGPoint {
        let point = Self.apply(toFrame, SIMD2(output.x + crop.minX, output.y + crop.minY)) ?? .zero
        return CGPoint(x: point.x / Double(frame.width), y: point.y / Double(frame.height))
    }

    public func outputPoint(ofGuide point: CGPoint) -> CGPoint {
        output(Self.apply(fromFrame, SIMD2(point.x * Double(frame.width), point.y * Double(frame.height))))
    }

    private func output(_ picture: SIMD2<Double>?) -> CGPoint {
        guard let picture else { return CGPoint(x: -1e9, y: -1e9) }
        return CGPoint(x: picture.x - crop.minX, y: picture.y - crop.minY)
    }

    /// Nil at the horizon and past it, where there's nothing to see.
    private static func apply(_ matrix: simd_double3x3, _ point: SIMD2<Double>) -> SIMD2<Double>? {
        let result = matrix * SIMD3(point, 1)
        guard result.z > 1e-6 else { return nil }
        return SIMD2(result.x, result.y) / result.z
    }

    private func picturePointInSource(_ point: CGPoint) -> CGPoint? {
        guard let straight = Self.apply(toSource, SIMD2(point.x, point.y)) else { return nil }
        let bent = distorted(straight)
        return CGPoint(x: bent.x, y: bent.y)
    }

    private var sourceCenter: SIMD2<Double> { SIMD2(Double(source.width), Double(source.height)) / 2 }

    private func distorted(_ point: SIMD2<Double>) -> SIMD2<Double> {
        guard distortionK != 0 else { return point }
        let offset = point - sourceCenter
        return sourceCenter + offset * (1 + Double(distortionK) * simd_length_squared(offset) / simd_length_squared(sourceCenter))
    }

    private func undistorted(_ point: SIMD2<Double>) -> SIMD2<Double> {
        guard distortionK != 0 else { return point }
        let offset = point - sourceCenter
        let target = simd_length(offset) / simd_length(sourceCenter)
        guard target > 0 else { return point }
        // Newton's method on r + k r³ = target.
        var radius = target
        for _ in 0..<20 {
            let k = Double(distortionK)
            radius -= (radius + k * radius * radius * radius - target) / max(0.1, 1 + 3 * k * radius * radius)
        }
        return sourceCenter + offset * (radius / target)
    }

    // MARK: Crop

    /// Whether `rect`, in frame pixels, is in the frame and every part of it shows the photo.
    public func contains(_ rect: CGRect) -> Bool { contains(rect, steps: 48) }

    /// `steps` along each side.
    private func contains(_ rect: CGRect, steps: Int) -> Bool {
        let tolerance = 0.01
        guard CGRect(origin: .zero, size: frame.cgSize).insetBy(dx: -tolerance, dy: -tolerance).contains(rect) else { return false }
        let limit = CGRect(x: -tolerance, y: -tolerance, width: Double(source.width) + 2 * tolerance, height: Double(source.height) + 2 * tolerance)
        // Edges can bend over the photo's, so the points between the corners count too.
        let steps = distortionK == 0 ? 1 : steps
        for step in 0..<steps {
            let t = Double(step) / Double(steps)
            let points = [CGPoint(x: rect.minX + t * rect.width, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY + t * rect.height),
                          CGPoint(x: rect.maxX - t * rect.width, y: rect.maxY), CGPoint(x: rect.minX, y: rect.maxY - t * rect.height)]
            for point in points {
                guard let source = picturePointInSource(point), limit.contains(source) else { return false }
            }
        }
        return true
    }

    /// The largest crop of a shape (width over height; the photo's own when nil) that shows no empty corners.
    func largestCrop(aspect: Double?) -> CGRect {
        let width = Double(frame.width), height = Double(frame.height)
        let shape = aspect ?? width / height
        let full = shape > width / height ? CGSize(width: width, height: width / shape) : CGSize(width: height * shape, height: height)
        let center = mindingTheLens(full, from: bestCenter(full))
        let scale = largestScale(full, at: center)
        // In whole pixels, or the last ones would lie half beside the photo.
        let whole = CGSize(width: max(1, (full.width * scale + 0.001).rounded(.down)), height: max(1, (full.height * scale + 0.001).rounded(.down)))
        return Self.rect(whole, scale: 1, at: center)
    }

    /// Lines bent by the lens move the best place for a crop a little from where it would be without that.
    private func mindingTheLens(_ shape: CGSize, from start: CGPoint) -> CGPoint {
        // Bent, the hill is flat on top: with less of a preference for the middle the crop would jump about it.
        let width = Double(frame.width), height = Double(frame.height), reach = 0.12, aside = 2.0
        guard distortionK != 0, fromFrame != matrix_identity_double3x3 else { return start }
        func worth(_ x: Double, _ y: Double) -> Double { largestScale(shape, at: CGPoint(x: x * width, y: y * height), steps: 8) - aside * ((x - 0.5) * (x - 0.5) + (y - 0.5) * (y - 0.5)) }
        // One hill here too. Each step keeps one of the two places looked at, by the golden section.
        func top(_ middle: Double, _ worth: (Double) -> Double) -> (place: Double, worth: Double) {
            let part = 0.6180339887498949
            var low = middle - reach, high = middle + reach, a = high - part * (high - low), b = low + part * (high - low), atA = worth(a), atB = worth(b)
            for _ in 0..<12 {
                if atA > atB {
                    (high, b, atB) = (b, a, atA)
                    a = high - part * (high - low)
                    atA = worth(a)
                } else {
                    (low, a, atA) = (a, b, atB)
                    b = low + part * (high - low)
                    atB = worth(b)
                }
            }
            return atA > atB ? (a, atA) : (b, atB)
        }
        func bestX(_ y: Double) -> (place: Double, worth: Double) { top(start.x / width) { worth($0, y) } }
        let y = top(start.y / height) { bestX($0).worth }.place
        return CGPoint(x: bestX(y).place * width, y: y * height)
    }

    /// How much less a crop is worth for lying away from the middle.
    private static let aside = 0.3

    /// Where a crop of a shape can be the largest. Many places are nearly as good once the photo is turned, so nearer to
    /// the middle counts for a little: otherwise the crop would jump among them while a slider is dragged.
    private func bestCenter(_ shape: CGSize) -> CGPoint {
        let width = Double(frame.width), height = Double(frame.height), middle = CGPoint(x: width / 2, y: height / 2)
        if fromFrame == matrix_identity_double3x3 { return middle }
        // The photo and the frame are both cut out by straight lines, `normal · point ≤ limit`.
        let corners = [(0, 0), (source.width, 0), (source.width, source.height), (0, source.height)].compactMap { Self.apply(fromSource, SIMD2(Double($0.0), Double($0.1))) }
        guard corners.count == 4 else { return middle }
        let inner = corners.reduce(SIMD2()) { $0 + $1 / 4 }
        var across = SIMD8<Double>(-1, 0, 1, 0, 0, 0, 0, 0), down = SIMD8<Double>(0, -1, 0, 1, 0, 0, 0, 0), limits = SIMD8<Double>(0, 0, width, height, 0, 0, 0, 0)
        for index in 0..<4 {
            let from = corners[index], to = corners[(index + 1) % 4]
            var normal = simd_normalize(SIMD2(to.y - from.y, from.x - to.x))
            if simd_dot(normal, inner - from) > 0 { normal = -normal }
            (across[index + 4], down[index + 4], limits[index + 4]) = (normal.x, normal.y, simd_dot(normal, from))
        }
        // How far a crop of full size reaches past its center toward each line.
        var reaches: SIMD8<Double> = simd_abs(across) * (Double(shape.width) / 2)
        reaches += simd_abs(down) * (Double(shape.height) / 2)
        func worth(_ x: Double, _ y: Double) -> Double {
            var room: SIMD8<Double> = limits
            room -= across * x
            room -= down * y
            let scale: Double = (room / reaches).min()
            let aside = (x - middle.x) / width, below = (y - middle.y) / height
            return scale - Self.aside * (aside * aside + below * below)
        }
        // One hill, so each step can leave out the lower third.
        func top(_ range: ClosedRange<Double>, _ worth: (Double) -> Double) -> Double {
            var low = range.lowerBound, high = range.upperBound
            for _ in 0..<32 {
                let third = (high - low) / 3
                if worth(low + third) < worth(high - third) { low += third } else { high -= third }
            }
            return (low + high) / 2
        }
        func bestX(_ y: Double) -> Double { top(0...width) { worth($0, y) } }
        let y = top(0...height) { worth(bestX($0), $0) }
        return CGPoint(x: bestX(y), y: y)
    }

    private static func rect(_ size: CGSize, scale: Double, at center: CGPoint) -> CGRect {
        CGRect(x: center.x - size.width * scale / 2, y: center.y - size.height * scale / 2,
               width: size.width * scale, height: size.height * scale)
    }

    /// With few `steps` it's quick, and may leave a pixel empty where an edge bends.
    func largestScale(_ size: CGSize, at center: CGPoint, steps: Int = 48) -> Double {
        var low = 0.0, high = 2.0
        for _ in 0..<30 {
            let middle = (low + high) / 2
            if contains(Self.rect(size, scale: middle, at: center), steps: steps) { low = middle } else { high = middle }
        }
        return low
    }

    /// A saved crop made to fit the photo as it lies now: kept if it does, or else shrunk around its center.
    private func repaired(_ rect: CGRect) -> CGRect {
        let standard = rect.standardized
        let sized = CGRect(x: standard.minX, y: standard.minY, width: max(1, standard.width), height: max(1, standard.height))
        if contains(sized) { return sized }
        let largest = largestCrop(aspect: nil)
        let from = CGPoint(x: sized.midX, y: sized.midY), to = CGPoint(x: largest.midX, y: largest.midY)
        for step in 0...16 {
            let t = Double(step) / 16
            let center = CGPoint(x: from.x + (to.x - from.x) * t, y: from.y + (to.y - from.y) * t)
            let scale = min(1, largestScale(sized.size, at: center))
            if scale > 0.1 || step == 16 && scale > 0 { return Self.rect(sized.size, scale: scale, at: center) }
        }
        return largest
    }
}

extension GeometrySettings {
    /// `rect` is in frame pixels.
    public mutating func setCrop(_ rect: CGRect, frame: PixelSize) {
        let width = Double(max(1, frame.width)), height = Double(max(1, frame.height))
        crop = CGRect(x: rect.minX / width, y: rect.minY / height, width: rect.width / width, height: rect.height / height)
    }

    /// Gives the crop another shape, as large as it was and around the same point, or as near to that as the photo
    /// allows. With no crop set there's none to reshape: it's the largest that fits, unless `always`.
    public mutating func reshapeCrop(_ rect: CGRect, to shape: Double, frame: PixelSize, always: Bool = false) {
        guard crop != nil || always, shape > 0 else { return }
        let room = frame.cgSize
        var size = CGSize(width: sqrt(rect.width * rect.height * shape), height: sqrt(rect.width * rect.height / shape))
        let fit = min(1, room.width / size.width, room.height / size.height)
        size = CGSize(width: size.width * fit, height: size.height * fit)
        setCrop(CGRect(x: min(room.width - size.width, max(0, rect.midX - size.width / 2)), y: min(room.height - size.height, max(0, rect.midY - size.height / 2)),
                       width: size.width, height: size.height), frame: frame)
    }

    /// Turns and tilts the picture so that its guides stand upright or lie level.
    public mutating func followGuides(frame: PixelSize) {
        (vertical, horizontal, angle) = GuidedUpright.solve(guides, frame: frame)
    }

    /// Turns the picture by a quarter, crop, perspective and all, so the crop stays on the same part of the photo.
    public mutating func turn(clockwise: Bool) {
        func turned(_ point: CGPoint) -> CGPoint {
            clockwise ? CGPoint(x: 1 - point.y, y: point.x) : CGPoint(x: point.y, y: 1 - point.x)
        }
        quarterTurns = (quarterTurns + (clockwise ? 1 : 3)) % 4
        swap(&flippedHorizontally, &flippedVertically)
        // Taken from zero, as a minus in front would make a negative zero.
        (horizontal, vertical) = clockwise ? (0 - vertical, horizontal) : (vertical, 0 - horizontal)
        guides = guides.map { PerspectiveGuide(start: turned($0.start), end: turned($0.end)) }
        if case .ratio(let width, let height) = aspect { aspect = .ratio(width: height, height: width) }
        if let rect = crop {
            crop = clockwise ? CGRect(x: 1 - rect.maxY, y: rect.minX, width: rect.height, height: rect.width)
                : CGRect(x: rect.minY, y: 1 - rect.maxX, width: rect.height, height: rect.width)
        }
    }

    /// Mirrors the picture as it's seen now, left to right or top to bottom.
    public mutating func flip(horizontally: Bool) {
        func flipped(_ point: CGPoint) -> CGPoint {
            horizontally ? CGPoint(x: 1 - point.x, y: point.y) : CGPoint(x: point.x, y: 1 - point.y)
        }
        if horizontally { flippedHorizontally.toggle(); horizontal = 0 - horizontal } else { flippedVertically.toggle(); vertical = 0 - vertical }
        angle = 0 - angle
        guides = guides.map { PerspectiveGuide(start: flipped($0.start), end: flipped($0.end)) }
        if let rect = crop {
            crop = horizontally ? CGRect(x: 1 - rect.maxX, y: rect.minY, width: rect.width, height: rect.height)
                : CGRect(x: rect.minX, y: 1 - rect.maxY, width: rect.width, height: rect.height)
        }
    }
}
