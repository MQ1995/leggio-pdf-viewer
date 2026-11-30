import PDFKit

// Copying paragraphs and the context menu. Neither uses the user's clipboard or browser.

/// Core Text lays out the paragraphs, so the original text is known exactly.
private func makeTextPDF(_ columns: [(frame: CGRect, text: NSAttributedString)]) -> PDFDocument {
    let data = NSMutableData()
    var media = CGRect(x: 0, y: 0, width: 595, height: 842)
    let context = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &media, nil)!
    context.beginPDFPage(nil)
    for column in columns {
        let setter = CTFramesetterCreateWithAttributedString(column.text)
        CTFrameDraw(CTFramesetterCreateFrame(setter, CFRange(), CGPath(rect: column.frame, transform: nil), nil), context)
    }
    context.endPDFPage()
    context.closePDF()
    return PDFDocument(data: data as Data)!
}

private func styled(_ paragraphs: [String], size: CGFloat = 11, first: CGFloat = 0, rest: CGFloat = 0,
                    alignment: NSTextAlignment = .justified) -> NSAttributedString {
    let style = NSMutableParagraphStyle()
    style.firstLineHeadIndent = first
    style.headIndent = rest
    style.alignment = alignment
    return NSAttributedString(string: paragraphs.joined(separator: "\n"),
                              attributes: [.font: NSFont(name: "Times New Roman", size: size)!, .paragraphStyle: style])
}

