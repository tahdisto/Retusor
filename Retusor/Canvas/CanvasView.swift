import AppKit
import Editor
import Edits
import Metal
import QuartzCore
import SwiftUI

/// Puts the engine's frames on screen and turns gestures into the viewport's moves.
final class CanvasView: NSView, CALayerDelegate {
    private let state: AppState
    private let model: EditorModel
    private let metal = CAMetalLayer()
    /// Shows the picture saved in the file until the first frame is ready.
    private let previewLayer = CALayer()
    private let queue: MTLCommandQueue?
    private let pipeline: MTLRenderPipelineState?
    /// How much of each side the toolbar and the panel lie over.
    var covered = EdgeInsets() { didSet { if covered != oldValue { resized() } } }
    /// Where the crop's frame is, for the pointer's shape.
    var cropFrame: CGRect? { didSet { if cropFrame != oldValue { window?.invalidateCursorRects(for: self) } } }
    /// Something is picked or drawn on the photo, which has a pointer of its own.
    var tool = false { didSet { if tool != oldValue { window?.invalidateCursorRects(for: self) } } }
    /// False while the grid is in its place: the canvas is then only a background.
    var isShown = true {
        didSet {
            guard isShown != oldValue else { return }
            if isShown { window?.makeFirstResponder(self) }
            Task { followHeadroom() }
        }
    }
    var isHDR = false {
        didSet {
            // Not in the middle of SwiftUI's own update: it may change what's drawn.
            if isHDR != oldValue { Task { followHeadroom() } }
        }
    }
    /// Looks at how bright the screen can go, while that matters: it changes with the screen's brightness, a moment after
    /// HDR appears, and nothing tells when.
    private var headroomWatch: Timer?
    private var isToolPressed = false
    /// The brush in hand, shown under the pointer.
    var brush: HeldBrush? { didSet { if (brush == nil) != (oldValue == nil) { window?.invalidateCursorRects(for: self) } } }
    /// Dark under light, to be seen on any photo, and what the brush restores whole.
    private let ring = (dark: CAShapeLayer(), light: CAShapeLayer(), core: CAShapeLayer())
    private var pointer: CGPoint?
    var isHandHeld = false { didSet { if isHandHeld != oldValue { window?.invalidateCursorRects(for: self) } } }

    init(state: AppState, model: EditorModel) {
        self.state = state
        self.model = model
        let device = MTLCreateSystemDefaultDevice()
        queue = device?.makeCommandQueue()
        let library = device?.makeDefaultLibrary(), descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library?.makeFunction(name: "canvas_vertex")
        descriptor.fragmentFunction = library?.makeFunction(name: "canvas_fragment")
        descriptor.colorAttachments[0].pixelFormat = .rgba16Float
        pipeline = try? device?.makeRenderPipelineState(descriptor: descriptor)
        super.init(frame: .zero)
        metal.device = device
        metal.pixelFormat = .rgba16Float
        metal.colorspace = CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020)
        metal.framebufferOnly = true
        metal.isOpaque = true
        // The engine has already fitted the light to what the screen can show.
        metal.toneMapMode = .never
        previewLayer.contentsGravity = .resizeAspect
        previewLayer.isHidden = true
        metal.addSublayer(previewLayer)
        for (layer, white, alpha, width) in [(ring.dark, 0.0, 0.6, 2.5), (ring.light, 1, 1, 1), (ring.core, 1, 0.6, 0.5)] {
            layer.fillColor = nil
            layer.strokeColor = CGColor(gray: white, alpha: alpha)
            layer.lineWidth = width
            layer.isHidden = true
            metal.addSublayer(layer)
        }
        metal.delegate = self
        wantsLayer = true
        layerContentsRedrawPolicy = .duringViewResize
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("Photo")
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func makeBackingLayer() -> CALayer { metal }
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    /// A click that only brings the window to the front doesn't paint.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { brush == nil }

