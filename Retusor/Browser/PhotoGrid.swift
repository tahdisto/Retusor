import AppKit
import Editor
import Edits
import Library
import SwiftUI

/// The photos of a folder, or in a row under the photo that's open.
struct PhotoGrid: NSViewRepresentable {
    enum Style { case grid, strip }

    let style: Style
    let browser: PhotoBrowser
    let loader: ThumbnailLoader
    /// Hidden rather than gone, so that it's where it was when one comes back to it.
    let isShown: Bool
    // Read here, so that SwiftUI updates the view when they change.
    let selection: IndexSet
    let current: PhotoID?
    /// For what the menu does with edits.
    let edits: AppState
    let open: (PhotoItem) -> Void

    func makeCoordinator() -> GridKeeper { GridKeeper(style: style, browser: browser, loader: loader) }

    func makeNSView(context: Context) -> NSView {
        // A view that hides itself inside another: SwiftUI has its own idea of whether its views are hidden.
        let box = NSView()
        context.coordinator.scroll.frame = box.bounds
        context.coordinator.scroll.autoresizingMask = [.width, .height]
        box.addSubview(context.coordinator.scroll)
        return box
    }

    func updateNSView(_ view: NSView, context: Context) {
        context.coordinator.open = open
        context.coordinator.edits = edits
        context.coordinator.update(isShown: isShown, selection: selection, current: current)
    }
}

/// Keeps a collection view the same as the browser's list.
final class GridKeeper: NSObject, NSCollectionViewDataSource, NSCollectionViewDelegate {
    let scroll: NSScrollView
    var open: ((PhotoItem) -> Void)?
    weak var edits: AppState?

    private let style: PhotoGrid.Style
    private let browser: PhotoBrowser
    private let loader: ThumbnailLoader
    private let collection = PhotoCollectionView()
    /// What's on screen. The browser's own is ahead of it until its update has come.
    private var list: any PhotoList = ItemList([])
    private var source: BrowserSource?
    private var following: Task<Void, Never>?
    private var watch: UUID?
    private var isShown = false
    private var isSyncing = false
    /// No photos have been shown yet.
    private var isFirst = true

