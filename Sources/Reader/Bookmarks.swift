import AppKit

/// At most one per page.
struct Bookmark: Codable, Equatable {
    var page: Int
    var title: String
}

/// Keeps bookmarks outside the PDFs, which are never modified.
///
/// The file is read again before every change, so two running copies of the app don't
/// erase each other's bookmarks. If it can't be read, saving fails instead of replacing it.
final class BookmarkStore {
    static let shared = BookmarkStore(file: URL.applicationSupportDirectory.appending(path: "Leggio/bookmarks.json"))

    private struct Entry: Codable {
        var path: String
        /// Lets macOS find the PDF again after it's moved or renamed.
        var reference: Data?
        var bookmarks: [Bookmark]
    }

    private let file: URL

    init(file: URL) { self.file = file }

    func bookmarks(for url: URL) throws -> [Bookmark] {
        var entries = try read()
        guard let index = index(of: url, in: entries) else { return [] }
        if entries[index].path != path(url) {
            // The PDF was moved: remember where it is now. If this fails, the old reference still works.
            update(&entries[index], for: url)
            try? write(entries)
        }
        return entries[index].bookmarks
    }

    func save(_ bookmarks: [Bookmark], for url: URL) throws {
        var entries = try read()
        let index = index(of: url, in: entries)
        if bookmarks.isEmpty {
            guard let index else { return }
            entries.remove(at: index)
        } else {
            var entry = index.map { entries[$0] } ?? Entry(path: "", reference: nil, bookmarks: [])
            update(&entry, for: url)
            entry.bookmarks = bookmarks
            if let index { entries[index] = entry } else { entries.append(entry) }
        }
        try write(entries)
    }

    private func path(_ url: URL) -> String { url.resolvingSymlinksInPath().path }

    private func update(_ entry: inout Entry, for url: URL) {
        entry.path = path(url)
        if let reference = try? url.resolvingSymlinksInPath().bookmarkData() { entry.reference = reference }
    }

    /// The path comes first, so a PDF replaced by a new version keeps its bookmarks.
    private func index(of url: URL, in entries: [Entry]) -> Int? {
        let target = path(url)
        if let index = entries.firstIndex(where: { $0.path == target }) { return index }
        return entries.firstIndex { entry in
            guard !FileManager.default.fileExists(atPath: entry.path), let reference = entry.reference else { return false }
            var isStale = false
            let found = try? URL(resolvingBookmarkData: reference, options: [.withoutUI, .withoutMounting],
                                 bookmarkDataIsStale: &isStale)
            return found.map(path) == target
        }
    }

    private func read() throws -> [Entry] {
        guard FileManager.default.fileExists(atPath: file.path) else { return [] }
        let data = try Data(contentsOf: file)
        if let entries = try? JSONDecoder().decode([Entry].self, from: data) { return entries }
        // Damaged: set it aside instead of overwriting it. If that fails, so does the save.
        let name = "bookmarks-damaged-\(Int(Date().timeIntervalSince1970))-\(UUID().uuidString.prefix(8)).json"
        try FileManager.default.moveItem(at: file, to: file.deletingLastPathComponent().appendingPathComponent(name))
        return []
    }

    private func write(_ entries: [Entry]) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(entries).write(to: file, options: .atomic)
    }
}

