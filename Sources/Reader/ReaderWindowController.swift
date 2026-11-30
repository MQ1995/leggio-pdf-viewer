import PDFKit

final class ReaderWindowController: NSWindowController, NSWindowDelegate {
    /// Everything that depends on the document, replaced as a whole when the file changes.
    private struct Parts {
        let pages: PageScrollView
        let outline: OutlineController
        let thumbnails: ThumbnailController
        let search: SearchEngine

        init(_ content: LoadedPDF, state: ViewState) {
            let snapshot = content.snapshot
            let queue = RenderQueue(workers: 1) {
                if let pdfium = PDFiumRasterizer(snapshot: snapshot) { return pdfium }
                return PDFKitRasterizer(snapshot: snapshot)
            }
            pages = PageScrollView(document: content.document, pageSizes: content.pageSizes, queue: queue, state: state)
            outline = OutlineController(document: content.document)
            thumbnails = ThumbnailController(snapshot: snapshot, pageSizes: content.pageSizes)
            search = SearchEngine(snapshot: snapshot, pageCount: content.document.pageCount)
        }
    }

    private(set) var content: LoadedPDF
    private var parts: Parts
    var pages: PageScrollView { parts.pages }
    var outline: OutlineController { parts.outline }
    let sidebar: SidebarController
    private let openedURL: URL
    private let bookmarkStore: BookmarkStore
    private(set) var bookmarks: [Bookmark] = []
    private var watcher: FileWatcher?
    private let split = NSSplitViewController()
    private let pagesContainer = NSView()
    let findBar = FindBar()
    private var findBarHeight: NSLayoutConstraint?
    /// Whether this search opened the sidebar, which then has to be closed at the end.
    private var didOpenSidebar = false
    /// Whether the history already has the place where this search started.
    private var hasSavedStart = false

    private let pageField = NSTextField()
    private let pageCountLabel = NSTextField(labelWithString: "")
    let searchItem = NSSearchToolbarItem(itemIdentifier: .init("search"))
    private let bookmarkItem = NSToolbarItem(itemIdentifier: .init("bookmark"))
    private(set) var hits: [SearchHit] = []
    private var hitIndex: Int?
    var currentHit: SearchHit? { hitIndex.map { hits[$0] } }
    private(set) var isSearching = false
    private var query = ""

    init(_ content: LoadedPDF, url: URL, bookmarkStore: BookmarkStore = .shared) {
        self.content = content
        self.bookmarkStore = bookmarkStore
        openedURL = url
        parts = Parts(content, state: StateStore.load(url))
        sidebar = SidebarController(outline: parts.outline, thumbnails: parts.thumbnails)

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 850),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.minSize = NSSize(width: 600, height: 400)
        window.tabbingMode = .preferred
        super.init(window: window)

        let pagesController = NSViewController()
        pagesController.view = pagesContainer

