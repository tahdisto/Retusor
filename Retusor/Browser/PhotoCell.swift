import AppKit
import Library

/// One photo in the grid or the filmstrip.
final class PhotoCell: NSCollectionViewItem {
    static let id = NSUserInterfaceItemIdentifier("photo")

    private(set) var photo: PhotoItem?
    private var request: ThumbnailLoader.Request?
    private var marking: Task<Void, Never>?
    private var picture: PhotoCellView { view as! PhotoCellView }

    override func loadView() { view = PhotoCellView() }

    /// `open` is for VoiceOver.
    func show(_ item: PhotoItem, from loader: ThumbnailLoader, showsMarks: Bool, open: @escaping () -> Void) {
        let isSame = photo?.id == item.id
        guard photo != item else { return }
        request?.cancel()
        request = nil
        photo = item
        let kept = loader.picture(item)
        if kept != nil || !isSame { picture.picture = kept }
        picture.showsMarks = showsMarks
        picture.describe(item, open: open)
        mark(item, from: loader)
        guard kept?.isDraft ?? true else { return }
        load(item, from: loader)
    }

    private func load(_ item: PhotoItem, from loader: ThumbnailLoader) {
        request = loader.load(item, failed: { [weak self] in self?.picture.isBroken = true }) { [weak self] picture in self?.picture.picture = picture }
    }

    private func mark(_ item: PhotoItem, from loader: ThumbnailLoader) {
        marking?.cancel()
        marking = nil
        picture.mark(loader.marks(item))
        guard item.marks.contains(.edited) else { return }
        marking = Task { [weak self] in
            let marks = await loader.findMarks(item)
            if !Task.isCancelled { self?.picture.mark(marks) }
        }
    }

    /// The same photo looks different now.
    func refresh(from loader: ThumbnailLoader) {
        guard let item = photo else { return }
        mark(item, from: loader)
        request?.cancel()
        if let kept = loader.picture(item) { picture.picture = kept }
        guard loader.picture(item)?.isDraft ?? true else { return }
        load(item, from: loader)
    }

    /// Off the screen.
    func letGo() {
        request?.cancel()
        marking?.cancel()
        (request, marking, photo) = (nil, nil, nil)
        picture.picture = nil
    }

    override var isSelected: Bool { didSet { picture.isSelected = isSelected } }
}

/// Only layers, and nothing drawn while scrolling: a cell comes on screen many times a second.
final class PhotoCellView: NSView {
    private let image = CALayer(), border = CALayer(), marks = CALayer(), broken = CALayer()
    private var item: PhotoItem?
    private var open: (() -> Void)?

    var picture: ThumbnailPicture? {
        didSet {
            isBroken = false
            image.contents = picture?.surface
            color()
            if picture?.size != oldValue?.size { needsLayout = true }
        }
    }
    /// There's no picture to show: the file is damaged, or can't be reached.
    var isBroken = false {
        didSet {
            guard isBroken != oldValue else { return }
            broken.isHidden = !isBroken
            showBroken()
        }
    }
    var showsMarks = true
    var isSelected = false { didSet { if isSelected != oldValue { colorBorder() } } }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        image.contentsGravity = .resizeAspect
        image.minificationFilter = .trilinear
        image.preferredDynamicRange = .standard
        border.borderWidth = 3
        border.cornerRadius = 4
        border.isHidden = true
        marks.contentsGravity = .bottomLeft
        let still: [String: any CAAction] = Dictionary(uniqueKeysWithValues: ["contents", "bounds", "position", "hidden", "backgroundColor", "borderColor", "contentsScale"].map { ($0, NSNull()) })
        broken.isHidden = true
        broken.contentsGravity = .center
        for part in [border, image, broken, marks] {
            part.actions = still
            layer?.addSublayer(part)
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {}

    override func layout() {
        super.layout()
        let room = bounds.insetBy(dx: 6, dy: 6)
        var place = room
        if let size = picture?.size, size.width > 0, size.height > 0, room.width > 0, room.height > 0 {
            let scale = min(room.width / Double(size.width), room.height / Double(size.height))
            let width = Double(size.width) * scale, height = Double(size.height) * scale
            place = CGRect(x: room.midX - width / 2, y: room.midY - height / 2, width: width, height: height)
        }
        image.frame = place
        broken.frame = place
        border.frame = place.insetBy(dx: -5, dy: -5)
        marks.frame = CGRect(x: place.minX + 4, y: place.minY + 3, width: max(0, place.width - 8), height: 20)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        colorBorder()
        showBroken()
        if picture == nil { color() }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        showBroken()
        if let item { showMarks(item) }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        colorBorder()
    }

    private func color() {
        effectiveAppearance.performAsCurrentDrawingAppearance { image.backgroundColor = picture == nil ? NSColor.quaternarySystemFill.cgColor : nil }
    }

    private func showBroken() {
        guard isBroken else { return broken.contents = nil }
        let scale = window?.backingScaleFactor ?? 2
        effectiveAppearance.performAsCurrentDrawingAppearance {
            // Resolved here: the picture is drawn later, when the appearance may be another.
            let color = NSColor.secondaryLabelColor.usingColorSpace(.sRGB) ?? .gray
            let symbol = NSImage(systemSymbolName: "photo.badge.exclamationmark", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 22, weight: .regular).applying(.init(paletteColors: [color])))
            broken.contentsScale = scale
            broken.contents = symbol?.layerContents(forContentsScale: scale)
        }
    }