func testParagraphs() {
    let body = [
        "Small boats usually stay close to the shore when the weather is uncertain. Larger ones can wait further out, where the water is deeper and the waves are longer. Both need somebody on watch.",
        "On some days the wind drops before noon and the harbour becomes very quiet. Nobody leaves until the afternoon. Then the first sails appear near the lighthouse, and the others soon follow them.",
        "The evening is the busiest part of the day. Crews unload their boxes, clean the decks and repair anything that broke. After that they share a meal and talk about the next morning.",
    ]
    let list = [
        "• Check every rope before leaving, and replace any that look worn or damaged near the knots.",
        "• Keep the radio charged.",
        "• Write down the time, the direction of the wind and the number of people on board each boat.",
    ]
    let glossary = [
        "anchor: a heavy object that is dropped to the bottom of the sea so that a boat stays in the same place",
        "bow: the front of a boat, which is usually narrower than the back and meets the waves first",
        "keel: a long piece along the bottom of a boat that keeps it steady and stops it from drifting sideways",
    ]
    let frame = CGRect(x: 60, y: 80, width: 235, height: 700)

    func copied(_ document: PDFDocument) -> [String] {
        let page = document.page(at: 0)!
        let all = NSRange(location: 0, length: (page.string! as NSString).length)
        return ParagraphText.text(of: page.selection(for: all)!).components(separatedBy: "\n")
    }

    func test(_ name: String, _ expected: [String], _ columns: [(frame: CGRect, text: NSAttributedString)]) {
        let document = makeTextPDF(columns)
        let lines = document.page(at: 0)!.string!.components(separatedBy: "\n").count
        let result = copied(document)
        check(result == expected && lines > expected.count, "paragraphs: \(name)",
              "\(lines) lines -> \(result.count), expected \(expected.count)\(result == expected ? "" : " \(result)")")
    }

    test("indented first lines", body, [(frame, styled(body, first: 12))])
    test("no indent", body, [(frame, styled(body))])
    test("uneven right edge", body, [(frame, styled(body, first: 12, alignment: .left))])
    test("bulleted list", list, [(frame, styled(list, rest: 12))])
    test("glossary", glossary, [(frame, styled(glossary, rest: 14))])

    let heading = NSMutableAttributedString(attributedString: styled(["The harbour"], size: 18, alignment: .left))
    heading.append(NSAttributedString(string: "\n"))
    heading.append(styled(body, first: 12))
    test("heading", ["The harbour"] + body, [(frame, heading)])

    // The last paragraph continues from the left column to the right one. Tries a few heights
    // to find one that ends the left column in the middle of a sentence.
    let source = body.joined(separator: "\n") as NSString
    let setter = CTFramesetterCreateWithAttributedString(styled(body, first: 12))
    var split: (height: CGFloat, first: String, second: String)?
    for height in stride(from: CGFloat(112), through: 170, by: 4) where split == nil {
        let path = CGPath(rect: CGRect(x: 40, y: 760 - height, width: 235, height: height), transform: nil)
        let length = CTFrameGetVisibleStringRange(CTFramesetterCreateFrame(setter, CFRange(), path, nil)).length
        let first = source.substring(to: length).trimmingCharacters(in: .whitespaces)
        let second = source.substring(from: length)
        if first.last?.isLetter == true, second.first?.isLowercase == true, !second.contains("\n") { split = (height, first, second) }
    }
    if let split {
        test("continues in the next column", body, [
            (CGRect(x: 40, y: 760 - split.height, width: 235, height: split.height),
             styled(split.first.components(separatedBy: "\n"), first: 12)),
            (CGRect(x: 310, y: 560, width: 235, height: 200), styled([split.second])),
        ])
    } else {
        check(false, "paragraphs: no height splits the text in the middle of a sentence")
    }

    // Table cells are also side by side, but they're short. Their text must not be joined,
    // even when it reads as if it continued.
    let cells = ["a small boat that is used near the coast and in the harbour", "with sails and a motor for days when there is no wind at all"]
    test("neighbouring table cells", cells, [
        (CGRect(x: 40, y: 700, width: 150, height: 60), styled([cells[0]], alignment: .left)),
        (CGRect(x: 230, y: 700, width: 150, height: 60), styled([cells[1]], alignment: .left)),
    ])

    // Part of the text, from the middle of one paragraph to the middle of the next.
    let document = makeTextPDF([(frame, styled(body, first: 12))])
    let page = document.page(at: 0)!
    let text = page.string! as NSString
    let start = text.range(of: "deeper").location
    let end = NSMaxRange(text.range(of: "harbour"))
    let part = ParagraphText.text(of: page.selection(for: NSRange(location: start, length: end - start))!)
    check(part == "deeper and the waves are longer. Both need somebody on watch.\nOn some days the wind drops before noon and the harbour",
          "paragraphs: partial selection", part.debugDescription)

    // Hyphens
    let dictionary: Set<String> = ["medico", "chirurgica", "dimostrato", "well", "known"]
    func joined(_ start: String, _ end: String) -> String {
        var result = start
        ParagraphText.append(end, to: &result, newParagraph: false) { dictionary.contains($0.lowercased()) }
        return result
    }
    check(joined("è dimostra-", "to che") == "è dimostrato che", "hyphens: a split word is joined")
    check(joined("area medico-", "chirurgica") == "area medico-chirurgica", "hyphens: kept between two real words")
    check(joined("un angioe-", "dema") == "un angioedema", "hyphens: an unknown word is joined")
    check(joined("a soft\u{AD}", "ware") == "a software", "hyphens: soft hyphens are removed")
    check(joined("Rossi-", "Bianchi") == "Rossi-Bianchi" && joined("DNA-", "binding") == "DNA-binding",
          "hyphens: kept next to a capital letter")
    check(joined("https://example.org/dimostra-", "to.pdf") == "https://example.org/dimostrato.pdf",
          "hyphens: a split word in a web address is joined")
    check(joined("table 10-", "6. The") == "table 10-6. The" && joined("COVID-", "19") == "COVID-19",
          "hyphens: kept without a space before a number")
    check(joined("cure pre-", "e post-operatorie") == "cure pre- e post-operatorie", "hyphens: kept with a space before “and”")
    check(joined("see https://example.org/causes/tobacco-", "and-cancer.htm") == "see https://example.org/causes/tobacco-and-cancer.htm"
            && joined("long-causes/tobacco-", "use.htm") == "long-causes/tobacco-use.htm",
          "hyphens: kept in web addresses")
    check(joined("state-of-", "the-art") == "state-of-the-art", "hyphens: kept in longer compounds")
    check(joined("per infusione/sommini-", "strazione") == "per infusione/somministrazione", "hyphens: a slash alone isn't an address")
    check(joined("a note –", "with a dash") == "a note – with a dash", "hyphens: dashes aren't hyphens")
    check(joined("one", "two") == "one two", "hyphens: other lines are joined with a space")
    check(["• a", "1. a", "12) a", "b) a", "– a"].allSatisfy(ParagraphText.startsWithMarker)
            && !["2019). A", "1.5 mg", "a word", "-based"].contains(where: ParagraphText.startsWithMarker),
          "list markers are recognised")
    check(ParagraphText.areNeighbours("1. a", "2. b") && ParagraphText.areNeighbours("b) a", "a) b")
            && ParagraphText.areNeighbours("– a", "– b") && !ParagraphText.areNeighbours("118. a", "2. b")
            && !ParagraphText.areNeighbours("1. a", "2) b") && !ParagraphText.areNeighbours("a) a", "– b"),
          "items of the same list are recognised")

    // A line can start with a dash, number or letter by chance. Tries widths until that happens.
    func testChance(_ name: String, _ paragraph: String, lineStart: String) {
        for width in stride(from: CGFloat(180), through: 320, by: 1) {
            let frame = CGRect(x: 60, y: 400, width: width, height: 380)
            let document = makeTextPDF([(frame, styled([body[0], paragraph, body[2]], first: 12))])
            guard document.page(at: 0)!.string!.contains("\n" + lineStart) else { continue }
            let result = copied(document)
            return check(result == [body[0], paragraph, body[2]], "chance: \(name)", result.count == 3 ? "" : "\(result)")
        }
        check(false, "chance: \(name)", "no width puts it at the start of a line")
    }
    testChance("a dash at the start of a line",
               "The amount is written in equivalents instead of milligrams (mg) – a unit of weight – for each litre of water that the crew carries on board during the whole journey.",
               lineStart: "– a unit")
    testChance("a number at the start of a line",
               "If somebody falls into the water and cannot get back to the boat, call the number 118. Do not wait for the others to return, because every minute matters.",
               lineStart: "118. Do")
    testChance("an initial at the start of a line",
               "These rules for small harbours were first collected by several authors, including Morton, G. M. and Fontaine, who worked on the same coast for many years.",
               lineStart: "G. M.")

    // Real lists still have to be separate, even after a title without a full stop.
    let numbered = ["1. Check every rope before leaving the harbour and replace the worn ones", "2. Keep the radio charged",
                    "3. Write down the time, the direction of the wind and the number of people on board"]
    let dashes = ["– ropes, knots and other things to check before leaving the harbour", "– radio", "– people on board and their names"]
    for (name, items) in [("numbered", numbered), ("dashed", dashes)] {
        test("\(name) list after a title", ["Before leaving the harbour each day"] + items,
             [(frame, styled(["Before leaving the harbour each day"] + items))])
    }
}

