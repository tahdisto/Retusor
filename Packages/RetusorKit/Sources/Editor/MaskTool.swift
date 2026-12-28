import CoreGraphics
import Edits
import Engine
import Observation
import Subjects

/// What the Masks tab does to the photo. Places are on the canvas, in the screen's own pixels.
@MainActor @Observable public final class MaskTool {
    /// Kept from one photo to the next, and from one launch to the next.
    public struct Brush: Codable, Equatable, Sendable {
        /// Across, in points of the screen: zoomed in, the same brush paints more finely.
        public var size = 60.0 { didSet { size = size.isFinite ? min(RetouchTool.Brush.sizes.upperBound, max(RetouchTool.Brush.sizes.lowerBound, size)) : oldValue } }
        /// 0…100.
        public var hardness = 30.0 { didSet { hardness = hardness.isFinite ? min(100, max(0, hardness)) : oldValue } }
        public var isErasing = false

        public init() {}
    }

    /// How looking for a subject or people goes.
    public enum Finding: Equatable, Sendable {
        case idle, searching
        case choosing([Found])
        case nothing(FoundMask.Kind)
    }

    public private(set) var isOpen = false
    public var brush = Brush() { didSet { if brush != oldValue { keep(brush) } } }
    /// Told of every change of the brush, to remember it.
    @ObservationIgnored public var keep: (Brush) -> Void = { _ in }
    /// The screen's own pixels in a point.
    public var pixelsPerPoint = 2.0
    /// The wash stays, also while nothing is painted.
    public var showsMask = false { didSet { if showsMask != oldValue { model.refresh() } } }
    public var masks: [Mask] { model.value(\.masks).masks }
    /// The one that's painted on and whose sliders are shown.
    public var selected: Int? {
        get { selectedMask?.id }
        set {
            guard newValue != hand.selection else { return }
            endPress()
            hand.selection = newValue
            model.refresh()
        }
    }
    public var selectedMask: Mask? { hand.selection.flatMap { id in masks.first { $0.id == id } } }
    public var isPainting: Bool { hand.press != nil }
    public var canAdd: Bool { masks.count < MaskSettings.most && model.phase == .ready && !model.isReadOnly }
    /// About the photo it began on.
    public var finding: Finding { search.visit == model.visit ? search.finding : .idle }

    @ObservationIgnored private let model: EditorModel
    /// Takes the kind, `subject` or `people`, and the picture.
    @ObservationIgnored var find: @Sendable (FoundMask.Kind, CGImage) async throws -> [Found]
    @ObservationIgnored private var searching: Task<Void, Never>?
    private var search = (visit: 0, finding: Finding.idle)
    private var lastHand = Hand()

    /// What's being done, all of it to one photo: masks of another one have the same numbers.
    private struct Hand {
        var visit = 0
        var selection: Int?
        var press: Press?
        /// Where the last stroke ended, in the photo's pixels, for one that goes on from there.
        var end: (id: Int, point: CGPoint)?
    }

    private var hand: Hand {
        get { lastHand.visit == model.visit ? lastHand : Hand(visit: model.visit) }
        set { lastHand = newValue }
    }

    /// Goes into the edits at every step, and is there once it's let go of.
    private struct Press {
        enum Kind {
            case stroke(BrushPath, isErasing: Bool, isStraight: Bool)
            /// `offset` is from the pointer to the middle of the handle.
            case handle(MaskHandles.Part, offset: CGSize, start: CGPoint)
        }

        /// As it was before.
        let mask: Mask
        /// As this press has left it. If it's another one by now, there was a step back.
        var last: Mask
        var kind: Kind
    }

    public init(model: EditorModel, finder: SubjectFinder) {
        self.model = model
        find = { kind, picture in kind == .subject ? try await finder.subjects(in: picture) : try await finder.people(in: picture) }
        model.wash = { [weak self] in self?.wash }
    }

    // MARK: Opening

    public func open() {
        isOpen = true
        model.refresh()
    }

    /// What was painted so far stays.
    public func close() {
        endPress()
        stopSearching()
        hand = Hand(visit: model.visit)
        isOpen = false
        model.refresh()
    }

    // MARK: The list

    public func addBrush() { add(.none) }

