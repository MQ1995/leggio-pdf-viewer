import AppKit

/// Shows where the search results are, over the vertical scroll bar.
///
/// It's a separate view because macOS can hide the scroll bar, and the marks should stay.
/// It ignores the mouse, so the scroll bar works as usual.
final class ScrollMarkers: NSView {
    private let all = CAShapeLayer()
    private let current = CAShapeLayer()
    /// Distances from the top. Marks that would overlap are only drawn once.
    private(set) var positions: [CGFloat] = []
    private(set) var currentPosition: CGFloat?
    /// For the tests.
    var markWidths: (all: CGFloat, current: CGFloat) {
        (all.path?.boundingBox.width ?? 0, current.path?.boundingBox.width ?? 0)
    }

    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { updateColors() } // Also called when the appearance changes.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.zPosition = 1 // Above the scroll bar, which is sometimes added again.
        layer?.addSublayer(all)
        layer?.addSublayer(current)
        setAccessibilityElement(false)
        updateColors()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            // Plain yellow is hard to see on a light scroll bar.
            let isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            all.fillColor = (isDark ? NSColor.systemYellow : NSColor.systemYellow.blended(withFraction: 0.2, of: .black)!)
                .withAlphaComponent(0.85).cgColor
            current.fillColor = NSColor.systemOrange.cgColor
        }
    }

    /// `fractions` go from 0, the top of the document, to 1. `track` is the part of the
    /// scroll bar that its knob moves along.
    ///
    /// When a result is on screen, its mark is always inside the knob, even though macOS
    /// makes the knob larger than it should be in long documents.
    func show(_ fractions: [CGFloat], current currentFraction: CGFloat?, track: NSRect) {
        func position(_ fraction: CGFloat) -> CGFloat { track.minY + min(max(fraction, 0), 1) * track.height }
        // Half a point is one pixel on a Retina display.
        positions = Set(fractions.map { (position($0) * 2).rounded() }).sorted().map { $0 / 2 }
        currentPosition = currentFraction.map(position)

        // Always the same width. The track is very thin when macOS hides the scroll bar.
        func mark(_ y: CGFloat, width: CGFloat, height: CGFloat) -> CGRect {
            CGRect(x: bounds.midX - width / 2, y: y - height / 2, width: width, height: height)
        }
        let path = CGMutablePath()
        for y in positions { path.addRect(mark(y, width: 9, height: 2)) }
        let currentPath = CGMutablePath()
        if let y = currentPosition {
            currentPath.addRoundedRect(in: mark(y, width: 13, height: 4), cornerWidth: 1.5, cornerHeight: 1.5)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        all.frame = bounds
        current.frame = bounds
        all.path = path
        current.path = currentPath
        CATransaction.commit()
    }
}
