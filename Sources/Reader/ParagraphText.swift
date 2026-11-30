import NaturalLanguage
import PDFKit

/// Turns selected text into paragraphs, removing line breaks that only come from the page layout.
///
/// The text alone isn't enough: "…the end.\nThe next…" may or may not be a new paragraph.
/// So each page's lines are rebuilt from where the words are, then compared by indent,
/// spacing, size and leftover space. If it's unclear, the line break stays.
enum ParagraphText {
    static func text(of selection: PDFSelection) -> String {
        let plain = selection.string ?? ""
        let isWord = wordChecker(for: plain)
        var result = ""
        for page in selection.pages {
            guard let layout = Layout(page) else { return plain }
            for index in 0..<selection.numberOfTextRanges(on: page) {
                let pieces = layout.pieces(in: selection.range(at: index, on: page))
                for (position, piece) in pieces.enumerated() {
                    // Nothing on the page links two columns or pages, so only the text can tell.
                    let isNew = position == 0 ? !clearlyContinues(result, piece.text) : piece.startsParagraph
                    append(piece.text, to: &result, newParagraph: isNew, isWord: isWord)
                }
            }
        }
        return result
    }

    // MARK: Text

    static func append(_ text: String, to result: inout String, newParagraph: Bool, isWord: (String) -> Bool) {
        if result.isEmpty {
            result = text
        } else if newParagraph {
            result += "\n" + text
        } else if let joined = joinHyphenated(result, text, isWord: isWord) {
            result = joined
        } else {
            result += " " + text
        }
    }

    /// Joins a word split by a hyphen at the end of a line. The hyphen may belong to the word,
    /// as in "well-known", so it's kept when only the two halves are real words. It's also kept
    /// next to a number or capital letter, as in "table 10-6", and in web addresses
    /// unless the two halves form a real word.
    /// Nil if the two lines should be joined with a space instead.
    static func joinHyphenated(_ start: String, _ end: String, isWord: (String) -> Bool) -> String? {
        guard let hyphen = start.last, "-\u{2010}\u{AD}".contains(hyphen),
              let before = start.dropLast().last, before.isLetter || before.isNumber,
              let after = end.first, after.isLetter || after.isNumber else { return nil }
        if hyphen == "\u{AD}" { return start.dropLast() + end } // A soft hyphen is never part of the word.
        let second = String(end.prefix { $0.isLetter })
        let next = end.dropFirst(second.count).first
        // As in "pre- and post-operative", but not "rock-and-roll".
        if ["e", "ed", "o", "od", "and", "or"].contains(second), next?.isWhitespace ?? true { return nil }
        guard before.isLowercase, after.isLowercase else { return start + end }
        let first = String(start.dropLast().reversed().prefix { $0.isLetter }.reversed())
        let isCompound = next == "-" || endsWithAddress(start.dropLast()) || isWord(first) && isWord(second)
        let keepsHyphen = !isWord(first + second) && isCompound
        return (keepsHyphen ? start : String(start.dropLast())) + end
    }

    /// A slash alone isn't enough, because of text like "and/or". Addresses that wrap more than
    /// once may have lost their beginning.
    private static func endsWithAddress(_ text: Substring) -> Bool {
        let last = String(text.reversed().prefix { !$0.isWhitespace }.reversed())
        return last.contains("://") || last.contains("www.")
            || last.contains("/") && last.contains { ".-_".contains($0) }
    }

    /// Uses the dictionaries macOS has for the text's language and for English, which is
    /// common in web addresses and technical terms such as "follow-up".
    private static func wordChecker(for text: String) -> (String) -> Bool {
        let checker = NSSpellChecker.shared
        let codes = Set([NLLanguageRecognizer.dominantLanguage(for: text)?.rawValue, "en"].compactMap { $0 })
        let languages = codes.compactMap { code in
            checker.availableLanguages.first { $0 == code || $0.hasPrefix(code + "_") }
        }
        return { word in
            languages.contains { language in
                checker.checkSpelling(of: word, startingAt: 0, language: language, wrap: false,
                                      inSpellDocumentWithTag: 0, wordCount: nil).location == NSNotFound
            }
        }
    }

    private static func endsSentence(_ text: String) -> Bool {
        guard let last = text.last(where: { !$0.isWhitespace && !"\"'”’»)]".contains($0) }) else { return true }
        return ".!?:;…_".contains(last) // Underscores are blanks to fill in.
    }

    private static func startsLowercase(_ text: String) -> Bool {
        text.first { !$0.isWhitespace && !"\"'“‘«([".contains($0) }?.isLowercase == true
    }