    /// Also when the window becomes active or stops being it.
    func colorBorder() {
        border.isHidden = !isSelected
        guard isSelected else { return }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            border.borderColor = (window?.isKeyWindow == true ? NSColor.controlAccentColor : NSColor.unemphasizedSelectedContentBackgroundColor).cgColor
        }
    }

    func describe(_ item: PhotoItem, open: @escaping () -> Void) {
        (self.item, self.open) = (item, open)
    }

    func mark(_ marks: PhotoMarks) {
        item?.marks = marks
        if let item { showMarks(item) }
    }

    // MARK: For VoiceOver

    override func accessibilityLabel() -> String? {
        guard let item else { return nil }
        var words = [item.name, item.taken?.formatted(date: .long, time: .omitted)].compactMap(\.self)
        for (mark, word) in [(PhotoMarks.edited, "edited"), (.live, "Live Photo"), (.raw, "RAW"), (.hdr, "HDR"), (.inCloud, "in iCloud")] where item.marks.contains(mark) { words.append(word) }
        if isBroken { words.append("can't be shown") }
        return words.joined(separator: ", ")
    }

    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        [NSAccessibilityCustomAction(name: "Open") { [weak self] in self?.open?(); return true }]
    }

    // MARK: Marks

    private struct Drawn: Hashable { var marks: Int, scale: CGFloat }
    /// Of the few combinations there are.
    private static var drawn: [Drawn: CGImage?] = [:]

    private func showMarks(_ item: PhotoItem) {
        let scale = window?.backingScaleFactor ?? 2
        marks.contentsScale = scale
        marks.contents = showsMarks && !item.marks.isEmpty ? Self.image(item.marks, scale) : nil
    }

    private static func image(_ marks: PhotoMarks, _ scale: CGFloat) -> CGImage? {
        let key = Drawn(marks: marks.rawValue, scale: scale)
        if let known = drawn[key] { return known }
        let text = text(marks), size = text.size(), width = Int(((size.width + 8) * scale).rounded(.up)), height = Int(20 * scale)
        let canvas = text.length == 0 ? nil : CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        if let canvas {
            canvas.scaleBy(x: scale, y: scale)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: canvas, flipped: false)
            text.draw(at: NSPoint(x: 3, y: 3))
            NSGraphicsContext.restoreGraphicsState()
        }
        let image = canvas?.makeImage()
        drawn[key] = image
        return image
    }

    private static func text(_ marks: PhotoMarks) -> NSAttributedString {
        let result = NSMutableAttributedString(), shadow = NSShadow()
        shadow.shadowColor = .black.withAlphaComponent(0.8)
        shadow.shadowBlurRadius = 2
        func space() { if result.length > 0 { result.append(NSAttributedString(string: "  ")) } }
        for (mark, symbol) in [(PhotoMarks.edited, "slider.horizontal.3"), (.live, "livephoto"), (.inCloud, "icloud")] where marks.contains(mark) {
            let attachment = NSTextAttachment()
            attachment.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 11, weight: .semibold).applying(.init(paletteColors: [.white])))
            space()
            result.append(NSAttributedString(attachment: attachment))
        }
        for (mark, word) in [(PhotoMarks.raw, "RAW"), (.hdr, "HDR")] where marks.contains(mark) {
            space()
            result.append(NSAttributedString(string: word, attributes: [.font: NSFont.systemFont(ofSize: 10, weight: .bold)]))
        }
        result.addAttributes([.shadow: shadow, .foregroundColor: NSColor.white], range: NSRange(location: 0, length: result.length))
        return result
    }
}
