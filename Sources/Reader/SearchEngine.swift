import PDFKit

/// Searches in the background, starting from the page being read.
/// Extracting text is the slow part (about 28 ms per page in PDFKit), so it runs on
/// several threads and the text is kept for later searches.
final class SearchEngine {
    private final class Token {
        private let lock = NSLock()
        private var cancelled = false
        var isCancelled: Bool { lock.withLock { cancelled } }
        func cancel() { lock.withLock { cancelled = true } }
    }

    /// Beyond four threads there is almost no gain.
    private static let workers = 4
    /// Each chunk opens its own document: PDFDocument isn't shared between threads,
    /// and closing it frees everything PDFKit keeps for the visited pages.
    private static let chunkSize = 24

    private let snapshot: PDFSnapshot
    private let pageCount: Int
    private let queue = OperationQueue()
    private let textLock = NSLock()
    private var texts: [Int: String] = [:]
    private var token = Token() // Only used on the main thread.

    init(snapshot: PDFSnapshot, pageCount: Int) {
        self.snapshot = snapshot
        self.pageCount = pageCount
        queue.maxConcurrentOperationCount = Self.workers
        queue.qualityOfService = .userInitiated
    }

    func cancel() {
        token.cancel()
        queue.cancelAllOperations()
    }

    /// Both closures are called on the main thread. Each batch is sorted by page, and
    /// batches arrive in reading order from `startPage`, wrapping around at the end.
    func search(_ text: String, from startPage: Int, onHits: @escaping ([SearchHit]) -> Void, onFinish: @escaping () -> Void) {
        cancel()
        let token = Token()
        self.token = token
        let text = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")

        func split(_ range: Range<Int>) -> [Range<Int>] {
            stride(from: range.lowerBound, to: range.upperBound, by: Self.chunkSize).map {
                $0..<min($0 + Self.chunkSize, range.upperBound)
            }
        }
        let chunks = split(startPage..<pageCount) + split(0..<startPage)
        var finished: [Int: [SearchHit]] = [:] // Main thread only, like `next`.
        var next = 0

        for (index, chunk) in chunks.enumerated() {
            queue.addOperation { [weak self] in
                guard let self, !token.isCancelled else { return }
                let hits = autoreleasepool { self.hits(text, pages: chunk, token: token) }
                DispatchQueue.main.async {
                    guard !token.isCancelled else { return }
                    finished[index] = hits
                    while let ready = finished.removeValue(forKey: next) {
                        next += 1
                        if !ready.isEmpty { onHits(ready) }
                    }
                    if next == chunks.count { onFinish() }
                }
            }
        }
    }

    private func hits(_ text: String, pages: Range<Int>, token: Token) -> [SearchHit] {
        var document: PDFDocument? // Not opened if the text is known and has no matches.
        func page(_ index: Int) -> PDFPage? {
            if document == nil { document = PDFDocument(url: snapshot.url) }
            return document?.page(at: index)
        }
        var result: [SearchHit] = []
        for index in pages {
            if token.isCancelled { return [] }
            autoreleasepool {
                let content: String
                if let known = textLock.withLock({ texts[index] }) {
                    content = known
                } else {
                    // Line breaks become spaces, so phrases are found even when they wrap.
                    // Positions must still match the page's, so the length can't change.
                    let string = NSMutableString(string: page(index)?.string ?? "")
                    for lineBreak in ["\r", "\n", "\u{2028}", "\u{2029}"] {
                        string.replaceOccurrences(of: lineBreak, with: " ", options: .literal,
                                                  range: NSRange(location: 0, length: string.length))
                    }
                    content = string as String
                    textLock.withLock { texts[index] = content }
                }
                for range in Self.ranges(of: text, in: content as NSString) {
                    guard let page = page(index), let selection = page.selection(for: range) else { continue }
                    let rects = selection.selectionsByLine().map { page.displayRect($0.bounds(for: page)) }
                    guard !rects.isEmpty else { continue }
                    result.append(SearchHit(page: index, rects: rects, location: range.location,
                                            snippet: SearchHit.Snippet(content as NSString, range: range)))
                }
            }
        }
        return result
    }

    private static func ranges(of text: String, in content: NSString) -> [NSRange] {
        var result: [NSRange] = []
        var remaining = NSRange(location: 0, length: content.length)
        while remaining.length > 0 {
            let found = content.range(of: text, options: [.caseInsensitive, .diacriticInsensitive], range: remaining)
            guard found.location != NSNotFound, found.length > 0 else { break }
            result.append(found)
            let next = found.location + found.length
            remaining = NSRange(location: next, length: content.length - next)
        }
        return result
    }
}
