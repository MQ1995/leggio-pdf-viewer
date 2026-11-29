import PDFKit

final class ReaderWindowController: NSWindowController, NSWindowDelegate {
    private let pdf: PDFDocument
    private let fileURL: URL
    let pages: PageScrollView
    let outline: OutlineController
    private let search: SearchEngine
    private let split = NSSplitViewController()

    private let pageField = NSTextField()
    private let pageCountLabel = NSTextField(labelWithString: "")
    let searchItem = NSSearchToolbarItem(itemIdentifier: .init("search"))
    private(set) var hits: [SearchHit] = []
    private var hitIndex: Int?
    private(set) var isSearching = false
    private var query = ""

    init(pdf: PDFDocument, url: URL) {
        self.pdf = pdf
        fileURL = url
        let sizes = (0..<pdf.pageCount).map { pdf.page(at: $0)?.displaySize ?? CGSize(width: 595, height: 842) }
        let renderQueue = RenderQueue(workers: 1) {
            if let pdfium = PDFiumRasterizer(url: url) { return pdfium }
            return PDFKitRasterizer(url: url)
        }
        pages = PageScrollView(document: pdf, pageSizes: sizes, queue: renderQueue, state: StateStore.load(url))
        outline = OutlineController(document: pdf)
        search = SearchEngine(url: url, pageCount: pdf.pageCount)

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 850),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.minSize = NSSize(width: 600, height: 400)
        window.tabbingMode = .preferred
        super.init(window: window)

        // Pages sit below the toolbar, so fitting them doesn't have to account for it.
        let container = NSView()
        pages.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(pages)
        NSLayoutConstraint.activate([
            pages.topAnchor.constraint(equalTo: container.safeAreaLayoutGuide.topAnchor),
            pages.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            pages.leadingAnchor.constraint(equalTo: container.safeAreaLayoutGuide.leadingAnchor),
            pages.trailingAnchor.constraint(equalTo: container.trailingAnchor),
        ])
        let pagesController = NSViewController()
        pagesController.view = container

        let sidebar = NSSplitViewItem(sidebarWithViewController: outline)
        sidebar.minimumThickness = 240
        sidebar.preferredThicknessFraction = 0.24
        sidebar.maximumThickness = 500
        sidebar.isCollapsed = pdf.outlineRoot == nil
        split.addSplitViewItem(sidebar)
        split.addSplitViewItem(NSSplitViewItem(viewController: pagesController))
        split.splitView.autosaveName = "ReaderSplit"
        window.contentViewController = split
        window.setContentSize(NSSize(width: 1200, height: 850))
        window.center()
        window.setFrameAutosaveName("Reader")
        window.delegate = self

        setUpControls()
        let toolbar = NSToolbar(identifier: "Reader")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        window.toolbar = toolbar
        window.toolbarStyle = .unified

        pages.onPageChange = { [weak self] in self?.pageChanged() }
        pages.canvas.onLink = { [weak self] in self?.open($0) }
        outline.onSelect = { [weak self] item in
            guard let page = item.page else { return }
            self?.pages.go(to: page, point: item.point)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(saveState),
                                               name: NSApplication.willTerminateNotification, object: nil)
        window.initialFirstResponder = pages.canvas
        window.makeFirstResponder(pages.canvas)
        pageChanged()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private func setUpControls() {
        pageField.alignment = .right
        pageField.bezelStyle = .roundedBezel
        pageField.target = self
        pageField.action = #selector(pageEntered)
        pageField.cell?.sendsActionOnEndEditing = false
        pageField.widthAnchor.constraint(equalToConstant: 56).isActive = true
        pageField.setAccessibilityLabel("Numero di pagina")
        pageCountLabel.stringValue = "di \(pdf.pageCount)"
        pageCountLabel.textColor = .secondaryLabelColor
        searchItem.searchField.delegate = self
        searchItem.searchField.placeholderString = "Cerca"
        searchItem.searchField.target = self
        searchItem.searchField.action = #selector(searchChanged)
    }

    func windowWillClose(_ notification: Notification) {
        saveState()
        search.cancel()
    }

    func windowDidResignMain(_ notification: Notification) { saveState() }

    @objc private func saveState() { StateStore.save(pages.state, for: fileURL) }

