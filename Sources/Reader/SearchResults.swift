import AppKit

/// Search match, already converted to top-left page coordinates.
struct SearchHit {
    /// Stays the same while results from earlier pages are still being added.
    struct ID: Hashable {
        let page: Int
        let location: Int
    }

    /// The match and the words around it.
    struct Snippet: Equatable {
        let before: String
        let match: String
        let after: String
    }

    let page: Int
    let rects: [CGRect]
    /// Where the match starts in the page's text.
    var location = 0
    var snippet = Snippet(before: "", match: "", after: "")

    var id: ID { ID(page: page, location: location) }
}

extension SearchHit.Snippet {
    /// `text` must not contain line breaks. There's less text before the match than after it,
    /// so the match is always on the first lines.
    init(_ text: NSString, range: NSRange, before: Int = 18, after: Int = 70) {
        func isSpace(_ index: Int) -> Bool { text.character(at: index) == 32 }
        var start = max(0, range.location - before)
        var end = min(text.length, NSMaxRange(range) + after)
        // Don't cut words, unless there's no space to cut at.
        if start > 0, let space = (start..<range.location).first(where: isSpace) { start = space + 1 }
        if end < text.length, let space = (NSMaxRange(range)..<end).last(where: isSpace) { end = space }
        // Don't cut characters made of several units, such as emoji.
        if start > 0, start < text.length { start = text.rangeOfComposedCharacterSequence(at: start).location }
        if end < text.length { end = text.rangeOfComposedCharacterSequence(at: end).location }
        start = min(start, range.location)
        end = max(end, NSMaxRange(range))
        while start < range.location, isSpace(start) { start += 1 }
        func clean(_ part: NSRange) -> String {
            text.substring(with: part).replacingOccurrences(of: " +", with: " ", options: .regularExpression)
        }
        self.init(before: (start > 0 ? "…" : "") + clean(NSRange(location: start, length: range.location - start)),
                  match: clean(range),
                  after: clean(NSRange(location: NSMaxRange(range), length: end - NSMaxRange(range))) + (end < text.length ? "…" : ""))
    }
}

/// Bar below the toolbar. Only shown during a search.
final class FindBar: NSView {
    static let height: CGFloat = 36

    private let label = NSTextField(labelWithString: "")
    private let spinner = NSProgressIndicator()
    private let previous: NSButton
    private let next: NSButton
    var onPrevious: (() -> Void)?
    var onNext: (() -> Void)?
    var onDone: (() -> Void)?

    var status: String { label.stringValue }
    var isBusy: Bool { !spinner.isHidden }

