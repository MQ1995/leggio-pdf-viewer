import PDFKit

// The search bar and the results in the sidebar, with a generated PDF.

private func rowCounts(_ results: SearchResultsController) -> (chapters: Int, hits: Int) {
    let rows = 0..<results.tableView.numberOfRows
    let chapters = rows.filter { results.tableView(results.tableView, isGroupRow: $0) }.count
    return (chapters, rows.count - chapters)
}

func testSnippets() {
    func snippet(_ text: String, _ word: String) -> SearchHit.Snippet {
        let string = text as NSString
        return SearchHit.Snippet(string, range: string.range(of: word), before: 12, after: 16)
    }
    check(snippet("one match here", "match") == .init(before: "one ", match: "match", after: " here"), "snippet: short text isn't shortened")
    let long = snippet("several words before the match and several words after it", "match")
    check(long == .init(before: "…before the ", match: "match", after: " and several…"), "snippet: words aren't cut", "\(long)")
    let emoji = snippet("👩‍👩‍👧‍👦👩‍👩‍👧‍👦match👩‍👩‍👧‍👦👩‍👩‍👧‍👦", "match")
    check(emoji.match == "match" && !(emoji.before + emoji.after).contains("\u{FFFD}"), "snippet: emoji aren't cut", "\(emoji)")
    check(snippet("a   big   match", "match").before == "a big "
            && snippet("long words     wide     match", "match").before == "…wide ", "snippet: repeated spaces are removed",
          snippet("long words     wide     match", "match").before.debugDescription)
}

