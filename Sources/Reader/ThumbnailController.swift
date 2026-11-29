import PDFKit

/// Page thumbnails in the sidebar.
///
/// They have their own low-priority thread and use PDFKit. PDFium can only do one thing
/// at a time, so sharing it would make the page being read wait for thumbnails.
/// They also wait for that page to be sharp, because both still share the processor and memory.
/// Only the ones on screen are drawn, and nothing starts until they are first shown.
final class ThumbnailController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    private static let box = CGSize(width: 150, height: 190)
    /// Extra thumbnails drawn above and below the visible ones.
    private static let margin = 3

    private let snapshot: PDFSnapshot
    private let pageSizes: [CGSize]
    private let cache = ImageCache(megabytes: 32)
    /// Includes rows the table has prepared but not shown yet. The table doesn't return those,
    /// so if it were asked for them, they could miss their image and appear blank later.
    private let cells = NSHashTable<ThumbnailCell>.weakObjects()
    private var queue: RenderQueue?
    private var isSyncing = false
    private var retry: Timer?
    private var waitingSince: Date?
    /// True when the page being read is sharp.
    var isPageReady: () -> Bool = { true }
    let tableView = NSTableView()
    var onSelect: ((Int) -> Void)?

    init(snapshot: PDFSnapshot, pageSizes: [CGSize]) {
        self.snapshot = snapshot
        self.pageSizes = pageSizes
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    deinit { retry?.invalidate() }

    override func loadView() {
        tableView.addTableColumn(NSTableColumn(identifier: .init("page")))
        tableView.headerView = nil
        tableView.style = .sourceList
        tableView.rowHeight = Self.box.height + 36
        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.action = #selector(clicked)
        tableView.setAccessibilityLabel("Page thumbnails")
        let scroll = NSScrollView()
        scroll.documentView = tableView
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(requestVisible),
                                               name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        view = scroll
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        if tableView.selectedRow >= 0 { tableView.scrollRowToVisible(tableView.selectedRow) }
        requestVisible()
    }

    override func viewDidDisappear() {
        super.viewDidDisappear()
        queue?.setWanted([])
    }

    /// Also covers showing the sidebar again and resizing the window.
    override func viewDidLayout() {
        super.viewDidLayout()
        requestVisible()
    }

    func showCurrent(page: Int) {
        guard isViewLoaded, pageSizes.indices.contains(page), page != tableView.selectedRow else { return }
        isSyncing = true
        tableView.selectRowIndexes([page], byExtendingSelection: false)
        if isShown { tableView.scrollRowToVisible(page) }
        isSyncing = false
    }

    // MARK: Rendering

    private var isShown: Bool { view.window != nil && !view.isHiddenOrHasHiddenAncestor }

    private func key(_ page: Int) -> RenderKey {
        let size = pageSizes[page]
        let scale = min(Self.box.width / max(size.width, 1), Self.box.height / max(size.height, 1))
            * (view.window?.backingScaleFactor ?? 2)
        return RenderKey(page: page, scale: scale, x: 0, y: 0,
                         width: max(1, Int(ceil(size.width * scale))), height: max(1, Int(ceil(size.height * scale))))
    }

    private var visibleRows: Range<Int> {
        Range(tableView.rows(in: tableView.visibleRect)) ?? 0..<0
    }

    /// For the tests: true when every visible thumbnail is drawn.
    var isComplete: Bool {
        !visibleRows.isEmpty && visibleRows.allSatisfy {
            (tableView.view(atColumn: 0, row: $0, makeIfNecessary: false) as? ThumbnailCell)?.image != nil
        }
    }

    @objc private func requestVisible() {
        guard isShown, !pageSizes.isEmpty else {
            queue?.setWanted([])
            return
        }
        let visible = visibleRows
        guard !visible.isEmpty else { return }
        retry?.invalidate()
        retry = nil
        // Waits a second at most, in case the page can't be drawn.
        if !isPageReady(), Date().timeIntervalSince(waitingSince ?? Date()) < 1 {
            if waitingSince == nil { waitingSince = Date() }
            queue?.setWanted([])
            let timer = Timer(timeInterval: 0.05, repeats: false) { [weak self] _ in self?.requestVisible() }
            RunLoop.main.add(timer, forMode: .common)
            retry = timer
            return
        }
        waitingSince = nil
        if queue == nil {
            let snapshot = snapshot
            queue = RenderQueue(workers: 1, qualityOfService: .utility) { PDFKitRasterizer(snapshot: snapshot) }
            queue?.onImage = { [weak self] key, image in self?.received(key, image) }
        }
        let before = max(0, visible.lowerBound - Self.margin)..<visible.lowerBound
        let after = visible.upperBound..<min(pageSizes.count, visible.upperBound + Self.margin)
        queue?.setWanted((Array(visible) + Array(after) + Array(before)).map(key).filter { cache[$0] == nil })
    }

    private func received(_ key: RenderKey, _ image: PageImage) {
        cache[key] = image
        for cell in cells.allObjects where cell.page == key.page { cell.image = image }
    }

    // MARK: Table

    @objc private func clicked() {
        if tableView.clickedRow >= 0 { onSelect?(tableView.clickedRow) }
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        // Mouse clicks are handled by `clicked`; this is for the arrow keys.
        guard !isSyncing, NSApp.currentEvent?.type == .keyDown, tableView.selectedRow >= 0 else { return }
        onSelect?(tableView.selectedRow)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { pageSizes.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("thumbnail")
        let cell = tableView.makeView(withIdentifier: id, owner: nil) as? ThumbnailCell ?? ThumbnailCell()
        cell.identifier = id
        cells.add(cell)
        let size = pageSizes[row]
        let scale = min(Self.box.width / max(size.width, 1), Self.box.height / max(size.height, 1))
        cell.show(page: row, size: CGSize(width: size.width * scale, height: size.height * scale), image: cache[key(row)])
        return cell
    }
}

final class ThumbnailCell: NSTableCellView {
    private let picture = CALayer()
    private let label = NSTextField(labelWithString: "")
    private var pictureSize = CGSize.zero
    private(set) var page: Int?

    var image: PageImage? {
        didSet {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            picture.contents = image
            CATransaction.commit()
        }
    }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        picture.backgroundColor = .white // Blank page until the thumbnail is ready.
        picture.isOpaque = true
        picture.borderWidth = 0.5
        picture.borderColor = NSColor.gray.withAlphaComponent(0.5).cgColor
        layer?.addSublayer(picture)
        label.alignment = .center
        label.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        addSubview(label)
        textField = label
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func show(page: Int, size: CGSize, image: PageImage?) {
        self.page = page
        pictureSize = size
        label.stringValue = "\(page + 1)"
        setAccessibilityLabel("Page \(page + 1)")
        self.image = image
        needsLayout = true
    }

    override func layout() {
        super.layout()
        label.sizeToFit()
        let labelHeight = label.frame.height
        label.frame = CGRect(x: 0, y: 4, width: bounds.width, height: labelHeight)
        let area = CGRect(x: 0, y: labelHeight + 8, width: bounds.width, height: bounds.height - labelHeight - 14)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        picture.frame = CGRect(x: (area.midX - pictureSize.width / 2).rounded(), y: (area.midY - pictureSize.height / 2).rounded(),
                               width: pictureSize.width, height: pictureSize.height)
        CATransaction.commit()
    }
}
