import CryptoKit
import Editor
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// A photo chosen in the system's picker, not copied yet.
nonisolated struct PickedPhoto: @unchecked Sendable {
    /// What Photos knows it by.
    let identifier: String
    let name: String
    let type: UTType
    let provider: NSItemProvider

    init?(_ result: PHPickerResult) {
        provider = result.itemProvider
        let types = provider.registeredTypeIdentifiers.compactMap { UTType($0) }
        // The RAW of a RAW and JPEG pair, then what the camera saved.
        guard let type = types.first(where: { $0.conforms(to: .rawImage) }) ?? [.heic, .heif, .jpeg, .png, .tiff, .webP].first(where: types.contains) ?? types.first(where: { $0.conforms(to: .image) }) else { return nil }
        self.type = type
        // It comes without the file's ending. What follows a dot in it may be anything.
        let given = provider.suggestedName ?? "Photo", ending = URL(filePath: given).pathExtension
        name = ending.isEmpty || UTType(filenameExtension: ending)?.conforms(to: .image) != true ? given + "." + (type.preferredFilenameExtension ?? "jpg") : given
        identifier = result.assetIdentifier ?? EditorModel.unnamed + name
    }
}

/// The system's own window onto the photo library. The app sees only what's chosen in it, so it needs no access.
struct PhotosPicker: NSViewControllerRepresentable {
    let done: (PickedPhoto?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(done: done) }

    func makeNSViewController(context: Context) -> PHPickerViewController {
        var configuration = PHPickerConfiguration(photoLibrary: .shared())
        configuration.filter = .images
        configuration.selectionLimit = 1
        configuration.preferredAssetRepresentationMode = .current
        let picker = PHPickerViewController(configuration: configuration)
        picker.delegate = context.coordinator
        return picker
    }

    func updateNSViewController(_ picker: PHPickerViewController, context: Context) {}

    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        private let done: (PickedPhoto?) -> Void

        init(done: @escaping (PickedPhoto?) -> Void) { self.done = done }

        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) { done(results.first.flatMap(PickedPhoto.init)) }
    }
}

/// Copies of photos from Photos, which hands them over only for a moment.
actor PhotosCache {
    private let folder: URL
    private var isClean = false

    init(folder: URL) { self.folder = folder }

    func copy(_ photo: PickedPhoto) async throws -> URL {
        let files = FileManager.default
        // The last run's copies: each photo is copied again when it's opened again.
        if !isClean { try? files.removeItem(at: folder) }
        isClean = true
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = SHA256.hash(data: Data(photo.identifier.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
        let place = folder.appending(path: name).appendingPathExtension(photo.type.preferredFilenameExtension ?? "jpg")
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
            photo.provider.loadFileRepresentation(forTypeIdentifier: photo.type.identifier) { url, error in
                do {
                    guard let url else { throw error ?? CocoaError(.fileReadUnknown) }
                    try? FileManager.default.removeItem(at: place)
                    try FileManager.default.copyItem(at: url, to: place)
                    done.resume()
                } catch {
                    done.resume(throwing: error)
                }
            }
        }
        return place
    }
}
