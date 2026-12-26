import CoreGraphics
import CoreImage
import Decode
import Edits
import Engine
import Film
import Foundation
import Library
import Retouch

extension DecodeOptions {
    /// How a RAW has to be read for these settings, or for what's shown of them.
    static func needed(for settings: EditSettings, showing shown: EditSettings? = nil, decoder: String?, format: PhotoFormat?) -> DecodeOptions {
        // Film has a curve of its own, and is exposed by the light that was there.
        let isOnFilm = FilmCatalog.shared.film(for: (shown ?? settings).film) != nil && format ?? .proRAW == .proRAW
        return DecodeOptions(decoderVersion: decoder, lensProfile: settings.optics.lensProfile, localToneMap: !isOnFilm,
                             // Other RAW files have all of their light anyway.
                             hdr: settings.hdr == true && !isOnFilm && format ?? .proRAW == .proRAW)
    }
}

/// Thumbnails of photos with their edits, drawn by the engine. With a renderer and a decoder of its own, so that the open
/// photo keeps what the others have remembered of it.
public actor EditedThumbnails {
    private let renderer: Renderer
    private let decoder: PhotoDecoder
    private let retoucher: Retoucher
    private let context = CIContext(options: [.cacheIntermediates: false])

    public init(renderer: Renderer, decoder: PhotoDecoder, retoucher: Retoucher) { (self.renderer, self.decoder, self.retoucher) = (renderer, decoder, retoucher) }

    /// Of a photo in a folder, with the edits kept for it. Nil without any.
    public func picture(of url: URL, from store: EditStore) async -> ThumbnailPicture? {
        guard let document = await store.peek(.file(url), stamp: await decoder.stamp(url)) else { return nil }
        return await picture(url, document)
    }

    /// Nil if the photo can't be read.
    public func picture(_ url: URL, _ document: EditDocument) async -> ThumbnailPicture? {
        let format: PhotoFormat? = PhotoTypes.isRaw(url.lastPathComponent) ? nil : .heic
        guard let photo = try? await decoder.decode(url, options: .needed(for: document.settings, decoder: document.decoder, format: format)) else { return nil }
        return await picture(photo, document)
    }

    /// Of a photo that's decoded already.
    public func picture(_ photo: DecodedPhoto, _ document: EditDocument) async -> ThumbnailPicture? {
        let size = renderer.outputSize(document.settings, source: photo.source)
        var request = RenderRequest(settings: document.settings, region: CGRect(origin: .zero, size: size.cgSize), scale: min(1, Double(ThumbnailReader.side) / Double(size.longSide)))
        request.caching = .none
        request.seed = document.seed
        guard let source = try? await retoucher.retouched(photo.source, document.settings.retouch.strokes).source, let frame = try? await renderer.render(request, source: source),
              let image = CIImage(mtlTexture: frame.texture, options: [.colorSpace: CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020)!])?.oriented(.downMirrored).premultiplyingAlpha(),
              // The texture may be larger than what was drawn.
              let picture = context.createCGImage(image, from: image.extent, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.displayP3)!) else { return nil }
        return withExtendedLifetime(frame) { ThumbnailReader.picture(picture, isDraft: false) }
    }
}