func testContextMenu(_ reader: ReaderWindowController, page index: Int) {
    let pages = reader.pages
    let canvas = pages.canvas
    let document = reader.content.document
    let page = document.page(at: index)!
    let pasteboard = NSPasteboard(name: .init("LeggioTests-\(UUID().uuidString)"))
    var opened: [URL] = []
    canvas.pasteboard = pasteboard
    canvas.openURL = { opened.append($0) }
    defer {
        pasteboard.releaseGlobally()
        canvas.pasteboard = .general
        canvas.openURL = { NSWorkspace.shared.open($0) }
    }

    pages.setView(arrangement: .single, continuous: true)
    pages.setFit(.width)
    pages.go(to: index, remember: false)
    settle(0.1)

    func event(_ type: NSEvent.EventType, _ point: CGPoint, clicks: Int = 1) -> NSEvent {
        let frame = canvas.layout.frame(ofPage: index)!
        let local = page.displayPoint(fromPage: point)
        let location = canvas.convert(CGPoint(x: frame.minX + local.x, y: frame.minY + local.y), to: nil)
        return NSEvent.mouseEvent(with: type, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                  windowNumber: reader.window!.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1)!
    }
    func menu(_ point: CGPoint) -> NSMenu? { autoreleasepool { canvas.menu(for: event(.rightMouseDown, point)) } }
    func titles(_ menu: NSMenu?) -> [String] { menu?.items.filter { !$0.isSeparatorItem }.map(\.title) ?? [] }
    func choose(_ title: String, _ menu: NSMenu?) {
        guard let item = menu?.items.first(where: { $0.title == title }), let action = item.action else {
            return check(false, "menu: \(title) exists")
        }
        NSApp.sendAction(action, to: item.target, from: item)
    }

    let text = page.string! as NSString
    let regex = try! NSRegularExpression(pattern: "(?<![\\p{L}'’])\\p{L}{6,}(?![\\p{L}'’])")
    let words = regex.matches(in: text as String, range: NSRange(location: 0, length: text.length)).map(\.range).filter { range in
        guard let selection = page.selection(for: range), selection.selectionsByLine().count == 1 else { return false }
        let box = selection.bounds(for: page)
        return page.selectionForWord(at: CGPoint(x: box.midX, y: box.midY))?.string == text.substring(with: range)
    }
    guard words.count > 20 else { return check(false, "menu: enough words on page \(index + 1)") }
    func center(_ range: NSRange) -> CGPoint {
        let box = page.selection(for: range)!.bounds(for: page)
        return CGPoint(x: box.midX, y: box.midY)
    }

    // A word that isn't selected
    canvas.mouseDown(with: event(.leftMouseDown, CGPoint(x: 1, y: 1)))
    canvas.mouseUp(with: event(.leftMouseUp, CGPoint(x: 1, y: 1)))
    let word = text.substring(with: words[10])
    let wordMenu = menu(center(words[10]))
    check(canvas.selection?.string == word, "right-click selects the word", word)
    check(titles(wordMenu) == ["Copy", "Copy Without Line Breaks", "Look Up “\(word)”", "Find in Document", "Search with Google"],
          "right-click on a word shows every item", "\(titles(wordMenu))")
    _ = menu(center(words[15]))
    check(canvas.selection?.string == text.substring(with: words[15]), "right-click outside the selection selects another word")

    // Text that is already selected
    func selectByDragging(_ from: NSRange, _ to: NSRange) {
        canvas.mouseDown(with: event(.leftMouseDown, center(from), clicks: 2))
        canvas.mouseDragged(with: event(.leftMouseDragged, center(to), clicks: 2))
        canvas.mouseUp(with: event(.leftMouseUp, center(to), clicks: 2))
    }
    selectByDragging(words[2], words[words.count / 2])
    let long = canvas.selection?.string ?? ""
    let longMenu = menu(center(words[5]))
    check(!long.isEmpty && canvas.selection?.string == long, "right-click inside the selection keeps it", "\(long.count) characters")
    check(titles(longMenu) == ["Copy", "Copy Without Line Breaks"] && longMenu?.items.contains(where: \.isSeparatorItem) == false,
          "a long selection can only be copied", "\(titles(longMenu))")

    // Shortcuts
    func shortcut(_ item: NSMenuItem) -> String {
        let flags = item.keyEquivalentModifierMask
        // A capital letter means the same as adding Shift.
        let isUpper = item.keyEquivalent != item.keyEquivalent.lowercased()
        return (flags.contains(.control) ? "⌃" : "") + (flags.contains(.option) ? "⌥" : "")
            + (flags.contains(.shift) || isUpper ? "⇧" : "") + (flags.contains(.command) ? "⌘" : "") + item.keyEquivalent.uppercased()
    }
    func allItems(_ menu: NSMenu) -> [NSMenuItem] { menu.items.flatMap { [$0] + ($0.submenu.map(allItems) ?? []) } }
    let mainItems = allItems(MainMenu.build()).filter { !$0.keyEquivalent.isEmpty }
    let repeated = Dictionary(grouping: mainItems, by: shortcut).filter { $0.value.count > 1 }
    check(repeated.isEmpty, "no shortcut is used twice", "\(mainItems.count) shortcuts \(repeated.mapValues { $0.map(\.title) })")
    let expected = ["⌘C", "⇧⌘C", "⇧⌘D", "⌘E", "⇧⌘L"]
    let contextItems = wordMenu?.items.filter { !$0.isSeparatorItem } ?? []
    check(contextItems.map(shortcut) == expected, "the context menu shows every shortcut", "\(contextItems.map(shortcut))")
    check(contextItems.allSatisfy { item in mainItems.contains { $0.action == item.action && shortcut($0) == shortcut(item) && $0.target == nil } },
          "the Edit menu has the same actions and shortcuts")
    check(contextItems.allSatisfy { $0.action.map(canvas.responds(to:)) ?? false }, "the page handles every action")

    func enabled() -> [String] {
        (PageCanvas.copyActions + PageCanvas.searchActions).map { $0.makeItem() }.filter(canvas.validateMenuItem).map(shortcut)
    }
    check(enabled() == ["⌘C", "⇧⌘C"], "shortcuts: only copying works with a long selection", "\(enabled())")
    let opensBefore = opened.count
    canvas.searchWeb(nil)
    canvas.findInDocument(nil)
    check(opened.count == opensBefore && !reader.isSearching, "shortcuts: a long selection is never searched for")
    var phraseEnd = 3
    func lengthOfSelection() -> Int { canvas.selection?.string?.split(whereSeparator: \.isWhitespace).joined(separator: " ").count ?? 0 }
    selectByDragging(words[2], words[phraseEnd])
    while lengthOfSelection() <= 60, phraseEnd < 30 {
        phraseEnd += 1
        selectByDragging(words[2], words[phraseEnd])
    }
    check((61...200).contains(lengthOfSelection()) && enabled() == ["⌘C", "⇧⌘C", "⌘E", "⇧⌘L"],
          "shortcuts: a phrase can be searched for, but not looked up", "\(lengthOfSelection()) characters, \(enabled())")
    selectByDragging(words[10], words[10])
    check(enabled() == expected, "shortcuts: everything works with a word")
    canvas.mouseDown(with: event(.leftMouseDown, CGPoint(x: 1, y: 1)))
    canvas.mouseUp(with: event(.leftMouseUp, CGPoint(x: 1, y: 1)))
    check(enabled().isEmpty, "shortcuts: nothing works without a selection", "\(enabled())")

    // Copying
    selectByDragging(words[2], words[words.count / 2])
    check(canvas.selection?.string == long, "the long selection can be made again")
    choose("Copy", longMenu)
    check(pasteboard.string(forType: .string) == long, "Copy keeps the text as it is")
    choose("Copy Without Line Breaks", longMenu)
    let reflowed = pasteboard.string(forType: .string) ?? ""
    func letters(_ string: String) -> String { String(string.filter { !$0.isWhitespace && !"-\u{2010}\u{AD}".contains($0) }) }
    let (before, after) = (long.components(separatedBy: "\n").count, reflowed.components(separatedBy: "\n").count)
    check(after < before && letters(reflowed) == letters(long), "Copy Without Line Breaks only removes line breaks", "\(before) lines -> \(after)")

    // Searching the web. Nothing is opened.
    selectByDragging(words[10], words[10])
    choose("Search with Google", menu(center(words[10])))
    let query = opened.last.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }
    check(opened.count == 1 && query?.scheme == "https" && query?.host == "www.google.com"
            && query?.queryItems == [URLQueryItem(name: "q", value: word)], "the web search is correct", opened.last?.absoluteString ?? "none")

    // Finding a phrase that wraps onto the next line
    var phrase: (from: NSRange, to: NSRange)?
    for (a, b) in zip(words, words.dropFirst()) {
        let gap = NSRange(location: NSMaxRange(a), length: max(0, b.location - NSMaxRange(a)))
        if text.substring(with: gap) == "\n" {
            phrase = (a, b)
            break
        }
    }
    if let phrase {
        selectByDragging(phrase.from, phrase.to)
        let selected = canvas.selection?.string ?? ""
        let place = pages.state.position
        choose("Find in Document", menu(center(phrase.from)))
        _ = wait(60) { !reader.isSearching }
        let found = reader.searchItem.searchField.stringValue
        check(selected.contains("\n") && found == selected.replacingOccurrences(of: "\n", with: " "),
              "Find in Document uses the phrase on one line", found.debugDescription)
        check(reader.hits.contains { $0.page == index }, "a phrase that wraps onto the next line is found", "\(reader.hits.count) results")
        check(reader.currentHit?.page == index, "Find in Document starts from the selected text")
        let now = pages.state.position
        check(now.page == place.page && abs(now.dy - place.dy) < 1, "Find in Document doesn't move the page")
    } else {
        print("skip finding a wrapped phrase: none on page \(index + 1)")
        skipped += 1
    }
    reader.searchItem.searchField.stringValue = ""
    reader.searchChanged()
    reader.window?.makeFirstResponder(canvas)
}
