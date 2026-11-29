import PDFKit

/// Table of contents in the sidebar.
final class OutlineController: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate {
    final class Item: NSObject {
        let title: String
        let page: Int?
        let point: CGPoint?
        private(set) var children: [Item] = []
        private(set) weak var parent: Item?

        init(_ outline: PDFOutline, document: PDFDocument, parent: Item?) {
            title = outline.label?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let destination = outline.destination ?? (outline.action as? PDFActionGoTo)?.destination
            page = destination?.page.map { document.index(for: $0) }.flatMap { $0 == NSNotFound ? nil : $0 }
            point = destination?.displayPoint
            self.parent = parent
            super.init()
            children = (0..<outline.numberOfChildren).compactMap { outline.child(at: $0) }
                .map { Item($0, document: document, parent: self) }
        }
    }

    let items: [Item]
    /// Entries with a page, sorted by page: used to find the current chapter.
    private let ordered: [Item]
    let outlineView = NSOutlineView()
    private var isSyncing = false
    var onSelect: ((Item) -> Void)?

    init(document: PDFDocument) {
        let root = document.outlineRoot
        items = (0..<(root?.numberOfChildren ?? 0)).compactMap { root?.child(at: $0) }
            .map { Item($0, document: document, parent: nil) }
        func flatten(_ items: [Item]) -> [Item] { items.flatMap { [$0] + flatten($0.children) } }
        ordered = flatten(items).filter { $0.page != nil }.enumerated()
            .sorted { ($0.element.page!, $0.offset) < ($1.element.page!, $1.offset) }.map(\.element)
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func loadView() {
        guard !items.isEmpty else {
            let label = NSTextField(wrappingLabelWithString: "This PDF has no table of contents.")
            label.textColor = .secondaryLabelColor
            label.alignment = .center
            label.translatesAutoresizingMaskIntoConstraints = false
            view = NSView()
            view.addSubview(label)
            NSLayoutConstraint.activate([
                label.centerYAnchor.constraint(equalTo: view.centerYAnchor),
                label.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
                label.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            ])
            return
        }
        let column = NSTableColumn(identifier: .init("title"))
        outlineView.addTableColumn(column)
        outlineView.outlineTableColumn = column
        outlineView.headerView = nil
        outlineView.style = .sourceList
        outlineView.rowSizeStyle = .default
        outlineView.indentationPerLevel = 12
        outlineView.dataSource = self
        outlineView.delegate = self
        outlineView.target = self
        outlineView.action = #selector(clicked)
        let scroll = NSScrollView()
        scroll.documentView = outlineView
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        view = scroll
        outlineView.reloadData()
        if items.count == 1 { outlineView.expandItem(items[0]) }
    }

    /// The entry that `page` belongs to.
    func item(forPage page: Int) -> Item? {
        var low = 0
        var high = ordered.count
        while low < high {
            let mid = (low + high) / 2
            if ordered[mid].page! <= page { low = mid + 1 } else { high = mid }
        }
        return low > 0 ? ordered[low - 1] : nil
    }

    /// Open entries, as titles from the top level down. Used when the document is reloaded.
    var expandedPaths: Set<[String]> {
        get {
            guard isViewLoaded, !items.isEmpty else { return [] }
            return Set((0..<outlineView.numberOfRows).compactMap { outlineView.item(atRow: $0) as? Item }
                .filter { outlineView.isItemExpanded($0) }.map(titlePath))
        }
        set {
            guard !items.isEmpty else { return }
            loadViewIfNeeded()
            func expand(_ items: [Item]) {
                for item in items where newValue.contains(titlePath(item)) {
                    outlineView.expandItem(item)
                    expand(item.children)
                }
            }
            expand(items)
        }
    }

    private func titlePath(_ item: Item) -> [String] {
        (item.parent.map(titlePath) ?? []) + [item.title]
    }

    func showCurrent(page: Int) {
        guard isViewLoaded, !ordered.isEmpty else { return }
        // If its parent is collapsed, highlight the closest visible ancestor.
        var item = item(forPage: page)
        if item == nil { return outlineView.deselectAll(nil) }
        while let candidate = item, outlineView.row(forItem: candidate) < 0 { item = candidate.parent }
        guard let item else { return }
        let row = outlineView.row(forItem: item)
        guard row != outlineView.selectedRow else { return }
        isSyncing = true
        outlineView.selectRowIndexes([row], byExtendingSelection: false)
        outlineView.scrollRowToVisible(row)
        isSyncing = false
    }

    private func open(row: Int) {
        guard row >= 0, let item = outlineView.item(atRow: row) as? Item else { return }
        onSelect?(item)
    }

    @objc private func clicked() { open(row: outlineView.clickedRow) }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        // Mouse clicks are handled by `clicked`; this is for the arrow keys.
        guard !isSyncing, NSApp.currentEvent?.type == .keyDown else { return }
        open(row: outlineView.selectedRow)
    }

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        (item as? Item)?.children.count ?? items.count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        (item as? Item)?.children[index] ?? items[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        !((item as? Item)?.children.isEmpty ?? true)
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let item = item as? Item else { return nil }
        let id = NSUserInterfaceItemIdentifier("cell")
        let cell = outlineView.makeView(withIdentifier: id, owner: nil) as? NSTableCellView ?? {
            let cell = NSTableCellView()
            cell.identifier = id
            let title = NSTextField(labelWithString: "")
            title.lineBreakMode = .byTruncatingTail
            title.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(title)
            cell.textField = title
            NSLayoutConstraint.activate([
                title.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
                title.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2),
                title.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
            return cell
        }()
        cell.textField?.stringValue = item.title
        cell.toolTip = item.page.map { "\(item.title) (page \($0 + 1))" } ?? item.title
        return cell
    }
}

extension PDFDestination {
    /// Top-left page coordinates, or nil when the destination doesn't specify a position.
    var displayPoint: CGPoint? {
        guard let page, point.y < 1e6, point.y > -1e6 else { return nil } // kPDFDestinationUnspecifiedValue is huge.
        let x = abs(point.x) < 1e6 ? point.x : page.bounds(for: .cropBox).minX
        let result = page.displayPoint(fromPage: CGPoint(x: x, y: point.y))
        // Some PDFs use 0 to mean "top of the page".
        return result.y >= page.displaySize.height - 1 ? nil : result
    }
}
