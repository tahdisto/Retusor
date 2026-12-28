import Decode
import Edits
import Foundation
import Library

/// Reads photos that aren't open, the way their edits need them.
@MainActor final class PhotoPreparer {
    /// Large, so it's let go of as soon as it can be.
    @MainActor final class Prepared {
        let name: String, photo: DecodedPhoto
        /// For one in Apple Photos.
        let library: OpenedPhoto?
        /// The pixels it was read for.
        let base: EditBase
        fileprivate let options: DecodeOptions
        private var letGo: (() -> Void)?

        fileprivate init(_ name: String, _ photo: DecodedPhoto, _ library: OpenedPhoto?, _ base: EditBase, _ options: DecodeOptions, letGo: @escaping () -> Void) {
            (self.name, self.photo, self.library, self.base, self.options, self.letGo) = (name, photo, library, base, options, letGo)
        }

        /// Call when nothing reads it anymore.
        func done() {
            letGo?()
            letGo = nil
        }
    }

    /// For tests: those that aren't done with, and the most there were.
    private(set) var held = 0, mostHeld = 0

    /// Whether a photo in a folder has to come from iCloud first.
    var isOffDisk: (PhotoItem) -> Bool = \.isOffDisk

    private let model: EditorModel, decoder: PhotoDecoder
    /// Not the model's, which is cleared whenever a photo is opened.
    private let copies: URL

    init(model: EditorModel, decoder: PhotoDecoder, copies: URL) { (self.model, self.decoder, self.copies) = (model, decoder, copies) }

    /// Asked for once more when it's the photo's turn, as they may have changed.
    func edits(of item: PhotoItem) async throws(EditTransfer.Left) -> ItemEdits {
        await model.untilPasted?()
        await model.store.bringBack(item.id)
        return try await model.edits(of: item)
    }

    /// `progress`, from 0 to 1, is called only if it has to come from iCloud.
    func prepare(_ item: PhotoItem, for edits: ItemEdits, progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> Prepared {
        switch item.id {
        case .file(let url):
            // Reading it brings it back, and doesn't say how far that is.
            let isOffDisk = isOffDisk(item)
            if isOffDisk { progress(0) }
            let options = Self.options(for: edits, url), photo = try await decoder.decode(url, options: options)
            if isOffDisk { progress(1) }
            return hold(url.lastPathComponent, photo, nil, edits.base, options)
        case .photos(let id):
            guard let library = model.library else { throw PhotoLibraryError.unavailable }
            let opened = try await library.open(id, base: edits.base, into: copies, progress: progress), options = Self.options(for: edits, opened.file)
            do {
                return hold(opened.name, try await decoder.decode(opened.file, options: options), opened, edits.base, options)
            } catch {
                try? FileManager.default.removeItem(at: opened.file)
                throw error
            }
        }
    }

    /// Whether the photo needn't be read anew for these.
    func fits(_ photo: Prepared, _ edits: ItemEdits) -> Bool {
        if let library = photo.library {
            guard edits.base == photo.base, edits.photo?.mark.isSame(as: library.photo.mark) != false else { return false }
        }
        guard photo.photo.format.isRaw else { return true }
        var needed = Self.options(for: edits, nil)
        // It's noted with the first edit. Until then it was whichever is best.
        if needed.decoderVersion == photo.photo.decoderVersion { needed.decoderVersion = photo.options.decoderVersion }
        return needed == photo.options
    }

    /// What an earlier run may have left behind.
    func clear() { try? FileManager.default.removeItem(at: copies) }

    /// Without a file it's known to be a RAW.
    private static func options(for edits: ItemEdits, _ url: URL?) -> DecodeOptions {
        let isRaw = url.map { PhotoTypes.isRaw($0.lastPathComponent) } ?? true
        return .needed(for: edits.document?.settings ?? EditSettings(), decoder: edits.document?.decoder, format: isRaw ? nil : .heic)
    }

    private func hold(_ name: String, _ photo: DecodedPhoto, _ library: OpenedPhoto?, _ base: EditBase, _ options: DecodeOptions) -> Prepared {
        held += 1
        mostHeld = max(mostHeld, held)
        return Prepared(name, photo, library, base, options) { [weak self] in
            self?.held -= 1
            if let file = library?.file { try? FileManager.default.removeItem(at: file) }
        }
    }
}