    init() {
        func button(_ symbol: String, _ title: String) -> NSButton {
            let button = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: title)!, target: nil, action: nil)
            button.bezelStyle = .accessoryBarAction
            return button
        }
        previous = button("chevron.up", "Previous Result")
        next = button("chevron.down", "Next Result")
        super.init(frame: .zero)

        let background = NSBox()
        background.boxType = .custom
        background.borderWidth = 0
        background.fillColor = .windowBackgroundColor
        let line = NSBox()
        line.boxType = .separator
        let done = NSButton(title: "Done", target: self, action: #selector(doneClicked))
        done.bezelStyle = .accessoryBarAction
        done.toolTip = "Close Search (Esc)"
        previous.toolTip = "Previous Result (⇧⌘G)"
        next.toolTip = "Next Result (⌘G)"
        for (button, action) in [(previous, #selector(previousClicked)), (next, #selector(nextClicked))] {
            button.target = self
            button.action = action
        }
        label.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        label.lineBreakMode = .byTruncatingMiddle
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isHidden = true

        let left = NSStackView(views: [label, spinner])
        let right = NSStackView(views: [previous, next, done])
        left.spacing = 8
        right.spacing = 6
        for child in [background, line, left, right] {
            child.translatesAutoresizingMaskIntoConstraints = false
            addSubview(child)
        }
        NSLayoutConstraint.activate([
            background.topAnchor.constraint(equalTo: topAnchor),
            background.bottomAnchor.constraint(equalTo: bottomAnchor),
            background.leadingAnchor.constraint(equalTo: leadingAnchor),
            background.trailingAnchor.constraint(equalTo: trailingAnchor),
            line.leadingAnchor.constraint(equalTo: leadingAnchor),
            line.trailingAnchor.constraint(equalTo: trailingAnchor),
            line.bottomAnchor.constraint(equalTo: bottomAnchor),
            left.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            left.centerYAnchor.constraint(equalTo: centerYAnchor),
            left.trailingAnchor.constraint(lessThanOrEqualTo: right.leadingAnchor, constant: -12),
            right.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            right.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func update(query: String, current: Int?, count: Int, isSearching: Bool) {
        if count > 0 {
            label.stringValue = (current.map { "\($0 + 1) of " } ?? "") + "\(count)" + (isSearching ? "+" : "")
                + (current == nil ? (count == 1 ? " result" : " results") : "")
        } else {
            label.stringValue = isSearching ? "Searching…" : "No results for “\(query)”"
        }
        label.textColor = count > 0 ? .labelColor : .secondaryLabelColor
        previous.isEnabled = count > 0
        next.isEnabled = count > 0
        if isSearching != isBusy {
            spinner.isHidden = !isSearching
            if isSearching { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
        }
    }

    @objc private func previousClicked() { onPrevious?() }
    @objc private func nextClicked() { onNext?() }
    @objc private func doneClicked() { onDone?() }
}

/// Search results in the sidebar, grouped by chapter.
final class SearchResultsController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    private enum Row {
        case chapter(OutlineController.Item, count: Int)
        case hit(SearchHit)

        /// The same for a chapter even when its number of results changes.
        var key: AnyHashable {
            switch self {
            case .chapter(let item, _): ObjectIdentifier(item)
            case .hit(let hit): hit.id
            }
        }
    }

    private final class Table: NSTableView {
        var onCancel: (() -> Void)?

        override func keyDown(with event: NSEvent) {
            if event.keyCode == 53 { onCancel?() } else { super.keyDown(with: event) } // Esc
        }
    }

    /// Results arrive in dozens of batches, so the list isn't rebuilt for each one.
    private static let interval: TimeInterval = 0.15

    private var rows: [Row] = []
    private var rowByID: [SearchHit.ID: Int] = [:]
    private var pending: [SearchHit] = []
    private var current: SearchHit.ID?
    private var timer: Timer?
    private var isSyncing = false
    private let table = Table()
    private let placeholder = NSTextField(wrappingLabelWithString: "")
    var tableView: NSTableView { table }

    /// The chapter a page belongs to, if the document has a table of contents.
    var chapter: (Int) -> OutlineController.Item? = { _ in nil }
    var onSelect: ((SearchHit.ID) -> Void)?
    var onCancel: (() -> Void)?
    /// For the tests.
    private(set) var rebuilds = 0

    deinit { timer?.invalidate() }

    override func loadView() {
        table.addTableColumn(NSTableColumn(identifier: .init("result")))
        table.headerView = nil
        table.style = .sourceList
        table.floatsGroupRows = false // They could cover the results below them.
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(clicked)
        table.onCancel = { [weak self] in self?.onCancel?() }
        table.setAccessibilityLabel("Search results")
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        placeholder.textColor = .secondaryLabelColor
        placeholder.alignment = .center
        view = NSView()
        for child in [scroll, placeholder] {
            child.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(child)
        }
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            placeholder.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            placeholder.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            placeholder.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
        ])
        rebuild()
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        showCurrent()
    }

    // MARK: Updating

    /// `hits` must be in page order.
    func update(_ hits: [SearchHit], current newCurrent: SearchHit.ID?, isSearching: Bool) {
        let isNewCurrent = newCurrent != current
        let hitsChanged = hits.count != pending.count || hits.first?.id != pending.first?.id || hits.last?.id != pending.last?.id
        current = newCurrent
        placeholder.stringValue = hits.isEmpty ? (isSearching ? "Searching…" : "No results") : ""
        if hitsChanged {
            pending = hits
            // The first results, a cleared list and the final one are shown straight away.
            if rows.isEmpty || hits.isEmpty || !isSearching {
                rebuild()
            } else if timer == nil {
                let timer = Timer(timeInterval: Self.interval, repeats: false) { [weak self] _ in self?.rebuild() }
                RunLoop.main.add(timer, forMode: .common)
                self.timer = timer
            }
        } else if !isSearching, timer != nil {
            rebuild()
        }
        if isNewCurrent { showCurrent() }
    }

    private func rebuild() {
        timer?.invalidate()
        timer = nil
        rebuilds += 1
        var newRows: [Row] = []
        var index = 0
        while index < pending.count {
            let item = chapter(pending[index].page)
            var end = index + 1
            while end < pending.count, pending[end].page == pending[end - 1].page || chapter(pending[end].page) === item { end += 1 }
            if let item { newRows.append(.chapter(item, count: end - index)) }
            newRows += pending[index..<end].map(Row.hit)
            index = end
        }

        // Results can be added above the ones on screen, which must not move.
        let anchor = firstVisibleHit()
        let oldRows = rows
        rows = newRows
        rowByID = [:]
        for (row, content) in rows.enumerated() {
            if case .hit(let hit) = content { rowByID[hit.id] = row }
        }
        guard isViewLoaded else { return }
        isSyncing = true
        if let added = Self.addedRows(from: oldRows, to: newRows) {
            // Much faster than reloading, which would make every visible row again.
            table.insertRows(at: added, withAnimation: [])
            updateChapterCounts(from: oldRows)
        } else {
            table.reloadData()
        }
        if let row = current.flatMap({ rowByID[$0] }), row != table.selectedRow {
            table.selectRowIndexes([row], byExtendingSelection: false)
        }
        isSyncing = false
        if let anchor, let row = rowByID[anchor.id], let clip = table.enclosingScrollView?.contentView {
            clip.scroll(to: CGPoint(x: clip.bounds.minX, y: table.rect(ofRow: row).minY + anchor.offset))
            table.enclosingScrollView?.reflectScrolledClipView(clip)
        } else {
            showCurrent()
        }
    }

    /// Which rows are new, or nil if any old one was removed or moved.
    private static func addedRows(from old: [Row], to new: [Row]) -> IndexSet? {
        guard !old.isEmpty else { return nil }
        var added = IndexSet()
        var next = 0
        for (index, row) in new.enumerated() {
            if next < old.count, old[next].key == row.key { next += 1 } else { added.insert(index) }
        }
        return next == old.count ? added : nil
    }

    private func updateChapterCounts(from oldRows: [Row]) {
        var oldCounts: [AnyHashable: Int] = [:]
        for row in oldRows {
            if case .chapter(_, let count) = row { oldCounts[row.key] = count }
        }
        let changed = rows.indices.filter { index in
            guard case .chapter(_, let count) = rows[index], let old = oldCounts[rows[index].key] else { return false }
            return count != old
        }
        if !changed.isEmpty { table.reloadData(forRowIndexes: IndexSet(changed), columnIndexes: [0]) }
    }

    /// For the tests: how far a result is from the top of the visible part of the list.
    func distanceFromTop(_ id: SearchHit.ID) -> CGFloat? {
        guard let row = rowByID[id], let clip = table.enclosingScrollView?.contentView else { return nil }
        return table.rect(ofRow: row).minY - clip.bounds.minY
    }

    func firstVisibleHit() -> (id: SearchHit.ID, offset: CGFloat)? {
        guard isViewLoaded, view.window != nil, !rows.isEmpty, let clip = table.enclosingScrollView?.contentView,
              let visible = Range(table.rows(in: clip.documentVisibleRect)) else { return nil }
        for row in visible where rows.indices.contains(row) {
            if case .hit(let hit) = rows[row] { return (hit.id, clip.bounds.minY - table.rect(ofRow: row).minY) }
        }
        return nil
    }

    private func showCurrent() {
        guard isViewLoaded else { return }
        isSyncing = true
        if let row = current.flatMap({ rowByID[$0] }) {
            table.selectRowIndexes([row], byExtendingSelection: false)
            table.scrollRowToVisible(row)
        } else {
            table.deselectAll(nil)
        }
        isSyncing = false
    }

    // MARK: Table

    private func select(row: Int) {
        guard rows.indices.contains(row), case .hit(let hit) = rows[row] else { return }
        onSelect?(hit.id)
    }

    @objc private func clicked() { select(row: table.clickedRow) }

    func tableViewSelectionDidChange(_ notification: Notification) {
        // Mouse clicks are handled by `clicked`; this is for the arrow keys.
        guard !isSyncing, NSApp.currentEvent?.type == .keyDown else { return }
        select(row: table.selectedRow)
    }

    private func isChapter(_ row: Int) -> Bool {
        if case .chapter = rows[row] { true } else { false }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool { isChapter(row) }
    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { !isChapter(row) }
    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat { isChapter(row) ? 26 : 58 }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        func reuse<Cell: NSTableCellView>(_ name: String, _ make: () -> Cell) -> Cell {
            let id = NSUserInterfaceItemIdentifier(name)
            let cell = tableView.makeView(withIdentifier: id, owner: nil) as? Cell ?? make()
            cell.identifier = id
            return cell
        }
        switch rows[row] {
        case .chapter(let item, let count):
            let cell = reuse("chapter", ChapterCell.init)
            cell.show(title: item.title, count: count)
            return cell
        case .hit(let hit):
            let cell = reuse("hit", ResultCell.init)
            cell.show(hit)
            return cell
        }
    }
}

private final class ChapterCell: NSTableCellView {
    private let title = NSTextField(labelWithString: "")
    private let count = NSTextField(labelWithString: "")

    init() {
        super.init(frame: .zero)
        title.lineBreakMode = .byTruncatingTail
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for label in [title, count] {
            label.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
            label.textColor = .secondaryLabelColor
            label.translatesAutoresizingMaskIntoConstraints = false
            addSubview(label)
            label.centerYAnchor.constraint(equalTo: centerYAnchor).isActive = true
        }
        NSLayoutConstraint.activate([
            title.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            title.trailingAnchor.constraint(lessThanOrEqualTo: count.leadingAnchor, constant: -6),
            count.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func show(title newTitle: String, count newCount: Int) {
        title.stringValue = newTitle
        count.stringValue = "\(newCount)"
        toolTip = newTitle
        setAccessibilityLabel("\(newTitle), \(newCount) \(newCount == 1 ? "result" : "results")")
    }
}

final class ResultCell: NSTableCellView {
    private let page = NSTextField(labelWithString: "")
    private let snippet = NSTextField(wrappingLabelWithString: "")
    private var hit: SearchHit?

    /// The sidebar would replace the match's style in a cell's standard text field, so this
    /// one isn't. That means changing the color of selected rows here.
    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { if backgroundStyle != oldValue { update() } }
    }

    /// For the tests.
    var text: NSAttributedString { snippet.attributedStringValue }

    init() {
        super.init(frame: .zero)
        page.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        page.textColor = .secondaryLabelColor
        snippet.isSelectable = false // Clicks have to reach the table.
        snippet.maximumNumberOfLines = 2
        snippet.cell?.truncatesLastVisibleLine = true
        for label in [page, snippet] {
            label.translatesAutoresizingMaskIntoConstraints = false
            addSubview(label)
            NSLayoutConstraint.activate([
                label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
                label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
            ])
        }
        NSLayoutConstraint.activate([
            page.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            snippet.topAnchor.constraint(equalTo: page.bottomAnchor, constant: 1),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func show(_ newHit: SearchHit) {
        hit = newHit
        update()
    }

    private func update() {
        guard let hit else { return }
        let isEmphasized = backgroundStyle == .emphasized
        let color = isEmphasized ? NSColor.alternateSelectedControlTextColor : .labelColor
        page.textColor = isEmphasized ? color : .secondaryLabelColor
        page.stringValue = "Page \(hit.page + 1)"
        let size = NSFont.smallSystemFontSize + 1
        let regular: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: size), .foregroundColor: color]
        let text = NSMutableAttributedString(string: hit.snippet.before, attributes: regular)
        text.append(NSAttributedString(string: hit.snippet.match, attributes: [
            .font: NSFont.systemFont(ofSize: size, weight: .semibold),
            .foregroundColor: color,
            .backgroundColor: NSColor.systemYellow.withAlphaComponent(0.35),
        ]))
        text.append(NSAttributedString(string: hit.snippet.after, attributes: regular))
        snippet.attributedStringValue = text
        toolTip = text.string
        setAccessibilityLabel("Page \(hit.page + 1): \(text.string)")
    }
}