    private func pageChanged() {
        if pageField.currentEditor() == nil { pageField.stringValue = "\(pages.currentPage + 1)" }
        outline.showCurrent(page: pages.currentPage)
    }

    private func open(_ annotation: PDFAnnotation) {
        if let url = annotation.url ?? (annotation.action as? PDFActionURL)?.url {
            // Never open file: or custom-scheme links from inside a PDF.
            if ["http", "https", "mailto"].contains(url.scheme?.lowercased()) { NSWorkspace.shared.open(url) }
        } else if let destination = annotation.destination ?? (annotation.action as? PDFActionGoTo)?.destination,
                  let page = destination.page {
            pages.go(to: pdf.index(for: page), point: destination.displayPoint)
        }
    }

    // MARK: Actions

    @objc private func pageEntered() {
        if let number = Int(pageField.stringValue.trimmingCharacters(in: .whitespaces)), (1...max(pdf.pageCount, 1)).contains(number) {
            pages.go(to: number - 1)
        } else {
            NSSound.beep()
        }
        window?.makeFirstResponder(pages.canvas)
        pageField.stringValue = "\(pages.currentPage + 1)"
    }

    @objc func focusPageField(_ sender: Any?) { window?.makeFirstResponder(pageField) }
    @objc func setArrangement(_ sender: NSMenuItem) {
        guard let arrangement = PageArrangement(rawValue: sender.tag) else { return }
        pages.setView(arrangement: arrangement, continuous: pages.continuous)
    }
    @objc func toggleContinuous(_ sender: Any?) {
        pages.setView(arrangement: pages.arrangement, continuous: !pages.continuous)
    }
    @objc func zoomIn(_ sender: Any?) { pages.zoom(by: 1.25) }
    @objc func zoomOut(_ sender: Any?) { pages.zoom(by: 0.8) }
    @objc func actualSize(_ sender: Any?) { pages.actualSize() }
    @objc func fitWidth(_ sender: Any?) { pages.setFit(.width) }
    @objc func fitPage(_ sender: Any?) { pages.setFit(.page) }
    @objc func nextPage(_ sender: Any?) { pages.turn(by: 1) }
    @objc func previousPage(_ sender: Any?) { pages.turn(by: -1) }
    @objc func goBack(_ sender: Any?) { pages.goBack() }
    @objc func goForward(_ sender: Any?) { pages.goForward() }

    // MARK: Search

    @objc func focusSearch(_ sender: Any?) { searchItem.beginSearchInteraction() }

    @objc func searchChanged() {
        let text = searchItem.searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text != query else { return }
        query = text
        search.cancel()
        hits = []
        hitIndex = nil
        isSearching = text.count >= 2
        showHits()
        guard isSearching else { return }
        let startPage = pages.currentPage
        search.search(text, from: startPage, onHits: { [weak self] found in
            guard let self, let last = found.last else { return }
            // Results before the starting page arrive last, so keep the list in page order.
            let position = hits.firstIndex { $0.page > last.page } ?? hits.count
            hits.insert(contentsOf: found, at: position)
            if let index = hitIndex {
                if position <= index { hitIndex = index + found.count }
                showHits()
            } else {
                showHit(position) // The first batch holds the match closest to the page being read.
            }
        }, onFinish: { [weak self] in
            self?.isSearching = false
            self?.showHits()
        })
    }

    private func showHit(_ index: Int) {
        hitIndex = index
        pages.reveal(hits[index])
        showHits()
    }

    private func showHits() {
        pages.canvas.showHits(hits, current: hitIndex.map { hits[$0] })
        if query.count < 2 {
            window?.subtitle = ""
        } else if hits.isEmpty {
            window?.subtitle = isSearching ? "Ricerca in corso…" : "Nessun risultato"
        } else {
            window?.subtitle = "\(hitIndex.map { "\($0 + 1) di " } ?? "")\(hits.count)\(isSearching ? "+" : "") \(hits.count == 1 ? "risultato" : "risultati")"
        }
    }

    private func step(_ delta: Int) {
        guard !hits.isEmpty else { return NSSound.beep() }
        showHit(((hitIndex ?? (delta > 0 ? -1 : 0)) + delta + hits.count) % hits.count)
    }

    @objc func findNext(_ sender: Any?) { step(1) }
    @objc func findPrevious(_ sender: Any?) { step(-1) }
}

