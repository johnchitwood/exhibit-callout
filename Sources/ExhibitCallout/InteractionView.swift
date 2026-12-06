import AppKit

enum Tool: Int {
    case callout = 0, highlight, pen, redact, pan, laser, spotlight
}

/// Transparent view above the page and callouts. It captures boxes, pen strokes and clicks,
/// and passes them to the controller, which works out whether they landed on the page,
/// the dimmed background, or a callout.
final class InteractionView: NSView {
    weak var controller: DocumentWindowController?

    var tool: Tool = .callout {
        didSet {
            needsDisplay = true
            window?.invalidateCursorRects(for: self)
            if tool != .laser { controller?.hidePointer() }
        }
    }

    private var tracking: NSTrackingArea?
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = tracking { removeTrackingArea(t) }
        let t = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                               owner: self, userInfo: nil)
        addTrackingArea(t)
        tracking = t
    }
    override func mouseMoved(with event: NSEvent) {
        if tool == .laser { controller?.handlePointer(at: convert(event.locationInWindow, from: nil)) }
    }
    override func mouseExited(with event: NSEvent) {
        if tool == .laser { controller?.hidePointer() }
    }

    private var start: NSPoint?
    private var current: NSPoint?
    private var points: [NSPoint] = []

    private var selectionRect: NSRect? {
        guard let s = start, let c = current else { return nil }
        return NSRect(x: min(s.x, c.x), y: min(s.y, c.y), width: abs(s.x - c.x), height: abs(s.y - c.y))
    }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // In Pan mode with no callout open, let the mouse reach the PDF view underneath.
    override func hitTest(_ point: NSPoint) -> NSView? {
        if tool == .pan && !(controller?.stage.isShowingCallouts ?? false) { return nil }
        return super.hitTest(point)
    }

    override func resetCursorRects() {
        if tool == .laser { addCursorRect(bounds, cursor: .pointingHand) }
        else if tool != .pan { addCursorRect(bounds, cursor: .crosshair) }
    }

    override func mouseDown(with event: NSEvent) {
        start = convert(event.locationInWindow, from: nil)
        current = start
        points = [start!]
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        current = convert(event.locationInWindow, from: nil)
        if tool == .pen { points.append(current!) }
        if tool == .laser { controller?.handlePointer(at: current!); return }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        let end = convert(event.locationInWindow, from: nil)
        let s = start, stroke = points + [end]
        start = nil
        current = nil
        points = []
        needsDisplay = true
        guard let s else { return }
        let moved = hypot(end.x - s.x, end.y - s.y) > 5
        if !moved || tool == .pan {
            controller?.handleClick(at: end)
        } else if tool == .laser {
            controller?.handlePointer(at: end)
        } else if tool == .pen {
            controller?.handleStroke(stroke)
        } else {
            controller?.handleRect(from: s, to: end)
        }
    }

    override func scrollWheel(with event: NSEvent) {
        if controller?.stage.isShowingCallouts == false { controller?.pdfView.scrollWheel(with: event) }
    }
    override func magnify(with event: NSEvent) {
        if controller?.stage.isShowingCallouts == false { controller?.pdfView.magnify(with: event) }
    }

    override func draw(_ dirtyRect: NSRect) {
        if tool == .pen, points.count > 1 {
            let path = NSBezierPath()
            path.move(to: points[0])
            points.dropFirst().forEach { path.line(to: $0) }
            path.lineWidth = 3.5
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            NSColor.systemRed.setStroke()
            path.stroke()
            return
        }
        guard let r = selectionRect else { return }
        switch tool {
        case .highlight: NSColor.systemYellow.withAlphaComponent(0.35).setFill(); r.fill()
        case .redact: NSColor.black.withAlphaComponent(0.7).setFill(); r.fill()
        case .laser: return
        default: break
        }
        let path = NSBezierPath(rect: r.insetBy(dx: 1, dy: 1))
        path.lineWidth = 2
        NSColor.black.withAlphaComponent(0.6).setStroke()
        path.stroke()
        path.setLineDash([6, 4], count: 2, phase: 0)
        NSColor.systemYellow.setStroke()
        path.stroke()
    }
}
