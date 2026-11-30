import PDFKit

/// Selects text with real mouse events: by letter, word and line, in both directions and across pages.
func testSelection(_ reader: ReaderWindowController, page index: Int) {
    let pages = reader.pages
    let canvas = pages.canvas
    let window = reader.window!
    let document = reader.content.document
    typealias Word = (page: PDFPage, range: NSRange, center: CGPoint)

    /// `point` is in the page's own coordinates.
    func send(_ type: NSEvent.EventType, _ page: PDFPage, _ point: CGPoint, clicks: Int, flags: NSEvent.ModifierFlags = []) {
        autoreleasepool {
            let frame = canvas.layout.frame(ofPage: document.index(for: page))!
            let local = page.displayPoint(fromPage: point)
            let location = canvas.convert(CGPoint(x: frame.minX + local.x, y: frame.minY + local.y), to: nil)
            let event = NSEvent.mouseEvent(with: type, location: location, modifierFlags: flags,
                                           timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                           context: nil, eventNumber: 0, clickCount: clicks, pressure: 1)!
            switch type {
            case .leftMouseDown: canvas.mouseDown(with: event)
            case .leftMouseDragged: canvas.mouseDragged(with: event)
            default: canvas.mouseUp(with: event)
            }
        }
    }

    /// As on a Mac, a double click is two presses. The button stays down on the last one to drag.
    func press(_ word: Word, clicks: Int) {
        for click in 1...clicks {
            send(.leftMouseDown, word.page, word.center, clicks: click)
            if click < clicks { send(.leftMouseUp, word.page, word.center, clicks: click) }
        }
    }

    func drag(_ path: [Word], clicks: Int) -> String {
        press(path[0], clicks: clicks)
        for word in path.dropFirst() { send(.leftMouseDragged, word.page, word.center, clicks: clicks) }
        send(.leftMouseUp, path.last!.page, path.last!.center, clicks: clicks)
        return canvas.selection?.string ?? ""
    }

    func words(on page: PDFPage) -> [Word] {
        guard let string = page.string,
              let regex = try? NSRegularExpression(pattern: "\\p{L}{5,}") else { return [] }
        return regex.matches(in: string, range: NSRange(location: 0, length: (string as NSString).length)).compactMap { match in
            guard let box = page.selection(for: match.range)?.bounds(for: page), box.width > 0,
                  page.selection(for: match.range)?.selectionsByLine().count == 1 else { return nil }
            let center = CGPoint(x: box.midX, y: box.midY)
            // Some words are joined to others, such as "l'uomo". Use what a double click selects.
            guard let word = page.selectionForWord(at: center), word.numberOfTextRanges(on: page) == 1 else { return nil }
            return (page, word.range(at: 0, on: page), center)
        }
    }

    func text(_ from: Word, _ to: Word) -> String {
        from.page.selection(for: NSUnionRange(from.range, to.range))?.string ?? ""
    }

    pages.setView(arrangement: .single, continuous: true)
    pages.setFit(.width)
    pages.go(to: index, remember: false)
    settle(0.1)
    let first = document.page(at: index)!
    let found = words(on: first)
    guard found.count > 60 else { return check(false, "selection: enough words on page \(index + 1)") }

    // Words
    var tested = 0
    var wrong: [String] = []
    for start in stride(from: 2, to: found.count - 25, by: 9) {
        for distance in [1, 4, 20] {
            let (a, b) = (found[start], found[start + distance])
            for path in [[a, b], [b, a]] {
                let expected = text(a, b)
                let selected = drag(path, clicks: 2)
                tested += 1
                if selected != expected { wrong.append("\(selected.suffix(30).debugDescription) instead of \(expected.suffix(30).debugDescription)") }
            }
        }
    }
    check(wrong.isEmpty, "double click and drag selects whole words, both ways", "\(tested) tested, \(wrong.count) wrong \(wrong.prefix(2))")

    let (a, b, c) = (found[20], found[26], found[40])
    check(drag([b, c, a], clicks: 2) == text(a, b), "double click and drag: changing direction keeps the first word")
    check(drag([a, c, b], clicks: 2) == text(a, b), "double click and drag: the selection shrinks too")
    check(drag([a, c, a], clicks: 2) == text(a, a), "double click and drag: going back leaves the first word")
    check(drag([a], clicks: 2) == text(a, a), "double click without dragging selects one word")

    press(a, clicks: 2)
    send(.leftMouseUp, a.page, a.center, clicks: 2)
    send(.leftMouseDown, b.page, b.center, clicks: 1, flags: .shift)
    send(.leftMouseUp, b.page, b.center, clicks: 1, flags: .shift)
    check(canvas.selection?.string == text(a, b), "shift-click after a double click extends by words")

    // Letters: both ends are inside words, so they must be cut.
    let letters = drag([a, b], clicks: 1)
    let whole = text(a, b)
    check(!letters.isEmpty && letters.count < whole.count && whole.contains(letters), "a normal drag still selects letters",
          "\(letters.count) of \(whole.count) characters")
    send(.leftMouseDown, c.page, c.center, clicks: 1)
    send(.leftMouseUp, c.page, c.center, clicks: 1)
    check(canvas.selection == nil, "a normal click clears the selection")

    // Lines
    func line(_ word: Word) -> NSRange? {
        guard let line = word.page.selectionForLine(at: word.center), line.numberOfTextRanges(on: word.page) == 1 else { return nil }
        return line.range(at: 0, on: word.page)
    }
    if let lineA = line(a), let lineC = line(c) {
        let expected = first.selection(for: NSUnionRange(lineA, lineC))?.string ?? ""
        check(drag([a], clicks: 3) == first.selection(for: lineA)?.string, "triple click selects one line")
        check(drag([a, c], clicks: 3) == expected, "triple click and drag selects whole lines")
        check(drag([c, a], clicks: 3) == expected, "triple click and drag selects whole lines, backwards")
    } else {
        check(false, "selection: lines on page \(index + 1)")
    }

    // Across pages
    if let second = document.page(at: index + 1), case let next = words(on: second), next.count > 10 {
        let (from, to) = (found[found.count - 8], next[6])
        for (path, name) in [([from, to], "forwards"), ([to, from], "backwards")] {
            let selected = drag(path, clicks: 2)
            let selection = canvas.selection
            func range(_ page: PDFPage) -> NSRange? {
                guard let selection, selection.numberOfTextRanges(on: page) > 0 else { return nil }
                return (0..<selection.numberOfTextRanges(on: page)).map { selection.range(at: $0, on: page) }
                    .reduce(selection.range(at: 0, on: page), NSUnionRange)
            }
            check(selection?.pages.count == 2 && range(first)?.location == from.range.location
                    && range(second).map(NSMaxRange) == NSMaxRange(to.range),
                  "double click and drag across pages, \(name)", "\(selected.count) characters")
        }
    } else {
        print("skip selection across pages: not enough text on page \(index + 2)")
        skipped += 1
    }

    // Speed
    var slowest = 0.0
    press(found[2], clicks: 2)
    for word in found.dropFirst(3) {
        let start = Date()
        send(.leftMouseDragged, word.page, word.center, clicks: 2)
        slowest = max(slowest, Date().timeIntervalSince(start) * 1000)
    }
    send(.leftMouseUp, first, found.last!.center, clicks: 2)
    check(slowest < 50, "dragging by words over a whole page is responsive", String(format: "slowest update %.1f ms", slowest))
}
