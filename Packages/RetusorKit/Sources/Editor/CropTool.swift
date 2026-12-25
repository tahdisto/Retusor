import CoreGraphics
import Edits
import Foundation
import Observation

/// What the Crop tab does to the photo. Places are on the canvas, in the screen's own pixels.
@MainActor @Observable public final class CropTool {
    public struct Line: Equatable, Sendable {
        public var start, end: CGPoint
    }

    public private(set) var isOpen = false
    /// A drag draws a line along something that should stand upright or lie level, instead of moving the crop.
    public var drawsGuides = false
    /// The line being drawn.
    public private(set) var newGuide: Line?
    /// While the crop's frame is dragged.
    public var isDragging: Bool { press != nil }

    @ObservationIgnored private let model: EditorModel
    @ObservationIgnored private var before: (photo: URL?, geometry: GeometrySettings) = (nil, GeometrySettings())
    private var press: (handle: CropHandle, start: CGPoint, crop: CGRect, setting: CGRect?)?

    public init(model: EditorModel) { self.model = model }

    // MARK: Opening

    public func open() {
        guard !isOpen, model.phase == .ready else { return }
        isOpen = true
        before = (model.url, model.settings.geometry)
        model.showsWholeFrame = true
    }

    public func close() {
        release()
        isOpen = false
        drawsGuides = false
        model.showsWholeFrame = false
    }

    /// Closes, with the geometry back as it was. What was changed on other tabs stays.
    public func cancel() {
        guard isOpen else { return }
        let before = before
        close()
        // Another photo may have come meanwhile.
        if before.photo == model.url { model.change { $0.geometry = before.geometry } }
    }

    // MARK: On the canvas

    /// The crop's frame.
    public var frame: CGRect? {
        guard let transform = model.geometry else { return nil }
        return model.viewport.place(transform.crop, canvas: model.canvasSize, output: transform.frame)
    }

    public var guides: [Line] {
        guard let transform = model.geometry else { return [] }
        return model.settings.geometry.guides.map {
            Line(start: onCanvas(transform.outputPoint(ofGuide: $0.start), transform), end: onCanvas(transform.outputPoint(ofGuide: $0.end), transform))
        }
    }

    /// From the finished picture's pixels.
    private func onCanvas(_ point: CGPoint, _ transform: GeometryTransform) -> CGPoint {
        model.viewport.place(CGRect(x: point.x + transform.crop.minX, y: point.y + transform.crop.minY, width: 0, height: 0),
                             canvas: model.canvasSize, output: transform.frame).origin
    }

    private func inFrame(_ point: CGPoint, _ transform: GeometryTransform) -> CGPoint {
        model.viewport.outputPoint(point, canvas: model.canvasSize, output: transform.frame)
    }

    /// The part of the crop's frame under a point. Corners win over edges, and edges over the inside.
    public func handle(at point: CGPoint, reach: Double) -> CropHandle? {
        guard let frame, frame.insetBy(dx: -reach, dy: -reach).contains(point) else { return nil }
        // Small frames keep room inside to be moved by.
        let across = min(reach, frame.width / 4), down = min(reach, frame.height / 4)
        let x = point.x < frame.minX + across ? -1.0 : point.x > frame.maxX - across ? 1 : 0
        let y = point.y < frame.minY + down ? -1.0 : point.y > frame.maxY - down ? 1 : 0
        return CropHandle.allCases.first { $0.pull == (x, y) }
    }

    /// Whether the press was for the tool.
    public func press(at point: CGPoint, reach: Double) -> Bool {
        guard isOpen, !model.isReadOnly, let transform = model.geometry else { return false }
        if drawsGuides {
            if model.settings.geometry.guides.count < GeometrySettings.maximumGuides { newGuide = Line(start: point, end: point) }
            return true
        }
        guard let handle = handle(at: point, reach: reach) else { return false }
        press = (handle, inFrame(point, transform), transform.crop, model.settings.geometry.crop)
        model.beginDrag()
        return true
    }

    /// `symmetric` keeps the crop's center in place, `keepsShape` its shape, whatever the aspect ratio is set to.
    public func drag(to point: CGPoint, symmetric: Bool = false, keepsShape: Bool = false) {
        newGuide?.end = point
        guard let press, let transform = model.geometry else { return }
        let shape = model.settings.geometry.aspect.shape(of: transform.frame) ?? (keepsShape ? press.crop.width / press.crop.height : nil)
        let crop = CropInteraction(crop: press.crop, handle: press.handle, start: press.start, aspect: shape, transform: transform)
            .dragged(to: inFrame(point, transform), symmetric: symmetric)
        // Back where it was, or with no room to move, it isn't an edit.
        let isBack = zip([crop.minX, crop.minY, crop.maxX, crop.maxY], [press.crop.minX, press.crop.minY, press.crop.maxX, press.crop.maxY]).allSatisfy { abs($0 - $1) < 0.05 }
        model.change { if isBack { $0.geometry.crop = press.setting } else { $0.geometry.setCrop(crop, frame: transform.frame) } }
    }

    public func release() {
        if press != nil {
            press = nil
            model.endDrag()
        }
        guard let line = newGuide else { return }
        newGuide = nil
        guard let transform = model.geometry else { return }
        func kept(_ point: CGPoint) -> CGPoint {
            let point = inFrame(point, transform)
            return transform.guidePoint(CGPoint(x: point.x - transform.crop.minX, y: point.y - transform.crop.minY))
        }
        let guide = PerspectiveGuide(start: kept(line.start), end: kept(line.end))
        guard guide.isLongEnough else { return }
        model.change { settings in
            settings.geometry.guides.append(guide)
            settings.geometry.followGuides(frame: transform.frame)
        }
    }

    // MARK: In the panel

    public func choose(_ aspect: CropAspect) {
        guard let transform = model.geometry else { return }
        model.change { settings in
            // Free starts from the crop that's there, which a ratio alone doesn't save.
            if aspect == .free, settings.geometry.crop == nil, transform.crop.width < Double(transform.frame.width) - 1 || transform.crop.height < Double(transform.frame.height) - 1 {
                settings.geometry.setCrop(transform.crop, frame: transform.frame)
            }
            settings.geometry.aspect = aspect
            if let shape = aspect.shape(of: transform.frame) { settings.geometry.reshapeCrop(transform.crop, to: shape, frame: transform.frame) }
        }
    }

    /// Makes a wide crop tall, and the other way round.
    public func swapSides() {
        guard let transform = model.geometry else { return }
        switch model.settings.geometry.aspect {
        case .ratio(let width, let height): choose(.ratio(width: height, height: width))
        case .original: choose(.ratio(width: Double(transform.frame.height), height: Double(transform.frame.width)))
        case .free: model.change { $0.geometry.reshapeCrop(transform.crop, to: transform.crop.height / transform.crop.width, frame: transform.frame, always: true) }
        }
    }

    public func turn(clockwise: Bool) { model.change { $0.geometry.turn(clockwise: clockwise) } }
    public func flip(horizontally: Bool) { model.change { $0.geometry.flip(horizontally: horizontally) } }

    public func removeGuides() {
        guard let transform = model.geometry else { return }
        model.change { settings in
            settings.geometry.guides = []
            settings.geometry.followGuides(frame: transform.frame)
        }
    }
}
