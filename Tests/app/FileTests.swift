import PDFKit

// Bookmarks and automatic reloading. These only use generated PDFs in a temporary folder.

/// Every page contains `word`. The table of contents is Part > Chapter, with Chapter on page 3.
func makePDF(pages count: Int, word: String) -> Data {
    let data = NSMutableData()
    var media = CGRect(x: 0, y: 0, width: 595, height: 842)
    let context = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &media, nil)!
    for page in 1...count {
        context.beginPDFPage(nil)
        let text = NSAttributedString(string: "\(word) on page \(page)", attributes: [.font: NSFont.systemFont(ofSize: 24)])
        context.textPosition = CGPoint(x: 60, y: 700)
        CTLineDraw(CTLineCreateWithAttributedString(text), context)
        context.endPDFPage()
    }
    // PDFKit loses a new table of contents when it saves, so Core Graphics writes it.
    let chapter: [CFString: Any] = [kCGPDFOutlineTitle: "Chapter", kCGPDFOutlineDestination: 3]
    let part: [CFString: Any] = [kCGPDFOutlineTitle: "Part", kCGPDFOutlineDestination: 1, kCGPDFOutlineChildren: [chapter]]
    let other: [CFString: Any] = [kCGPDFOutlineTitle: "Another Part", kCGPDFOutlineDestination: 2]
    CGPDFContextSetOutline(context, [kCGPDFOutlineChildren: [part, other]] as CFDictionary)
    context.closePDF()
    return data as Data
}

func testFiles() throws {
    let files = FileManager.default
    let folder = files.temporaryDirectory.appendingPathComponent("LeggioTests-\(UUID().uuidString)", isDirectory: true)
    try files.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? files.removeItem(at: folder) }
    try testBookmarkStore(in: folder)
    try testReload(in: folder)
}

private func testBookmarkStore(in folder: URL) throws {
    let files = FileManager.default
    let file = folder.appendingPathComponent("store/bookmarks.json")
    let store = BookmarkStore(file: file)
    let pdf = folder.appendingPathComponent("book.pdf")
    let moved = folder.appendingPathComponent("renamed book.pdf")
    let saved = [Bookmark(page: 4, title: "Four"), Bookmark(page: 9, title: "Niné 🔖")]
    try makePDF(pages: 10, word: "book").write(to: pdf)

    try check(store.bookmarks(for: pdf).isEmpty, "bookmarks: none at first")
    try store.save(saved, for: pdf)
    try check(BookmarkStore(file: file).bookmarks(for: pdf) == saved, "bookmarks: saved to disk")

    try makePDF(pages: 12, word: "new").write(to: pdf, options: .atomic)
    try check(store.bookmarks(for: pdf) == saved, "bookmarks: kept when the PDF is replaced")

    // The reference saved above points to the first version, so save again for the current one.
    try store.save(saved, for: pdf)
    try files.moveItem(at: pdf, to: moved)
    try check(store.bookmarks(for: moved) == saved, "bookmarks: kept when the PDF is moved")
    try makePDF(pages: 3, word: "other").write(to: pdf)
    try check(store.bookmarks(for: pdf).isEmpty, "bookmarks: a different PDF in the old place doesn't get them")
    try check(store.bookmarks(for: moved) == saved, "bookmarks: the moved PDF still has them")

    let garbage = Data("{ damaged".utf8)
    try garbage.write(to: file)
    try check(store.bookmarks(for: moved).isEmpty, "bookmarks: a damaged file doesn't stop the app")
    try store.save([saved[0]], for: moved)
    let kept = try files.contentsOfDirectory(at: file.deletingLastPathComponent(), includingPropertiesForKeys: nil)
        .filter { $0.lastPathComponent.hasPrefix("bookmarks-damaged-") }
    try check(kept.count == 1 && Data(contentsOf: kept[0]) == garbage, "bookmarks: a damaged file is kept, not overwritten")

    // A folder in place of the file can't be read, as with a permission problem.
    let blocked = folder.appendingPathComponent("blocked.json", isDirectory: true)
    try files.createDirectory(at: blocked, withIntermediateDirectories: true)
    var failed = false
    do { try BookmarkStore(file: blocked).save(saved, for: moved) } catch { failed = true }
    check(failed, "bookmarks: an unreadable file is an error, not an empty list")
}

