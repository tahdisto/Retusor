import CoreGraphics
import CoreImage
import CoreVideo
import Edits
import Vision

/// Something in a photo that a mask can be made of.
public struct Found: Equatable, Sendable, Identifiable {
    public let id: Int
    public let mask: FoundMask
    /// In the units of masks.
    public let bounds: CGRect
}

/// Looks for the subject of a photo and the people in it, on this Mac.
public actor SubjectFinder {
    /// Masks are numbers, not colors.
    private static let context = CIContext(options: [.workingColorSpace: NSNull(), .cacheIntermediates: false])

    public init() {}

    /// Everything in the foreground, as one. `picture` is the photo upright and uncropped, 2,048 pixels long. Empty when
    /// there's nothing that stands out.
    public func subjects(in picture: CGImage) async throws -> [Found] {
        try Task.checkCancellation()
        let handler = ImageRequestHandler(picture), result = try await handler.perform(GenerateForegroundInstanceMaskRequest())
        try Task.checkCancellation()
        guard let result, !result.allInstances.isEmpty else { return [] }
        return try [Self.found(result.generateScaledMask(for: result.allInstances, scaledToImageFrom: handler), kind: .subject, id: 0)].compactMap(\.self)
    }

    /// One each, from left to right. People close together may come out as one or in pieces: when there are more faces than
    /// were told apart, all of them follow as one more, which is reliable.
    public func people(in picture: CGImage) async throws -> [Found] {
        try Task.checkCancellation()
        let handler = ImageRequestHandler(picture), result = try await handler.perform(GeneratePersonInstanceMaskRequest())
        try Task.checkCancellation()
        guard let result, !result.allInstances.isEmpty else { return [] }
        // It takes an empty sky for a person now and then, but then sees neither a face nor a body there.
        let faces = try await handler.perform(DetectFaceRectanglesRequest()).count
        if faces == 0, try await handler.perform(DetectHumanRectanglesRequest()).isEmpty, try await handler.perform(DetectHumanBodyPoseRequest()).isEmpty { return [] }
        try Task.checkCancellation()
        let apart = try Self.people(result.allInstances.map { try result.generateScaledMask(for: [$0], scaledToImageFrom: handler) })
        guard faces > apart.count else { return apart }
        let request = GeneratePersonSegmentationRequest()
        request.qualityLevel = .accurate
        let all = try await handler.perform(request).cgImage
        try Task.checkCancellation()
        return apart + [Self.found(CIImage(cgImage: all), of: PixelSize(width: picture.width, height: picture.height), kind: .people, id: apart.count)].compactMap(\.self)
    }

    static func people(_ buffers: [CVPixelBuffer]) -> [Found] {
        buffers.compactMap { found($0, kind: .person(0), id: 0) }.sorted { $0.bounds.midX < $1.bounds.midX }.enumerated().compactMap { index, person in
            person.mask.weights().flatMap { FoundMask(kind: .person(index), size: person.mask.size, weights: $0) }.map { Found(id: index, mask: $0, bounds: person.bounds) }
        }
    }

    static func found(_ buffer: CVPixelBuffer, kind: FoundMask.Kind, id: Int) -> Found? {
        found(CIImage(cvPixelBuffer: buffer), of: PixelSize(width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer)), kind: kind, id: id)
    }

    /// Nil when there's hardly anything in it. `photo` may be of another size than the mask, which then lies over all of it.
    private static func found(_ image: CIImage, of photo: PixelSize, kind: FoundMask.Kind, id: Int) -> Found? {
        let long = Double(photo.longSide), scale = min(1, Double(FoundMask.longSide) / long)
        let size = PixelSize(width: max(1, Int((Double(photo.width) * scale).rounded())), height: max(1, Int((Double(photo.height) * scale).rounded())))
        let across = Double(size.width) / image.extent.width, down = Double(size.height) / image.extent.height
        let small = across == 1 && down == 1 ? image : image.clampedToExtent().applyingFilter("CILanczosScaleTransform", parameters: ["inputScale": down, "inputAspectRatio": across / down])
        var weights = [UInt8](repeating: 0, count: size.width * size.height)
        context.render(small, toBitmap: &weights, rowBytes: size.width, bounds: CGRect(origin: .zero, size: size.cgSize), format: .L8, colorSpace: nil)

        var left = size.width, top = size.height, right = -1, bottom = -1
        for y in 0..<size.height {
            for x in 0..<size.width where weights[y * size.width + x] >= 128 { (left, top, right, bottom) = (min(left, x), min(top, y), max(right, x), max(bottom, y)) }
        }
        guard right >= 0, let mask = FoundMask(kind: kind, size: size, weights: weights) else { return nil }
        let unit = MaskSettings.longSide / Double(size.longSide)
        return Found(id: id, mask: mask, bounds: CGRect(x: Double(left) * unit, y: Double(top) * unit, width: Double(right + 1 - left) * unit, height: Double(bottom + 1 - top) * unit))
    }
}
