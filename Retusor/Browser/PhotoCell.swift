import AppKit
import Library

/// One photo in the grid or the filmstrip.
final class PhotoCell: NSCollectionViewItem {
    static let id = NSUserInterfaceItemIdentifier("photo")

    private(set) var photo: PhotoItem?
    private var request: ThumbnailLoader.Request?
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
        guard kept?.isDraft ?? true else { return }
        request = loader.load(item) { [weak self] picture in self?.picture.picture = picture }
    }

    /// Off the screen.
    func letGo() {
        request?.cancel()
        (request, photo) = (nil, nil)
        picture.picture = nil
    }

    override var isSelected: Bool { didSet { picture.isSelected = isSelected } }
}

final class PhotoCellView: NSView {
    private let image = CALayer(), border = CALayer(), marks = NSTextField(labelWithString: "")
    private var open: (() -> Void)?

    var picture: ThumbnailPicture? {
        didSet {
            image.contents = picture?.surface
            image.backgroundColor = picture == nil ? NSColor.quaternarySystemFill.cgColor : nil
            needsLayout = true
        }
    }
    var showsMarks = true { didSet { marks.isHidden = !showsMarks } }
    var isSelected = false { didSet { colorBorder() } }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        image.contentsGravity = .resizeAspect
        image.minificationFilter = .trilinear
        image.preferredDynamicRange = .standard
        border.borderWidth = 3
        border.cornerRadius = 4
        border.isHidden = true
        let still: [String: any CAAction] = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "hidden": NSNull(), "backgroundColor": NSNull(), "borderColor": NSNull()]
        (image.actions, border.actions) = (still, still)
        layer?.addSublayer(border)
        layer?.addSublayer(image)
        addSubview(marks)
        marks.setAccessibilityElement(false)
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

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
        border.frame = place.insetBy(dx: -5, dy: -5)
        let size = marks.fittingSize
        marks.frame = CGRect(x: place.minX + 5, y: place.minY + 4, width: min(size.width, place.width - 10), height: size.height)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        colorBorder()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        colorBorder()
    }

    /// Also when the window becomes active or stops being it.
    func colorBorder() {
        border.isHidden = !isSelected
        effectiveAppearance.performAsCurrentDrawingAppearance {
            border.borderColor = (window?.isKeyWindow == true ? NSColor.controlAccentColor : NSColor.unemphasizedSelectedContentBackgroundColor).cgColor
        }
    }

    func describe(_ item: PhotoItem, open: @escaping () -> Void) {
        self.open = open
        marks.attributedStringValue = Self.marks(item.marks)
        needsLayout = true
        var words = [item.name, item.taken?.formatted(date: .long, time: .omitted)].compactMap(\.self)
        for (mark, word) in [(PhotoMarks.edited, "edited"), (.live, "Live Photo"), (.raw, "RAW"), (.hdr, "HDR"), (.inCloud, "in iCloud")] where item.marks.contains(mark) { words.append(word) }
        setAccessibilityLabel(words.joined(separator: ", "))
        setAccessibilityCustomActions([NSAccessibilityCustomAction(name: "Open") { [weak self] in self?.open?(); return true }])
    }

    private static func marks(_ marks: PhotoMarks) -> NSAttributedString {
        let result = NSMutableAttributedString(), shadow = NSShadow()
        shadow.shadowColor = .black.withAlphaComponent(0.8)
        shadow.shadowBlurRadius = 2
        func space() { if result.length > 0 { result.append(NSAttributedString(string: "  ")) } }
        for (mark, symbol) in [(PhotoMarks.edited, "slider.horizontal.3"), (.live, "livephoto"), (.inCloud, "icloud")] where marks.contains(mark) {
            let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 11, weight: .semibold).applying(.init(paletteColors: [.white])))
            let attachment = NSTextAttachment()
            attachment.image = image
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
