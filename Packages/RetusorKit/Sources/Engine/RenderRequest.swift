import CoreGraphics
import Edits
import Metal

/// The steps from the decoded photo to the finished picture, in order.
public enum Stage: Int, CaseIterable, Sendable {
    case denoise, geometry, tone, effects, develop, finish
}

/// Something drawn over the picture to help with editing. Never exported.
public enum Overlay: Hashable, Sendable {
    case clipping(highlights: Bool, shadows: Bool)
    case sharpenMask
}

public struct RenderRequest: Sendable {
    public var settings: EditSettings
    /// Pixels of the finished full-size picture, from its top left.
    public var region: CGRect
    /// Rendered pixels for each pixel of the finished picture, above 0 and up to 1.
    public var scale: Double
    public var overlay: Overlay?
    /// How many times brighter than white the picture may get when it's in HDR: as much as the screen or the file can.
    public var peak = 1.0
    /// Shows everything the crop cuts off, with clear corners. The region is in frame pixels then.
    public var showsWholeFrame = false
    /// Off for work that shouldn't push out what the screen needs, such as export tiles.
    public var caches = true

    public init(settings: EditSettings, region: CGRect, scale: Double, overlay: Overlay? = nil) {
        self.settings = settings
        self.region = region
        self.scale = scale
        self.overlay = overlay
    }
}

public struct RenderedFrame: @unchecked Sendable {
    /// Linear Rec.2020, alpha not multiplied in. Reused once the frame is gone, so hold on to the frame, not to this.
    public var texture: MTLTexture { image.color.texture }
    /// What was asked for, moved onto whole rendered pixels.
    public let region: CGRect
    public let scale: Double
    /// The brightest it can be. 1 is white; an HDR picture goes past it.
    public let peak: Double
    public let milliseconds: Double
    /// The stages that ran; the rest came from the cache or had nothing to do.
    public let computed: [Stage]
    let image: StageImage
}
