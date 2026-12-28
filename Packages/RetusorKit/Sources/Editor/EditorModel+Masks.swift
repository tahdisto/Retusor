import CoreGraphics
import CoreImage
import Decode
import Edits
import Engine

extension EditorModel {
    /// The long side of the picture that a subject or people are looked for in.
    private static let searchedSide = 2048.0
    private nonisolated static let context = CIContext(options: [.cacheIntermediates: false])

    /// The whole photo with its spots taken away and nothing else done to it, so that a dark edit hides no one.
    func pictureToSearch() async throws -> CGImage? {
        guard let source = finishedSource else { return nil }
        let size = source.size.cgSize
        var request = RenderRequest(settings: EditSettings(), region: CGRect(origin: .zero, size: size), scale: min(1, Self.searchedSide / Double(source.size.longSide)))
        request.caching = .none
        return await Self.picture(try await renderer.render(request, source: source))
    }

    private nonisolated static func picture(_ frame: RenderedFrame) async -> CGImage? {
        guard let image = CIImage.drawn(frame.texture) else { return nil }
        return withExtendedLifetime(frame) { context.createCGImage(image, from: image.extent, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!) }
    }
}
