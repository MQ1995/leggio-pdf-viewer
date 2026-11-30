import AppKit

/// Switches between the table of contents, thumbnails, bookmarks and, during a search, its results.
final class SidebarController: NSViewController {
    enum Tab: Int, CaseIterable {
        case outline, thumbnails, bookmarks, results

        /// Always available, unlike the search results.
        static let permanent: [Tab] = [.outline, .thumbnails, .bookmarks]

        var title: String {
            switch self {
            case .outline: "Table of Contents"
            case .thumbnails: "Thumbnails"
            case .bookmarks: "Bookmarks"
            case .results: "Search Results"
            }
        }

        var symbol: String {
            switch self {
            case .outline: "list.bullet.indent"
            case .thumbnails: "square.grid.2x2"
            case .bookmarks: "bookmark"
            case .results: "magnifyingglass"
            }
        }
    }

    private static let defaultsKey = "sidebarTab"

    private(set) var outline: OutlineController
    private(set) var thumbnails: ThumbnailController
    let bookmarks = BookmarksController()
    let results = SearchResultsController()
    let picker = NSSegmentedControl()
    private let container = NSView()
    private(set) var tab: Tab
    private(set) var isSearching = false
    private var tabBeforeSearch: Tab?

    init(outline: OutlineController, thumbnails: ThumbnailController) {
        self.outline = outline
        self.thumbnails = thumbnails
        let last = Tab(rawValue: UserDefaults.standard.integer(forKey: Self.defaultsKey)) ?? .outline
        let saved = Tab.permanent.contains(last) ? last : .outline
        // An empty table of contents would be a poor place to start.
        tab = saved == .outline && outline.items.isEmpty ? .thumbnails : saved
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func loadView() {
        view = NSView()
        picker.trackingMode = .selectOne
        picker.segmentDistribution = .fillEqually
        updatePicker()
        picker.setAccessibilityLabel("Sidebar")
        picker.target = self
        picker.action = #selector(picked)
        for child in [picker, container] {
            child.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(child)
        }
        NSLayoutConstraint.activate([
            picker.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 6),
            picker.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            picker.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
            container.topAnchor.constraint(equalTo: picker.bottomAnchor, constant: 8),
            container.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            container.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            container.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        for child in [outline, thumbnails, bookmarks, results] { addChild(child) }
        display()
    }

    private func updatePicker() {
        let tabs = isSearching ? Tab.allCases : Tab.permanent
        picker.segmentCount = tabs.count
        for tab in tabs {
            picker.setImage(NSImage(systemSymbolName: tab.symbol, accessibilityDescription: tab.title), forSegment: tab.rawValue)
            picker.setToolTip(tab.title, forSegment: tab.rawValue)
        }
    }

    /// Switches to the results. Choosing another tab during the search is fine, so this is
    /// only done when a search begins, not when its text changes.
    func beginSearch() {
        guard !isSearching else { return }
        isSearching = true
        tabBeforeSearch = tab
        if isViewLoaded { updatePicker() }
        show(.results)
    }

    /// Goes back to the previous tab, unless another one was chosen in the meantime.
    func endSearch() {
        guard isSearching else { return }
        isSearching = false
        if tab == .results { show(tabBeforeSearch ?? .outline) }
        tabBeforeSearch = nil
        if isViewLoaded {
            updatePicker()
            picker.selectedSegment = tab.rawValue
        }
    }

    /// Used when the document is reloaded. Bookmarks don't depend on its contents.
    func replace(outline: OutlineController, thumbnails: ThumbnailController) {
        for child in [self.outline, self.thumbnails] as [NSViewController] {
            if child.isViewLoaded { child.view.removeFromSuperview() }
            child.removeFromParent()
        }
        self.outline = outline
        self.thumbnails = thumbnails
        guard isViewLoaded else { return }
        addChild(outline)
        addChild(thumbnails)
        // Leaves the other tabs alone: a bookmark may be being renamed.
        if tab == .outline || tab == .thumbnails { display() }
    }

    @objc private func picked() { show(Tab(rawValue: picker.selectedSegment) ?? .outline) }

    func show(_ newTab: Tab) {
        guard newTab != .results || isSearching else { return }
        // The results are only there during a search, so they can't be where the app starts.
        if newTab != .results { UserDefaults.standard.set(newTab.rawValue, forKey: Self.defaultsKey) }
        guard newTab != tab else { return }
        tab = newTab
        if isViewLoaded { display() }
    }

    private func display() {
        picker.selectedSegment = tab.rawValue
        // Removing the thumbnails also stops them from being drawn.
        container.subviews.forEach { $0.removeFromSuperview() }
        let child: NSView = switch tab {
        case .outline: outline.view
        case .thumbnails: thumbnails.view
        case .bookmarks: bookmarks.view
        case .results: results.view
        }
        child.translatesAutoresizingMaskIntoConstraints = true
        child.autoresizingMask = [.width, .height]
        child.frame = container.bounds
        container.addSubview(child)
    }

    func showCurrent(page: Int) {
        outline.showCurrent(page: page)
        thumbnails.showCurrent(page: page)
    }
}
