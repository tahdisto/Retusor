import CoreGraphics
import Edits
import Metal

/// The steps from the decoded photo to the finished picture, in order.
public enum Stage: Int, CaseIterable, Sendable {
    case denoise, geometry, look
    /// Exposing a film, developing it and printing it.
    case light, develop, print
    case finish
}

/// Something drawn over the picture to help with editing. Never exported.
public enum Overlay: Hashable, Sendable {
    case clipping(highlights: Bool, shadows: Bool)
    case sharpenMask
    /// Where the mask with this id is.
    case mask(Int)
}

/// Which earlier results a render may start from, and whose place its own take.
public enum Caching: Sendable {
    case screen
    /// The small copy of the whole photo that's counted when only a part is on screen.
    case histogram
    /// For work that shouldn't push out what the screen needs, such as export tiles.
    case none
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
    /// As bright as HDR gets, in files too: photos from phones have no more. What the photo holds is judged by this, and not by what
    /// the screen can show at the moment.
    public static let brightest = 8.0
    /// Shows everything the crop cuts off, with clear corners. The region is in frame pixels then.
    public var showsWholeFrame = false
    /// Of what's rendered next to the photo it looks like, for a frame of its video: some blurs are given in the photo's
    /// own pixels, and would be too broad on a smaller picture.
    public var detailScale = 1.0
    /// Which crystals develop. Each photo has its own number, so its grain is always the same.
    public var seed: UInt32 = 0
    public var caching = Caching.screen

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
    /// Whether some of it may be clear.
    public let hasAlpha: Bool
    public let milliseconds: Double
    /// The stages that ran; the rest came from the cache or had nothing to do.
    public let computed: [Stage]
    let image: StageImage
}
