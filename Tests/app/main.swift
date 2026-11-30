import PDFKit
// End-to-end test of the real window. Usage: Tests/run.sh file.pdf [screenshot folder]

setvbuf(stdout, nil, _IONBF, 0) // Keeps the last lines if something crashes.
alarm(900) // Ends the tests if they hang.
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let url = URL(fileURLWithPath: CommandLine.arguments[1])
let shots = CommandLine.arguments.count > 2 ? CommandLine.arguments[2] : nil
var failures = 0
var skipped = 0

/// The pools release temporary objects straight away, as a running app does after each event.
/// Otherwise they would keep old documents alive and look like leaks.
func check(_ condition: @autoclosure () throws -> Bool, _ name: String, _ detail: @autoclosure () -> String = "") rethrows {
    let ok = try autoreleasepool { try condition() }
    let detail = autoreleasepool { detail() }
    print(ok ? "ok  " : "FAIL", name, detail)
    if !ok { failures += 1 }
}

@discardableResult
func wait(_ timeout: TimeInterval = 10, until condition: () -> Bool) -> Double? {
    let start = Date()
    while !autoreleasepool(invoking: condition) {
        if Date().timeIntervalSince(start) > timeout { return nil }
        // Without a pool, temporary objects would pile up and distort the memory figures.
        _ = autoreleasepool { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.002)) }
    }
    return Date().timeIntervalSince(start) * 1000
}

/// The tests drive the window themselves, so it can't respond to clicks. It's kept invisible,
/// or it would look like a copy of the app that has frozen and can't be closed.
func showInvisibly(_ window: NSWindow, _ frame: NSRect) {
    window.alphaValue = 0
    window.ignoresMouseEvents = true
    window.tabbingMode = .disallowed
    window.setFrame(frame, display: true)
    window.orderBack(nil)
}

func settle(_ seconds: Double) { _ = wait(seconds) { false } }

func memory() -> Int {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
    _ = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
    }
    return Int(info.phys_footprint / 1_000_000)
}

let opened = Date()
let content = try LoadedPDF(url)
let pdf = content.document
// Never touches the user's real bookmarks.
let testBookmarks = FileManager.default.temporaryDirectory.appendingPathComponent("LeggioTests-\(UUID().uuidString).json")
let controller = ReaderWindowController(content, url: url, bookmarkStore: BookmarkStore(file: testBookmarks))
let window = controller.window!
showInvisibly(window, NSRect(x: 60, y: 60, width: 1200, height: 850))
(window.contentViewController as? NSSplitViewController)?.splitViewItems.first?.isCollapsed = false
let pages = controller.pages
let canvas = pages.canvas
let clip = pages.contentView

func shot(_ name: String) { snapshotWindow(window, name) }

func snapshotWindow(_ window: NSWindow, _ name: String) {
    guard let shots, let view = window.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
    view.cacheDisplay(in: view.bounds, to: rep)
    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(shots)/\(name).png"))
}

func sharp(_ name: String) {
    let time = wait { canvas.isSharp }
    check(time != nil, "\(name): sharp", time.map { String(format: "%.0f ms", $0) } ?? "timeout")
}

controller.sidebar.show(.outline) // The last tab is remembered, even from a run that was interrupted.
check(wait { canvas.isSharp } != nil, "opens", String(format: "%.0f ms from open to sharp page", Date().timeIntervalSince(opened) * 1000))
check(abs(clip.bounds.width - canvas.frame.width) < 1, "fits width")

// Table of contents
func firstTarget(_ items: [OutlineController.Item]) -> OutlineController.Item? {
    for item in items {
        if let page = item.page, page > 100 { return item }
        if let child = firstTarget(item.children) { return child }
    }
    return nil
}
if let item = firstTarget(controller.outline.items) {
    controller.outline.onSelect?(item)
    settle(0.05)
    check(pages.currentPage == item.page, "outline opens the right page", "page \(pages.currentPage + 1), expected \(item.page! + 1)")
    check(controller.outline.outlineView.selectedRow > 0, "outline follows the current chapter")
    sharp("outline jump")
    shot("outline")
    pages.goBack()
    check(pages.currentPage == 0, "back")
    pages.goForward()
    check(pages.currentPage == item.page, "forward")
}

