import CoreGraphics
// Run with: swiftc -parse-as-library Sources/Reader/PageLayout.swift Tests/layout.swift -o <out> && <out>
@main struct LayoutTests {
    static func main() {
        func check(_ ok: Bool, _ name: String) { print(ok ? "ok  " : "FAIL", name); if !ok { failures += 1 } }
        var failures = 0
        let sizes = [CGSize(width: 599, height: 792)] + Array(repeating: CGSize(width: 608, height: 792), count: 1442)
        check(PageLayout.makeRows(pageCount: 5, arrangement: .double) == [0..<2, 2..<4, 4..<5], "double rows")
        check(PageLayout.makeRows(pageCount: 5, arrangement: .doubleWithCover) == [0..<1, 1..<3, 3..<5], "cover rows")
        check(PageLayout.makeRows(pageCount: 0, arrangement: .doubleWithCover).isEmpty, "empty document")
        for a in PageArrangement.allCases {
            let rows = PageLayout.makeRows(pageCount: sizes.count, arrangement: a)
            check(rows.enumerated().allSatisfy { i, r in r.allSatisfy { PageLayout.rowIndex(ofPage: $0, arrangement: a) == i } }, "\(a) row index")
            let l = PageLayout(pageSizes: sizes, arrangement: a, continuous: true, currentPage: 0)
            let content = CGRect(origin: .zero, size: l.contentSize)
            check((0..<sizes.count).allSatisfy { content.contains(l.frame(ofPage: $0)!) }, "\(a) pages inside content")
            check((0..<sizes.count).allSatisfy { p in let f = l.frame(ofPage: p)!; return l.nearestPage(to: CGPoint(x: f.midX, y: f.midY)) == p }, "\(a) hit test")
            let f = l.frame(ofPage: 700)!
            check(l.pages(in: f.insetBy(dx: 20, dy: 20)) == [700], "\(a) visible lookup")
            let paged = PageLayout(pageSizes: sizes, arrangement: a, continuous: false, currentPage: 700)
            check(paged.visibleRows.count == 1 && paged.frame(ofPage: 700) != nil && paged.frame(ofPage: 0) == nil, "\(a) paged")
            check(paged.pages(in: CGRect(origin: .zero, size: paged.contentSize)).contains(700), "\(a) paged lookup")
        }
        let cover = PageLayout(pageSizes: sizes, arrangement: .doubleWithCover, continuous: true, currentPage: 0)
        check(cover.frame(ofPage: 0)!.minX == cover.frame(ofPage: 2)!.minX, "cover sits on the right")
        print(failures == 0 ? "all passed" : "\(failures) failed")
    }
}
