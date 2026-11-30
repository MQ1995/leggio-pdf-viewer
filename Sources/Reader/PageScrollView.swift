import PDFKit

/// Keeps pages centred when they are smaller than the window.
final class CenteringClipView: NSClipView {
    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var rect = super.constrainBoundsRect(proposedBounds)
        guard let documentView, rect.width > 0 else { return rect }
        if rect.width > documentView.frame.width { rect.origin.x = (documentView.frame.width - rect.width) / 2 }
        if rect.height > documentView.frame.height { rect.origin.y = (documentView.frame.height - rect.height) / 2 }
        if (documentView as? PageCanvas)?.isZooming == false {
            let scale = frame.width / rect.width * (window?.backingScaleFactor ?? 2)
            rect.origin.x = (rect.origin.x * scale).rounded() / scale
            rect.origin.y = (rect.origin.y * scale).rounded() / scale
        }
        return rect
    }
}

/// A place in the document that survives layout and zoom changes.
struct ReadingPosition: Codable {
    var page: Int
    var dx: CGFloat
    var dy: CGFloat
}

struct ViewState: Codable {
    var position = ReadingPosition(page: 0, dx: 0, dy: -PageLayout.margin)
    var arrangement = PageArrangement.single.rawValue
    var continuous = true
    var fit = PageScrollView.Fit.width.rawValue
    var magnification: CGFloat = 1
}

final class PageScrollView: NSScrollView {
    enum Fit: Int { case none, width, page }

    let canvas: PageCanvas
    private let pageSizes: [CGSize]
    private(set) var arrangement: PageArrangement
    private(set) var continuous: Bool
    private(set) var fit: Fit
    private(set) var currentPage: Int
    private var reportedPage: Int?
    let markers = ScrollMarkers()
    private var hits: [SearchHit] = []
    private var currentHit: SearchHit?
    /// Called for Esc. Returns whether there was something to close.
    var onCancel: (() -> Bool)?
    var onPageChange: (() -> Void)?

    private var pendingState: ViewState?
    private var settleTimer: Timer?
    private var lastSize = CGSize.zero
    private var isAdjusting = false
    private var backStack: [ReadingPosition] = []
    private var forwardStack: [ReadingPosition] = []
    // Page turning by swipe, when continuous scrolling is off.
    private var swipeDistance: CGFloat = 0
    private var canTurnPage = false
    private var lastWheelTurn: TimeInterval = 0

