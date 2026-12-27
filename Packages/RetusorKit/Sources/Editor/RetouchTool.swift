import CoreGraphics
import Edits
import Observation

/// What the Retouch tab does to the photo. Places are on the canvas, in the screen's own pixels.
@MainActor @Observable public final class RetouchTool {
    /// Kept from one photo to the next, and from one launch to the next.
    public struct Brush: Codable, Equatable, Sendable {
        public static let sizes = 4.0...200.0
        /// Across, in points of the screen: zoomed in, the same brush paints more finely.
        public var size = 25.0 { didSet { size = size.isFinite ? min(Self.sizes.upperBound, max(Self.sizes.lowerBound, size)) : oldValue } }
        /// 0…100.
        public var hardness = 75.0 { didSet { hardness = hardness.isFinite ? min(100, max(0, hardness)) : oldValue } }

        public init() {}
    }

    /// Where a stroke can be selected.
    public struct Mark: Identifiable, Equatable, Sendable {
        public let id: Int
        /// 1 for the one painted first.
        public let number: Int
        public let place: CGPoint
    }

    public private(set) var isOpen = false
    public var brush = Brush() { didSet { if brush != oldValue { keep(brush) } } }
    /// Told of every change of the brush, to remember it.
    @ObservationIgnored public var keep: (Brush) -> Void = { _ in }
    /// The screen's own pixels in a point.
    public var pixelsPerPoint = 2.0
    public var showsMarks = true { didSet { if !showsMarks { hand.selection = nil } } }
    /// The stroke that Delete deletes.
    public var selected: Int? { hand.selection.flatMap { id in strokes.contains { $0.id == id } ? id : nil } }
    /// The one whose mark is under the pointer.
    public var hovered: Int? { hand.hovered }
    public var isPainting: Bool { hand.press != nil }
    public var strokes: [RetouchStroke] { model.value(\.retouch).strokes }

    @ObservationIgnored private let model: EditorModel
    private var lastHand = Hand()

    /// What's being done, all of it to one photo: strokes of another one have the same numbers.
    private struct Hand {
        var visit = 0
        var press: Press?
        var selection: Int?
        var hovered: Int?
        /// Just painted. Its mark waits for the pointer to leave, as it would lie on what one wants to see.
        var fresh: Int?
        /// The last place a mark was clicked, on the canvas.
        var clicked: CGPoint?
        /// Where the last stroke ended, for one that goes on from there.
        var end: (id: Int, point: CGPoint)?
    }

    private var hand: Hand {
        get { lastHand.visit == model.visit ? lastHand : Hand(visit: model.visit) }
        set { lastHand = newValue }
    }

    private struct Press {
        /// In the photo's pixels.
        var points: [CGPoint]
        var diameter: Double
        let start: CGPoint
        var last: CGPoint
        /// Where a straight part began: how many points there were, and the place.
        var line: (count: Int, from: CGPoint)?
        var hasMoved = false
        /// The mark that was pressed. Let go of at once, it's selected; dragged, it's painted over.
        var mark: Int?
        var isStraight: Bool
        var reach: Double
    }

    public init(model: EditorModel) { self.model = model }

    // MARK: Opening

    public func open() { isOpen = true }

    public func close() {
        hand = Hand(visit: model.visit)
        isOpen = false
    }

    // MARK: On the canvas

    /// Whether the press was for the tool. `reach` is how near a mark counts as on it.
    public func press(at point: CGPoint, reach: Double, isStraight: Bool = false) -> Bool {
        guard isOpen, !model.isReadOnly, let transform = model.geometry else { return false }
        let radius = brush.size * pixelsPerPoint / 2, picture = model.viewport.place(transform.outputRect, canvas: model.canvasSize, output: transform.outputSize)
        let mark = mark(at: point, reach: reach)
        guard mark != nil || picture.insetBy(dx: -radius, dy: -radius).contains(point), !model.showsOriginal else { return false }
        // Where strong perspective shows nothing of the photo.
        guard let source = reached([inPhoto(point, transform)]).first else { return false }
        hand.press = Press(points: [source], diameter: diameter(at: point, transform), start: point, last: point, mark: mark, isStraight: isStraight, reach: reach)
        if mark == nil { hand.selection = nil }
        return true
    }

