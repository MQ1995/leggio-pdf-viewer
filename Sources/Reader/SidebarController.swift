import AppKit

/// Switches between the table of contents, thumbnails and bookmarks.
final class SidebarController: NSViewController {
    enum Tab: Int, CaseIterable {
        case outline, thumbnails, bookmarks

        var title: String {
            switch self {
            case .outline: "Table of Contents"
            case .thumbnails: "Thumbnails"
            case .bookmarks: "Bookmarks"
            }
        }

        var symbol: String {
            switch self {
            case .outline: "list.bullet.indent"
            case .thumbnails: "square.grid.2x2"
            case .bookmarks: "bookmark"
            }
        }
    }

    private static let defaultsKey = "sidebarTab"

    private(set) var outline: OutlineController
    private(set) var thumbnails: ThumbnailController
    let bookmarks = BookmarksController()
    let picker = NSSegmentedControl()
    private let container = NSView()
    private(set) var tab: Tab

    init(outline: OutlineController, thumbnails: ThumbnailController) {
        self.outline = outline
        self.thumbnails = thumbnails
        let saved = Tab(rawValue: UserDefaults.standard.integer(forKey: Self.defaultsKey)) ?? .outline
        // An empty table of contents would be a poor place to start.
        tab = saved == .outline && outline.items.isEmpty ? .thumbnails : saved
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func loadView() {
        view = NSView()
        picker.segmentCount = Tab.allCases.count
        picker.trackingMode = .selectOne
        picker.segmentDistribution = .fillEqually
        for tab in Tab.allCases {
            picker.setImage(NSImage(systemSymbolName: tab.symbol, accessibilityDescription: tab.title), forSegment: tab.rawValue)
            picker.setToolTip(tab.title, forSegment: tab.rawValue)
        }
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
        for child in [outline, thumbnails, bookmarks] { addChild(child) }
        display()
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
        if tab != .bookmarks { display() } // Leaves a bookmark that is being renamed alone.
    }

    @objc private func picked() { show(Tab(rawValue: picker.selectedSegment) ?? .outline) }

    func show(_ newTab: Tab) {
        UserDefaults.standard.set(newTab.rawValue, forKey: Self.defaultsKey)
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
