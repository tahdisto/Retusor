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
        writer.metadata = [item(.quickTimeMetadataContentIdentifier, identifier), item(.quickTimeMetadataLocationISO6709, "+47.0105+028.8638/")]
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.hevc, AVVideoWidthKey: size.width, AVVideoHeightKey: size.height,
            AVVideoColorPropertiesKey: [AVVideoColorPrimariesKey: AVVideoColorPrimaries_P3_D65, AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2, AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2]])
        let pictures = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: size.width, kCVPixelBufferHeightKey as String: size.height, kCVPixelBufferMetalCompatibilityKey as String: true])
        let sound = AVAssetWriterInput(mediaType: .audio, outputSettings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44100, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 64000])
        let specification: [String: Any] = [kCMMetadataFormatDescriptionMetadataSpecificationKey_Identifier as String: "mdta/com.apple.quicktime.still-image-time",
                                            kCMMetadataFormatDescriptionMetadataSpecificationKey_DataType as String: kCMMetadataBaseDataType_SInt8 as String]
        var description: CMFormatDescription?
        CMMetadataFormatDescriptionCreateWithMetadataSpecifications(allocator: nil, metadataType: kCMMetadataFormatType_Boxed, metadataSpecifications: [specification] as CFArray, formatDescriptionOut: &description)
        let moment = AVAssetWriterInput(mediaType: .metadata, outputSettings: nil, sourceFormatHint: description), moments = AVAssetWriterInputMetadataAdaptor(assetWriterInput: moment)
        for input in [video, sound, moment] { writer.add(input) }
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        writer.startSession(atSourceTime: .zero)
        let still = AVMutableMetadataItem()
        (still.key, still.keySpace, still.value, still.dataType) = ("com.apple.quicktime.still-image-time" as NSString, .quickTimeMetadata, 0 as NSNumber, kCMMetadataBaseDataType_SInt8 as String)
        moments.append(AVTimedMetadataGroup(items: [still], timeRange: CMTimeRange(start: CMTime(seconds: seconds / 2, preferredTimescale: 600), duration: CMTime(value: 1, timescale: 600))))
        moment.markAsFinished()

        let context = CIContext(), space = CGColorSpace(name: CGColorSpace.displayP3)!, width = Double(size.width), height = Double(size.height)
        let picture = CIImage(color: .white).cropped(to: CGRect(x: width * 0.65, y: height * 0.65, width: width * 0.1, height: height * 0.1))
            .composited(over: CIImage(color: CIColor(red: 0.5, green: 0.5, blue: 0.5, colorSpace: space)!).cropped(to: CGRect(x: 0, y: 0, width: width, height: height)))
        var written = 0, format = AudioStreamBasicDescription(mSampleRate: 44100, mFormatID: kAudioFormatLinearPCM, mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2, mChannelsPerFrame: 1, mBitsPerChannel: 16, mReserved: 0), kind: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(allocator: nil, asbd: &format, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &kind)
        // Whichever it asks for: the writer waits until it has as much of the one as of the other.
        var shown = 0, heard = 0
        while shown < frames || heard < frames {
            guard writer.status == .writing else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
            if shown < frames, video.isReadyForMoreMediaData {
                var buffer: CVPixelBuffer?
                CVPixelBufferPoolCreatePixelBuffer(nil, pictures.pixelBufferPool!, &buffer)
                context.render(picture, to: buffer!, bounds: CGRect(x: 0, y: 0, width: width, height: height), colorSpace: space)
                pictures.append(buffer!, withPresentationTime: CMTime(value: CMTimeValue(shown), timescale: 30))
                shown += 1
                if shown == frames { video.markAsFinished() }
            } else if heard < frames, sound.isReadyForMoreMediaData {
                let count = 1470
                var samples = (0..<count).map { Int16(4000 * sin(Double(written + $0) * 440 * 2 * .pi / 44100)) }, block: CMBlockBuffer?, piece: CMSampleBuffer?
                CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: count * 2, blockAllocator: nil, customBlockSource: nil, offsetToData: 0, dataLength: count * 2, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
                CMBlockBufferReplaceDataBytes(with: &samples, blockBuffer: block!, offsetIntoDestination: 0, dataLength: count * 2)
                CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block!, formatDescription: kind!, sampleCount: count, presentationTimeStamp: CMTime(value: CMTimeValue(written), timescale: 44100), packetDescriptions: nil, sampleBufferOut: &piece)
                sound.append(piece!)
                written += count
                heard += 1
                if heard == frames { sound.markAsFinished() }
            } else {
                try await Task.sleep(for: .milliseconds(1))
            }
        }
        await writer.finishWriting()
        if writer.status != .completed { throw writer.error ?? CocoaError(.fileWriteUnknown) }
    }
}
