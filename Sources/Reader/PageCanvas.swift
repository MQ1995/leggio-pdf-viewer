import PDFKit

extension PDFPage {
    func displayRect(_ rect: CGRect) -> CGRect {
        let r = rect.applying(transform(for: .cropBox))
        return CGRect(x: r.minX, y: displaySize.height - r.maxY, width: r.width, height: r.height)
    }

    func pagePoint(fromDisplay point: CGPoint) -> CGPoint {
        CGPoint(x: point.x, y: displaySize.height - point.y).applying(transform(for: .cropBox).inverted())
    }

    func displayPoint(fromPage point: CGPoint) -> CGPoint {
        let p = point.applying(transform(for: .cropBox))
        return CGPoint(x: p.x, y: displaySize.height - p.y)
    }
}

/// Document view. Never draws by itself: it positions layers whose bitmaps come from RenderQueue.
/// The scroll view scales those layers on the GPU while pinching.
final class PageCanvas: NSView {
    private final class PageLayer {
        let root = CALayer()
        let preview = CALayer()
        let tileContainer = CALayer()
        let hits = CAShapeLayer()
        let currentHit = CAShapeLayer()
        let selection = CAShapeLayer()
        var tiles: [RenderKey: CALayer] = [:]
    }

    private static let previewScale: CGFloat = 1
    private static let tileSize = 1536

    let document: PDFDocument
    let pageSizes: [CGSize]
    var layout: PageLayout {
        didSet {
            setFrameSize(layout.contentSize)
            pageLayers.values.forEach { $0.root.removeFromSuperlayer() }
            pageLayers.removeAll()
            refresh()
        }
    }
    /// Pixels per point of the sharp tiles. Doesn't change during a pinch.
    private(set) var renderScale: CGFloat = 1
    var isZooming = false
    var onLink: ((PDFAnnotation) -> Void)?
    /// Receives the text to find and where it's selected.
    var onFind: ((String, SearchHit) -> Void)?
    // Replaced by the tests, which must not touch the user's clipboard or browser.
    var pasteboard = NSPasteboard.general
    var openURL: (URL) -> Void = { NSWorkspace.shared.open($0) }

    private let queue: RenderQueue
    private let tileCache = ImageCache(megabytes: 128)
    private let previewCache = ImageCache(megabytes: 48)
    private var pageLayers: [Int: PageLayer] = [:]
    private var hitsByPage: [Int: [SearchHit]] = [:]
    private var currentHit: SearchHit?
    private(set) var selection: PDFSelection?
    /// What a drag selects: letters, or whole words or lines after a double or triple click.
    private enum Granularity { case letter, word, line }
    private var granularity = Granularity.letter
    private var anchor: (page: PDFPage, point: CGPoint)?
    private var pressedLink: PDFAnnotation?
    private var didDrag = false

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {}