    /// `isStraight` draws a line from where it was first true, at any angle.
    public func drag(to point: CGPoint, isStraight: Bool = false) {
        guard var press = hand.press, let transform = model.geometry else { return }
        // A hand that clicks moves a little.
        if !press.hasMoved {
            guard hypot(point.x - press.start.x, point.y - press.start.y) > min(3, brush.size / 4) * pixelsPerPoint else { return }
            press.hasMoved = true
            hand.selection = nil
        }
        if isStraight {
            let line = press.line ?? (press.points.count, press.last)
            press.line = line
            press.points.removeSubrange(line.count...)
            press.points += reached(straight(from: line.from, to: point, transform))
        } else {
            press.line = nil
            press.points += reached([inPhoto(point, transform)])
        }
        press.last = point
        hand.press = press
    }

    public func release() {
        guard let press = hand.press else { return }
        hand.press = nil
        if let mark = press.mark, !press.hasMoved {
            // Clicked again in the same place, the one that lies under it has its turn.
            let isAgain = hand.clicked.map { hypot($0.x - press.start.x, $0.y - press.start.y) <= 3 * pixelsPerPoint } ?? false, all = near(press.start, press.reach)
            hand.selection = isAgain ? all.firstIndex { $0.id == hand.selection }.map { all[($0 + 1) % all.count].id } ?? mark : mark
            hand.clicked = press.start
            return
        }
        guard let transform = model.geometry else { return }
        var points = press.points
        // As in other apps: click, then click with Shift, for a line between the two.
        if press.isStraight, !press.hasMoved, let end = hand.end, strokes.contains(where: { $0.id == end.id }) {
            points = [end.point] + reached(straight(from: onCanvas(end.point, transform), to: press.start, transform))
        }
        // Half a point of the screen, which no one sees, and not much for a small brush.
        points = RetouchStroke.simplified(points, tolerance: max(0.3, press.diameter * min(0.04, 0.5 / brush.size)))
        let id = model.settings.retouch.nextID, stroke = RetouchStroke(id: id, points: points, diameter: press.diameter, hardness: brush.hardness)
        guard let last = stroke.points.last else { return }
        // What it does has to be seen.
        model.hiddenSections.remove(.retouch)
        model.change { $0.retouch.strokes.append(stroke) }
        (hand.fresh, hand.end) = (id, (id, last))
    }

    /// Takes back a stroke that isn't finished. False when there's none.
    @discardableResult public func cancelStroke() -> Bool {
        defer { hand.press = nil }
        return hand.press != nil
    }

    /// The pointer moved without painting. Nil when it left.
    public func hover(at point: CGPoint?, reach: Double) {
        if point == nil {
            hand.fresh = nil
        } else if let fresh = hand.fresh, let stroke = strokes.first(where: { $0.id == fresh }), let transform = model.geometry, let point {
            let away = stroke.points.map { onCanvas($0, transform) }.map { hypot($0.x - point.x, $0.y - point.y) }.min() ?? .infinity
            if away > stroke.diameter / 2 * scale(at: stroke.points[0], transform) + reach { hand.fresh = nil }
        }
        let new = point.flatMap { mark(at: $0, reach: reach) }
        if new != hovered { hand.hovered = new }
    }

    private func diameter(at point: CGPoint, _ transform: GeometryTransform) -> Double {
        let output = model.viewport.outputPoint(point, canvas: model.canvasSize, output: transform.outputSize)
        let diameter = brush.size * pixelsPerPoint / model.viewport.scale(canvas: model.canvasSize, output: transform.outputSize) * transform.photoPixels(at: output)
        return min(RetouchStroke.diameters.upperBound, max(RetouchStroke.diameters.lowerBound, diameter))
    }

    /// Pixels of the canvas for one of the photo's, there.
    private func scale(at source: CGPoint, _ transform: GeometryTransform) -> Double {
        model.viewport.scale(canvas: model.canvasSize, output: transform.outputSize) / max(1e-6, transform.photoPixels(at: transform.outputPoint(source)))
    }

