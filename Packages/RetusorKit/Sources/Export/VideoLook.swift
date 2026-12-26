import CoreImage
import Decode
import Edits
import Engine
import Foundation
import Metal
import os

/// Puts a photo's edits on the frames of its video, so that the two halves of a Live Photo look alike.
public final class VideoLook: @unchecked Sendable {
    /// New patterns of grain a second. A real film has one for each frame, but then the video's encoder leaves little of it.
    public static let grainRate = 15.0

    /// The finished still's.
    public let stillSize: PixelSize
    private let settings: EditSettings
    /// The photo's, before any crop.
    let sourceSize: PixelSize
    private let asShot: WhitePoint?
    private let seed: UInt32
    private let renderer: Renderer
    private let decoder: FrameDecoder
    private let device: MTLDevice
    private let queue: MTLCommandQueue

    /// `renderer` should be another than the open photo's, which would forget what it has worked out.
    public init(renderer: Renderer, device: MTLDevice, photo: DecodedPhoto, settings: EditSettings, seed: UInt32) throws {
        guard let queue = device.makeCommandQueue() else { throw EngineError.allocation }
        stillSize = renderer.outputSize(settings, source: photo.source)
        (self.settings, sourceSize, asShot, self.seed) = (settings.forVideo, photo.source.size, photo.source.asShot, seed)
        (self.renderer, decoder, self.device, self.queue) = (renderer, FrameDecoder(device: device), device, queue)
    }

    /// `scale` is the frame's size next to the photo's. The result is as much smaller than the finished still.
    public func render(_ frame: CIImage, seconds: Double, scale: Double) async throws -> CIImage {
        let part = shaped(frame), input = try decoder.source(part, asShot: asShot), size = renderer.outputSize(settings, source: input)
        var request = RenderRequest(settings: settings, region: CGRect(origin: .zero, size: size.cgSize), scale: 1)
        request.caching = .none
        request.detailScale = scale
        request.seed = seed ^ (UInt32(truncatingIfNeeded: Int(max(0, seconds) * Self.grainRate + 0.001)) &* 0x9E37_79B9)
        let rendered = try await renderer.render(request, source: input)
        // Core Image reads it when it likes, while the engine uses its textures again as soon as the frame is gone.
        let copy = try await copied(rendered, size)
        guard let picture = CIImage(mtlTexture: copy, options: [.colorSpace: CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020)!])?.oriented(.downMirrored) else { throw EngineError.allocation }
        return fitted(picture, to: CGSize(width: (Double(stillSize.width) * scale).rounded(.up), height: (Double(stillSize.height) * scale).rounded(.up)))
    }

    /// For Apple's block, which wants the answer at once. Waits on the calling thread, so never from a task or an actor: with
    /// all of Swift's own threads waiting, nothing would be left to do the work.
    public func blocking(_ frame: CIImage, seconds: Double, scale: Double) throws -> CIImage {
        let result = OSAllocatedUnfairLock<Result<CIImage, any Error>?>(uncheckedState: nil), done = DispatchSemaphore(value: 0)
        Task.detached(priority: .userInitiated) {
            let answer: Result<CIImage, any Error>
            do { answer = .success(try await self.render(frame, seconds: seconds, scale: scale)) } catch { answer = .failure(error) }
            result.withLockUnchecked { $0 = answer }
            done.signal()
        }
        done.wait()
        return try result.withLockUnchecked { $0! }.get()
    }

    /// The part of the frame with the photo's shape: a crop of the photo has to be the same part of the video.
    private func shaped(_ frame: CIImage) -> CIImage {
        let area = frame.extent, shape = Double(sourceSize.width) / Double(sourceSize.height), own = area.width / area.height
        guard area.width > 0, area.height > 0, abs(own / shape - 1) > 0.01 else { return frame }
        let width = own > shape ? (area.height * shape).rounded() : area.width, height = own > shape ? area.height : (area.width / shape).rounded()
        let part = CGRect(x: (area.midX - width / 2).rounded(), y: (area.midY - height / 2).rounded(), width: width, height: height)
        return frame.cropped(to: part).transformed(by: CGAffineTransform(translationX: -part.minX, y: -part.minY))
    }

    /// Exactly as large as asked for: what's left uncovered, the encoder fills with green.
    private func fitted(_ picture: CIImage, to size: CGSize) -> CIImage {
        let area = CGRect(origin: .zero, size: size)
        guard picture.extent != area else { return picture }
        return picture.transformed(by: CGAffineTransform(scaleX: size.width / picture.extent.width, y: size.height / picture.extent.height)).clampedToExtent().cropped(to: area)
    }

    private func copied(_ frame: RenderedFrame, _ size: PixelSize) async throws -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: size.width, height: size.height, mipmapped: false)
        descriptor.usage = [.shaderRead]
        descriptor.storageMode = .private
        guard let copy = device.makeTexture(descriptor: descriptor), let commands = queue.makeCommandBuffer(), let encoder = commands.makeBlitCommandEncoder() else { throw EngineError.allocation }
        encoder.copy(from: frame.texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(), sourceSize: MTLSize(width: size.width, height: size.height, depth: 1),
                     to: copy, destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin())
        encoder.endEncoding()
        commands.commit()
        await commands.completed()
        withExtendedLifetime(frame) {}
        if let error = commands.error { throw EngineError.failed(error.localizedDescription) }
        return copy
    }
}