/// Bookmarks in the sidebar.
final class BookmarksController: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
    private final class Table: NSTableView {
        var onDelete: (() -> Void)?

        override func keyDown(with event: NSEvent) {
            if event.specialKey == .delete || event.specialKey == .deleteForward {
                onDelete?()
            } else {
                super.keyDown(with: event)
            }
        }
    }

    private final class Cell: NSTableCellView {
        let title = NSTextField(string: "")
        let page = NSTextField(labelWithString: "")

        init() {
            super.init(frame: .zero)
            title.isBordered = false
            title.drawsBackground = false
            title.isEditable = false
            title.lineBreakMode = .byTruncatingTail
            title.cell?.usesSingleLineMode = true
            title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            page.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            page.textColor = .secondaryLabelColor
            for label in [title, page] {
                label.translatesAutoresizingMaskIntoConstraints = false
                addSubview(label)
                NSLayoutConstraint.activate([
                    label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
                    label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
                ])
            }
            NSLayoutConstraint.activate([
                title.topAnchor.constraint(equalTo: topAnchor, constant: 5),
                page.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 1),
            ])
            textField = title
        }

        required init?(coder: NSCoder) { fatalError("not used") }
    }

    private let tableView = Table()
    private let placeholder = NSTextField(wrappingLabelWithString: "No bookmarks yet.\nPress ⌘D to add this page.")

    var bookmarks: [Bookmark] = [] {
        didSet { if isViewLoaded { update() } }
    }
    /// Each of these receives the bookmark's page.
    var onSelect: ((Int) -> Void)?
    var onDelete: ((Int) -> Void)?
    var onRename: ((Int, String) -> Void)?

    override func loadView() {
        tableView.addTableColumn(NSTableColumn(identifier: .init("bookmark")))
        tableView.headerView = nil
        tableView.style = .sourceList
        tableView.rowHeight = 44
        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.action = #selector(clicked)
        tableView.doubleAction = #selector(rename)
        tableView.onDelete = { [weak self] in self?.delete(row: self?.tableView.selectedRow ?? -1) }
        tableView.setAccessibilityLabel("Bookmarks")
        let menu = NSMenu()
        menu.addItem(withTitle: "Rename", action: #selector(rename), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Delete", action: #selector(deleteClicked), keyEquivalent: "").target = self
        tableView.menu = menu

        let scroll = NSScrollView()
        scroll.documentView = tableView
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
        update()
    }

    private func update() {
        placeholder.isHidden = !bookmarks.isEmpty
        tableView.reloadData()
    }

    // MARK: Actions

    @objc private func clicked() {
        guard bookmarks.indices.contains(tableView.clickedRow) else { return }
        onSelect?(bookmarks[tableView.clickedRow].page)
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        // Mouse clicks are handled by `clicked`; this is for the arrow keys.
        guard NSApp.currentEvent?.type == .keyDown, bookmarks.indices.contains(tableView.selectedRow) else { return }
        onSelect?(bookmarks[tableView.selectedRow].page)
    }

    @objc private func deleteClicked() { delete(row: tableView.clickedRow) }

    private func delete(row: Int) {
        guard bookmarks.indices.contains(row) else { return }
        onDelete?(bookmarks[row].page)
    }

    @objc private func rename() {
        guard bookmarks.indices.contains(tableView.clickedRow),
              let cell = tableView.view(atColumn: 0, row: tableView.clickedRow, makeIfNecessary: false) as? Cell else { return }
        cell.title.isEditable = true
        view.window?.makeFirstResponder(cell.title)
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        guard let field = notification.object as? NSTextField else { return }
        field.isEditable = false
        let row = tableView.row(for: field)
        guard bookmarks.indices.contains(row) else { return }
        let title = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if title.isEmpty || title == bookmarks[row].title {
            field.stringValue = bookmarks[row].title
        } else {
            onRename?(bookmarks[row].page, title)
        }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(NSResponder.cancelOperation(_:)), let field = control as? NSTextField else { return false }
        field.abortEditing() // Doesn't count as the end of editing, so nothing is saved.
        field.isEditable = false
        let row = tableView.row(for: field)
        if bookmarks.indices.contains(row) { field.stringValue = bookmarks[row].title }
        view.window?.makeFirstResponder(tableView)
        return true
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { bookmarks.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("bookmark")
        let cell = tableView.makeView(withIdentifier: id, owner: nil) as? Cell ?? Cell()
        cell.identifier = id
        cell.title.delegate = self
        cell.title.isEditable = false
        cell.title.stringValue = bookmarks[row].title
        cell.page.stringValue = "Page \(bookmarks[row].page + 1)"
        cell.toolTip = bookmarks[row].title
        return cell
    }
}