    /// Fades out around the upper third of what's on screen.
    public func addLinear() {
        guard let places = model.places, case let seen = places.visible,
              let full = places.inUnits(CGPoint(x: seen.midX, y: seen.minY + seen.height / 6)), let empty = places.inUnits(CGPoint(x: seen.midX, y: seen.midY)) else { return }
        add(.linear(MaskLine(full: full, none: empty)))
    }

    public func addRadial() {
        guard let places = model.places, case let seen = places.visible, let center = places.inUnits(CGPoint(x: seen.midX, y: seen.midY)),
              let right = places.inUnits(CGPoint(x: seen.midX + seen.width / 4, y: seen.midY)), let bottom = places.inUnits(CGPoint(x: seen.midX, y: seen.midY + seen.height / 4)) else { return }
        // Upright on the screen, whichever way the photo lies.
        let angle = atan2(right.y - center.y, right.x - center.x) * 180 / .pi
        add(.radial(MaskEllipse(center: center, radii: CGSize(width: max(10, hypot(right.x - center.x, right.y - center.y)), height: max(10, hypot(bottom.x - center.x, bottom.y - center.y))),
                                angle: (angle * 100).rounded() / 100 + 0)))
    }

    private func add(_ shape: MaskShape) {
        stopSearching()
        guard canAdd else { return }
        append(Mask(id: model.settings.masks.nextID, shape: shape))
    }

    private func append(_ mask: Mask) {
        endPress()
        model.hiddenSections.remove(.masks)
        model.change { $0.masks.masks.append(mask) }
        selected = mask.id
    }

    public func duplicate(_ id: Int) {
        guard canAdd, let mask = masks.first(where: { $0.id == id }) else { return }
        var copy = Mask(id: model.settings.masks.nextID, shape: mask.shape)
        (copy.isOn, copy.isInverted, copy.strokes, copy.changes) = (mask.isOn, mask.isInverted, mask.strokes, mask.changes)
        append(copy)
    }

    public func delete(_ id: Int) {
        endPress()
        model.change { $0.masks.masks.removeAll { $0.id == id } }
    }

    /// Whether there was one.
    @discardableResult public func deleteSelected() -> Bool {
        guard let selected, !model.isReadOnly else { return false }
        delete(selected)
        return true
    }

    public func invert(_ id: Int) { edit(id) { $0.invert() } }
    public func setOn(_ id: Int, _ isOn: Bool) { edit(id) { $0.isOn = isOn } }
    /// Of the selected one.
    public func change(_ body: (inout MaskChanges) -> Void) { if let selected { edit(selected, endsPress: false) { body(&$0.changes) } } }
    /// Of the selected ellipse.
    public func setFeather(_ feather: Double) {
        guard let selected, feather.isFinite else { return }
        edit(selected, endsPress: false) {
            guard case .radial(var ellipse) = $0.shape else { return }
            ellipse.feather = min(100, max(0, feather))
            $0.shape = .radial(ellipse)
        }
    }

    private func edit(_ id: Int, endsPress: Bool = true, _ body: (inout Mask) -> Void) {
        if endsPress { endPress() }
        model.change { settings in
            if let index = settings.masks.masks.firstIndex(where: { $0.id == id }) { body(&settings.masks.masks[index]) }
        }
    }

    /// Numbered as they were made, so that a name stays when others go.
    public func name(_ mask: Mask) -> String {
        switch mask.shape {
        case .none: "Brush \(mask.id)"
        case .linear: "Linear \(mask.id)"
        case .radial: "Radial \(mask.id)"
        case .found(let found):
            switch found.kind {
            case .subject: "Subject \(mask.id)"
            case .person(let index): "Person \(index + 1)"
            case .people: "People \(mask.id)"
            }
        }
    }

    // MARK: Finding

    public func addSubject() { look(for: .subject) }
    public func addPeople() { look(for: .people) }

    private func look(for kind: FoundMask.Kind) {
        stopSearching()
        guard canAdd else { return }
        start {
            guard let picture = try await $0.model.pictureToSearch() else { return .idle }
            let found = try await $0.find(kind, picture)
            guard found.count == 1 else { return found.isEmpty ? .nothing(kind) : .choosing(found) }
            return try $0.take(found[0].mask)
        }
    }