func testSearch() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("LeggioSearch-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appendingPathComponent("search.pdf")
    try makePDF(pages: 30, word: "alpha").write(to: file)
    let reader = try autoreleasepool {
        let reader = ReaderWindowController(try LoadedPDF(file), url: file,
                                            bookmarkStore: BookmarkStore(file: folder.appendingPathComponent("bookmarks.json")))
        showInvisibly(reader.window!, NSRect(x: 80, y: 80, width: 1000, height: 700))
        return reader
    }
    let window = reader.window!
    defer { window.close() }
    let sidebar = reader.sidebar
    let sidebarItem = (window.contentViewController as! NSSplitViewController).splitViewItems[0]
    sidebarItem.isCollapsed = false
    func type(_ text: String) {
        autoreleasepool {
            reader.searchItem.searchField.stringValue = text
            reader.searchChanged()
        }
        wait { !reader.isSearching }
        settle(0.05)
    }
    func buttons(_ view: NSView) -> [NSButton] { (view as? NSButton).map { [$0] } ?? view.subviews.flatMap(buttons) }
    func button(_ tip: String) -> NSButton? { buttons(reader.findBar).first { $0.toolTip?.hasPrefix(tip) == true } }
    func selectedHit() -> Int? {
        let table = sidebar.results.tableView
        guard table.selectedRow >= 0 else { return nil }
        return (0..<table.selectedRow).filter { !sidebar.results.tableView(table, isGroupRow: $0) }.count
    }
    wait { reader.pages.canvas.isSharp }
    sidebar.show(.thumbnails)
    reader.pages.go(to: 10, remember: false)
    let heightBefore = reader.pages.frame.height
    check(!reader.isSearchOpen && sidebar.picker.segmentCount == 3, "search: nothing extra is shown at first")

    // Opening
    type("alpha")
    check(reader.isSearchOpen && reader.findBar.status == "11 of 30" && !reader.findBar.isBusy, "search: the bar shows the position", reader.findBar.status)
    check(window.subtitle.isEmpty, "search: the count is no longer under the title")
    check(abs(heightBefore - reader.pages.frame.height - FindBar.height) < 1 && reader.findBar.frame.height == FindBar.height,
          "search: the bar doesn't cover the page", "\(heightBefore) -> \(reader.pages.frame.height)")
    check(sidebar.tab == .results && sidebar.picker.segmentCount == 4 && sidebar.picker.selectedSegment == 3, "search: the sidebar shows the results")
    let counts = rowCounts(sidebar.results)
    check(counts == (3, 30), "search: results are grouped by chapter", "\(counts)")
    check(reader.hits[10].snippet == .init(before: "", match: "alpha", after: " on page 11"), "search: results include the text around them",
          "\(reader.hits[10].snippet)")
    check(selectedHit() == 10, "search: the list selects the current result", "\(selectedHit() ?? -1)")
    autoreleasepool { snapshotWindow(window, "search-ui") }
    let table = sidebar.results.tableView
    let cell = table.view(atColumn: 0, row: table.selectedRow, makeIfNecessary: true) as? ResultCell
    var highlighted: [String] = []
    if let text = cell?.text {
        text.enumerateAttribute(.backgroundColor, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            if value != nil { highlighted.append((text.string as NSString).substring(with: range)) }
        }
    }
    check(highlighted == ["alpha"], "search: the match is highlighted in the list, even once it's on screen", "\(highlighted)")
    check(!table.floatsGroupRows, "search: chapter titles don't cover the results")

    // Marks on the scroll bar
    let markers = reader.pages.markers
    let scroller = reader.pages.verticalScroller!
    /// Whether the current result's mark is inside the knob, which is where the user would look.
    func isInsideKnob() -> Bool {
        let knob = scroller.rect(for: .knob)
        guard let y = markers.currentPosition, !knob.isEmpty else { return false }
        return y >= knob.minY - 1 && y <= knob.maxY + 1
    }
    check(!markers.isHidden && markers.positions.count == 30 && markers.currentPosition != nil, "marks: one for each result",
          "\(markers.positions.count)")
    check(markers.frame == scroller.frame && markers.hitTest(NSPoint(x: markers.frame.midX, y: markers.frame.midY)) == nil,
          "marks: they're over the scroll bar, and don't block it")
    let normalStyle = reader.pages.scrollerStyle
    for style in [NSScroller.Style.legacy, .overlay] {
        reader.pages.scrollerStyle = style
        settle(0.2)
        let name = style == .legacy ? "always shown" : "hidden by macOS"
        check(!markers.isHidden && markers.positions.count == 30 && markers.markWidths == (9, 13) && markers.bounds.width >= 13,
              "marks: easy to see when the scroll bar is \(name)", "\(markers.markWidths) in \(markers.bounds.width)")
    }
    reader.pages.scrollerStyle = normalStyle
    settle(0.2)
    let track = scroller.rect(for: .knobSlot)
    check(markers.positions.allSatisfy { $0 >= track.minY && $0 <= track.maxY } && markers.positions == markers.positions.sorted(),
          "marks: they're all on the scroll bar")
    for arrangement in PageArrangement.allCases {
        reader.pages.setView(arrangement: arrangement, continuous: true)
        var outside: [Int] = []
        for index in [0, 1, 7, 15, 22, 28, 29] {
            autoreleasepool { sidebar.results.onSelect?(reader.hits[index].id) }
            settle(0.03)
            if !isInsideKnob() { outside.append(index + 1) }
        }
        check(outside.isEmpty, "marks: the current one is always inside the knob, \(arrangement)", "\(outside)")
    }
    reader.pages.setView(arrangement: .single, continuous: false)
    sidebar.results.onSelect?(reader.hits[10].id)
    settle(0.05)
    check(markers.positions.count <= 1, "marks: without continuous scrolling, only the current page counts", "\(markers.positions.count)")
    reader.pages.setFit(.page)
    settle(0.1)
    check(markers.isHidden, "marks: none when there's nothing to scroll")
    reader.pages.setView(arrangement: .single, continuous: true)
    reader.pages.setFit(.width)
    settle(0.1)
    check(!markers.isHidden && markers.positions.count == 30, "marks: they come back with continuous scrolling")
    window.setContentSize(NSSize(width: 1000, height: 560))
    settle(0.2)
    check(markers.frame == scroller.frame && markers.positions.last! <= scroller.rect(for: .knobSlot).maxY, "marks: they follow the window's size")
    window.setFrame(NSRect(x: 80, y: 80, width: 1000, height: 700), display: true)
    settle(0.2)
    reader.closeSearch()
    check(markers.isHidden && markers.positions.isEmpty, "marks: they disappear with the search")
    reader.pages.history = ([], [])
    reader.pages.go(to: 10, remember: false)
    type("alpha")

    // Moving. The first result was already on screen, so there was nothing to remember.
    check(!reader.pages.canGoBack, "search: the history is unchanged if the page doesn't move")
    for _ in 0..<5 { button("Next")?.performClick(nil) }
    check(reader.findBar.status == "16 of 30" && selectedHit() == 15, "search: the down arrow goes to the next result", reader.findBar.status)
    button("Previous")?.performClick(nil)
    check(reader.findBar.status == "15 of 30" && selectedHit() == 14, "search: the up arrow goes to the previous result", reader.findBar.status)
    sidebar.results.onSelect?(reader.hits[20].id)
    check(reader.findBar.status == "21 of 30" && reader.currentHit?.page == 20 && selectedHit() == 20, "search: a result in the list opens", reader.findBar.status)
    reader.goBack(nil)
    check(reader.pages.currentPage == 10 && !reader.pages.canGoBack, "search: Back goes to where the search started, in one step",
          "page \(reader.pages.currentPage + 1)")
    sidebar.results.onSelect?(reader.hits[25].id)
    reader.goBack(nil)
    check(reader.pages.currentPage == 10, "search: Back still works when the search goes on", "page \(reader.pages.currentPage + 1)")
    sidebar.results.onSelect?(reader.hits[29].id)
    reader.findNext(nil)
    check(reader.findBar.status == "1 of 30", "search: it starts again after the last result", reader.findBar.status)
    reader.findPrevious(nil)
    check(reader.findBar.status == "30 of 30", "search: it goes back to the last result", reader.findBar.status)

    // Return and Shift-Return use this method. The test has no key event, so only Return can be checked.
    let editor = NSTextView()
    _ = reader.control(reader.searchItem.searchField, textView: editor, doCommandBy: #selector(NSResponder.insertNewline(_:)))
    check(reader.findBar.status == "1 of 30", "search: Return goes to the next result", reader.findBar.status)

    // Choosing another tab
    sidebar.show(.bookmarks)
    type("page 2")
    check(sidebar.tab == .bookmarks && reader.hits.count == 11, "search: changing the text doesn't change the tab", "\(sidebar.tab), \(reader.hits.count) results")
    sidebar.show(.results)
    check(rowCounts(sidebar.results).hits == 11, "search: the list is up to date when it's shown again")
    sidebar.show(.bookmarks)

    // No results
    type("zebra")
    check(reader.findBar.status == "No results for “zebra”" && button("Next")?.isEnabled == false && button("Previous")?.isEnabled == false
            && rowCounts(sidebar.results) == (0, 0), "search: it's clear when there are no results", reader.findBar.status)

    // Closing
    reader.closeSearch()
    settle(0.05)
    check(!reader.isSearchOpen && sidebar.tab == .bookmarks && sidebar.picker.segmentCount == 3 && sidebar.picker.selectedSegment == 2,
          "search: closing it keeps a tab chosen during the search")
    check(reader.searchItem.searchField.stringValue.isEmpty && reader.hits.isEmpty && abs(reader.pages.frame.height - heightBefore) < 1,
          "search: closing it clears everything")
    sidebar.show(.results)
    check(sidebar.tab == .bookmarks, "search: the results can't be shown without a search")

    func open() {
        type("alpha")
        check(sidebar.tab == .results && UserDefaults.standard.integer(forKey: "sidebarTab") == SidebarController.Tab.bookmarks.rawValue,
              "search: the results aren't remembered as the tab to start from")
    }
    open()
    let escape = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                  context: nil, characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53)!
    reader.pages.keyDown(with: escape)
    check(!reader.isSearchOpen && sidebar.tab == .bookmarks, "search: Esc on the page closes it and goes back to the previous tab")
    open()
    sidebar.results.tableView.keyDown(with: escape)
    check(!reader.isSearchOpen, "search: Esc in the list closes it")
    open()
    _ = reader.control(reader.searchItem.searchField, textView: editor, doCommandBy: #selector(NSResponder.cancelOperation(_:)))
    check(!reader.isSearchOpen, "search: Esc in the search field closes it")
    open()
    button("Close Search")?.performClick(nil)
    check(!reader.isSearchOpen, "search: Done closes it")
    open()
    type("")
    check(!reader.isSearchOpen, "search: clearing the text closes it")

    // With the sidebar closed. The place being read must stay the same when it opens and closes.
    func close(_ a: ReadingPosition, _ b: ReadingPosition) -> Bool { a.page == b.page && abs(a.dy - b.dy) < 2 }
    for fit in [PageScrollView.Fit.width, .none] {
        sidebarItem.isCollapsed = true
        settle(0.2)
        reader.pages.setFit(.width)
        if fit == .none { reader.pages.zoom(by: 1.3) }
        reader.pages.go(to: 12, point: CGPoint(x: 0, y: 100), remember: false)
        settle(0.2)
        let (place, width) = autoreleasepool { (reader.pages.state.position, reader.pages.frame.width) }
        type("alpha")
        check(!sidebarItem.isCollapsed && sidebar.tab == .results && reader.pages.frame.width < width - 200,
              "search: a closed sidebar opens with the results, fit \(fit)", "\(width) -> \(reader.pages.frame.width)")
        check(reader.currentHit?.page == 12 && close(reader.pages.state.position, place),
              "search: opening the sidebar doesn't move the page, fit \(fit)", "\(place) -> \(reader.pages.state.position)")
        check(fit != .width || abs(reader.pages.contentView.bounds.width - reader.pages.canvas.frame.width) < 1,
              "search: the page still fits next to the sidebar")
        reader.closeSearch()
        settle(0.2)
        check(sidebarItem.isCollapsed && abs(reader.pages.frame.width - width) < 1, "search: the sidebar closes again at the end, fit \(fit)")
        check(close(reader.pages.state.position, place), "search: closing the sidebar doesn't move the page, fit \(fit)",
              "\(place) -> \(reader.pages.state.position)")
    }
    check(!buttons(reader.findBar).contains { $0.toolTip?.contains("Sidebar") == true } && buttons(reader.findBar).count == 3,
          "search: the bar has no second sidebar button", "\(buttons(reader.findBar).count) buttons")

    type("alpha")
    sidebar.show(.bookmarks)
    reader.closeSearch()
    check(!sidebarItem.isCollapsed && sidebar.tab == .bookmarks, "search: the sidebar stays open if another tab was chosen")

    sidebarItem.isCollapsed = true
    type("alpha")
    sidebarItem.isCollapsed = true
    type("page 2")
    check(sidebarItem.isCollapsed, "search: a sidebar closed during the search stays closed when the text changes")
    reader.closeSearch()
    check(sidebarItem.isCollapsed, "search: it's still closed at the end")
    type("alpha")
    check(!sidebarItem.isCollapsed, "search: it opens again for a new search")
    reader.closeSearch()

    sidebarItem.isCollapsed = false
    type("alpha")
    reader.closeSearch()
    check(!sidebarItem.isCollapsed, "search: a sidebar that was already open stays open")
    settle(0.2)
}

/// The list must not slow down the app while many results arrive, or move while it's being read.
func testLargeSearch(_ reader: ReaderWindowController, word: String, from page: Int) {
    let results = reader.sidebar.results
    reader.closeSearch()
    settle(0.2)
    reader.pages.go(to: page, remember: false)
    settle(0.3)
    let rebuildsBefore = results.rebuilds
    autoreleasepool {
        reader.searchItem.searchField.stringValue = word
        reader.searchChanged()
    }
    var slowest = 0.0
    var firstUpdate = 0.0 // Makes every visible row, but only once.
    var firstID: SearchHit.ID?
    var firstDistance: CGFloat = 0
    var largestMove: CGFloat = 0
    var slow: [String] = []
    let start = Date()
    while reader.isSearching, Date().timeIntervalSince(start) < 90 {
        // Without waiting, so this only measures work on the main thread.
        let before = Date()
        let (rebuildsAtStart, hitsAtStart) = (results.rebuilds, reader.hits.count)
        _ = autoreleasepool { RunLoop.main.run(mode: .default, before: Date()) }
        let time = Date().timeIntervalSince(before) * 1000
        if hitsAtStart == 0, !reader.hits.isEmpty { firstUpdate = time } else { slowest = max(slowest, time) }
        if time > 16 {
            slow.append(String(format: "%.0f ms at %.2f s (%d rebuilds, +%d results)", time, before.timeIntervalSince(start),
                               results.rebuilds - rebuildsAtStart, reader.hits.count - hitsAtStart))
        }
        autoreleasepool {
            if let id = firstID {
                largestMove = max(largestMove, abs((results.distanceFromTop(id) ?? .infinity) - firstDistance))
            } else if let id = results.firstVisibleHit()?.id, let distance = results.distanceFromTop(id) {
                (firstID, firstDistance) = (id, distance)
            }
        }
        usleep(2000)
    }
    settle(0.3)
    let rebuilds = results.rebuilds - rebuildsBefore
    let seconds = Date().timeIntervalSince(start)
    check(!reader.isSearching && reader.hits.first!.page < page, "large search: finds results before the starting page too",
          "\(reader.hits.count) results in \(String(format: "%.1f", seconds)) s")
    check(slowest < 40, "large search: the app stays responsive", String(format: "slowest later update %.0f ms ", slowest) + "\(slow)")
    check(firstUpdate > 0 && firstUpdate < 100, "large search: the first results appear quickly", String(format: "%.0f ms", firstUpdate))
    check(Double(rebuilds) < seconds / 0.15 + 5, "large search: the list is rebuilt at a limited rate", "\(rebuilds) times")
    check(firstID != nil && largestMove < 1, "large search: the list doesn't move as results arrive", String(format: "%.1f points at most", largestMove))
    check(Set(reader.hits.map(\.id)).count == reader.hits.count, "large search: every result has its own identifier")
    let counts = rowCounts(results)
    check(counts.hits == reader.hits.count, "large search: every result is in the list", "\(counts.chapters) chapters, \(counts.hits) results")
    // The list is built up by inserting rows, so compare it with one made from scratch.
    let fresh = SearchResultsController()
    fresh.chapter = { reader.outline.item(forPage: $0) }
    _ = fresh.view
    fresh.update(reader.hits, current: reader.currentHit?.id, isSearching: false)
    func text(_ controller: SearchResultsController, _ row: Int) -> String {
        let cell = controller.tableView(controller.tableView, viewFor: nil, row: row) as? NSTableCellView
        return cell?.accessibilityLabel() ?? "none"
    }
    let rows = results.tableView.numberOfRows
    check(rows == fresh.tableView.numberOfRows && results.tableView.selectedRow == fresh.tableView.selectedRow
            && (0..<rows).allSatisfy { text(results, $0) == text(fresh, $0) },
          "large search: the final list is the same as one made from scratch", "\(rows) rows")
    let shown = results.tableView.rows(in: results.tableView.visibleRect)
    check((shown.lowerBound..<shown.upperBound).allSatisfy { row in
        (results.tableView.view(atColumn: 0, row: row, makeIfNecessary: false) as? NSTableCellView)
            .map { $0.accessibilityLabel() == text(fresh, row) } ?? true
    }, "large search: the visible rows and chapter counts are up to date")
    var slowestStep = 0.0
    for _ in 0..<40 {
        let before = Date()
        autoreleasepool { reader.findNext(nil) }
        slowestStep = max(slowestStep, Date().timeIntervalSince(before) * 1000)
        settle(0.01)
    }
    check(slowestStep < 50, "large search: moving between results is fast", String(format: "slowest %.0f ms", slowestStep))
    let markers = reader.pages.markers
    check(!markers.isHidden && markers.positions.count > 1 && markers.positions.count <= reader.hits.count, "large search: overlapping marks are only drawn once",
          "\(reader.hits.count) results, \(markers.positions.count) marks")
    let hits = reader.hits
    var slowestMarks = 0.0
    for _ in 0..<20 {
        let before = Date()
        reader.pages.showHits(hits, current: reader.currentHit)
        slowestMarks = max(slowestMarks, Date().timeIntervalSince(before) * 1000)
    }
    check(slowestMarks < 16, "large search: updating the marks is fast", String(format: "slowest %.1f ms", slowestMarks))
    var outside = 0
    let scroller = reader.pages.verticalScroller!
    for hit in stride(from: 0, to: hits.count, by: max(1, hits.count / 25)).map({ hits[$0] }) {
        autoreleasepool { results.onSelect?(hit.id) }
        settle(0.02)
        let knob = scroller.rect(for: .knob)
        if let y = markers.currentPosition, y >= knob.minY - 1, y <= knob.maxY + 1 { continue }
        outside += 1
    }
    check(outside == 0, "large search: the current mark is always inside the knob",
          String(format: "%d outside, knob %.0f of %.0f points", outside, scroller.rect(for: .knob).height, scroller.rect(for: .knobSlot).height))
    results.onSelect?(hits[hits.count / 3].id)
    wait(3) { reader.pages.canvas.isSharp }
    autoreleasepool { snapshotWindow(reader.window!, "search-large") }
    reader.closeSearch()
}