    private static func clearlyContinues(_ before: String, _ after: String) -> Bool {
        !before.isEmpty && !endsSentence(before) && startsLowercase(after)
    }

    static func startsWithBullet(_ text: String) -> Bool {
        text.range(of: #"^\s*[•◦▪▫■□●○‣⁃∙·✓✔➤►]"#, options: .regularExpression) != nil
    }

    /// A bullet, dash, number or single letter, such as "1.", "2)" or "a)". Except for bullets,
    /// these can also start a line by chance: "in milligrams\n– a unit of weight –".
    static func startsWithMarker(_ text: String) -> Bool {
        startsWithBullet(text)
            || text.range(of: #"^\s*([–—-]|(\d{1,3}|[A-Za-z])[.)])\s"#, options: .regularExpression) != nil
    }

    /// Whether two markers could belong to the same list, such as "1." and "2.", "a)" and "b)", or two dashes.
    static func areNeighbours(_ a: String, _ b: String) -> Bool {
        func marker(_ text: String) -> Substring { text.drop(while: \.isWhitespace).prefix { !$0.isWhitespace } }
        let (first, second) = (marker(a), marker(b))
        guard let lastA = first.last, let lastB = second.last, lastA == lastB else { return false }
        if "–—-".contains(lastA) { return true }
        let (x, y) = (first.dropLast(), second.dropLast())
        if let x = Int(x), let y = Int(y) { return abs(x - y) == 1 }
        guard x.count == 1, y.count == 1, let x = x.unicodeScalars.first, let y = y.unicodeScalars.first else { return false }
        return abs(Int(x.value) - Int(y.value)) == 1
    }

    // MARK: Page layout

    private struct Line {
        var box: CGRect // Top-left page coordinates.
        var text: String
        /// Where the line starts in the page's text.
        let location: Int
        /// Starts in the middle of a word that began on the line above.
        let continuesWord: Bool
    }

    /// Part of the page's text between two line breaks. Its lines on the page can differ,
    /// since a word split over two lines is stored whole, before the line break.
    private struct Fragment {
        let range: NSRange
        let firstLine: Int
        let lastLine: Int
    }

    struct Piece {
        let text: String
        let startsParagraph: Bool
    }

    private final class Layout {
        private let page: PDFPage
        private let text: NSString
        private var lines: [Line] = []
        private var fragments: [Fragment] = []
        private var starts: [Bool] = []

        init?(_ page: PDFPage) {
            guard let string = page.string else { return nil }
            self.page = page
            text = string as NSString
            readLines()
            findParagraphs()
        }

        func pieces(in range: NSRange) -> [Piece] {
            var result: [Piece] = []
            var previous: Fragment?
            for fragment in fragments {
                let part = NSIntersectionRange(fragment.range, range)
                guard part.length > 0 else { continue }
                let content = text.substring(with: part).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !content.isEmpty else { continue }
                let sameLine = previous?.lastLine == fragment.firstLine
                result.append(Piece(text: content, startsParagraph: !sameLine && starts[fragment.firstLine]))
                previous = fragment
            }
            return result
        }

        private func readLines() {
            var location = 0
            while location < text.length {
                let whole = text.lineRange(for: NSRange(location: location, length: 0))
                location = NSMaxRange(whole)
                var range = whole
                while range.length > 0, isSpace(NSMaxRange(range) - 1) { range.length -= 1 }
                while range.length > 0, isSpace(range.location) {
                    range.location += 1
                    range.length -= 1
                }
                guard range.length > 0, let selection = page.selection(for: range) else { continue }
                var first: Int?
                for (index, part) in selection.selectionsByLine().enumerated() {
                    let box = page.displayRect(part.bounds(for: page))
                    guard box.width > 0, box.height > 0, part.numberOfTextRanges(on: page) > 0 else { continue }
                    let start = part.range(at: 0, on: page).location
                    let content = part.string ?? ""
                    if index == 0, let last = lines.last, isSameLine(last.box, box) {
                        lines[lines.count - 1].box = last.box.union(box)
                        lines[lines.count - 1].text += " " + content
                    } else {
                        let continuesWord = index > 0 && start > 0 && start < text.length && !isSpace(start) && !isSpace(start - 1)
                        lines.append(Line(box: box, text: content, location: start, continuesWord: continuesWord))
                    }
                    if first == nil { first = lines.count - 1 }
                }
                if let first { fragments.append(Fragment(range: range, firstLine: first, lastLine: lines.count - 1)) }
            }
        }

        private func isSpace(_ index: Int) -> Bool {
            guard let scalar = UnicodeScalar(text.character(at: index)) else { return false }
            return CharacterSet.whitespacesAndNewlines.contains(scalar)
        }

        /// A wide gap means separate columns or table cells.
        private func isSameLine(_ a: CGRect, _ b: CGRect) -> Bool {
            let height = min(a.height, b.height)
            let gap = b.minX - a.maxX
            return abs(a.midY - b.midY) < height * 0.4 && gap > -height * 0.5 && gap < height
        }

        /// True if `b` is directly below `a` in the same block of text.
        private func isBelow(_ a: Line, _ b: Line) -> Bool {
            let height = max(a.box.height, b.box.height)
            let step = b.box.midY - a.box.midY
            return height / min(a.box.height, b.box.height) < 1.15
                && step > height * 0.5 && step < height * 1.6
                && a.box.minX < b.box.maxX && b.box.minX < a.box.maxX
                && abs(a.box.minX - b.box.minX) < height * 4
        }

        private func findParagraphs() {
            guard !lines.isEmpty else { return }
            // The right edge of each block shows how much space was left at the end of a line.
            var rightEdges = lines.map(\.box.maxX)
            var blockStart = 0
            for index in 1...lines.count where index == lines.count || !isBelow(lines[index - 1], lines[index]) {
                let edge = lines[blockStart..<index].map(\.box.maxX).max() ?? 0
                for line in blockStart..<index { rightEdges[line] = edge }
                blockStart = index
            }
            starts = [true]
            for index in 1..<max(lines.count, 1) {
                starts.append(startsParagraph(index, rightEdge: rightEdges[index - 1]))
            }
        }

        private func startsParagraph(_ index: Int, rightEdge: CGFloat) -> Bool {
            let line = lines[index]
            let above = lines[index - 1]
            if line.continuesWord { return false }
            if ParagraphText.startsWithBullet(line.text) { return true }
            if ParagraphText.startsWithMarker(line.text) {
                // It only starts a list item if something else suggests so too.
                let isIndented = line.box.minX - above.box.minX > line.box.height * 0.35
                let followsItem = starts[index - 1] && ParagraphText.startsWithMarker(above.text)
                if !isBelow(above, line) || isIndented || followsItem || ParagraphText.endsSentence(above.text)
                    || hasNeighbouringItem(index) { return true }
            }
            let height = line.box.height
            guard isBelow(above, line) else {
                // Text can continue at the top of the next column.
                let isNextColumn = line.box.midY < above.box.midY - height * 2 && line.box.minX > above.box.minX
                    && max(height, above.box.height) / min(height, above.box.height) < 1.15
                return !(isNextColumn && ParagraphText.clearlyContinues(above.text, line.text))
            }
            // If the next word would have fitted on the line above, the line was ended on purpose.
            let space = rightEdge - above.box.maxX
            if space > height * 0.5, firstWordWidth(line) + height * 0.25 < space { return true }

            let continues = !ParagraphText.endsSentence(above.text) || ParagraphText.startsLowercase(line.text)
            let indent = line.box.minX - above.box.minX
            if abs(indent) <= height * 0.35 { return false }
            if indent > 0 {
                // Usually a new paragraph. In a list or glossary, though, the first line sticks
                // out and the rest of the entry is indented.
                guard starts[index - 1] else { return true }
                return !(ParagraphText.startsWithMarker(above.text) || continues)
            }
            // Either the second line of a normal paragraph, or a new list or glossary entry.
            return !starts[index - 1]
        }

        /// Looks for the previous or next item of the same list, aligned with this one.
        private func hasNeighbouringItem(_ index: Int) -> Bool {
            let line = lines[index]
            // Dashes all look the same, so they have to be much closer.
            let distance = line.text.first { !$0.isWhitespace }.map { "–—-".contains($0) } == true ? 4 : 15
            return (max(0, index - distance)...min(lines.count - 1, index + distance)).contains { other in
                other != index && abs(lines[other].box.minX - line.box.minX) <= line.box.height * 0.35
                    && ParagraphText.startsWithMarker(lines[other].text)
                    && ParagraphText.areNeighbours(line.text, lines[other].text)
            }
        }

        private func firstWordWidth(_ line: Line) -> CGFloat {
            var end = line.location
            while end < text.length, !isSpace(end) { end += 1 }
            guard end > line.location,
                  let word = page.selection(for: NSRange(location: line.location, length: end - line.location)),
                  // A word split over two lines only needs its first part to fit.
                  let part = word.selectionsByLine().first else { return 0 }
            return part.bounds(for: page).width
        }
    }
}