    /// Makes one mask of those that were found. None of them: no mask.
    public func choose(_ ids: Set<Int>) {
        guard case .choosing(let found) = finding else { return }
        stopSearching()
        let masks = found.filter { ids.contains($0.id) }.map(\.mask)
        guard canAdd, let first = masks.first else { return }
        if masks.count == 1 { append(Mask(id: model.settings.masks.nextID, shape: .found(first))) } else { start { try $0.take(await Self.together(masks)) } }
    }

    private func take(_ mask: FoundMask?) throws -> Finding {
        // Another photo, another search or another tab: nobody waits for this one.
        try Task.checkCancellation()
        if let mask, canAdd { append(Mask(id: model.settings.masks.nextID, shape: .found(mask))) }
        return .idle
    }

    private func start(_ body: @escaping @MainActor (MaskTool) async throws -> Finding) {
        let visit = model.visit
        search = (visit, .searching)
        searching = Task { [weak self] in
            var finding = Finding.idle
            do { if let self { finding = try await body(self) } } catch {
                guard !Task.isCancelled, let self, visit == model.visit else { return }
                model.notice = "The photo couldn't be searched. \(EditorModel.words(error))"
            }
            guard !Task.isCancelled, let self, visit == model.visit else { return }
            search.finding = finding
        }
    }

    private func stopSearching() {
        searching?.cancel()
        searching = nil
        if search.finding != .idle { search.finding = .idle }
    }

    /// Each place as much as in the one that has the most of it. Compressing that takes too long for a click.
    private nonisolated static func together(_ masks: [FoundMask]) async -> FoundMask? {
        guard let size = masks.first?.size, masks.allSatisfy({ $0.size == size }) else { return nil }
        var all = [UInt8](repeating: 0, count: size.width * size.height)
        for mask in masks {
            guard let weights = mask.weights() else { return nil }
            for index in all.indices where weights[index] > all[index] { all[index] = weights[index] }
        }
        return FoundMask(kind: .people, size: size, weights: all)
    }

    // MARK: On the canvas

    /// Of the selected gradient.
    public var handles: MaskHandles? {
        guard isOpen, !model.showsOriginal, !isDrawing, let mask = selectedMask, let places = model.places else { return nil }
        return MaskHandles(mask.shape, places, pixelsPerPoint: pixelsPerPoint)
    }

    /// The brush is down, and handles would only be in its way.
    private var isDrawing: Bool { if case .stroke = hand.press?.kind { true } else { false } }
    /// While it's dragged.
    public var draggedPart: MaskHandles.Part? { if case .handle(let part, _, _) = hand.press?.kind { part } else { nil } }

    /// The part under the pointer that a press would drag.
    public func part(at point: CGPoint, reach: Double) -> MaskHandles.Part? { model.isReadOnly ? nil : handles?.handle(at: point, reach: reach)?.part }

    /// Where the mask is shown in red: painted or dragged, as long as it changes nothing, or for as long as one wants.
    private var wash: Int? {
        guard isOpen, !model.showsOriginal, let mask = selectedMask else { return nil }
        return isPainting || showsMask || mask.changes == MaskChanges() ? mask.id : nil
    }

    /// Whether the press was for the tool. `swapsBrush` takes the eraser instead of the brush, and the other way round.
    public func press(at point: CGPoint, reach: Double, isStraight: Bool = false, swapsBrush: Bool = false) -> Bool {
        endPress()
        guard isOpen, !model.isReadOnly, !model.showsOriginal, let mask = selectedMask, let places = model.places else { return false }
        if let handle = handles?.handle(at: point, reach: reach) {
            let offset = CGSize(width: handle.place.x - point.x, height: handle.place.y - point.y)
            begin(Press(mask: mask, last: mask, kind: .handle(handle.part, offset: offset, start: point)))
            return true
        }
        let radius = brush.size * pixelsPerPoint / 2
        guard places.picture.insetBy(dx: -radius, dy: -radius).contains(point),
              let path = BrushPath(at: point, size: brush.size, pixelsPerPoint: pixelsPerPoint, diameters: diameters(places), places) else { return false }
        begin(Press(mask: mask, last: mask, kind: .stroke(path, isErasing: brush.isErasing != swapsBrush, isStraight: isStraight)))
        paint(isDone: false)
        return true
    }