    init(document: PDFDocument, pageSizes: [CGSize], queue: RenderQueue, state: ViewState) {
        self.pageSizes = pageSizes
        arrangement = PageArrangement(rawValue: state.arrangement) ?? .single
        continuous = state.continuous
        fit = Fit(rawValue: state.fit) ?? .width
        currentPage = min(max(state.position.page, 0), max(pageSizes.count - 1, 0))
        pendingState = state
        canvas = PageCanvas(document: document, pageSizes: pageSizes,
                            layout: PageLayout(pageSizes: pageSizes, arrangement: arrangement, continuous: continuous, currentPage: currentPage),
                            queue: queue)
        super.init(frame: .zero)
        contentView = CenteringClipView()
        documentView = canvas
        drawsBackground = true
        backgroundColor = .underPageBackgroundColor
        automaticallyAdjustsContentInsets = false
        hasVerticalScroller = true
        hasHorizontalScroller = true
        autohidesScrollers = true
        usesPredominantAxisScrolling = false // Allows free diagonal scrolling.
        allowsMagnification = true
        minMagnification = 0.1
        maxMagnification = 10

        addSubview(markers)
        contentView.postsBoundsChangedNotifications = true
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(boundsChanged), name: NSView.boundsDidChangeNotification, object: contentView)
        center.addObserver(self, selector: #selector(zoomStarted), name: NSScrollView.willStartLiveMagnifyNotification, object: self)
        center.addObserver(self, selector: #selector(zoomEnded), name: NSScrollView.didEndLiveMagnifyNotification, object: self)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    deinit { settleTimer?.invalidate() }

    var state: ViewState {
        pendingState ?? ViewState(position: position, arrangement: arrangement.rawValue, continuous: continuous,
                                  fit: fit.rawValue, magnification: magnification)
    }

    // MARK: Position

    private var position: ReadingPosition {
        guard let frame = canvas.layout.frame(ofPage: currentPage) else { return ReadingPosition(page: currentPage, dx: 0, dy: 0) }
        let origin = contentView.bounds.origin
        return ReadingPosition(page: currentPage, dx: origin.x - frame.minX, dy: origin.y - frame.minY)
    }

    private func restore(_ position: ReadingPosition) {
        guard !pageSizes.isEmpty else { return }
        let page = min(max(position.page, 0), pageSizes.count - 1)
        if canvas.layout.frame(ofPage: page) == nil {
            currentPage = page
            rebuildLayout()
            if fit != .none { applyFit() }
        }
        guard let frame = canvas.layout.frame(ofPage: page) else { return }
        currentPage = page
        scroll(to: CGPoint(x: frame.minX + position.dx, y: frame.minY + position.dy))
    }

    private func scroll(to origin: CGPoint) {
        let target = contentView.constrainBoundsRect(CGRect(origin: origin, size: contentView.bounds.size))
        contentView.scroll(to: target.origin)
        reflectScrolledClipView(contentView)
        viewportChanged()
    }

    @objc private func boundsChanged() { viewportChanged() }

    private func viewportChanged() {
        guard !isAdjusting, pendingState == nil else { return }
        updateMarkersVisibility()
        canvas.refresh()
        let visible = contentView.documentVisibleRect
        let probe = CGPoint(x: visible.midX - 1, y: visible.minY + visible.height * 0.3)
        guard let nearest = canvas.layout.nearestPage(to: probe) else { return }
        let row = PageLayout.rowIndex(ofPage: nearest, arrangement: arrangement)
        // Keep the exact page while its row is on screen: always picking the left one
        // would drift by a page when switching between two-page views.
        if !canvas.layout.rows[row].contains(currentPage) {
            currentPage = canvas.layout.rows[row].lowerBound
        }
        if currentPage != reportedPage {
            reportedPage = currentPage
            onPageChange?()
        }
    }

    // MARK: Layout and zoom

    private func rebuildLayout() {
        isAdjusting = true
        canvas.layout = PageLayout(pageSizes: pageSizes, arrangement: arrangement, continuous: continuous, currentPage: currentPage)
        isAdjusting = false
        updateMarkers()
    }

    // MARK: Search results

    func showHits(_ newHits: [SearchHit], current: SearchHit?) {
        canvas.showHits(newHits, current: current)
        hits = newHits
        currentHit = current
        updateMarkers()
    }

    override func tile() {
        super.tile()
        guard let verticalScroller, markers.superview === self else { return }
        markers.frame = verticalScroller.frame
        updateMarkers()
    }

    /// Where a result is in what can be scrolled to, from 0 to 1. Without continuous
    /// scrolling that's only the current page, so most results aren't in it.
    private func fraction(_ hit: SearchHit) -> CGFloat? {
        guard let rect = hit.rects.first, let frame = canvas.layout.frame(ofPage: hit.page) else { return nil }
        return (frame.minY + rect.midY) / max(canvas.frame.height, 1)
    }

    private func updateMarkers() {
        guard let verticalScroller else { return }
        var track = verticalScroller.rect(for: .knobSlot)
        if track.isEmpty { track = verticalScroller.bounds }
        markers.show(hits.compactMap(fraction), current: currentHit.flatMap(fraction), track: track)
        updateMarkersVisibility()
    }

    /// Nothing to show if the whole document is on screen, which also depends on the zoom.
    private func updateMarkersVisibility() {
        markers.isHidden = hits.isEmpty || canvas.frame.height <= contentView.bounds.height + 1
    }

    func setView(arrangement: PageArrangement, continuous: Bool) {
        let page = currentPage
        let dy = position.dy
        self.arrangement = arrangement
        self.continuous = continuous
        rebuildLayout()
        if fit != .none { applyFit() }
        guard let frame = canvas.layout.frame(ofPage: page) else { return }
        scroll(to: CGPoint(x: canvas.frame.midX - contentView.bounds.width / 2, y: frame.minY + dy))
        onPageChange?()
    }

    override func layout() {
        super.layout()
        let size = contentView.frame.size
        guard size != lastSize, size.width > 50, size.height > 50 else { return }
        lastSize = size
        if let pending = pendingState {
            pendingState = nil
            if fit == .none { zoom(to: pending.magnification) } else { applyFit() }
            restore(pending.position)
            onPageChange?()
        } else if fit != .none {
            let old = position
            applyFit()
            restore(old)
        } else {
            canvas.refresh()
        }
    }

    func setFit(_ newFit: Fit) {
        let old = position
        fit = newFit
        applyFit()
        restore(ReadingPosition(page: old.page, dx: old.dx, dy: newFit == .page ? -PageLayout.margin : old.dy))
    }

    private func applyFit() {
        let size = contentView.frame.size
        let content = canvas.layout.contentSize
        guard content.width > 0, size.width > 0 else { return }
        var value = size.width / content.width
        if fit == .page {
            let row = PageLayout.rowIndex(ofPage: currentPage, arrangement: arrangement)
            let height = canvas.layout.rows[row].map { pageSizes[$0].height }.max() ?? 1
            value = min(value, size.height / (height + 2 * PageLayout.margin))
        }
        zoom(to: value)
    }

    private func zoom(to value: CGFloat) {
        let visible = contentView.documentVisibleRect
        isAdjusting = true
        setMagnification(min(max(value, minMagnification), maxMagnification), centeredAt: CGPoint(x: visible.midX, y: visible.midY))
        isAdjusting = false
        settle()
    }

    func zoom(by factor: CGFloat) {
        fit = .none
        zoom(to: magnification * factor)
        viewportChanged()
    }

    func actualSize() {
        fit = .none
        zoom(to: 1)
        viewportChanged()
    }

    override func smartMagnify(with event: NSEvent) {
        fit = .none
        canvas.isZooming = true
        super.smartMagnify(with: event)
        scheduleSettle(after: 0.4) // Waits for the zoom animation to finish.
    }

    @objc private func zoomStarted() {
        settleTimer?.invalidate()
        fit = .none
        canvas.isZooming = true
    }

    @objc private func zoomEnded() { scheduleSettle(after: 0.08) }

    private func scheduleSettle(after delay: TimeInterval) {
        settleTimer?.invalidate()
        settleTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in self?.settle() }
    }

    private func settle() {
        settleTimer?.invalidate()
        canvas.settle(scale: magnification * (window?.backingScaleFactor ?? 2))
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        if pendingState == nil { settle() }
    }

    // MARK: Navigation

    /// `point` is in top-left page coordinates.
    func go(to page: Int, point: CGPoint? = nil, remember: Bool = true) {
        guard pageSizes.indices.contains(page) else { return }
        if remember {
            backStack.append(position)
            forwardStack.removeAll()
        }
        let dy = point.map { max($0.y - 20, -PageLayout.margin) } ?? -PageLayout.margin
        let dx = canvas.layout.frame(ofPage: page).map { contentView.bounds.minX - $0.minX }
        restore(ReadingPosition(page: page, dx: dx ?? position.dx, dy: dy))
    }

    /// Scrolls only if needed, so stepping through nearby results doesn't make the page jump.
    /// Returns whether it did. `remember` adds the previous position to the history.
    @discardableResult
    func reveal(_ hit: SearchHit, remember: Bool = false) -> Bool {
        guard let first = hit.rects.first, pageSizes.indices.contains(hit.page) else { return false }
        if let frame = canvas.layout.frame(ofPage: hit.page),
           contentView.documentVisibleRect.contains(first.offsetBy(dx: frame.minX, dy: frame.minY)) { return false }
        if remember {
            backStack.append(position)
            forwardStack.removeAll()
        }
        go(to: hit.page, point: CGPoint(x: first.minX, y: first.minY - contentView.bounds.height / 3), remember: false)
        guard let frame = canvas.layout.frame(ofPage: hit.page) else { return true }
        let target = first.offsetBy(dx: frame.minX, dy: frame.minY)
        let visible = contentView.documentVisibleRect
        if target.minX < visible.minX || target.maxX > visible.maxX {
            scroll(to: CGPoint(x: target.midX - visible.width / 2, y: visible.minY))
        }
        return true
    }

    /// Carried over when the document is reloaded.
    var history: (back: [ReadingPosition], forward: [ReadingPosition]) {
        get { (backStack, forwardStack) }
        set { (backStack, forwardStack) = newValue }
    }

    var canGoBack: Bool { !backStack.isEmpty }
    var canGoForward: Bool { !forwardStack.isEmpty }

    func goBack() {
        guard let target = backStack.popLast() else { return }
        forwardStack.append(position)
        restore(target)
    }

    func goForward() {
        guard let target = forwardStack.popLast() else { return }
        backStack.append(position)
        restore(target)
    }

    /// Moves by one row: one page, or a two-page spread.
    @discardableResult
    func turn(by delta: Int, toBottom: Bool = false) -> Bool {
        let rows = canvas.layout.rows
        let row = PageLayout.rowIndex(ofPage: currentPage, arrangement: arrangement) + delta
        guard rows.indices.contains(row) else { return false }
        go(to: rows[row].lowerBound, remember: false)
        if toBottom {
            scroll(to: CGPoint(x: contentView.bounds.minX, y: canvas.frame.height - contentView.bounds.height))
        }
        return true
    }

    private var isAtTop: Bool { contentView.bounds.minY <= 1 }
    private var isAtBottom: Bool { contentView.bounds.maxY >= canvas.frame.height - 1 }

    override func scrollWheel(with event: NSEvent) {
        guard !continuous else { return super.scrollWheel(with: event) }
        let delta = event.scrollingDeltaY
        if event.phase.isEmpty && event.momentumPhase.isEmpty { // Regular mouse wheel.
            let atEdge = delta < 0 ? isAtBottom : isAtTop
            if delta != 0, atEdge {
                if event.timestamp - lastWheelTurn > 0.25, turn(by: delta < 0 ? 1 : -1, toBottom: delta > 0) {
                    lastWheelTurn = event.timestamp
                }
                return
            }
            return super.scrollWheel(with: event)
        }
        // Trackpad: only swipes that start at the edge turn the page, at most once each.
        if event.phase.contains(.began) {
            swipeDistance = 0
            canTurnPage = isAtTop || isAtBottom
        }
        if event.phase.contains(.changed), canTurnPage, abs(delta) > abs(event.scrollingDeltaX) {
            swipeDistance += delta
            if swipeDistance < -50, isAtBottom {
                canTurnPage = !turn(by: 1)
            } else if swipeDistance > 50, isAtTop {
                canTurnPage = !turn(by: -1, toBottom: true)
            }
        }
        super.scrollWheel(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53, onCancel?() == true { return } // Esc
        guard event.modifierFlags.intersection([.command, .option, .control]).isEmpty,
              let key = event.specialKey ?? (event.charactersIgnoringModifiers == " " ? .pageDown : nil)
        else { return super.keyDown(with: event) }
        let isSpace = event.charactersIgnoringModifiers == " "
        let visible = contentView.bounds
        func move(_ dy: CGFloat) {
            if !continuous, dy > 0, isAtBottom {
                turn(by: 1)
            } else if !continuous, dy < 0, isAtTop {
                turn(by: -1, toBottom: true)
            } else {
                scroll(to: CGPoint(x: visible.minX, y: visible.minY + dy))
            }
        }
        let fitsWidth = canvas.frame.width <= visible.width + 1
        switch key {
        case .downArrow: move(60)
        case .upArrow: move(-60)
        case .pageDown: move(visible.height * (isSpace && event.modifierFlags.contains(.shift) ? -0.9 : 0.9))
        case .pageUp: move(-visible.height * 0.9)
        case .rightArrow: if fitsWidth { turn(by: 1) } else { scroll(to: CGPoint(x: visible.minX + 60, y: visible.minY)) }
        case .leftArrow: if fitsWidth { turn(by: -1) } else { scroll(to: CGPoint(x: visible.minX - 60, y: visible.minY)) }
        case .home: go(to: 0)
        case .end: go(to: pageSizes.count - 1)
        default: super.keyDown(with: event)
        }
    }
}
