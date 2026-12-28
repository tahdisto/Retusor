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
        var path: BrushPath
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
        guard isOpen, !model.isReadOnly, let places = model.places else { return false }
        let radius = brush.size * pixelsPerPoint / 2, mark = mark(at: point, reach: reach)
        guard mark != nil || places.picture.insetBy(dx: -radius, dy: -radius).contains(point), !model.showsOriginal else { return false }
        guard let path = BrushPath(at: point, size: brush.size, pixelsPerPoint: pixelsPerPoint, diameters: RetouchStroke.diameters, places) else { return false }
        hand.press = Press(path: path, mark: mark, isStraight: isStraight, reach: reach)
        if mark == nil { hand.selection = nil }
        return true
    }

    public func drag(to point: CGPoint, isStraight: Bool = false) {
        guard var press = hand.press, let places = model.places else { return }
        let isFirst = !press.path.hasMoved
        guard press.path.drag(to: point, isStraight: isStraight, places) else { return }
        if isFirst { hand.selection = nil }
        hand.press = press
    }

    public func release() {
        guard let press = hand.press else { return }
        hand.press = nil
        let path = press.path
        if let mark = press.mark, !path.hasMoved {
            // Clicked again in the same place, the one that lies under it has its turn.
            let isAgain = hand.clicked.map { hypot($0.x - path.start.x, $0.y - path.start.y) <= 3 * pixelsPerPoint } ?? false, all = near(path.start, press.reach)
            hand.selection = isAgain ? all.firstIndex { $0.id == hand.selection }.map { all[($0 + 1) % all.count].id } ?? mark : mark
            hand.clicked = path.start
            return
        }
        guard let places = model.places else { return }
        var points = path.points
        if press.isStraight, !path.hasMoved, let end = hand.end, strokes.contains(where: { $0.id == end.id }) { points = path.line(from: end.point, places) }
        let id = model.settings.retouch.nextID, stroke = RetouchStroke(id: id, points: path.simplified(points), diameter: path.diameter, hardness: brush.hardness)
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
        } else if let fresh = hand.fresh, let stroke = strokes.first(where: { $0.id == fresh }), let places = model.places, let point {
            let away = stroke.points.map { places.onCanvas($0) }.map { hypot($0.x - point.x, $0.y - point.y) }.min() ?? .infinity
            if away > stroke.diameter / 2 * places.scale(at: stroke.points[0]) + reach { hand.fresh = nil }
        }
        let new = point.flatMap { mark(at: $0, reach: reach) }
        if new != hovered { hand.hovered = new }
    }

    // MARK: Marks

    /// Of the strokes whose middle, or some other part when that's cut off, is in the picture.
    public var marks: [Mark] {
        guard isOpen, showsMarks, !isPainting || hand.press?.path.hasMoved == false, !model.showsOriginal, let places = model.places else { return [] }
        return strokes.enumerated().compactMap { index, stroke in
            guard stroke.id != hand.fresh, let place = markPlace(stroke, places.transform) else { return nil }
            return Mark(id: stroke.id, number: index + 1, place: places.onCanvas(place))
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

    /// The brush at a point of the canvas: its edge, and what's inside of it restored whole.
    public func outline(at point: CGPoint) -> (edge: [CGPoint], core: [CGPoint])? {
        guard isOpen, !model.isReadOnly, let places = model.places else { return nil }
        return places.outline(at: point, diameter: hand.press?.path.diameter ?? places.diameter(brush.size * pixelsPerPoint, at: point, RetouchStroke.diameters), hardness: brush.hardness)
    }

    /// What's been painted and isn't restored yet: under the pointer, and on its way.
    public var washes: [CGPath] {
        guard !model.showsOriginal, let places = model.places else { return [] }
        var all = strokes.filter { model.strokesInWork.contains($0.id) }.map { area($0.points, $0.diameter, places) }
        if let press = hand.press, press.mark == nil || press.path.hasMoved { all.append(area(press.path.points, press.path.diameter, places)) }
        return all
    }

    /// Around the stroke that's selected or pointed at.
    public var outlined: CGPath? {
        guard !model.showsOriginal, let places = model.places, !isPainting, let id = hovered ?? selected, let stroke = strokes.first(where: { $0.id == id }) else { return nil }
        return area(stroke.points, stroke.diameter, places).normalized(using: .winding)
    }

    /// Everything within half a brush of the points, as it lies on the canvas. To be filled by winding.
    private func area(_ points: [CGPoint], _ diameter: Double, _ places: PhotoPlaces) -> CGPath {
        let line = CGMutablePath(), shape = CGMutablePath()
        line.move(to: points[0])
        if points.count == 1 { line.addLine(to: points[0]) }
        for (from, to) in zip(points, points.dropFirst()) {
            // Bent by the lens, a long part isn't straight here.
            let steps = places.transform.distortionK == 0 ? 1 : max(1, Int(hypot(to.x - from.x, to.y - from.y) / 100))
            for step in 1...steps { line.addLine(to: CGPoint(x: from.x + (to.x - from.x) * Double(step) / Double(steps), y: from.y + (to.y - from.y) * Double(step) / Double(steps))) }
        }
        let scale = places.scale(at: points[0])
        let outline = line.copy(strokingWithWidth: diameter, lineCap: .round, lineJoin: .round, miterLimit: 1).flattened(threshold: 0.25 / max(1e-6, scale))
        outline.applyWithBlock { element in
            switch element.pointee.type {
            case .moveToPoint: shape.move(to: places.onCanvas(element.pointee.points[0]))
            case .addLineToPoint: shape.addLine(to: places.onCanvas(element.pointee.points[0]))
            case .closeSubpath: shape.closeSubpath()
            default: break
            }
        }
        return shape
    }
}