    init(style: PhotoGrid.Style, browser: PhotoBrowser, loader: ThumbnailLoader) {
        (self.style, self.browser, self.loader) = (style, browser, loader)
        scroll = style == .grid ? NSScrollView() : BareScrollView()
        super.init()
        collection.keeper = self
        collection.collectionViewLayout = style == .grid ? Self.gridLayout() : Self.stripLayout()
        collection.register(PhotoCell.self, forItemWithIdentifier: PhotoCell.id)
        collection.dataSource = self
        collection.delegate = self
        collection.isSelectable = true
        collection.allowsMultipleSelection = style == .grid
        // In the strip the frame shows which photo is open.
        collection.allowsEmptySelection = style == .grid
        collection.backgroundColors = [.clear]
        collection.setAccessibilityLabel(style == .grid ? "Photos" : "Filmstrip")
        scroll.documentView = collection
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = style == .grid
        scroll.hasHorizontalScroller = false
        scroll.isHidden = true
        following = Task { [weak self, updates = browser.updates()] in
            for await update in updates { self?.apply(update) }
        }
        watch = loader.watch { [weak self] id in
            guard let self else { return }
            for case let cell as PhotoCell in collection.visibleItems() where cell.photo?.id == id { cell.refresh(from: loader) }
        }
        if style == .strip {
            scroll.contentView.postsFrameChangedNotifications = true
            NotificationCenter.default.addObserver(self, selector: #selector(resized), name: NSView.frameDidChangeNotification, object: scroll.contentView)
        }
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(windowChanged), name: name, object: nil)
        }
    }

    isolated deinit {
        following?.cancel()
        watch.map(loader.stopWatching)
    }

    private static func gridLayout() -> NSCollectionViewLayout {
        NSCollectionViewCompositionalLayout { _, environment in
            // At least a point: before the window has a size there's no width, and cells without one never fill a row.
            let width = max(1, environment.container.effectiveContentSize.width - 16), columns = max(1, Int(width / 164)), side = max(1, width / Double(columns))
            let item = NSCollectionLayoutItem(layoutSize: .init(widthDimension: .absolute(side), heightDimension: .absolute(side)))
            let group = NSCollectionLayoutGroup.horizontal(layoutSize: .init(widthDimension: .absolute(width), heightDimension: .absolute(side)), subitem: item, count: columns)
            let section = NSCollectionLayoutSection(group: group)
            section.contentInsets = .init(top: 8, leading: 8, bottom: 8, trailing: 8)
            return section
        }
    }

    private static func stripLayout() -> NSCollectionViewLayout {
        let item = NSCollectionLayoutItem(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .fractionalHeight(1)))
        let section = NSCollectionLayoutSection(group: .horizontal(layoutSize: .init(widthDimension: .absolute(84), heightDimension: .fractionalHeight(1)), subitems: [item]))
        let configuration = NSCollectionViewCompositionalLayoutConfiguration()
        configuration.scrollDirection = .horizontal
        return NSCollectionViewCompositionalLayout(section: section, configuration: configuration)
    }

    // MARK: Following the browser

    func update(isShown: Bool, selection: IndexSet, current: PhotoID?) {
        let appears = isShown && !self.isShown
        self.isShown = isShown
        scroll.isHidden = !isShown
        select(selection, current)
        guard appears else { return }
        // Not in the middle of SwiftUI's own layout. The width may be another one now.
        Task {
            guard self.isShown else { return }
            collection.layoutSubtreeIfNeeded()
            reveal(current)
            takeKeyboard()
        }
    }

    private func takeKeyboard() {
        guard style == .grid, isShown, let window = collection.window, !(window.firstResponder is NSText) else { return }
        window.makeFirstResponder(collection)
    }

    private func apply(_ update: ListUpdate) {
        let isAnother = source != browser.source, before = list
        source = browser.source
        isSyncing = true
        if let steps = update.steps, !isAnother {
            func paths(_ places: IndexSet) -> Set<IndexPath> { Set(places.map { IndexPath(item: $0, section: 0) }) }
            if !steps.removed.isEmpty || !steps.inserted.isEmpty {
                collection.performBatchUpdates {
                    list = update.list
                    collection.deleteItems(at: paths(steps.removed))
                    collection.insertItems(at: paths(steps.inserted))
                }
            }
            list = update.list
            for path in paths(steps.changed) { (collection.item(at: path) as? PhotoCell).map { show(path.item, in: $0) } }
        } else {
            list = update.list
            collection.reloadData()
            if isAnother, style == .grid { collection.scroll(NSPoint(x: 0, y: -scroll.contentInsets.top)) } else if before.count > 0 { reveal(browser.current) }
        }
        isSyncing = false
        select(browser.selection, browser.current)
        // At launch the system gives it to the sidebar. Later it's there because the person is going through the folders.
        if isFirst, list.count > 0 {
            isFirst = false
            takeKeyboard()
        }
        collection.setAccessibilityValue(list.count == 1 ? "1 photo" : "\(list.count.formatted()) photos")
    }

    private func select(_ selection: IndexSet, _ current: PhotoID?) {
        let wanted: IndexSet = style == .grid ? selection : current.flatMap { list.index(of: $0) }.map { [$0] } ?? []
        // Its update is still on the way.
        guard (wanted.max() ?? -1) < list.count else { return }
        let paths = Set(wanted.map { IndexPath(item: $0, section: 0) })
        guard collection.selectionIndexPaths != paths else { return }
        isSyncing = true
        collection.selectionIndexPaths = paths
        isSyncing = false
        if style == .strip { reveal(current) }
    }

    private func reveal(_ id: PhotoID?) {
        guard let id, let index = list.index(of: id), index < collection.numberOfItems(inSection: 0) else { return }
        let path = IndexPath(item: index, section: 0)
        if style == .grid {
            // Not at all if the whole of it can be seen, below the toolbar.
            guard let place = collection.collectionViewLayout?.layoutAttributesForItem(at: path)?.frame.insetBy(dx: 0, dy: -8) else { return }
            let top = scroll.contentInsets.top, seen = scroll.contentView.bounds.insetBy(dx: 0, dy: top / 2).offsetBy(dx: 0, dy: top / 2)
            guard !(seen.minY...max(seen.minY, seen.maxY) ~= place.minY && seen.maxY >= place.maxY) else { return }
            let isNear = seen.intersects(place), room = max(-top, collection.frame.height - scroll.contentView.bounds.height)
            let wanted = !isNear ? place.midY - seen.height / 2 : place.minY < seen.minY ? place.minY : place.maxY - seen.height
            scroll.contentView.scroll(to: NSPoint(x: scroll.contentView.bounds.minX, y: min(max(wanted - top, -top), room)))
            scroll.reflectScrolledClipView(scroll.contentView)
        } else {
            guard let place = collection.collectionViewLayout?.layoutAttributesForItem(at: path)?.frame else { return }
            let width = scroll.contentView.bounds.width
            scroll.contentView.scroll(to: NSPoint(x: min(max(0, place.midX - width / 2), max(0, collection.frame.width - width)), y: 0))
            scroll.reflectScrolledClipView(scroll.contentView)
        }
    }

    /// The open photo stays in the middle.
    @objc private func resized() { Task { reveal(browser.current) } }

    @objc private func windowChanged() { for case let cell as PhotoCell in collection.visibleItems() { (cell.view as? PhotoCellView)?.colorBorder() } }

    // MARK: Cells

    func numberOfSections(in collectionView: NSCollectionView) -> Int { 1 }
    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int { list.count }

    func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt path: IndexPath) -> NSCollectionViewItem {
        let cell = collectionView.makeItem(withIdentifier: PhotoCell.id, for: path) as! PhotoCell
        show(path.item, in: cell)
        return cell
    }

    func collectionView(_ collectionView: NSCollectionView, didEndDisplaying item: NSCollectionViewItem, forRepresentedObjectAt path: IndexPath) { (item as? PhotoCell)?.letGo() }

    private func show(_ index: Int, in cell: PhotoCell) {
        let item = list[index]
        cell.show(item, from: loader, showsMarks: style == .grid) { [weak self] in self?.open?(item) }
    }

    // MARK: The person's choice

    func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt paths: Set<IndexPath>) { chosen() }
    func collectionView(_ collectionView: NSCollectionView, didDeselectItemsAt paths: Set<IndexPath>) { chosen() }

    private func chosen() {
        guard !isSyncing else { return }
        if style == .grid {
            browser.selection = IndexSet(collection.selectionIndexPaths.map(\.item))
        } else if let index = collection.selectionIndexPaths.first?.item, index < list.count {
            open?(list[index])
        }
    }

    fileprivate func open(at path: IndexPath) { if path.item < list.count { open?(list[path.item]) } }

    /// A click on one of many that are selected is about that one. The system leaves all of them selected, for a drag.
    fileprivate func chooseOnly(_ path: IndexPath) {
        guard collection.selectionIndexPaths.count > 1, collection.selectionIndexPaths.contains(path) else { return }
        collection.selectionIndexPaths = [path]
        chosen()
    }

    fileprivate func openChosen() {
        guard let index = browser.current.flatMap({ list.index(of: $0) }) ?? collection.selectionIndexPaths.map(\.item).min(), index < list.count else { return }
        open?(list[index])
    }

    /// With nothing selected the system's own arrows do nothing.
    fileprivate func chooseFirst() -> Bool {
        guard collection.selectionIndexPaths.isEmpty, let first = collection.indexPathsForVisibleItems().min() else { return false }
        collection.selectItems(at: [first], scrollPosition: [])
        chosen()
        return true
    }

    fileprivate func menu(at place: NSPoint) -> NSMenu? {
        guard let path = collection.indexPathForItem(at: place), path.item < list.count else { return nil }
        let item = list[path.item], menu = NSMenu()
        // In the filmstrip selecting a photo opens it, which a right click shouldn't.
        if style == .grid {
            if !collection.selectionIndexPaths.contains(path) {
                collection.selectionIndexPaths = [path]
                chosen()
            }
            let open = NSMenuItem(title: "Open", action: #selector(openFromMenu), keyEquivalent: "")
            open.representedObject = item
            menu.addItem(open)
        }
        // For the photo that was clicked, and Paste for all that are selected. In the filmstrip it isn't opened for that.
        let targets = style == .grid ? collection.selectionIndexPaths.map(\.item).sorted().filter { $0 < list.count }.map { list[$0] } : [item]
        let copy = NSMenuItem(title: "Copy Edits", action: #selector(copyEdits), keyEquivalent: ""), paste = NSMenuItem(title: "Paste Edits", action: edits?.transfer.copied == nil ? nil : #selector(pasteEdits), keyEquivalent: "")
        (copy.representedObject, paste.representedObject) = (item, targets)
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        menu.addItem(copy)
        menu.addItem(paste)
        if let presets = edits?.presets.presets.filter(\.isUsable), !presets.isEmpty {
            let all = NSMenu(), entry = NSMenuItem(title: "Apply Preset", action: nil, keyEquivalent: "")
            for preset in presets {
                let item = NSMenuItem(title: preset.name, action: #selector(applyPreset), keyEquivalent: "")
                (item.representedObject, item.target) = ((preset, targets), self)
                all.addItem(item)
            }
            entry.submenu = all
            menu.addItem(entry)
        }
        // Which of them are in HDR is in their edits, and a menu can't wait for those.
        let hdr = NSMenu(), hdrEntry = NSMenuItem(title: "HDR", action: nil, keyEquivalent: "")
        for (title, isOn) in [("Turn On", true), ("Turn Off", false)] {
            let item = NSMenuItem(title: title, action: #selector(setHDR), keyEquivalent: "")
            (item.representedObject, item.target) = ((isOn, targets), self)
            hdr.addItem(item)
        }
        hdrEntry.submenu = hdr
        menu.addItem(hdrEntry)
        let revert = NSMenuItem(title: EditTransfer.revertTitle, action: edits?.canRevert(targets) == true ? #selector(revertEdits) : nil, keyEquivalent: "")
        revert.representedObject = targets
        menu.addItem(revert)
        if style == .grid, let edits {
            let export = NSMenuItem(title: BatchWords.export(targets.count), action: edits.canBatch ? #selector(exportPhotos) : nil, keyEquivalent: "")
            export.representedObject = targets
            menu.addItem(.separator())
            if edits.isInLibrary {
                let save = NSMenuItem(title: BatchWords.save(targets.count), action: edits.canBatch ? #selector(saveEdits) : nil, keyEquivalent: "")
                save.representedObject = targets
                menu.addItem(save)
            }
            menu.addItem(export)
        }
        // What's in Apple Photos isn't Finder's.
        if case .file(let clicked) = item.id {
            let selected = style == .grid ? collection.selectionIndexPaths.compactMap { path in if path.item < list.count, case .file(let url) = list[path.item].id { url } else { nil } } : [clicked]
            let show = NSMenuItem(title: "Show in Finder", action: #selector(showInFinder), keyEquivalent: "")
            show.representedObject = selected
            menu.addItem(.separator())
            menu.addItem(show)
        }
        for entry in menu.items { entry.target = self }
        return menu.items.isEmpty ? nil : menu
    }

    @objc private func openFromMenu(_ sender: NSMenuItem) { if let item = sender.representedObject as? PhotoItem { open?(item) } }
    @objc private func copyEdits(_ sender: NSMenuItem) { if let item = sender.representedObject as? PhotoItem { edits?.copyEdits(of: item) } }
    @objc private func pasteEdits(_ sender: NSMenuItem) { if let items = sender.representedObject as? [PhotoItem] { edits?.pasteEdits(onto: items) } }
    @objc private func applyPreset(_ sender: NSMenuItem) { if let (preset, items) = sender.representedObject as? (Preset, [PhotoItem]) { edits?.apply(preset.edits, preset: preset.name, to: items) } }
    @objc private func setHDR(_ sender: NSMenuItem) { if let (isOn, items) = sender.representedObject as? (Bool, [PhotoItem]) { edits?.setHDR(isOn, on: items) } }
    @objc private func revertEdits(_ sender: NSMenuItem) { if let items = sender.representedObject as? [PhotoItem] { edits?.revert(items) } }
    @objc private func exportPhotos(_ sender: NSMenuItem) { if let items = sender.representedObject as? [PhotoItem] { edits?.askHowToExport(items) } }
    @objc private func saveEdits(_ sender: NSMenuItem) { if let items = sender.representedObject as? [PhotoItem] { edits?.saveEdits(of: items) } }
    @objc private func showInFinder(_ sender: NSMenuItem) { if let urls = sender.representedObject as? [URL] { NSWorkspace.shared.activateFileViewerSelecting(urls) } }
}

/// The layout would put a scroller over the filmstrip.
private final class BareScrollView: NSScrollView {
    override var hasHorizontalScroller: Bool { get { false } set {} }
}

private final class PhotoCollectionView: NSCollectionView {
    weak var keeper: GridKeeper?

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 36, 49, 76:
            // Held down, it would go on in the photo.
            if !event.isARepeat, allowsMultipleSelection { keeper?.openChosen() }
        case 123...126:
            if keeper?.chooseFirst() != true { super.keyDown(with: event) }
        default: super.keyDown(with: event)
        }
    }

    override func mouseDown(with event: NSEvent) {
        super.mouseDown(with: event)
        guard allowsMultipleSelection, let path = indexPathForItem(at: convert(event.locationInWindow, from: nil)) else { return }
        if event.modifierFlags.isDisjoint(with: [.command, .shift]) { keeper?.chooseOnly(path) }
        // The one under the pointer, whichever was selected last.
        if event.clickCount == 2 { keeper?.open(at: path) }
    }

    override func menu(for event: NSEvent) -> NSMenu? { keeper?.menu(at: convert(event.locationInWindow, from: nil)) }
}
