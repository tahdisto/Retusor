import AVFoundation
import CoreImage
import Foundation

/// The finished video of a Live Photo, made without Apple Photos: for a new photo, when it can't be saved to the old one.
public enum LivePhotoFile {
    /// `video` is as it was taken. Sound, place and the moment of the still are kept.
    public static func write(video: URL, look: VideoLook, identifier: String, to url: URL, progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws {
        let asset = AVURLAsset(url: video), length = try await asset.load(.duration).seconds
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw CocoaError(.fileReadCorruptFile) }
        let (size, turn) = try await track.load(.naturalSize, .preferredTransform), upright = CGRect(origin: .zero, size: size).applying(turn).size
        // The still's shape decides what's kept of the video, as in Apple's own way.
        let shape = Double(look.sourceSize.width) / Double(look.sourceSize.height), width = min(upright.width, upright.height * shape), scale = width / Double(look.sourceSize.width)
        let filtered = try await AVVideoComposition(applyingFiltersTo: asset) { frame in
            let seconds = frame.compositionTime.seconds
            progress(length > 0 ? min(1, max(0, seconds / length)) : 0)
            return AVCIImageFilteringResult(resultImage: try await look.render(frame.sourceImage, seconds: seconds, scale: scale))
        }
        var composition = AVVideoComposition.Configuration()
        (composition.instructions, composition.customVideoCompositorClass) = (filtered.instructions, filtered.customVideoCompositorClass)
        (composition.frameDuration, composition.sourceTrackIDForFrameTiming) = (filtered.frameDuration, filtered.sourceTrackIDForFrameTiming)
        // Encoders take only even sides.
        composition.renderSize = CGSize(width: (Double(look.stillSize.width) * scale / 2).rounded(.down) * 2, height: (Double(look.stillSize.height) * scale / 2).rounded(.down) * 2)
        composition.colorPrimaries = AVVideoColorPrimaries_P3_D65
        composition.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
        composition.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetHEVCHighestQuality) else { throw CocoaError(.fileWriteUnknown) }
        session.videoComposition = AVVideoComposition(configuration: composition)
        let mark = AVMutableMetadataItem()
        mark.identifier = .quickTimeMetadataContentIdentifier
        mark.value = identifier as NSString
        mark.dataType = kCMMetadataBaseDataType_UTF8 as String
        session.metadata = try await asset.load(.metadata).filter { $0.identifier != .quickTimeMetadataContentIdentifier } + [mark]
        try? FileManager.default.removeItem(at: url)
        try await session.export(to: url, as: .mov)
        progress(1)
    }
}