        let sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebar)
        sidebarItem.minimumThickness = 240
        sidebarItem.preferredThicknessFraction = 0.24
        sidebarItem.maximumThickness = 500
        split.addSplitViewItem(sidebarItem)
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

        sidebar.bookmarks.onSelect = { [weak self] page in
            guard let self else { return }
            // The file may have been replaced by a shorter one.
            if page < self.content.document.pageCount { pages.go(to: page) } else { NSSound.beep() }
        }
        sidebar.bookmarks.onDelete = { [weak self] page in
            guard let self else { return }
            setBookmarks(bookmarks.filter { $0.page != page })
        }
        sidebar.bookmarks.onRename = { [weak self] page, title in
            guard let self else { return }
            setBookmarks(bookmarks.map { $0.page == page ? Bookmark(page: page, title: title) : $0 })
        }
        NotificationCenter.default.addObserver(self, selector: #selector(appWillTerminate),
                                               name: NSApplication.willTerminateNotification, object: nil)
        // If they can't be read, saving fails with a message instead of replacing them.
        bookmarks = (try? bookmarkStore.bookmarks(for: url)) ?? []
        sidebar.bookmarks.bookmarks = bookmarks
        setUpSearch()
        install()
        window.makeFirstResponder(pages.canvas)
        pageChanged()

        watcher = FileWatcher(
            loaded: content.snapshot.signature,
            locate: { [weak self] in self?.fileURL },
            canReload: { [weak self] in
                guard let self else { return false }
                // Not in the middle of a pinch, a drag or a print dialog.
                return !pages.canvas.isZooming && NSEvent.pressedMouseButtons == 0 && self.window?.attachedSheet == nil
            },
            onReload: { [weak self] in self?.reload($0) })
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// Follows the file if it's moved while open. The original location comes first, because
    /// a program that replaces a file may start by moving the old version out of the way.
    private var fileURL: URL {
        if FileManager.default.fileExists(atPath: openedURL.path) { return openedURL }
        return (document as? NSDocument)?.fileURL ?? openedURL
    }

    /// Shows the current parts and connects them.
    private func install() {
        // Pages sit below the toolbar, so fitting them doesn't have to account for it.
        let pages = pages
        pages.translatesAutoresizingMaskIntoConstraints = false
        pagesContainer.addSubview(pages)
        NSLayoutConstraint.activate([
            pages.topAnchor.constraint(equalTo: findBar.bottomAnchor),
            pages.bottomAnchor.constraint(equalTo: pagesContainer.bottomAnchor),
            pages.leadingAnchor.constraint(equalTo: pagesContainer.safeAreaLayoutGuide.leadingAnchor),
            pages.trailingAnchor.constraint(equalTo: pagesContainer.trailingAnchor),
        ])
        pages.onPageChange = { [weak self] in self?.pageChanged() }
        pages.canvas.onLink = { [weak self] in self?.open($0) }
        pages.onCancel = { [weak self] in
            guard let self, isSearchOpen else { return false }
            closeSearch()
            return true
        }
        pages.canvas.onFind = { [weak self] text, place in
            guard let self else { return }
            searchItem.beginSearchInteraction() // Return then goes to the next result.
            searchItem.searchField.stringValue = text
            query = text
            startSearch(reveal: false, at: place)
        }
        outline.onSelect = { [weak self] item in
            guard let page = item.page else { return }
            self?.pages.go(to: page, point: item.point)
        }
        parts.thumbnails.onSelect = { [weak self] page in self?.pages.go(to: page) }
        parts.thumbnails.isPageReady = { [weak pages] in pages?.canvas.isSharp ?? true }
        pageCountLabel.stringValue = "of \(content.document.pageCount)"
        window?.initialFirstResponder = pages.canvas
    }

    /// Shows a new version of the file in the same place, keeping zoom, view, history,
    /// open chapters and search. Bookmarks aren't affected.
    private func reload(_ newContent: LoadedPDF) {
        let state = pages.state
        let history = pages.history
        let expanded = outline.expandedPaths
        parts.search.cancel()
        pages.removeFromSuperview()

        content = newContent
        parts = Parts(newContent, state: state)
        pages.history = history
        outline.expandedPaths = expanded
        install()
        sidebar.replace(outline: outline, thumbnails: parts.thumbnails)
        window?.contentView?.layoutSubtreeIfNeeded()
        // Focus goes to the window when the view that had it is removed.
        if window?.firstResponder === window { window?.makeFirstResponder(pages.canvas) }
        pageChanged()
        startSearch(reveal: false)
    }

    private func setUpSearch() {
        findBar.translatesAutoresizingMaskIntoConstraints = false
        findBar.isHidden = true
        pagesContainer.addSubview(findBar)
        let height = findBar.heightAnchor.constraint(equalToConstant: 0)
        findBarHeight = height
        NSLayoutConstraint.activate([
            findBar.topAnchor.constraint(equalTo: pagesContainer.safeAreaLayoutGuide.topAnchor),
            findBar.leadingAnchor.constraint(equalTo: pagesContainer.safeAreaLayoutGuide.leadingAnchor),
            findBar.trailingAnchor.constraint(equalTo: pagesContainer.trailingAnchor),
            height,
        ])
        findBar.onNext = { [weak self] in self?.step(1) }
        findBar.onPrevious = { [weak self] in self?.step(-1) }
        findBar.onDone = { [weak self] in self?.closeSearch() }
        sidebar.results.chapter = { [weak self] page in self?.outline.item(forPage: page) }
        sidebar.results.onCancel = { [weak self] in self?.closeSearch() }
        sidebar.results.onSelect = { [weak self] id in
            guard let self, let index = hits.firstIndex(where: { $0.id == id }) else { return }
            showHit(index)
        }
    }

    private func setUpControls() {
        pageField.alignment = .center
        pageField.isBordered = false
        pageField.drawsBackground = false
        pageField.focusRingType = .none // Its background shows where it is.
        pageField.toolTip = "Go to Page (⌥⌘G)"
        pageField.target = self
        pageField.action = #selector(pageEntered)
        pageField.cell?.sendsActionOnEndEditing = false
        pageField.setAccessibilityLabel("Page number")
        pageCountLabel.textColor = .secondaryLabelColor
        // Without a limit, it fills all the free space in the toolbar.
        searchItem.preferredWidthForSearchField = 180
        searchItem.searchField.widthAnchor.constraint(lessThanOrEqualToConstant: 180).isActive = true
        searchItem.searchField.delegate = self
        searchItem.searchField.placeholderString = "Search"
        searchItem.searchField.target = self
        searchItem.searchField.action = #selector(searchChanged)
    }

    func windowWillClose(_ notification: Notification) {
        saveState()
        closeSidebarAfterSearch() // Its state is remembered for the next window.
        watcher?.stop()
        parts.search.cancel()
    }

    func windowDidResignMain(_ notification: Notification) { saveState() }

    @objc private func appWillTerminate() {
        saveState()
        closeSidebarAfterSearch()
    }

    private func saveState() { StateStore.save(pages.state, for: fileURL) }

    private func pageChanged() {
        if pageField.currentEditor() == nil { pageField.stringValue = "\(pages.currentPage + 1)" }
        sidebar.showCurrent(page: pages.currentPage)
        updateBookmarkItem()
    }

    private func open(_ annotation: PDFAnnotation) {
        if let url = annotation.url ?? (annotation.action as? PDFActionURL)?.url {
            // Never open file: or custom-scheme links from inside a PDF.
            if ["http", "https", "mailto"].contains(url.scheme?.lowercased()) { NSWorkspace.shared.open(url) }
        } else if let destination = annotation.destination ?? (annotation.action as? PDFActionGoTo)?.destination,
                  let page = destination.page {
            pages.go(to: content.document.index(for: page), point: destination.displayPoint)
        }
    }

    // MARK: Actions

    @objc private func pageEntered() {
        if let number = Int(pageField.stringValue.trimmingCharacters(in: .whitespaces)), (1...content.document.pageCount).contains(number) {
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
    @objc func showSidebarTab(_ sender: NSMenuItem) {
        guard let tab = SidebarController.Tab(rawValue: sender.tag) else { return }
        split.splitViewItems[0].animator().isCollapsed = false
        sidebar.show(tab)
    }
    @objc func zoomIn(_ sender: Any?) { pages.zoom(by: 1.25) }
    @objc func zoomOut(_ sender: Any?) { pages.zoom(by: 0.8) }
    @objc func actualSize(_ sender: Any?) { pages.actualSize() }
    @objc func fitWidth(_ sender: Any?) { pages.setFit(.width) }
    @objc func fitPage(_ sender: Any?) { pages.setFit(.page) }
    @objc func nextPage(_ sender: Any?) { pages.turn(by: 1) }
    @objc func previousPage(_ sender: Any?) { pages.turn(by: -1) }
    @objc func goBack(_ sender: Any?) {
        pages.goBack()
        hasSavedStart = false // Going on with the search should remember this place too.
    }
    @objc func goForward(_ sender: Any?) { pages.goForward() }

    // MARK: Bookmarks

    private var isBookmarked: Bool { bookmarks.contains { $0.page == pages.currentPage } }

    @objc func toggleBookmark(_ sender: Any?) {
        let page = pages.currentPage
        if isBookmarked {
            setBookmarks(bookmarks.filter { $0.page != page })
        } else {
            // The sidebar shows the page number under the title, so the chapter name is enough.
            let chapter = outline.item(forPage: page)?.title ?? ""
            let bookmark = Bookmark(page: page, title: chapter.isEmpty ? "Untitled" : chapter)
            setBookmarks((bookmarks + [bookmark]).sorted { $0.page < $1.page })
        }
    }

    private func setBookmarks(_ newBookmarks: [Bookmark]) {
        do {
            try bookmarkStore.save(newBookmarks, for: fileURL)
            bookmarks = newBookmarks
        } catch {
            if let window {
                NSAlert(error: error).beginSheetModal(for: window)
            }
        }
        sidebar.bookmarks.bookmarks = bookmarks // Also undoes the edit if saving failed.
        updateBookmarkItem()
    }

    private func updateBookmarkItem() {
        let label = isBookmarked ? "Remove Bookmark" : "Add Bookmark"
        bookmarkItem.image = NSImage(systemSymbolName: isBookmarked ? "bookmark.fill" : "bookmark", accessibilityDescription: label)
        bookmarkItem.label = label
        bookmarkItem.toolTip = label
    }

    // MARK: Search

    @objc func focusSearch(_ sender: Any?) { searchItem.beginSearchInteraction() }

    @objc func searchChanged() {
        let text = searchItem.searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text != query else { return }
        query = text
        startSearch(reveal: true)
    }

    /// `reveal` goes to the first result. After a reload, the page should stay where it is.
    /// `place` is the selected text being searched for, which becomes the current result.
    private func startSearch(reveal: Bool, at place: SearchHit? = nil) {
        parts.search.cancel()
        hits = []
        hitIndex = nil
        isSearching = query.count >= 2
        setSearchOpen(isSearching)
        showHits()
        guard isSearching else { return }
        parts.search.search(query, from: place?.page ?? pages.currentPage, onHits: { [weak self] found in
            guard let self, let last = found.last else { return }
            // Results before the starting page arrive last, so keep the list in page order.
            let position = hits.firstIndex { $0.page > last.page } ?? hits.count
            hits.insert(contentsOf: found, at: position)
            if let index = hitIndex {
                if position <= index { hitIndex = index + found.count }
                showHits()
            } else if reveal {
                showHit(position) // The first batch holds the match closest to the page being read.
            } else {
                let selected = found.firstIndex { hit in
                    hit.page == place?.page && hit.rects.contains { rect in place!.rects.contains { $0.intersects(rect) } }
                }
                hitIndex = position + (selected ?? 0)
                showHits()
            }
        }, onFinish: { [weak self] in
            self?.isSearching = false
            self?.showHits()
        })
    }

    var isSearchOpen: Bool { !findBar.isHidden }

    /// Shows or hides the bar and the results. Only called when a search begins or ends, so
    /// closing the sidebar during a search is fine.
    private func setSearchOpen(_ open: Bool) {
        guard open != isSearchOpen else { return }
        findBar.isHidden = !open
        findBarHeight?.constant = open ? FindBar.height : 0
        hasSavedStart = false
        // Not animated: the page would be drawn again for every width in between.
        let sidebarItem = split.splitViewItems[0]
        if open {
            sidebar.beginSearch()
            didOpenSidebar = sidebarItem.isCollapsed
            if didOpenSidebar { sidebarItem.isCollapsed = false }
        } else {
            closeSidebarAfterSearch()
            sidebar.endSearch()
        }
        // Results are revealed next, which depends on how much of the page is visible.
        pagesContainer.layoutSubtreeIfNeeded()
    }

    /// Leaves it open if it's now being used for something else.
    private func closeSidebarAfterSearch() {
        if didOpenSidebar, sidebar.tab == .results { split.splitViewItems[0].isCollapsed = true }
        didOpenSidebar = false
    }

    func closeSearch() {
        searchItem.searchField.stringValue = ""
        query = ""
        startSearch(reveal: false)
        searchItem.endSearchInteraction()
        window?.makeFirstResponder(pages.canvas)
    }

    private func showHit(_ index: Int) {
        hitIndex = index
        if pages.reveal(hits[index], remember: !hasSavedStart) { hasSavedStart = true }
        showHits()
    }

    private func showHits() {
        pages.showHits(hits, current: hitIndex.map { hits[$0] })
        findBar.update(query: query, current: hitIndex, count: hits.count, isSearching: isSearching)
        sidebar.results.update(hits, current: currentHit?.id, isSearching: isSearching)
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
        case #selector(showSidebarTab(_:)):
            if item.tag == SidebarController.Tab.results.rawValue, !sidebar.isSearching {
                item.state = .off
                return false
            }
            item.state = !split.splitViewItems[0].isCollapsed && item.tag == sidebar.tab.rawValue ? .on : .off
        case #selector(fitWidth(_:)): item.state = pages.fit == .width ? .on : .off
        case #selector(fitPage(_:)): item.state = pages.fit == .page ? .on : .off
        case #selector(toggleBookmark(_:)): item.title = isBookmarked ? "Remove Bookmark" : "Add Bookmark"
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
        guard control === searchItem.searchField else { return false }
        if selector == #selector(NSResponder.cancelOperation(_:)) {
            closeSearch()
            return true
        }
        guard selector == #selector(NSResponder.insertNewline(_:)) else { return false }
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
        [.toggleSidebar, .sidebarTrackingSeparator, Self.page, .flexibleSpace, Self.zoom, Self.view,
         bookmarkItem.itemIdentifier, searchItem.itemIdentifier]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        switch id {
        case Self.page:
            let item = NSToolbarItem(itemIdentifier: id)
            item.label = "Page"
            // The toolbar hides a text field's own border, so this shows that the number can be edited.
            let background = NSBox()
            background.boxType = .custom
            background.borderWidth = 0
            background.cornerRadius = 6
            background.fillColor = .secondarySystemFill // Adapts to light and dark mode.
            background.contentViewMargins = .zero
            pageField.translatesAutoresizingMaskIntoConstraints = false
            background.addSubview(pageField)
            NSLayoutConstraint.activate([
                background.widthAnchor.constraint(equalToConstant: 52),
                background.heightAnchor.constraint(equalToConstant: 22),
                pageField.leadingAnchor.constraint(equalTo: background.leadingAnchor, constant: 2),
                pageField.trailingAnchor.constraint(equalTo: background.trailingAnchor, constant: -2),
                pageField.centerYAnchor.constraint(equalTo: background.centerYAnchor),
            ])
            let label = NSTextField(labelWithString: "Page")
            let stack = NSStackView(views: [label, background, pageCountLabel])
            stack.spacing = 6
            stack.edgeInsets = NSEdgeInsets(top: 0, left: 10, bottom: 0, right: 10)
            item.view = stack
            return item
        case Self.zoom:
            func symbol(_ name: String, _ title: String) -> NSImage {
                NSImage(systemSymbolName: name, accessibilityDescription: title)!
            }
            let buttons: [(title: String, image: NSImage, action: Selector)] = [
                ("Zoom Out", symbol("minus.magnifyingglass", "Zoom Out"), #selector(zoomOut(_:))),
                ("Fit Width", .fitWidth, #selector(fitWidth(_:))),
                ("Zoom In", symbol("plus.magnifyingglass", "Zoom In"), #selector(zoomIn(_:))),
            ]
            let group = NSToolbarItemGroup(itemIdentifier: id)
            group.label = "Zoom"
            // Used in the menu that appears when the window is narrow.
            group.subitems = buttons.map { button in
                let item = NSToolbarItem(itemIdentifier: .init("zoom." + button.title))
                item.label = button.title
                item.image = button.image
                item.target = self
                item.action = button.action
                return item
            }
            // Standard toolbar buttons have wide gaps between them, and a segmented control has dividers.
            let stack = NSStackView(views: buttons.map { button in
                let view = NSButton(image: button.image, target: self, action: button.action)
                view.bezelStyle = .toolbar
                view.showsBorderOnlyWhileMouseInside = true
                view.toolTip = button.title
                view.widthAnchor.constraint(equalToConstant: 34).isActive = true
                return view
            })
            stack.spacing = 0
            // Keeps the highlight of the first and last buttons away from the edges.
            stack.edgeInsets = NSEdgeInsets(top: 0, left: 5, bottom: 0, right: 5)
            group.view = stack
            return group
        case Self.view:
            let item = NSMenuToolbarItem(itemIdentifier: id)
            item.image = NSImage(systemSymbolName: "book", accessibilityDescription: "View")
            item.label = "View"
            item.toolTip = "Page Layout"
            item.showsIndicator = true
            item.menu = NSMenu()
            // The button takes the first item as its title and doesn't list it.
            // Hidden, so it can't show up where the whole menu is listed either.
            item.menu.addItem(withTitle: item.label, action: nil, keyEquivalent: "").isHidden = true
            MainMenu.addViewItems(to: item.menu, target: self, shortcuts: false)
            return item
        case bookmarkItem.itemIdentifier:
            bookmarkItem.isBordered = true
            bookmarkItem.target = self
            bookmarkItem.action = #selector(toggleBookmark(_:))
            updateBookmarkItem()
            return bookmarkItem
        case searchItem.itemIdentifier:
            return searchItem
        default:
            return nil
        }
    }
}

extension NSImage {
    /// An arrow between two dashed edges. There's no system symbol like it.
    static let fitWidth: NSImage = {
        let image = NSImage(size: NSSize(width: 20, height: 16), flipped: false) { _ in
            NSColor.black.set()
            let edges = NSBezierPath()
            for x in [1.0, 19.0] {
                edges.move(to: NSPoint(x: x, y: 1.5))
                edges.line(to: NSPoint(x: x, y: 14.5))
            }
            edges.lineWidth = 1.3
            edges.lineCapStyle = .round
            edges.setLineDash([2, 3.5], count: 2, phase: 0)
            edges.stroke()
            let arrow = NSBezierPath()
            arrow.move(to: NSPoint(x: 4, y: 8))
            arrow.line(to: NSPoint(x: 16, y: 8))
            for (tip, back) in [(4.0, 6.9), (16.0, 13.1)] {
                arrow.move(to: NSPoint(x: back, y: 10.9))
                arrow.line(to: NSPoint(x: tip, y: 8))
                arrow.line(to: NSPoint(x: back, y: 5.1))
            }
            arrow.lineWidth = 1.4
            arrow.lineCapStyle = .round
            arrow.lineJoinStyle = .round
            arrow.stroke()
            return true
        }
        image.isTemplate = true // Takes the toolbar's color, in light and dark mode.
        image.accessibilityDescription = "Fit Width"
        return image
    }()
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