    private var pixels: Double { Double(window?.backingScaleFactor ?? 2) }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        resized()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        resized()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let window { state.window = window }
        if isShown { window?.makeFirstResponder(self) }
        resized()
        followHeadroom()
    }

    private func resized() {
        guard window != nil else { return }
        metal.contentsScale = pixels
        let size = PixelSize(width: Int((bounds.width * pixels).rounded()), height: Int((bounds.height * pixels).rounded()))
        guard size.width > 0, size.height > 0 else { return }
        metal.drawableSize = size.cgSize
        (state.retouch.pixelsPerPoint, state.masks.pixelsPerPoint) = (pixels, pixels)
        needsDisplay = true
        // Not in the middle of SwiftUI's own layout.
        let covered = CanvasInsets(top: covered.top * pixels, left: covered.leading * pixels, bottom: covered.bottom * pixels, right: covered.trailing * pixels)
        Task {
            model.canvasSize = size
            model.viewport.covered = covered
        }
    }

    // MARK: HDR

    /// Asks the screen for as much brightness above white as the photo has, and tells the engine how much there is.
    func followHeadroom() {
        let isHDR = model.isShownInHDR && window != nil && isShown
        metal.preferredDynamicRange = isHDR ? .high : .standard
        metal.contentsHeadroom = isHDR ? min(Self.mostHeadroom, max(2, Double(model.photo?.source.headroom ?? 1))) : 1
        if isHDR, headroomWatch == nil {
            let watch = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.followHeadroom() } }
            RunLoop.main.add(watch, forMode: .common)
            headroomWatch = watch
        } else if !isHDR {
            headroomWatch?.invalidate()
            headroomWatch = nil
        }
        let peak = isHDR ? min(Self.mostHeadroom, max(1, Double(window?.screen?.maximumExtendedDynamicRangeColorComponentValue ?? 1))) : 1
        // Not for every flicker of it.
        if abs(peak / model.displayPeak - 1) > 0.02 || (peak == 1) != (model.displayPeak == 1) { model.displayPeak = peak }
    }

    /// Photos from phones have no more.
    private static let mostHeadroom = 8.0

    // MARK: Drawing

    /// Once per pass of the screen, however many changes there were.
    func display(_ layer: CALayer) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        previewLayer.frame = CGRect(x: covered.leading, y: covered.top, width: max(0, bounds.width - covered.leading - covered.trailing),
                                    height: max(0, bounds.height - covered.top - covered.bottom))
        let picture: Any? = model.preview ?? model.thumbnail?.surface
        previewLayer.isHidden = !isShown || model.frame != nil || picture == nil
        previewLayer.contents = previewLayer.isHidden ? nil : picture
        CATransaction.commit()
        guard let pipeline, metal.drawableSize.width > 0, let commands = queue?.makeCommandBuffer(), let drawable = metal.nextDrawable() else { return }

        var background = SIMD4<Float>(0, 0, 0, 1), clear = SIMD4<Float>.zero
        effectiveAppearance.performAsCurrentDrawingAppearance {
            func light(_ color: NSColor) -> Float {
                let gray = Double(color.usingColorSpace(.sRGB)?.redComponent ?? 0)
                return Float(gray <= 0.04045 ? gray / 12.92 : pow((gray + 0.055) / 1.055, 2.4))
            }
            let canvas = light(Appearance.canvas)
            background = SIMD4(canvas, canvas, canvas, 1)
            // Not while cropping, when the corners beside a turned photo are clear too.
            if model.photo?.source.hasAlpha == true, !model.showsWholeFrame { clear = SIMD4(light(Appearance.clear.0), light(Appearance.clear.1), Float(8 * pixels), 0) }
        }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColor(red: Double(background.x), green: Double(background.y), blue: Double(background.z), alpha: 1)
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return }
        if isShown, let frame = model.frame {
            let canvas = PixelSize(width: drawable.texture.width, height: drawable.texture.height), output = model.framePictureSize
            let place = model.viewport.place(frame.region, canvas: canvas, output: output), size = canvas.cgSize
            var edges = SIMD4<Float>(Float(place.minX / size.width * 2 - 1), Float(1 - place.minY / size.height * 2),
                                     Float(place.maxX / size.width * 2 - 1), Float(1 - place.maxY / size.height * 2))
            // Enlarged a lot, pixels are what one wants to see.
            var isSmooth = model.viewport.scale(canvas: canvas, output: output) <= 2 || frame.scale < 1
            encoder.setRenderPipelineState(pipeline)
            encoder.setVertexBytes(&edges, length: 16, index: 0)
            encoder.setFragmentBytes(&background, length: 16, index: 0)
            encoder.setFragmentBytes(&isSmooth, length: 1, index: 1)
            encoder.setFragmentBytes(&clear, length: 16, index: 2)
            encoder.setFragmentTexture(frame.texture, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            // Its texture goes back to the engine once nobody holds the frame.
            commands.addCompletedHandler { _ in withExtendedLifetime(frame) {} }
        }
        encoder.endEncoding()
        if inLiveResize {
            // Together with the window's new size, or the photo would wobble.
            metal.presentsWithTransaction = true
            commands.commit()
            commands.waitUntilScheduled()
            drawable.present()
        } else {
            metal.presentsWithTransaction = false
            commands.present(drawable)
            commands.commit()
        }
    }

    // MARK: Gestures

    /// In the screen's own pixels, from the top left.
    private func place(_ event: NSEvent) -> CGPoint {
        let point = convert(event.locationInWindow, from: nil)
        return CGPoint(x: point.x * pixels, y: point.y * pixels)
    }

    private func magnify(by factor: Double, at point: CGPoint) {
        model.viewport.magnify(by: factor, at: point, canvas: model.canvasSize, output: model.pictureSize)
    }

    private func pan(by width: Double, _ height: Double) {
        model.viewport.pan(by: CGSize(width: width * pixels, height: height * pixels), canvas: model.canvasSize, output: model.pictureSize)
    }

    override func magnify(with event: NSEvent) { if !state.isPainting { magnify(by: 1 + event.magnification, at: place(event)) } }

    override func smartMagnify(with event: NSEvent) { toggleZoom(at: place(event)) }

    override func scrollWheel(with event: NSEvent) {
        // The photo stays put under a stroke.
        if state.isPainting { return }
        if event.hasPreciseScrollingDeltas, event.modifierFlags.isDisjoint(with: [.command, .option]) {
            pan(by: event.scrollingDeltaX, event.scrollingDeltaY)
        } else {
            // A wheel turns in steps, a trackpad glides.
            magnify(by: exp(event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 0.01 : 0.12)), at: place(event))
        }
    }

    private func toggleZoom(at point: CGPoint) {
        if model.viewport.zoom == .fit {
            magnify(by: 1 / model.viewport.scale(canvas: model.canvasSize, output: model.pictureSize), at: point)
        } else {
            model.viewport.showAll()
        }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        isToolPressed = !isHandHeld && state.press(at: place(event), reach: reach * pixels, shift: event.modifierFlags.contains(.shift), option: event.modifierFlags.contains(.option))
        if isToolPressed { return }
        if event.clickCount == 2 { toggleZoom(at: place(event)) }
    }

    override func mouseDragged(with event: NSEvent) {
        if isToolPressed {
            state.drag(to: place(event), shift: event.modifierFlags.contains(.shift), option: event.modifierFlags.contains(.option))
            follow(event)
        } else {
            pan(by: event.deltaX, event.deltaY)
        }
    }

    override func mouseUp(with event: NSEvent) {
        if isToolPressed { state.release() }
        isToolPressed = false
        follow(event)
    }

    // MARK: The brush

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas where area.owner === self { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseMoved(with event: NSEvent) { follow(event) }
    override func mouseEntered(with event: NSEvent) { follow(event) }
    override func mouseExited(with event: NSEvent) {
        guard !isToolPressed else { return }
        pointer = nil
        state.hover(at: nil, reach: 0)
        followPointer()
    }

    private func follow(_ event: NSEvent) {
        guard brush != nil else { return }
        // The panel and the zoom control lie over the canvas, and the pointer is theirs there.
        let isHere = isToolPressed || window?.contentView?.superview?.hitTest(event.locationInWindow) === self
        pointer = isHere ? place(event) : nil
        if !isToolPressed { state.hover(at: pointer, reach: reach * pixels) }
        followPointer()
    }

    /// Also when the brush or the photo under it has changed.
    func followPointer() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let outline = brush == nil || isHandHeld ? nil : pointer.flatMap { state.brushOutline(at: $0) }
        for layer in [ring.dark, ring.light, ring.core] { layer.isHidden = outline == nil }
        guard let outline else { return }
        func path(_ points: [CGPoint]) -> CGPath {
            let path = CGMutablePath()
            path.addLines(between: points.map { CGPoint(x: $0.x / pixels, y: $0.y / pixels) })
            if !points.isEmpty { path.closeSubpath() }
            return path
        }
        ring.dark.path = path(outline.edge)
        ring.light.path = ring.dark.path
        ring.core.path = path(outline.core)
        // Dashed for the eraser, also for the one that's in hand only as long as Option is.
        let isErasing = if case .mask = brush { state.masks.erases(swapsBrush: NSEvent.modifierFlags.contains(.option)) } else { false }
        ring.light.lineDashPattern = isErasing ? [4, 3] : nil
    }

    override func flagsChanged(with event: NSEvent) {
        super.flagsChanged(with: event)
        followPointer()
    }

    /// The middle of the brush, for the system to draw: never late, and never lost.
    private static let dot = NSCursor(image: NSImage(size: CGSize(width: 7, height: 7), flipped: false) { rect in
        NSColor(white: 0, alpha: 0.6).setFill()
        NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1)).fill()
        NSColor.white.setFill()
        NSBezierPath(ovalIn: rect.insetBy(dx: 2, dy: 2)).fill()
        return true
    }, hotSpot: CGPoint(x: 3.5, y: 3.5))

    override func resetCursorRects() {
        // Only where nothing lies over the canvas.
        let free = CGRect(x: covered.leading, y: covered.top, width: max(0, bounds.width - covered.leading - covered.trailing), height: max(0, bounds.height - covered.top - covered.bottom))
        if isHandHeld {
            addCursorRect(bounds, cursor: .openHand)
        } else if brush != nil {
            addCursorRect(free, cursor: Self.dot)
        } else if state.picksWhite || (state.tab == .crop && state.crop.drawsGuides) {
            addCursorRect(bounds, cursor: .crosshair)
        } else if let cropFrame {
            addCropCursors(CGRect(x: cropFrame.minX / pixels, y: cropFrame.minY / pixels, width: cropFrame.width / pixels, height: cropFrame.height / pixels))
        }
    }

    /// How near a handle counts as on it.
    private static let reach = 12.0
    /// The same for a stroke's mark. Small, as beside it one paints.
    private static let markReach = 8.0
    private var reach: Double { if case .retouch = brush { Self.markReach } else { Self.reach } }

    private func addCropCursors(_ frame: CGRect) {
        let across = min(Self.reach, frame.width / 4), down = min(Self.reach, frame.height / 4)
        let columns = [(frame.minX - Self.reach, frame.minX + across), (frame.minX + across, frame.maxX - across), (frame.maxX - across, frame.maxX + Self.reach)]
        let rows = [(frame.minY - Self.reach, frame.minY + down), (frame.minY + down, frame.maxY - down), (frame.maxY - down, frame.maxY + Self.reach)]
        let positions: [[NSCursor.FrameResizePosition?]] = [[.topLeft, .top, .topRight], [.left, nil, .right], [.bottomLeft, .bottom, .bottomRight]]
        for (row, positions) in zip(rows, positions) {
            for (column, position) in zip(columns, positions) {
                addCursorRect(CGRect(x: column.0, y: row.0, width: column.1 - column.0, height: row.1 - row.0).intersection(bounds),
                              cursor: position.map { .frameResize(position: $0, directions: .all) } ?? .openHand)
            }
        }
    }
}
