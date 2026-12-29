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
    private let frames = FrameDecoder(device: MTLCreateSystemDefaultDevice()!)

    public init(renderer: Renderer, decoder: PhotoDecoder, retoucher: Retoucher) { (self.renderer, self.decoder, self.retoucher) = (renderer, decoder, retoucher) }

    /// Of a photo in a folder, with the edits kept for it. Nil without any.
    public func picture(of url: URL, from store: EditStore) async -> ThumbnailPicture? {
        // Reading a file that iCloud has to bring back would hold up all other edits.
        guard !store.isInCloud(.file(url)), let document = await store.peek(.file(url), stamp: await decoder.stamp(url)) else { return nil }
        return await picture(url, document)
    }

    /// Nil if the photo can't be read.
    public func picture(_ url: URL, _ document: EditDocument) async -> ThumbnailPicture? {
        let format: PhotoFormat? = PhotoTypes.isRaw(url.lastPathComponent) ? nil : .heic
        guard let photo = try? await decoder.decode(url, options: .needed(for: document.settings, decoder: document.decoder, format: format)) else { return nil }
        return await picture(photo, document)
    }

    /// The edits drawn on a small picture of the photo, without its strokes: near enough until the real one is there.
    public func draft(_ small: ThumbnailPicture, _ document: EditDocument) async -> ThumbnailPicture? {
        var document = document
        document.settings.retouch = RetouchSettings()
        let image = CIImage(ioSurface: small.surface, options: [.colorSpace: CGColorSpace(name: CGColorSpace.displayP3)!])
        guard let source = try? frames.source(image, asShot: nil) else { return nil }
        return await draw(source, document)?.with(isDraft: true)
    }

    /// The same with the edits kept for a photo. Nil when the library's picture has edits in it that these aren't made on: ours, or
    /// someone's that the person started from the original of.
    public func draft(_ small: ThumbnailPicture, of item: PhotoItem, from store: EditStore) async -> ThumbnailPicture? {
        guard !store.isInCloud(item.id) else { return nil }
        var stamp: PhotoStamp?
        if case .file(let url) = item.id, !item.marks.contains(.inCloud) { stamp = await decoder.stamp(url) }
        guard let document = await store.peek(item.id, stamp: stamp), Self.areMadeOnWhatIsShown(document) else { return nil }
        return await draft(small, document)
    }

    /// Whether a photo is in HDR with the edits kept for it, or with those just saved to the library. Nil without any.
    public func isHDR(_ item: PhotoItem, from store: EditStore) async -> Bool? {
        guard !store.isInCloud(item.id) else { return nil }
        var stamp: PhotoStamp?
        if case .file(let url) = item.id, !item.marks.contains(.inCloud) { stamp = await decoder.stamp(url) }
        let saved = await store.savedHDR(of: item.id)
        guard let settings = await store.peek(item.id, stamp: stamp)?.settings else { return saved?.version == item.version ? saved?.isOn : nil }
        return FilmCatalog.shared.film(for: settings.film) == nil && (settings.hdr ?? (item.marks.contains(.hdr) || saved?.opensOn == true))
    }

    static func areMadeOnWhatIsShown(_ document: EditDocument) -> Bool {
        guard let origin = document.origin, let format = origin.mark.format else { return true }
        return format != StoredEdits.format && origin.base != .taken
    }

    /// Of a photo that's decoded already.
    public func picture(_ photo: DecodedPhoto, _ document: EditDocument) async -> ThumbnailPicture? {
        guard let source = try? await retoucher.retouched(photo.source, document.settings.retouch.strokes).source else { return nil }
        return await draw(source, document)
    }

    private func draw(_ source: SourceImage, _ document: EditDocument) async -> ThumbnailPicture? {
        let size = renderer.outputSize(document.settings, source: source)
        var request = RenderRequest(settings: document.settings, region: CGRect(origin: .zero, size: size.cgSize), scale: min(1, Double(ThumbnailReader.side) / Double(size.longSide)))
        request.caching = .none
        request.seed = document.seed
        guard let frame = try? await renderer.render(request, source: source),
              let image = CIImage.drawn(frame.texture),
              // The texture may be larger than what was drawn.
              let picture = context.createCGImage(image, from: image.extent, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.displayP3)!) else { return nil }
        return withExtendedLifetime(frame) { ThumbnailReader.picture(picture, isDraft: false) }
    }
}
