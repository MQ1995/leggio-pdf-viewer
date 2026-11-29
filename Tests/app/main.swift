import PDFKit
// End-to-end test of the real window. Usage: Tests/run.sh file.pdf [screenshot folder]

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let url = URL(fileURLWithPath: CommandLine.arguments[1])
let shots = CommandLine.arguments.count > 2 ? CommandLine.arguments[2] : nil
var failures = 0

func check(_ ok: Bool, _ name: String, _ detail: String = "") {
    print(ok ? "ok  " : "FAIL", name, detail)
    if !ok { failures += 1 }
}

@discardableResult
func wait(_ timeout: TimeInterval = 10, until condition: () -> Bool) -> Double? {
    let start = Date()
    while !condition() {
        if Date().timeIntervalSince(start) > timeout { return nil }
        // Without a pool, temporary objects would pile up and distort the memory figures.
        _ = autoreleasepool { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.002)) }
    }
    return Date().timeIntervalSince(start) * 1000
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
let pdf = PDFDocument(url: url)!
let controller = ReaderWindowController(pdf: pdf, url: url)
let window = controller.window!
window.setFrame(NSRect(x: 60, y: 60, width: 1200, height: 850), display: true)
window.orderBack(nil)
let pages = controller.pages
let canvas = pages.canvas
let clip = pages.contentView

func shot(_ name: String) {
    guard let shots, let view = window.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
    view.cacheDisplay(in: view.bounds, to: rep)
    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(shots)/\(name).png"))
}

func sharp(_ name: String) {
    let time = wait { canvas.isSharp }
    check(time != nil, "\(name): sharp", time.map { String(format: "%.0f ms", $0) } ?? "timeout")
}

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
    check(item.menu.items.first?.isHidden == true && listed.first?.title == "Pagina singola", "view button lists the single page",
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
check(moved.x > 1 && moved.y > 1, "diagonal scroll moves both axes", String(format: "x %.0f, y %.0f", moved.x, moved.y))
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
controller.searchItem.searchField.stringValue = "emoglobina"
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
controller.searchItem.searchField.stringValue = "ipertensione"
controller.searchChanged()
let again = wait(60) { !controller.isSearching }
check(again != nil && count > 0, "second search", String(format: "%.1f s, %d results", (again ?? 0) / 1000, controller.hits.count))

// Saved position
pages.go(to: 321)
let saved = pages.state
let decoded = try! JSONDecoder().decode(ViewState.self, from: JSONEncoder().encode(saved))
check(decoded.position.page == 321, "position is saved")

print("     memory at the end: \(memory()) MB")
print(failures == 0 ? "all passed" : "\(failures) failed")
exit(failures == 0 ? 0 : 1)