    private func begin(_ press: Press) {
        // What it does has to be seen.
        model.hiddenSections.remove(.masks)
        model.beginDrag()
        hand.press = press
        model.refresh()
    }

    public func drag(to point: CGPoint, isStraight: Bool = false) {
        guard goesOn, let places = model.places, let press = hand.press else { return }
        switch press.kind {
        case .stroke(var path, let isErasing, let began):
            guard path.drag(to: point, isStraight: isStraight, places) else { return }
            hand.press?.kind = .stroke(path, isErasing: isErasing, isStraight: began)
            paint(isDone: false)
        case .handle(let part, let offset, let start):
            var mask = press.last
            // Back where it was, it isn't an edit.
            let isBack = hypot(point.x - start.x, point.y - start.y) < 0.5
            guard let shape = isBack ? press.mask.shape : MaskHandles.dragged(press.mask.shape, part, to: CGPoint(x: point.x + offset.width, y: point.y + offset.height), isStraight: isStraight, places) else { return }
            mask.shape = shape
            put(mask)
        }
    }

    public func release() {
        guard goesOn else { return }
        if isDrawing { paint(isDone: true) }
        endPress()
    }

    /// Takes back a stroke or a drag that isn't finished. False when there's none.
    @discardableResult public func cancel() -> Bool {
        guard goesOn, let press = hand.press else { return false }
        put(press.mask)
        endPress()
        return true
    }

    /// Moves a handle by some of the screen's pixels, in one step, for those who can't drag it.
    public func move(_ part: MaskHandles.Part, by distance: CGSize) {
        endPress()
        guard !model.isReadOnly, let selected, let shape = selectedMask?.shape, let places = model.places, let place = handles?.all.first(where: { $0.part == part })?.place,
              let new = MaskHandles.dragged(shape, part, to: CGPoint(x: place.x + distance.width, y: place.y + distance.height), isStraight: false, places) else { return }
        model.hiddenSections.remove(.masks)
        edit(selected) { $0.shape = new }
    }

    /// False if nothing is pressed, also when a step back came in between: then it's over.
    private var goesOn: Bool {
        guard let press = hand.press else { return false }
        if selectedMask == press.last { return true }
        endPress()
        return false
    }

    private func endPress() {
        guard hand.press != nil else { return }
        hand.press = nil
        model.endDrag()
        model.refresh()
    }

    /// Puts the stroke as it is by now into the mask.
    private func paint(isDone: Bool) {
        guard let press = hand.press, case .stroke(let path, let isErasing, let isStraight) = press.kind, let places = model.places else { return }
        var points = path.points
        if isStraight, !path.hasMoved, let end = hand.end, end.id == press.mask.id, !press.mask.strokes.isEmpty { points = path.line(from: end.point, places) }
        if isDone { points = path.simplified(points) }
        var mask = press.last
        mask.strokes = press.mask.strokes + [MaskStroke(points: points.compactMap(places.units), diameter: path.diameter * places.unit, hardness: brush.hardness, isErasing: isErasing)]
        put(mask)
        if isDone, let last = points.last { hand.end = (mask.id, last) }
    }

    private func put(_ mask: Mask) {
        model.change { settings in
            if let index = settings.masks.masks.firstIndex(where: { $0.id == mask.id }) { settings.masks.masks[index] = mask }
        }
        // As it is there now: a photo that's about to be left takes nothing any more.
        if let now = selectedMask { hand.press?.last = now }
    }

    /// The brush at a point of the canvas: its edge, and what's inside of it that has all of its strength. Nil when nothing would
    /// be painted.
    public func outline(at point: CGPoint) -> (edge: [CGPoint], core: [CGPoint])? {
        guard isOpen, !model.isReadOnly, selectedMask != nil, let places = model.places else { return nil }
        let now: Double? = if case .stroke(let path, _, _) = hand.press?.kind { path.diameter } else { nil }
        return places.outline(at: point, diameter: now ?? places.diameter(brush.size * pixelsPerPoint, at: point, diameters(places)), hardness: brush.hardness)
    }

    private func diameters(_ places: PhotoPlaces) -> ClosedRange<Double> { MaskStroke.diameters.lowerBound / places.unit...MaskStroke.diameters.upperBound / places.unit }
}
