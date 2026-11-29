import CoreGraphics

/// How pages are grouped into rows.
enum PageArrangement: Int, CaseIterable {
    case single, double, doubleWithCover
}

/// Pure geometry, independent from the rendering engine.
/// Coordinates are PDF points at zoom 1, origin top-left, y pointing down.
struct PageLayout {
    static let pageGap: CGFloat = 8
    static let margin: CGFloat = 12

    let rows: [Range<Int>]
    /// Rows included in this layout: all of them when continuous, otherwise just one.
    let visibleRows: Range<Int>
    let contentSize: CGSize
    private let frames: [Int: CGRect]
    private let rowBounds: [(minY: CGFloat, maxY: CGFloat)]

    static func makeRows(pageCount: Int, arrangement: PageArrangement) -> [Range<Int>] {
        guard pageCount > 0 else { return [] }
        if arrangement == .single { return (0..<pageCount).map { $0..<($0 + 1) } }
        var rows: [Range<Int>] = []
        var next = 0
        if arrangement == .doubleWithCover {
            rows.append(0..<1)
            next = 1
        }
        while next < pageCount {
            let end = min(next + 2, pageCount)
            rows.append(next..<end)
            next = end
        }
        return rows
    }

    static func rowIndex(ofPage page: Int, arrangement: PageArrangement) -> Int {
        switch arrangement {
        case .single: return page
        case .double: return page / 2
        case .doubleWithCover: return (page + 1) / 2
        }
    }

    /// `currentPage` selects the row shown when `continuous` is false.
    init(pageSizes: [CGSize], arrangement: PageArrangement, continuous: Bool, currentPage: Int) {
        rows = Self.makeRows(pageCount: pageSizes.count, arrangement: arrangement)
        guard !rows.isEmpty else {
            visibleRows = 0..<0
            contentSize = .zero
            frames = [:]
            rowBounds = []
            return
        }
        if continuous {
            visibleRows = 0..<rows.count
        } else {
            let page = min(max(currentPage, 0), pageSizes.count - 1)
            let row = Self.rowIndex(ofPage: page, arrangement: arrangement)
            visibleRows = row..<(row + 1)
        }

        // Two-page layouts share one spine, so it never shifts between rows.
        var leftWidth: CGFloat = 0
        var rightWidth: CGFloat = 0
        func isOnRight(_ page: Int) -> Bool {
            switch arrangement {
            case .single: return false
            case .double: return page % 2 == 1
            case .doubleWithCover: return page % 2 == 0
            }
        }
        for row in visibleRows {
            for page in rows[row] {
                let width = pageSizes[page].width
                if isOnRight(page) { rightWidth = max(rightWidth, width) } else { leftWidth = max(leftWidth, width) }
            }
        }
        if arrangement != .single {
            // Symmetric halves keep the spine centred, even next to a lone cover.
            leftWidth = max(leftWidth, rightWidth)
            rightWidth = leftWidth
        }

        var frames: [Int: CGRect] = [:]
        var bounds: [(minY: CGFloat, maxY: CGFloat)] = []
        var y = Self.margin
        let spine = Self.margin + leftWidth
        for row in visibleRows {
            let height = rows[row].map { pageSizes[$0].height }.max() ?? 0
            for page in rows[row] {
                let size = pageSizes[page]
                let x: CGFloat
                if arrangement == .single {
                    x = Self.margin + (leftWidth - size.width) / 2
                } else if isOnRight(page) {
                    x = spine + Self.pageGap
                } else {
                    x = spine - size.width
                }
                frames[page] = CGRect(x: x, y: y + (height - size.height) / 2, width: size.width, height: size.height)
            }
            bounds.append((y, y + height))
            y += height + Self.pageGap
        }
        self.frames = frames
        rowBounds = bounds
        let inner = arrangement == .single ? leftWidth : leftWidth + Self.pageGap + rightWidth
        contentSize = CGSize(width: inner + 2 * Self.margin, height: y - Self.pageGap + Self.margin)
    }

    func frame(ofPage page: Int) -> CGRect? { frames[page] }

    /// Pages intersecting `rect`, in order. Binary search keeps this cheap with thousands of pages.
    func pages(in rect: CGRect) -> [Int] {
        var low = 0
        var high = rowBounds.count
        while low < high {
            let mid = (low + high) / 2
            if rowBounds[mid].maxY < rect.minY { low = mid + 1 } else { high = mid }
        }
        var result: [Int] = []
        while low < rowBounds.count, rowBounds[low].minY <= rect.maxY {
            for page in rows[visibleRows.lowerBound + low] where frames[page]?.intersects(rect) == true {
                result.append(page)
            }
            low += 1
        }
        return result
    }

    /// The page under `point`, or the closest one in the nearest row.
    func nearestPage(to point: CGPoint) -> Int? {
        guard !rowBounds.isEmpty else { return nil }
        var low = 0
        var high = rowBounds.count - 1
        while low < high {
            let mid = (low + high) / 2
            if rowBounds[mid].maxY + Self.pageGap / 2 < point.y { low = mid + 1 } else { high = mid }
        }
        return rows[visibleRows.lowerBound + low].min { a, b in
            distance(point.x, frames[a]!) < distance(point.x, frames[b]!)
        }
    }

    private func distance(_ x: CGFloat, _ frame: CGRect) -> CGFloat {
        max(frame.minX - x, 0, x - frame.maxX)
    }
}
