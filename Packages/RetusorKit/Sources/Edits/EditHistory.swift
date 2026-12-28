/// One photo's undo and redo, for as long as it's open. A drag, however many values it passes through, is one step.
public struct EditHistory: Sendable {
    public private(set) var current: EditSettings
    private var past: [EditSettings] = []
    private var future: [EditSettings] = []
    private var dragStart: EditSettings?

    public init(_ settings: EditSettings) { current = settings }

    public var canUndo: Bool { !past.isEmpty || (dragStart != nil && dragStart != current) }
    /// Not once a drag has moved: that forgets them.
    public var canRedo: Bool { !future.isEmpty && (dragStart == nil || dragStart == current) }

    /// Where undo and redo lead.
    public var previous: EditSettings? { dragStart.flatMap { $0 == current ? nil : $0 } ?? past.last }
    public var next: EditSettings? { canRedo ? future.last : nil }

    public mutating func begin() {
        if dragStart == nil { dragStart = current }
    }

    public mutating func update(_ settings: EditSettings) {
        guard settings != current else { return }
        if dragStart == nil { remember(current) }
        current = settings
    }

    public mutating func end() {
        guard let start = dragStart else { return }
        dragStart = nil
        if start != current { remember(start) }
    }

    /// In the middle of a drag, what comes of it from here on is one step again.
    @discardableResult public mutating func undo() -> Bool {
        // A step that leads nowhere leaves the drag as it is.
        guard canUndo else { return false }
        let isDrag = dragStart != nil
        end()
        defer { if isDrag { begin() } }
        guard let last = past.popLast() else { return false }
        future.append(current)
        current = last
        return true
    }

    @discardableResult public mutating func redo() -> Bool {
        guard canRedo else { return false }
        let isDrag = dragStart != nil
        end()
        defer { if isDrag { begin() } }
        guard let next = future.popLast() else { return false }
        past.append(current)
        current = next
        return true
    }

    /// To settings that were reached elsewhere: a step back or forward if that leads there, and otherwise a new one.
    public mutating func go(to settings: EditSettings) {
        let isDrag = dragStart != nil
        end()
        defer { if isDrag { begin() } }
        if past.last == settings { undo() } else if future.last == settings { redo() } else { update(settings) }
    }

    /// Where a stroke is copied from has been found. That's no step of its own, and is known in every step that has the stroke.
    public mutating func note(_ sources: RetouchSources, of stroke: RetouchStroke) {
        func noted(_ settings: inout EditSettings) {
            if let index = settings.retouch.strokes.firstIndex(of: stroke) { settings.retouch.strokes[index].sources = sources }
        }
        noted(&current)
        for index in past.indices { noted(&past[index]) }
        for index in future.indices { noted(&future[index]) }
        if dragStart != nil { noted(&dragStart!) }
    }

    private mutating func remember(_ settings: EditSettings) {
        past.append(settings)
        future.removeAll()
    }
}