extension ReaderWindowController: NSMenuItemValidation {
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(setArrangement(_:)): item.state = item.tag == pages.arrangement.rawValue ? .on : .off
        case #selector(toggleContinuous(_:)): item.state = pages.continuous ? .on : .off
        case #selector(fitWidth(_:)): item.state = pages.fit == .width ? .on : .off
        case #selector(fitPage(_:)): item.state = pages.fit == .page ? .on : .off
        case #selector(goBack(_:)): return pages.canGoBack
        case #selector(goForward(_:)): return pages.canGoForward
        case #selector(findNext(_:)), #selector(findPrevious(_:)): return !hits.isEmpty
        default: break
        }
        return true
    }
}

extension ReaderWindowController: NSSearchFieldDelegate {
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard control === searchItem.searchField, selector == #selector(NSResponder.insertNewline(_:)) else { return false }
        let text = searchItem.searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if text != query {
            searchChanged()
        } else if !hits.isEmpty {
            step(NSApp.currentEvent?.modifierFlags.contains(.shift) == true ? -1 : 1)
        }
        return true
    }
}

extension ReaderWindowController: NSToolbarDelegate {
    private static let page = NSToolbarItem.Identifier("page")
    private static let zoom = NSToolbarItem.Identifier("zoom")
    private static let view = NSToolbarItem.Identifier("view")

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.toggleSidebar, .sidebarTrackingSeparator, Self.page, .flexibleSpace, Self.zoom, Self.view, searchItem.itemIdentifier]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        switch id {
        case Self.page:
            let item = NSToolbarItem(itemIdentifier: id)
            item.label = "Pagina"
            let stack = NSStackView(views: [pageField, pageCountLabel])
            stack.spacing = 6
            stack.edgeInsets = NSEdgeInsets(top: 0, left: 6, bottom: 0, right: 8)
            item.view = stack
            return item
        case Self.zoom:
            func button(_ symbol: String, _ label: String, _ action: Selector) -> NSToolbarItem {
                let item = NSToolbarItem(itemIdentifier: .init("zoom." + symbol))
                item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
                item.label = label
                item.toolTip = label
                item.isBordered = true
                item.target = self
                item.action = action
                return item
            }
            let group = NSToolbarItemGroup(itemIdentifier: id)
            group.label = "Zoom"
            group.subitems = [
                button("minus.magnifyingglass", "Riduci", #selector(zoomOut(_:))),
                button("arrow.left.and.right", "Adatta alla larghezza", #selector(fitWidth(_:))),
                button("plus.magnifyingglass", "Ingrandisci", #selector(zoomIn(_:))),
            ]
            return group
        case Self.view:
            let item = NSMenuToolbarItem(itemIdentifier: id)
            item.image = NSImage(systemSymbolName: "book", accessibilityDescription: "Vista")
            item.label = "Vista"
            item.toolTip = "Disposizione delle pagine"
            item.showsIndicator = true
            item.menu = NSMenu()
            // The button takes the first item as its title and doesn't list it.
            // Hidden, so it can't show up where the whole menu is listed either.
            item.menu.addItem(withTitle: item.label, action: nil, keyEquivalent: "").isHidden = true
            MainMenu.addViewItems(to: item.menu, target: self, shortcuts: false)
            return item
        case searchItem.itemIdentifier:
            return searchItem
        default:
            return nil
        }
    }
}

/// Remembers page, zoom and view for each file.
enum StateStore {
    private static let key = "readingStates"
    private static let limit = 200

    private struct Entry: Codable {
        var state: ViewState
        var date: Date
    }

    private static func all() -> [String: Entry] {
        guard let data = UserDefaults.standard.data(forKey: key) else { return [:] }
        return (try? JSONDecoder().decode([String: Entry].self, from: data)) ?? [:]
    }

    static func load(_ url: URL) -> ViewState {
        all()[url.resolvingSymlinksInPath().path]?.state ?? ViewState()
    }

    static func save(_ state: ViewState, for url: URL) {
        var entries = all()
        entries[url.resolvingSymlinksInPath().path] = Entry(state: state, date: Date())
        if entries.count > limit, let oldest = entries.min(by: { $0.value.date < $1.value.date })?.key {
            entries[oldest] = nil
        }
        if let data = try? JSONEncoder().encode(entries) { UserDefaults.standard.set(data, forKey: key) }
    }
}