    init(document: PDFDocument, pageSizes: [CGSize], layout: PageLayout, queue: RenderQueue) {
        self.document = document
        self.pageSizes = pageSizes
        self.layout = layout
        self.queue = queue
        super.init(frame: CGRect(origin: .zero, size: layout.contentSize))
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        queue.onImage = { [weak self] key, image in self?.received(key, image) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: Rendering

    func settle(scale: CGFloat) {
        isZooming = false
        renderScale = scale
        refresh()
    }

    /// True when everything on screen is drawn at the current zoom level.
    var isSharp: Bool {
        guard !isZooming, let visible = enclosingScrollView?.contentView.documentVisibleRect else { return false }
        return layout.pages(in: visible).allSatisfy { page in
            guard let layers = pageLayers[page], layers.preview.contents != nil else { return false }
            return tileKeys(page: page, in: visible).allSatisfy { layers.tiles[$0] != nil }
        }
    }

    private func previewKey(_ page: Int) -> RenderKey {
        let size = pageSizes[page]
        return RenderKey(page: page, scale: Self.previewScale, x: 0, y: 0,
                         width: max(1, Int(ceil(size.width * Self.previewScale))),
                         height: max(1, Int(ceil(size.height * Self.previewScale))))
    }

    private func received(_ key: RenderKey, _ image: PageImage) {
        if key == previewKey(key.page) { previewCache[key] = image } else { tileCache[key] = image }
        refresh(justRendered: (key, image))
    }

    /// Sharp tiles covering `area` (document coordinates).
    private func tileKeys(page: Int, in area: CGRect) -> [RenderKey] {
        guard renderScale > Self.previewScale, let frame = layout.frame(ofPage: page) else { return [] }
        let local = area.intersection(frame).offsetBy(dx: -frame.minX, dy: -frame.minY)
        guard !local.isNull, !local.isEmpty else { return [] }
        let size = Self.tileSize
        let width = Int(ceil(frame.width * renderScale))
        let height = Int(ceil(frame.height * renderScale))
        let columns = max(0, Int(local.minX * renderScale) / size)...min((width - 1) / size, Int(local.maxX * renderScale) / size)
        let rows = max(0, Int(local.minY * renderScale) / size)...min((height - 1) / size, Int(local.maxY * renderScale) / size)
        return rows.flatMap { row in
            columns.map { column in
                RenderKey(page: page, scale: renderScale, x: column * size, y: row * size,
                          width: min(size, width - column * size), height: min(size, height - row * size))
            }
        }
    }

    func refresh() { refresh(justRendered: nil) }

    private func refresh(justRendered: (key: RenderKey, image: PageImage)?) {
        guard let clip = enclosingScrollView?.contentView else { return }
        let visible = clip.documentVisibleRect
        guard visible.width > 0, visible.height > 0 else { return }
        let nearby = visible.insetBy(dx: 0, dy: -visible.height)
        let visiblePages = layout.pages(in: visible)
        let nearbyPages = layout.pages(in: nearby)
        func cached(_ key: RenderKey, _ cache: ImageCache) -> PageImage? {
            justRendered?.key == key ? justRendered?.image : cache[key]
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        let keep = Set(nearbyPages)
        for (page, layers) in pageLayers where !keep.contains(page) {
            layers.root.removeFromSuperlayer()
            pageLayers[page] = nil
        }

        var wantedPreviews: [RenderKey] = []
        var wantedTiles: [RenderKey] = []
        var wantedLater: [RenderKey] = []
        let visibleSet = Set(visiblePages)
        for page in visiblePages + nearbyPages.filter({ !visibleSet.contains($0) }) {
            let layers = pageLayers[page] ?? makeLayers(page)
            let isVisible = visibleSet.contains(page)
            if layers.preview.contents == nil {
                let key = previewKey(page)
                if let image = cached(key, previewCache) {
                    layers.preview.contents = image
                } else if isVisible {
                    wantedPreviews.append(key)
                } else {
                    wantedLater.append(key)
                }
            }
            guard !isZooming else { continue }

            let needed = tileKeys(page: page, in: visible)
            let optional = tileKeys(page: page, in: nearby)
            var allNeededReady = true
            for key in optional where layers.tiles[key] == nil {
                let isNeeded = needed.contains(key)
                if let image = cached(key, tileCache) {
                    layers.tiles[key] = addTile(key, image, to: layers)
                } else {
                    if isNeeded { allNeededReady = false }
                    if isNeeded { wantedTiles.append(key) } else { wantedLater.append(key) }
                }
            }
            // Tiles from the previous zoom stay up until the sharp ones replace them.
            let optionalSet = Set(optional)
            for (key, layer) in layers.tiles where !optionalSet.contains(key) && (key.scale == renderScale || allNeededReady) {
                layer.removeFromSuperlayer()
                layers.tiles[key] = nil
            }
        }
        queue.setWanted(wantedPreviews + wantedTiles + wantedLater)
    }

    private func makeLayers(_ page: Int) -> PageLayer {
        let layers = PageLayer()
        let frame = layout.frame(ofPage: page)!
        let bounds = CGRect(origin: .zero, size: frame.size)
        layers.root.frame = frame
        layers.root.backgroundColor = .white
        layers.preview.isOpaque = true
        layers.preview.frame = bounds
        layers.tileContainer.frame = bounds
        for shape in [layers.hits, layers.currentHit, layers.selection] { shape.frame = bounds }
        layers.hits.fillColor = NSColor.systemYellow.withAlphaComponent(0.3).cgColor
        // Mostly an outline, so the text stays easy to read.
        layers.currentHit.fillColor = NSColor.systemOrange.withAlphaComponent(0.2).cgColor
        layers.currentHit.strokeColor = NSColor.systemOrange.cgColor
        layers.currentHit.lineWidth = 1.5
        layers.selection.fillColor = NSColor.systemBlue.withAlphaComponent(0.3).cgColor
        for child in [layers.preview, layers.tileContainer, layers.hits, layers.currentHit, layers.selection] {
            layers.root.addSublayer(child)
        }
        layer?.addSublayer(layers.root)
        pageLayers[page] = layers
        updateOverlays(page)
        return layers
    }

    private func addTile(_ key: RenderKey, _ image: PageImage, to layers: PageLayer) -> CALayer {
        let tile = CALayer()
        let origin = layers.root.frame.origin
        // Aligned to physical pixels, otherwise text would look slightly blurred.
        let dx = (origin.x * key.scale).rounded() / key.scale - origin.x
        let dy = (origin.y * key.scale).rounded() / key.scale - origin.y
        tile.frame = CGRect(x: CGFloat(key.x) / key.scale + dx, y: CGFloat(key.y) / key.scale + dy,
                            width: CGFloat(key.width) / key.scale, height: CGFloat(key.height) / key.scale)
        tile.contents = image
        tile.isOpaque = true
        tile.edgeAntialiasingMask = [] // No hairlines between tiles.
        layers.tileContainer.addSublayer(tile)
        return tile
    }

    // MARK: Overlays

    private func path(_ rects: [CGRect]) -> CGPath {
        let path = CGMutablePath()
        path.addRects(rects)
        return path
    }

    private func updateOverlays(_ page: Int) {
        guard let layers = pageLayers[page], let pdfPage = document.page(at: page) else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layers.hits.path = path((hitsByPage[page] ?? []).flatMap(\.rects))
        layers.currentHit.path = currentHit?.page == page ? path(currentHit!.rects.map { $0.insetBy(dx: -1.5, dy: -1) }) : nil
        if let selection, selection.pages.contains(pdfPage) {
            layers.selection.path = path(selection.selectionsByLine()
                .filter { $0.pages.contains(pdfPage) }
                .map { pdfPage.displayRect($0.bounds(for: pdfPage)) })
        } else {
            layers.selection.path = nil
        }
        CATransaction.commit()
    }

    func showHits(_ hits: [SearchHit], current: SearchHit?) {
        hitsByPage = Dictionary(grouping: hits, by: \.page)
        currentHit = current
        pageLayers.keys.forEach(updateOverlays)
    }

    private func select(_ newSelection: PDFSelection?) {
        selection = newSelection
        pageLayers.keys.forEach(updateOverlays)
    }

    // MARK: Mouse, selection and links

    private func hitTest(_ event: NSEvent) -> (page: PDFPage, point: CGPoint, inside: Bool)? {
        let location = convert(event.locationInWindow, from: nil)
        guard let index = layout.nearestPage(to: location), let frame = layout.frame(ofPage: index),
              let page = document.page(at: index) else { return nil }
        let local = CGPoint(x: location.x - frame.minX, y: location.y - frame.minY)
        return (page, page.pagePoint(fromDisplay: local), frame.contains(location))
    }

    private func link(_ event: NSEvent) -> PDFAnnotation? {
        guard let hit = hitTest(event), hit.inside, let annotation = hit.page.annotation(at: hit.point),
              annotation.type == "Link" else { return nil }
        return annotation
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        didDrag = false
        pressedLink = link(event)
        guard pressedLink == nil, let hit = hitTest(event) else { return }
        if event.clickCount == 1, event.modifierFlags.contains(.shift), anchor != nil {
            extendSelection(to: hit.page, at: hit.point)
            return
        }
        switch event.clickCount {
        case 2: granularity = .word
        case 3...: granularity = .line
        default: granularity = .letter
        }
        anchor = (hit.page, hit.point)
        select(unit(on: hit.page, at: hit.point))
    }

    /// The word or line at a point. Nil when selecting letters, or where there's no text.
    private func unit(on page: PDFPage, at point: CGPoint) -> PDFSelection? {
        switch granularity {
        case .letter: nil
        case .word: page.selectionForWord(at: point)
        case .line: page.selectionForLine(at: point)
        }
    }

    /// Selects from the anchor to a point, including the whole word or line at both ends.
    private func extendSelection(to page: PDFPage, at point: CGPoint) {
        guard let anchor else { return }
        let between = document.selection(from: anchor.page, at: anchor.point, to: page, at: point)
        let ends = [unit(on: anchor.page, at: anchor.point), unit(on: page, at: point)].compactMap { $0 }
        guard !ends.isEmpty else { return select(between) }
        let whole = PDFSelection(document: document)
        whole.add(ends + [between].compactMap { $0 }) // Text that overlaps is only included once.
        select(whole)
    }

    override func mouseDragged(with event: NSEvent) {
        didDrag = true
        guard pressedLink == nil, anchor != nil, let hit = hitTest(event) else { return }
        autoscroll(with: event)
        extendSelection(to: hit.page, at: hit.point)
    }

    override func mouseUp(with event: NSEvent) {
        if let pressedLink, !didDrag { onLink?(pressedLink) }
        pressedLink = nil
    }

    override func mouseMoved(with event: NSEvent) {
        guard let hit = hitTest(event), hit.inside else { return NSCursor.arrow.set() }
        (link(event) == nil ? NSCursor.iBeam : NSCursor.pointingHand).set()
    }

    // MARK: Context menu

    /// Something to do with the selected text. The Edit menu and the context menu share these,
    /// so their shortcuts always match.
    struct TextAction {
        let title: String
        let selector: Selector
        let key: String
        var modifiers: NSEvent.ModifierFlags = .command

        func makeItem() -> NSMenuItem {
            let item = NSMenuItem(title: title, action: selector, keyEquivalent: key)
            item.keyEquivalentModifierMask = modifiers
            return item
        }
    }

    static let copyActions = [
        TextAction(title: "Copy", selector: #selector(copy(_:)), key: "c"),
        TextAction(title: "Copy Without Line Breaks", selector: #selector(copyWithoutLineBreaks(_:)), key: "c",
                   modifiers: [.command, .shift]),
    ]

    /// These only make sense for a word or a short phrase.
    static let searchActions = [
        // Control-Command-D is taken by macOS, which looks up the word under the pointer instead.
        TextAction(title: "Look Up", selector: #selector(lookUp(_:)), key: "d", modifiers: [.command, .shift]),
        TextAction(title: "Find in Document", selector: #selector(findInDocument(_:)), key: "e"),
        TextAction(title: "Search with Google", selector: #selector(searchWeb(_:)), key: "l", modifiers: [.command, .shift]),
    ]

    override func menu(for event: NSEvent) -> NSMenu? {
        window?.makeFirstResponder(self)
        selectWordForMenu(event)
        guard hasSelectedText else { return nil }
        let menu = NSMenu()
        func add(_ actions: [TextAction]) {
            for item in actions.map({ $0.makeItem() }) where isEnabled(item.action) {
                item.target = self
                if item.action == #selector(lookUp(_:)), let text = shortSelectedText {
                    item.title += " “\(text.count > 30 ? text.prefix(29) + "…" : text)”"
                }
                menu.addItem(item)
            }
        }
        add(Self.copyActions)
        if selectedLength <= Self.searchLimit {
            menu.addItem(.separator())
            add(Self.searchActions)
        }
        return menu
    }

    /// Selects the word under the pointer, unless it's already part of the selection.
    private func selectWordForMenu(_ event: NSEvent) {
        guard let hit = hitTest(event), hit.inside else { return }
        func contains(_ selection: PDFSelection?) -> Bool {
            selection?.selectionsByLine().contains {
                $0.pages.contains(hit.page) && $0.bounds(for: hit.page).insetBy(dx: -2, dy: -2).contains(hit.point)
            } ?? false
        }
        guard !contains(selection), let word = hit.page.selectionForWord(at: hit.point), contains(word) else { return }
        granularity = .word
        anchor = (hit.page, hit.point)
        select(word)
    }

    private var hasSelectedText: Bool {
        selection?.string?.contains { !$0.isWhitespace } ?? false
    }

    private static let lookUpLimit = 60
    private static let searchLimit = 200

    /// Quick enough to check whenever a menu or shortcut is used, without rebuilding paragraphs.
    private var selectedLength: Int {
        selection?.string?.split(whereSeparator: \.isWhitespace).joined(separator: " ").count ?? 0
    }

    private func isEnabled(_ action: Selector?) -> Bool {
        switch action {
        case #selector(copy(_:)), #selector(copyWithoutLineBreaks(_:)): hasSelectedText
        case #selector(lookUp(_:)): (1...Self.lookUpLimit).contains(selectedLength)
        case #selector(findInDocument(_:)), #selector(searchWeb(_:)): (1...Self.searchLimit).contains(selectedLength)
        default: true
        }
    }

    /// The selection on one line. Nil if it's empty or too long to look up or search for.
    private var shortSelectedText: String? {
        guard let selection, (1...Self.searchLimit).contains(selectedLength) else { return nil }
        let text = ParagraphText.text(of: selection).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return text.isEmpty ? nil : text
    }

    private func copy(text: String) {
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    @objc func copy(_ sender: Any?) {
        guard hasSelectedText, let text = selection?.string else { return }
        copy(text: text)
    }

    @objc func copyWithoutLineBreaks(_ sender: Any?) {
        guard hasSelectedText, let selection else { return }
        copy(text: ParagraphText.text(of: selection))
    }

    @objc func lookUp(_ sender: Any?) {
        guard isEnabled(#selector(lookUp(_:))), let text = shortSelectedText,
              let line = selection?.selectionsByLine().first, let page = line.pages.first,
              let frame = layout.frame(ofPage: document.index(for: page)) else { return }
        let box = page.displayRect(line.bounds(for: page)).offsetBy(dx: frame.minX, dy: frame.minY)
        scrollToVisible(box.insetBy(dx: -20, dy: -20)) // With the shortcut, it may be off screen.
        let font = NSFont.systemFont(ofSize: max(box.height * 0.8, 1))
        // The position is the start of the text's baseline.
        showDefinition(for: NSAttributedString(string: text, attributes: [.font: font]),
                       at: CGPoint(x: box.minX, y: box.maxY - box.height * 0.2))
    }

    @objc func findInDocument(_ sender: Any?) {
        guard let text = shortSelectedText, let selection, let page = selection.pages.first else { return }
        let rects = selection.selectionsByLine().filter { $0.pages.contains(page) }.map { page.displayRect($0.bounds(for: page)) }
        onFind?(text, SearchHit(page: document.index(for: page), rects: rects))
    }

    /// The text only leaves the Mac when this is chosen.
    @objc func searchWeb(_ sender: Any?) {
        guard let text = shortSelectedText else { return }
        var components = URLComponents(string: "https://www.google.com/search")!
        components.queryItems = [URLQueryItem(name: "q", value: text)]
        // URLComponents leaves "+" as it is, but in a search it means a space.
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        if let url = components.url { openURL(url) }
    }

    /// Two-finger double tap: zoom to the page under the pointer.
    override func rectForSmartMagnification(at location: NSPoint, in visibleRect: NSRect) -> NSRect {
        guard let page = layout.nearestPage(to: location), let frame = layout.frame(ofPage: page) else { return .zero }
        return frame
    }
}

extension PageCanvas: NSMenuItemValidation {
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        isEnabled(item.action)
    }
}