private func testReload(in folder: URL) throws {
    let files = FileManager.default
    let normalInterval = FileWatcher.interval
    FileWatcher.interval = 0.1
    defer { FileWatcher.interval = normalInterval }

    let file = folder.appendingPathComponent("reload.pdf")
    let store = BookmarkStore(file: folder.appendingPathComponent("reload-bookmarks.json"))
    try makePDF(pages: 8, word: "alpha").write(to: file)
    let reader = try autoreleasepool {
        let reader = ReaderWindowController(try LoadedPDF(file), url: file, bookmarkStore: store)
        showInvisibly(reader.window!, NSRect(x: 80, y: 80, width: 1000, height: 700))
        return reader
    }
    let window = reader.window!
    defer { window.close() }

    func pageCount() -> Int { autoreleasepool { reader.content.document.pageCount } }
    func text(_ page: Int) -> String { autoreleasepool { reader.content.document.page(at: page)?.string ?? "" } }
    func isSharp() -> Bool { autoreleasepool { reader.pages.canvas.isSharp } }

    check(wait { isSharp() } != nil, "reload: opens")
    func chaptersOpen() -> Bool {
        autoreleasepool { reader.outline.items.first.map { reader.outline.outlineView.isItemExpanded($0) } ?? false }
    }
    check(autoreleasepool { reader.content.snapshot.isClone }, "reload: reads a private copy of the file")

    // Bookmarks, through the same calls as the menu, the button and the sidebar.
    autoreleasepool {
        reader.sidebar.show(.bookmarks)
        reader.pages.go(to: 4)
        reader.toggleBookmark(nil)
    }
    check(reader.bookmarks == [Bookmark(page: 4, title: "Chapter")], "bookmark: added, named after its chapter", "\(reader.bookmarks)")
    autoreleasepool {
        reader.pages.go(to: 0)
        reader.toggleBookmark(nil)
    }
    check(reader.bookmarks.map(\.page) == [0, 4], "bookmark: kept in page order")
    autoreleasepool { reader.sidebar.bookmarks.onRename?(4, "Renamed") }
    check(reader.bookmarks.last?.title == "Renamed", "bookmark: renamed")
    autoreleasepool { reader.toggleBookmark(nil) }
    check(reader.bookmarks.map(\.page) == [4], "bookmark: removed with the same command")
    autoreleasepool { reader.sidebar.bookmarks.onSelect?(4) }
    check(reader.pages.currentPage == 4, "bookmark: opens its page")
    try check(store.bookmarks(for: file) == [Bookmark(page: 4, title: "Renamed")], "bookmark: changes are on disk")
    settle(0.2)
    autoreleasepool { snapshotWindow(window, "bookmarks") }

    // Things a reload must keep.
    autoreleasepool {
        reader.sidebar.show(.outline)
        reader.outline.outlineView.expandItem(reader.outline.items.first)
        reader.searchItem.searchField.stringValue = "alpha"
        reader.searchChanged()
    }
    _ = wait { !reader.isSearching }
    check(chaptersOpen(), "reload: a chapter is open before")
    check(reader.hits.count == 8, "reload: search before", "\(reader.hits.count) results")
    autoreleasepool {
        reader.pages.setView(arrangement: .doubleWithCover, continuous: true)
        reader.pages.go(to: 4)
        reader.pages.zoom(by: 1.5)
    }
    settle(0.2)
    let (zoom, place) = autoreleasepool { (reader.pages.magnification, reader.pages.state.position) }
    weak var oldPages: PageScrollView?
    var oldCopy = ""
    autoreleasepool {
        oldPages = reader.pages
        oldCopy = reader.content.snapshot.url.path
    }

    // Replaced in one step.
    try makePDF(pages: 10, word: "alpha").write(to: file, options: .atomic)
    let time = wait(5) { pageCount() == 10 }
    check(time != nil, "reload: after the file is replaced", String(format: "%.0f ms", time ?? -1))
    check(wait { isSharp() } != nil, "reload: the new version is drawn")
    let newPlace = autoreleasepool { reader.pages.state.position }
    check(reader.pages.currentPage == 4 && newPlace.page == place.page && abs(newPlace.dy - place.dy) < 2 && abs(newPlace.dx - place.dx) < 2,
          "reload: stays in the same place", "\(place) -> \(newPlace)")
    check(abs(reader.pages.magnification - zoom) < 0.001, "reload: keeps the zoom")
    check(reader.pages.arrangement == .doubleWithCover && reader.pages.continuous, "reload: keeps the view")
    check(reader.pages.canGoBack, "reload: keeps the history")
    check(chaptersOpen(), "reload: keeps chapters open")
    check(reader.bookmarks == [Bookmark(page: 4, title: "Renamed")], "reload: keeps bookmarks")
    _ = wait { !reader.isSearching && reader.hits.count == 10 }
    check(reader.hits.count == 10 && reader.pages.currentPage == 4, "reload: repeats the search without moving", "\(reader.hits.count) results")
    check(wait(5) { oldPages == nil } != nil, "reload: the old version is released")
    check(wait(5) { !files.fileExists(atPath: oldCopy) } != nil, "reload: the old copy is deleted")

    // Overwritten in place, stopping halfway for much longer than the check interval.
    let next = makePDF(pages: 12, word: "beta")
    let handle = try FileHandle(forWritingTo: file)
    try handle.truncate(atOffset: 0)
    try handle.write(contentsOf: next.prefix(next.count / 2))
    try handle.synchronize()
    settle(1.5)
    check(pageCount() == 10, "reload: half-written file is ignored")
    autoreleasepool { reader.pages.go(to: 8) }
    check(wait { isSharp() } != nil, "reload: unseen pages still work while it's half-written")
    check(text(9).contains("alpha on page 10"), "reload: text still works while it's half-written")
    try handle.write(contentsOf: next.suffix(from: next.count / 2))
    try handle.close()
    check(wait(5) { pageCount() == 12 } != nil, "reload: loads once the file is complete")
    check(text(11).contains("beta on page 12"), "reload: shows the new text")

    // Garbage, then deleted and recreated, with fewer pages than the current one.
    autoreleasepool { reader.pages.go(to: 11) }
    try Data("not a PDF %%EOF".utf8).write(to: file, options: .atomic)
    settle(1)
    check(pageCount() == 12 && wait { isSharp() } != nil, "reload: a broken file is ignored")
    try files.removeItem(at: file)
    settle(1)
    check(pageCount() == 12 && wait { isSharp() } != nil, "reload: keeps working when the file is deleted")
    try makePDF(pages: 3, word: "gamma").write(to: file)
    check(wait(5) { pageCount() == 3 } != nil, "reload: loads the recreated file")
    check(wait { isSharp() } != nil && reader.pages.currentPage < 3, "reload: moves to a page that exists", "page \(reader.pages.currentPage + 1)")
    check(reader.bookmarks.map(\.page) == [4], "reload: bookmarks past the end are kept")
    autoreleasepool { reader.sidebar.bookmarks.onSelect?(4) }
    check(reader.pages.currentPage < 3, "reload: opening one of those is harmless")
}