// View button in the toolbar
if let item = window.toolbar?.items.compactMap({ $0 as? NSMenuToolbarItem }).first {
    func popUps(_ view: NSView) -> [NSPopUpButton] {
        (view as? NSPopUpButton).map { [$0] } ?? view.subviews.flatMap(popUps)
    }
    let buttons = (window.contentView?.superview).map(popUps) ?? []
    print("     toolbar pop-up buttons: \(buttons.map { "pullsDown \($0.pullsDown), \($0.numberOfItems) items" })")
    let listed = item.menu.items.dropFirst().filter { !$0.isHidden }
    check(item.menu.items.first?.isHidden == true && listed.first?.title == "Single Page", "view button lists the single page",
          "\(listed.filter { !$0.isSeparatorItem }.map(\.title))")
    for arrangement in [PageArrangement.double, .doubleWithCover, .single] {
        guard let choice = listed.first(where: { $0.action == #selector(ReaderWindowController.setArrangement(_:)) && $0.tag == arrangement.rawValue }),
              let action = choice.action else {
            check(false, "view button selects \(arrangement)", "not in the menu")
            continue
        }
        NSApp.sendAction(action, to: choice.target, from: choice)
        _ = controller.validateMenuItem(choice)
        check(pages.arrangement == arrangement && choice.state == .on, "view button selects \(arrangement)")
    }
} else {
    check(false, "view button exists")
}

// Page views
let middle = pdf.pageCount / 2
pages.go(to: middle)
sharp("jump to the middle")
for arrangement in PageArrangement.allCases {
    for continuous in [true, false] {
        pages.setView(arrangement: arrangement, continuous: continuous)
        let name = "\(arrangement), continuous \(continuous)"
        let row = PageLayout.rowIndex(ofPage: middle, arrangement: arrangement)
        check(canvas.layout.rows[row].contains(pages.currentPage), "\(name): keeps the page", "page \(pages.currentPage + 1)")
        check(abs(clip.bounds.width - canvas.frame.width) < 1, "\(name): fits width")
        pages.setFit(.page)
        check(pages.magnification * (pdf.page(at: middle)!.displaySize.height) <= clip.frame.height, "\(name): fits page")
        sharp(name)
        shot("view-\(arrangement)-\(continuous)")
        if !continuous {
            let before = pages.currentPage
            pages.turn(by: 1)
            check(pages.currentPage == canvas.layout.rows[row + 1].lowerBound, "\(name): next page")
            pages.turn(by: -1)
            check(canvas.layout.rows[row].contains(pages.currentPage), "\(name): previous page")
            pages.go(to: before, remember: false)
        }
        pages.setFit(.width)
    }
}
check(pages.currentPage == middle, "cycling through every view doesn't drift", "page \(pages.currentPage + 1), expected \(middle + 1)")
pages.setView(arrangement: .single, continuous: true)
pages.go(to: middle)

// Pinch. Real gestures can't be synthesised, so this replays what NSScrollView does during one.
let center = NotificationCenter.default
for target: CGFloat in [4, 10, 0.5] {
    center.post(name: NSScrollView.willStartLiveMagnifyNotification, object: pages)
    let scaleBefore = canvas.renderScale
    let fixed = CGPoint(x: clip.bounds.midX + 40, y: clip.bounds.midY + 30)
    var slowest = 0.0
    let start = pages.magnification
    for step in 1...30 {
        let t = Date()
        pages.setMagnification(start + (target - start) * CGFloat(step) / 30, centeredAt: fixed)
        slowest = max(slowest, Date().timeIntervalSince(t) * 1000)
        settle(0.008)
    }
    check(canvas.renderScale == scaleBefore, "pinch to \(target)x: no re-rendering during the gesture")
    check(slowest < 16, "pinch to \(target)x: main thread stays under 16 ms", String(format: "max %.1f ms", slowest))
    center.post(name: NSScrollView.didEndLiveMagnifyNotification, object: pages)
    sharp("pinch to \(target)x")
    shot("zoom-\(target)")
}

// Scrolling
func wheel(_ dx: Int32, _ dy: Int32) {
    guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: dy, wheel2: dx, wheel3: 0),
          let event = NSEvent(cgEvent: cg) else { return }
    pages.scrollWheel(with: event)
}
pages.go(to: middle)
pages.zoom(by: 4 / pages.magnification)
settle(0.3)
let before = clip.bounds.origin
for _ in 0..<5 { wheel(-20, -20); settle(0.02) }
settle(0.5)
let moved = CGPoint(x: clip.bounds.minX - before.x, y: clip.bounds.minY - before.y)
if CGDisplayIsAsleep(CGMainDisplayID()) != 0 {
    print("skip diagonal scroll: macOS doesn't process these events while the display is asleep")
    skipped += 1
} else {
    check(moved.x > 1 && moved.y > 1, "diagonal scroll moves both axes", String(format: "x %.0f, y %.0f", moved.x, moved.y))
}
check(!pages.usesPredominantAxisScrolling, "axis lock is off")

// Fast scrolling through the whole book
pages.setFit(.width)
var slowest = 0.0
var total = 0.0
let frames = 600
for frame in 0..<frames {
    let y = (canvas.frame.height - clip.bounds.height) * CGFloat(frame) / CGFloat(frames)
    let t = Date()
    autoreleasepool {
        clip.scroll(to: CGPoint(x: clip.bounds.minX, y: y))
        pages.reflectScrolledClipView(clip)
    }
    let ms = Date().timeIntervalSince(t) * 1000
    slowest = max(slowest, ms)
    total += ms
    settle(0.004)
}
check(slowest < 16, "fast scroll: main thread stays under 16 ms", String(format: "mean %.2f, max %.1f ms", total / Double(frames), slowest))
sharp("after fast scroll")

// Normal reading
for page in stride(from: 100, to: min(160, pdf.pageCount), by: 1) {
    autoreleasepool { pages.go(to: page, remember: false) }
    _ = wait { canvas.isSharp }
}
print("     memory after reading 60 pages: \(memory()) MB")

// Thumbnails must not slow down reading. Alternates runs with and without them, always on
// new pages, so caches and a busy Mac affect both equally.
let thumbnails = controller.sidebar.thumbnails
func jumpTimes(_ targets: [Int]) -> [Double] {
    targets.compactMap { page in
        autoreleasepool { pages.go(to: page, remember: false) }
        let time = wait { canvas.isSharp }
        settle(0.05)
        return time
    }
}
func median(_ values: [Double]) -> Double { values.isEmpty ? -1 : values.sorted()[values.count / 2] }
var without: [Double] = []
var with: [Double] = []
let jumpCount = 48
let targets = (0..<jumpCount).map { 200 + $0 * max(1, (pdf.pageCount - 250) / jumpCount) }.filter { $0 < pdf.pageCount }
for (round, start) in stride(from: 0, to: targets.count, by: 6).enumerated() {
    let batch = Array(targets[start..<min(start + 6, targets.count)])
    controller.sidebar.show(round % 2 == 0 ? .outline : .thumbnails)
    settle(0.3)
    if round % 2 == 0 { without += jumpTimes(batch) } else { with += jumpTimes(batch) }
}
check(with.count + without.count == targets.count, "every jump becomes sharp, with and without thumbnails")
check(median(with) < median(without) * 1.25 + 10, "thumbnails don't slow down reading",
      String(format: "median %.0f ms without, %.0f ms with; max %.0f and %.0f ms",
             median(without), median(with), without.max() ?? -1, with.max() ?? -1))

controller.sidebar.show(.thumbnails)
pages.go(to: middle, remember: false)
let thumbnailTime = wait { thumbnails.isComplete }
check(thumbnailTime != nil, "visible thumbnails are drawn", String(format: "%.0f ms", thumbnailTime ?? -1))
check(thumbnails.tableView.selectedRow == pages.currentPage, "thumbnails follow the current page")
check(thumbnails.tableView.rows(in: thumbnails.tableView.visibleRect).contains(pages.currentPage), "the current thumbnail is visible")
shot("thumbnails")
thumbnails.onSelect?(middle + 7)
check(pages.currentPage == middle + 7, "a thumbnail opens its page", "page \(pages.currentPage + 1)")

slowest = 0
total = 0
for frame in 0..<frames {
    let y = (canvas.frame.height - clip.bounds.height) * CGFloat(frame) / CGFloat(frames)
    let t = Date()
    autoreleasepool {
        clip.scroll(to: CGPoint(x: clip.bounds.minX, y: y))
        pages.reflectScrolledClipView(clip)
    }
    let ms = Date().timeIntervalSince(t) * 1000
    slowest = max(slowest, ms)
    total += ms
    settle(0.004)
}
check(slowest < 16, "fast scroll with thumbnails: main thread stays under 16 ms",
      String(format: "mean %.2f, max %.1f ms", total / Double(frames), slowest))

let beforeThumbnails = memory()
// Right after a fast scroll, when rows are still being prepared as images arrive.
var blank: [Int] = []
for page in stride(from: 0, to: min(400, pdf.pageCount), by: 5) where blank.count < 3 {
    autoreleasepool { thumbnails.tableView.scrollRowToVisible(page) }
    if wait(3, until: { thumbnails.isComplete }) == nil { blank.append(page + 1) }
}
check(blank.isEmpty, "no thumbnail stays blank", blank.isEmpty ? "" : "near pages \(blank)")
print("     memory after scrolling 400 thumbnails: \(memory()) MB, was \(beforeThumbnails) MB")
controller.sidebar.show(.outline)

// Text selection and copy, using real mouse events
pages.go(to: middle)
sharp("page for selection")
func mouse(_ type: NSEvent.EventType, _ point: CGPoint, clicks: Int = 1) -> NSEvent {
    NSEvent.mouseEvent(with: type, location: canvas.convert(point, to: nil), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                       windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1)!
}
let pdfPage = pdf.page(at: middle)!
let pageFrame = canvas.layout.frame(ofPage: middle)!
if let line = pdfPage.selection(for: NSRange(location: 200, length: 300))?.selectionsByLine().first(where: { ($0.string?.count ?? 0) > 20 }) {
    let rect = pdfPage.displayRect(line.bounds(for: pdfPage)).offsetBy(dx: pageFrame.minX, dy: pageFrame.minY)
    let t = Date()
    canvas.mouseDown(with: mouse(.leftMouseDown, CGPoint(x: rect.minX + 1, y: rect.midY)))
    canvas.mouseDragged(with: mouse(.leftMouseDragged, CGPoint(x: rect.maxX - 1, y: rect.midY)))
    canvas.mouseUp(with: mouse(.leftMouseUp, CGPoint(x: rect.maxX - 1, y: rect.midY)))
    let text = canvas.selection?.string ?? ""
    let expected = line.string!.trimmingCharacters(in: .whitespacesAndNewlines)
    check(text.contains(expected.dropFirst(2).dropLast(2)), "drag selects the line", String(format: "%.0f ms, %d of %d characters", Date().timeIntervalSince(t) * 1000, text.count, expected.count))
    shot("selection")
    canvas.mouseDown(with: mouse(.leftMouseDown, CGPoint(x: rect.minX + 15, y: rect.midY), clicks: 2))
    let word = canvas.selection?.string ?? ""
    check(!word.isEmpty && !word.contains(" "), "double click selects a word", word)
    // The copy command itself isn't run: it would overwrite the user's clipboard.
} else {
    print("skip selection: no text on page \(middle + 1)")
}

// Search
testSelection(controller, page: middle)
testParagraphs()
testContextMenu(controller, page: middle)
pages.go(to: middle)

/// Long words from pages after the middle, so any PDF with text will do.
func searchWords() -> [String] {
    var words: [String] = []
    for index in (middle + 10)..<min(middle + 40, pdf.pageCount) {
        let text = pdf.page(at: index)?.string ?? ""
        let word = text.components(separatedBy: CharacterSet.letters.inverted)
            .first { word in word.count >= 8 && !words.contains { $0.caseInsensitiveCompare(word) == .orderedSame } }
        if let word { words.append(word) }
        if words.count == 2 { break }
    }
    return words
}
let words = searchWords()
guard words.count == 2 else {
    print("FAIL this PDF doesn't have enough text to test search")
    exit(1)
}
controller.searchItem.searchField.stringValue = words[0]
let searchStart = Date()
controller.searchChanged()
let first = wait(60) { !controller.hits.isEmpty }
let finished = wait(120) { !controller.isSearching }
check(first != nil && finished != nil, "search", String(format: "first result %.0f ms, whole book %.1f s, %d results", first ?? -1, Date().timeIntervalSince(searchStart), controller.hits.count))
sharp("search result")
shot("search")
check(controller.hits.allSatisfy { !$0.rects.isEmpty }, "every result has a highlight")
check(zip(controller.hits, controller.hits.dropFirst()).allSatisfy { $0.page <= $1.page }, "results are in page order")
check((controller.hits.first { $0.page >= middle }?.page ?? 0) == pages.currentPage, "search starts from the current page", "page \(pages.currentPage + 1)")
print("     memory after the first search: \(memory()) MB")
let count = controller.hits.count
controller.searchItem.searchField.stringValue = words[1]
controller.searchChanged()
let again = wait(60) { !controller.isSearching }
check(again != nil && count > 0, "second search", String(format: "%.1f s, %d results", (again ?? 0) / 1000, controller.hits.count))

// Saved position
pages.go(to: 321)
let saved = pages.state
let decoded = try! JSONDecoder().decode(ViewState.self, from: JSONEncoder().encode(saved))
check(decoded.position.page == 321, "position is saved")

testSnippets()
testLargeSearch(controller, word: words[0], from: middle)
controller.sidebar.show(.outline)

// Sidebar buttons
check(controller.sidebar.picker.segmentCount == 3 && (0..<3).allSatisfy {
    controller.sidebar.picker.image(forSegment: $0) != nil && (controller.sidebar.picker.label(forSegment: $0) ?? "").isEmpty
}, "sidebar buttons are icons")
check(window.toolbar?.items.contains { $0.itemIdentifier.rawValue == "bookmark" && $0.image != nil } == true, "bookmark button exists")

// Zoom buttons and search field
if let group = window.toolbar?.items.first(where: { $0.itemIdentifier.rawValue == "zoom" }) as? NSToolbarItemGroup,
   let buttons = (group.view as? NSStackView)?.arrangedSubviews as? [NSButton], buttons.count == 3 {
    let frames = buttons.map { $0.convert($0.bounds, to: nil) }
    check(zip(frames, frames.dropFirst()).allSatisfy { abs($1.minX - $0.maxX) < 0.6 } && Set(frames.map { $0.width.rounded() }).count == 1,
          "zoom buttons are evenly spaced, without gaps", "\(frames.map { "\(Int($0.minX))-\(Int($0.maxX))" })")
    let edges = group.view!.convert(group.view!.bounds, to: nil)
    check(frames[0].minX - edges.minX >= 4 && edges.maxX - frames[2].maxX >= 4 && abs((frames[0].minX - edges.minX) - (edges.maxX - frames[2].maxX)) < 1,
          "zoom buttons keep away from the edges", String(format: "%.0f and %.0f points", frames[0].minX - edges.minX, edges.maxX - frames[2].maxX))
    check(buttons[1].image?.isTemplate == true && buttons[1].image?.accessibilityDescription == "Fit Width",
          "the fit width icon adapts to light and dark mode")
    check(buttons.allSatisfy { $0.toolTip?.isEmpty == false } && group.subitems.map(\.label) == ["Zoom Out", "Fit Width", "Zoom In"]
            && group.subitems.allSatisfy { $0.target === controller && $0.action != nil },
          "zoom buttons have tooltips, and work in the menu for narrow windows")
    let start = pages.magnification
    buttons[2].performClick(nil)
    let larger = pages.magnification
    buttons[0].performClick(nil)
    check(larger > start && pages.magnification < larger, "zoom buttons zoom in and out")
    buttons[1].performClick(nil)
    check(pages.fit == .width, "the middle button fits the width")
} else {
    check(false, "zoom buttons exist")
}
let searchWidth = controller.searchItem.searchField.frame.width
check(searchWidth > 120 && searchWidth <= 181, "the search field isn't too wide", String(format: "%.0f points", searchWidth))

// Page number, which has to be recognisable and easy to edit
if let view = window.toolbar?.items.first(where: { $0.itemIdentifier.rawValue == "page" })?.view {
    func fields(_ view: NSView) -> [NSTextField] { (view as? NSTextField).map { [$0] } ?? view.subviews.flatMap(fields) }
    let texts = fields(view)
    pages.go(to: middle)
    check(texts.map(\.stringValue) == ["Page", "\(middle + 1)", "of \(pdf.pageCount)"], "the toolbar says “Page N of M”", "\(texts.map(\.stringValue))")
    if let field = texts.first(where: \.isEditable), let action = field.action {
        check(field.toolTip?.isEmpty == false && field.cell!.cellSize.width < field.bounds.width + 1, "the page number fits and has a tooltip",
              String(format: "%.0f of %.0f points", field.cell!.cellSize.width, field.bounds.width))
        field.stringValue = "42"
        NSApp.sendAction(action, to: field.target, from: field)
        check(pages.currentPage == 41, "typing a page number opens that page", "page \(pages.currentPage + 1)")
    } else {
        check(false, "the page number can be edited")
    }
} else {
    check(false, "the page number exists")
}

print("     memory before the file tests: \(memory()) MB")
try testSearch()
try testFiles()
try? FileManager.default.removeItem(at: testBookmarks)
PDFSnapshot.removeOwn()
print((failures == 0 ? "all passed" : "\(failures) failed") + (skipped == 0 ? "" : ", \(skipped) skipped"))
exit(failures == 0 ? 0 : 1)