    func inPhoto(_ point: CGPoint, _ transform: GeometryTransform) -> CGPoint {
        let source = transform.sourcePoint(model.viewport.outputPoint(point, canvas: model.canvasSize, output: transform.outputSize)), shift = shift(transform)
        return CGPoint(x: source.x - shift.width, y: source.y - shift.height)
    }

    /// Past the horizon of a strong perspective there's nothing of the photo's plane, and just before it places are farther away
    /// than a stroke can hold.
    private func reached(_ points: [CGPoint]) -> [CGPoint] { points.filter { abs($0.x) < 1e6 && abs($0.y) < 1e6 } }

    private func shift(_ transform: GeometryTransform) -> CGSize {
        model.viewport.scale(canvas: model.canvasSize, output: transform.outputSize) >= 1 ? transform.alignment : .zero
    }

    func onCanvas(_ point: CGPoint, _ transform: GeometryTransform) -> CGPoint {
        let shift = shift(transform), point = transform.outputPoint(CGPoint(x: point.x + shift.width, y: point.y + shift.height))
        return model.viewport.place(CGRect(origin: point, size: .zero), canvas: model.canvasSize, output: transform.outputSize).origin
    }

    /// What's straight on the canvas may be bent on the photo, by the lens.
    private func straight(from start: CGPoint, to end: CGPoint, _ transform: GeometryTransform) -> [CGPoint] {
        let steps = transform.distortionK == 0 ? 1 : max(1, Int((hypot(end.x - start.x, end.y - start.y) / 16).rounded(.up)))
        return (1...steps).map { step in
            let t = Double(step) / Double(steps)
            return inPhoto(CGPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t), transform)
        }
    }

    // MARK: Marks

    /// Of the strokes whose middle, or some other part when that's cut off, is in the picture.
    public var marks: [Mark] {
        guard isOpen, showsMarks, !isPainting || hand.press?.hasMoved == false, !model.showsOriginal, let transform = model.geometry else { return [] }
        return strokes.enumerated().compactMap { index, stroke in
            guard stroke.id != hand.fresh, let place = markPlace(stroke, transform) else { return nil }
            return Mark(id: stroke.id, number: index + 1, place: onCanvas(place, transform))
        }
    }

    /// Strokes that lie outside the crop. They're kept, for when it's changed.
    public var outside: Int {
        guard let transform = model.geometry else { return 0 }
        return strokes.count { markPlace($0, transform) == nil }
    }

    /// The visible point of a stroke that's nearest to its middle, measured along it.
    private func markPlace(_ stroke: RetouchStroke, _ transform: GeometryTransform) -> CGPoint? {
        let picture = transform.outputRect
        if stroke.points.count == 1 { return picture.contains(transform.outputPoint(stroke.points[0])) ? stroke.points[0] : nil }
        let parts = zip(stroke.points, stroke.points.dropFirst()).map { ($0, $1, hypot($1.x - $0.x, $1.y - $0.y)) }, length = parts.reduce(0) { $0 + $1.2 }
        var best: (away: Double, point: CGPoint)?, passed = 0.0
        let step = max(stroke.diameter / 2, length / 64)
        for (from, to, long) in parts {
            // The middle itself is among them.
            let inner = length / 2 - passed
            var places = Array(stride(from: 0, through: long, by: step)) + [long]
            if inner > 0, inner < long { places.append(inner) }
            for place in places {
                let away = abs(passed + place - length / 2)
                guard away < best?.away ?? .infinity else { continue }
                let t = long > 0 ? place / long : 0, point = CGPoint(x: from.x + (to.x - from.x) * t, y: from.y + (to.y - from.y) * t)
                if picture.contains(transform.outputPoint(point)) { best = (away, point) }
            }
            passed += long
        }
        return best?.point
    }

    /// The nearest one. Of two in the same place, the later.
    private func mark(at point: CGPoint, reach: Double) -> Int? { near(point, reach).first?.id }

    private func near(_ point: CGPoint, _ reach: Double) -> [Mark] {
        marks.reversed().map { ($0, hypot($0.place.x - point.x, $0.place.y - point.y)) }.filter { $0.1 <= reach }.sorted { $0.1 < $1.1 }.map(\.0)
    }

    public func select(_ id: Int?) {
        hand.selection = id
        guard let id, let stroke = strokes.first(where: { $0.id == id }), let transform = model.geometry, let place = markPlace(stroke, transform) else { return }
        model.viewport.reveal(transform.outputPoint(place), canvas: model.canvasSize, output: transform.outputSize)
    }

    /// To the stroke painted before or after the selected one, among those that are in the picture.
    public func step(by offset: Int) {
        showsMarks = true
        hand.fresh = nil
        let all = marks
        guard !all.isEmpty else { return }
        let from = all.firstIndex { $0.id == selected }
        select(all[from.map { ($0 + offset + all.count) % all.count } ?? (offset > 0 ? 0 : all.count - 1)].id)
    }

    public func deselect() { hand.selection = nil }

    public func delete(_ id: Int) {
        model.change { $0.retouch.strokes.removeAll { $0.id == id } }
        if hovered == id { hand.hovered = nil }
    }

    /// Whether there was one.
    @discardableResult public func deleteSelected() -> Bool {
        guard let selected, !model.isReadOnly else { return false }
        delete(selected)
        return true
    }

    // MARK: Drawing

    /// The brush at a point of the canvas: its edge, and what's inside of it restored whole. Round on the photo, it may be
    /// an oval here.
    public func outline(at point: CGPoint) -> (edge: [CGPoint], core: [CGPoint])? {
        guard isOpen, !model.isReadOnly, let transform = model.geometry else { return nil }
        let center = inPhoto(point, transform), radius = (hand.press?.diameter ?? diameter(at: point, transform)) / 2
        guard !reached([center]).isEmpty else { return nil }
        func ring(_ radius: Double) -> [CGPoint] {
            (0..<48).map { step in
                let angle = Double(step) / 48 * 2 * .pi
                return onCanvas(CGPoint(x: center.x + radius * cos(angle), y: center.y + radius * sin(angle)), transform)
            }
        }
        return (ring(radius), brush.hardness < 100 ? ring(radius * brush.hardness / 100) : [])
    }

    /// What's been painted and isn't restored yet: under the pointer, and on its way.
    public var washes: [CGPath] {
        guard !model.showsOriginal, let transform = model.geometry else { return [] }
        var all = strokes.filter { model.strokesInWork.contains($0.id) }.map { area($0.points, $0.diameter, transform) }
        if let press = hand.press, press.mark == nil || press.hasMoved { all.append(area(press.points, press.diameter, transform)) }
        return all
    }

    /// Around the stroke that's selected or pointed at.
    public var outlined: CGPath? {
        guard !model.showsOriginal, let transform = model.geometry, !isPainting, let id = hovered ?? selected, let stroke = strokes.first(where: { $0.id == id }) else { return nil }
        return area(stroke.points, stroke.diameter, transform).normalized(using: .winding)
    }

    /// Everything within half a brush of the points, as it lies on the canvas. To be filled by winding.
    func area(_ points: [CGPoint], _ diameter: Double, _ transform: GeometryTransform) -> CGPath {
        let line = CGMutablePath(), shape = CGMutablePath()
        line.move(to: points[0])
        if points.count == 1 { line.addLine(to: points[0]) }
        for (from, to) in zip(points, points.dropFirst()) {
            // Bent by the lens, a long part isn't straight here.
            let steps = transform.distortionK == 0 ? 1 : max(1, Int(hypot(to.x - from.x, to.y - from.y) / 100))
            for step in 1...steps { line.addLine(to: CGPoint(x: from.x + (to.x - from.x) * Double(step) / Double(steps), y: from.y + (to.y - from.y) * Double(step) / Double(steps))) }
        }
        let scale = scale(at: points[0], transform)
        let outline = line.copy(strokingWithWidth: diameter, lineCap: .round, lineJoin: .round, miterLimit: 1).flattened(threshold: 0.25 / max(1e-6, scale))
        outline.applyWithBlock { element in
            switch element.pointee.type {
            case .moveToPoint: shape.move(to: onCanvas(element.pointee.points[0], transform))
            case .addLineToPoint: shape.addLine(to: onCanvas(element.pointee.points[0], transform))
            case .closeSubpath: shape.closeSubpath()
            default: break
            }
        }
        return shape
    }
}

extension GeometryTransform {
    var outputRect: CGRect { CGRect(origin: .zero, size: outputSize.cgSize) }
}
