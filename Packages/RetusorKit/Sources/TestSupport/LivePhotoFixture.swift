import AVFoundation
import CoreImage
import Edits
import Foundation

extension FixtureFiles {
    /// A second of video with sound, a place, and the track that says when the still was taken: gray, with a white lamp at
    /// (0.7, 0.3) of its sides from the top left.
    public static func liveVideo(at url: URL, size: PixelSize = PixelSize(width: 480, height: 360), frames: Int = 30, identifier: String = UUID().uuidString) async throws {
        func item(_ identifier: AVMetadataIdentifier, _ value: String) -> AVMetadataItem {
            let item = AVMutableMetadataItem()
            (item.identifier, item.value, item.dataType) = (identifier, value as NSString, kCMMetadataBaseDataType_UTF8 as String)
            return item
        }
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov), seconds = Double(frames) / 30
        writer.metadata = [item(.quickTimeMetadataContentIdentifier, identifier), item(.quickTimeMetadataLocationISO6709, "+64.1466-021.9426/")]
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.hevc, AVVideoWidthKey: size.width, AVVideoHeightKey: size.height,
            AVVideoColorPropertiesKey: [AVVideoColorPrimariesKey: AVVideoColorPrimaries_P3_D65, AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2, AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2]])
        let pictures = writer.inputPixelBufferReceiver(for: video, pixelBufferAttributes: CVPixelBufferCreationAttributes(pixelFormatType: .init(rawValue: kCVPixelFormatType_32BGRA),
            size: CVImageSize(width: size.width, height: size.height), compatibility: .metalTexture))
        let sound = AVAssetWriterInput(mediaType: .audio, outputSettings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44100, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 64000])
        let specification: [String: Any] = [kCMMetadataFormatDescriptionMetadataSpecificationKey_Identifier as String: "mdta/com.apple.quicktime.still-image-time",
                                            kCMMetadataFormatDescriptionMetadataSpecificationKey_DataType as String: kCMMetadataBaseDataType_SInt8 as String]
        var description: CMFormatDescription?
        CMMetadataFormatDescriptionCreateWithMetadataSpecifications(allocator: nil, metadataType: kCMMetadataFormatType_Boxed, metadataSpecifications: [specification] as CFArray, formatDescriptionOut: &description)
        let moment = AVAssetWriterInput(mediaType: .metadata, outputSettings: nil, sourceFormatHint: description)
        let sounds = writer.inputReceiver(for: sound), moments = writer.inputMetadataReceiver(for: moment)
        try writer.start()
        writer.startSession(atSourceTime: .zero)
        let still = AVMutableMetadataItem()
        (still.key, still.keySpace, still.value, still.dataType) = ("com.apple.quicktime.still-image-time" as NSString, .quickTimeMetadata, 0 as NSNumber, kCMMetadataBaseDataType_SInt8 as String)
        try await moments.append(AVTimedMetadataGroup(items: [still], timeRange: CMTimeRange(start: CMTime(seconds: seconds / 2, preferredTimescale: 600), duration: CMTime(value: 1, timescale: 600))))
        moments.finish()

        let context = CIContext(), space = CGColorSpace(name: CGColorSpace.displayP3)!, width = Double(size.width), height = Double(size.height)
        let picture = CIImage(color: .white).cropped(to: CGRect(x: width * 0.65, y: height * 0.65, width: width * 0.1, height: height * 0.1))
            .composited(over: CIImage(color: CIColor(red: 0.5, green: 0.5, blue: 0.5, colorSpace: space)!).cropped(to: CGRect(x: 0, y: 0, width: width, height: height)))
        var format = AudioStreamBasicDescription(mSampleRate: 44100, mFormatID: kAudioFormatLinearPCM, mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2, mChannelsPerFrame: 1, mBitsPerChannel: 16, mReserved: 0), kind: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(allocator: nil, asbd: &format, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &kind)
        // Whichever it takes: the writer waits until it has as much of the one as of the other.
        var shown = 0, heard = 0
        while shown < frames || heard < frames {
            var took = false
            if shown < frames {
                let buffer = try pictures.pixelBufferPool!.makeMutablePixelBuffer()
                buffer.withUnsafeBuffer { context.render(picture, to: $0, bounds: CGRect(x: 0, y: 0, width: width, height: height), colorSpace: space) }
                if try pictures.appendImmediately(CVReadOnlyPixelBuffer(buffer), with: CMTime(value: CMTimeValue(shown), timescale: 30)) {
                    (shown, took) = (shown + 1, true)
                    if shown == frames { pictures.finish() }
                }
            }
            if heard < frames {
                let count = 1470, written = heard * count
                let samples = (0..<count).map { Int16(4000 * sin(Double(written + $0) * 440 * 2 * .pi / 44100)) }
                let piece = CMReadySampleBuffer(audioDataBuffer: CMReadOnlyDataBlockBuffer(samples.withUnsafeBytes { Data($0) }), formatDescription: kind!, sampleCount: count,
                                                presentationTimeStamp: CMTime(value: CMTimeValue(written), timescale: 44100))
                if try sounds.appendImmediately(CMReadySampleBuffer(piece)) {
                    (heard, took) = (heard + 1, true)
                    if heard == frames { sounds.finish() }
                }
            }
            if !took { try await Task.sleep(for: .milliseconds(1)) }
        }
        await writer.finishWriting()
        if writer.status != .completed { throw writer.error ?? CocoaError(.fileWriteUnknown) }
    }
}
