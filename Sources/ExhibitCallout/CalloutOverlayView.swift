import AppKit
import QuartzCore

/// Layer-hosting view that shows up to two callouts. The page snapshot shrinks and dims into
/// the background while each selected region flies forward and enlarges.
final class CalloutOverlayView: NSView {
    struct Item {
        var source: CGRect   // region on the undimmed page, in this view's coordinates
        var target: CGRect   // where the enlarged callout sits
        var image: CGImage
    }

    private(set) var items: [Item] = []
    var isShowing: Bool { !items.isEmpty }

    private let root = CALayer()
    private let bgLayer = CALayer()
    private let dimLayer = CALayer()
    private var calloutLayers: [CALayer] = []
    private var outlineLayers: [CALayer] = []
    private var generation = 0

    static let openDuration: CFTimeInterval = 0.45
    static let moveDuration: CFTimeInterval = 0.4
    static let closeDuration: CFTimeInterval = 0.35
    static let backgroundScale: CGFloat = 0.9
    static let dimOpacity: Float = 0.6

    private static let noActions: [String: CAAction] = [
        "position": NSNull(), "bounds": NSNull(), "contents": NSNull(), "opacity": NSNull(),
        "transform": NSNull(), "frame": NSNull(), "hidden": NSNull(), "sublayers": NSNull()]

    override init(frame: NSRect) {
        super.init(frame: frame)
        layer = root          // layer-hosting
        wantsLayer = true
        root.backgroundColor = NSColor.black.cgColor
        root.addSublayer(bgLayer)
        root.addSublayer(dimLayer)
        dimLayer.backgroundColor = NSColor.black.cgColor
        bgLayer.actions = Self.noActions
        dimLayer.actions = Self.noActions
        root.actions = Self.noActions
    }
    required init?(coder: NSCoder) { fatalError() }

    /// Mouse handling is done by the interaction view above.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private var center: CGPoint { CGPoint(x: bounds.midX, y: bounds.midY) }

    /// Converts a point on the shrunken background back to undimmed-page coordinates.
    func unscaledPoint(_ p: CGPoint) -> CGPoint {
        let c = center, s = Self.backgroundScale
        return CGPoint(x: c.x + (p.x - c.x) / s, y: c.y + (p.y - c.y) / s)
    }
    /// Undimmed-page point to where it sits on the shrunken background.
    func scaledPoint(_ p: CGPoint) -> CGPoint {
        let c = center, s = Self.backgroundScale
        return CGPoint(x: c.x + (p.x - c.x) * s, y: c.y + (p.y - c.y) * s)
    }
    func scaledRect(_ r: CGRect) -> CGRect {
        let c = center, s = Self.backgroundScale
        return CGRect(x: c.x + (r.minX - c.x) * s, y: c.y + (r.minY - c.y) * s,
                      width: r.width * s, height: r.height * s)
    }

    // MARK: - Public API

    func set(background: CGImage, items new: [Item], animated: Bool) {
        generation += 1
        let opening = items.isEmpty
        let old = items
        isHidden = false

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if opening {
            bgLayer.removeAllAnimations()
            dimLayer.removeAllAnimations()
        }
        bgLayer.bounds = CGRect(origin: .zero, size: bounds.size)
        bgLayer.position = center
        bgLayer.contents = background
        dimLayer.frame = bounds
        let s = Self.backgroundScale
        bgLayer.transform = CATransform3DMakeScale(s, s, 1)
        dimLayer.opacity = Self.dimOpacity
        CATransaction.commit()

        let duration = opening ? Self.openDuration : Self.moveDuration
        let timing = opening ? CAMediaTimingFunction(controlPoints: 0.2, 0.85, 0.25, 1.0)
                             : CAMediaTimingFunction(controlPoints: 0.4, 0.0, 0.2, 1.0)
        CATransaction.begin()
        if opening && animated {
            animate(bgLayer, "transform", NSValue(caTransform3D: CATransform3DIdentity),
                    NSValue(caTransform3D: CATransform3DMakeScale(s, s, 1)), duration, timing)
            animate(dimLayer, "opacity", Float(0), Self.dimOpacity, duration, timing)
        }
        var newLayers: [CALayer] = [], newOutlines: [CALayer] = []
        for i in 0..<max(old.count, new.count) {
            guard i < new.count else {
                retire(calloutLayers[i], outlineLayers[i], to: scaledRect(old[i].source), fade: true, animated: animated)
                continue
            }
            let item = new[i]
            let layer: CALayer, outline: CALayer, from: CGRect
            if i < old.count && old[i].source == item.source {
                layer = calloutLayers[i]
                outline = outlineLayers[i]
                from = currentFrame(layer)
            } else {
                if i < old.count {
                    retire(calloutLayers[i], outlineLayers[i], to: scaledRect(old[i].source), fade: true, animated: animated)
                }
                layer = makeCalloutLayer()
                outline = makeOutline(item.source)
                root.addSublayer(layer)
                bgLayer.addSublayer(outline)
                from = opening ? item.source : scaledRect(item.source)
                if animated { animate(outline, "opacity", Float(0), Float(1), duration, timing) }
            }
            layer.contents = item.image
            place(layer, item.target)
            if animated && from != item.target { animateFrame(layer, from, item.target, duration, timing) }
            newLayers.append(layer)
            newOutlines.append(outline)
        }
        CATransaction.commit()
        calloutLayers = newLayers
        outlineLayers = newOutlines
        items = new
    }

    func dismiss(animated: Bool, completion: (() -> Void)? = nil) {
        guard isShowing else { completion?(); return }
        generation += 1
        let gen = generation
        let old = items, layers = calloutLayers, outlines = outlineLayers
        items = []
        calloutLayers = []
        outlineLayers = []
        let finish = { [weak self] in
            layers.forEach { $0.removeFromSuperlayer() }
            outlines.forEach { $0.removeFromSuperlayer() }
            if let self, self.generation == gen {
                self.isHidden = true
                self.bgLayer.contents = nil
            }
            completion?()
        }
        guard animated else { finish(); return }

        let d = Self.closeDuration
        let timing = CAMediaTimingFunction(controlPoints: 0.4, 0.0, 0.2, 1.0)
        CATransaction.begin()
        CATransaction.setCompletionBlock(finish)
        let s = Self.backgroundScale
        bgLayer.transform = CATransform3DIdentity
        dimLayer.opacity = 0
        animate(bgLayer, "transform", NSValue(caTransform3D: CATransform3DMakeScale(s, s, 1)),
                NSValue(caTransform3D: CATransform3DIdentity), d, timing)
        animate(dimLayer, "opacity", Self.dimOpacity, Float(0), d, timing)
        for (i, layer) in layers.enumerated() {
            let from = currentFrame(layer)
            place(layer, old[i].source)
            animateFrame(layer, from, old[i].source, d, timing)
            outlines[i].opacity = 0
            animate(outlines[i], "opacity", Float(1), Float(0), d, timing)
        }
        CATransaction.commit()
    }

    /// Testing aid: live (on-screen, mid-animation) state of the layers.
    var debugState: String {
        let bg = bgLayer.presentation() ?? bgLayer
        let dim = dimLayer.presentation() ?? dimLayer
        let frames = calloutLayers.map { l -> String in
            let r = currentFrame(l); return String(format: "(%.0f,%.0f %.0fx%.0f)", r.minX, r.minY, r.width, r.height)
        }
        return String(format: "bgScale=%.3f dim=%.2f callouts=%@", bg.transform.m11, dim.opacity, frames.joined(separator: " "))
    }
    /// Testing aid: renders the on-screen (presentation) layer tree.
    func renderPresentation(into ctx: CGContext) {
        (root.presentation() ?? root).render(in: ctx)
    }

    // MARK: - Helpers

    private func makeCalloutLayer() -> CALayer {
        let l = CALayer()
        l.actions = Self.noActions
        l.contentsGravity = .resize
        l.minificationFilter = .trilinear
        l.backgroundColor = NSColor.white.cgColor
        l.borderColor = NSColor(white: 0.85, alpha: 1).cgColor
        l.borderWidth = 1.5
        l.shadowColor = NSColor.black.cgColor
        l.shadowOpacity = 0.75
        l.shadowRadius = 26
        l.shadowOffset = CGSize(width: 0, height: -10)
        return l
    }

    private func makeOutline(_ r: CGRect) -> CALayer {
        let l = CALayer()
        l.actions = Self.noActions
        l.borderColor = NSColor.systemYellow.cgColor
        l.borderWidth = 3
        l.frame = r.insetBy(dx: -3, dy: -3)
        return l
    }

    private func retire(_ layer: CALayer, _ outline: CALayer, to r: CGRect, fade: Bool, animated: Bool) {
        guard animated else { layer.removeFromSuperlayer(); outline.removeFromSuperlayer(); return }
        let from = currentFrame(layer)
        let timing = CAMediaTimingFunction(controlPoints: 0.4, 0.0, 0.2, 1.0)
        CATransaction.begin()
        CATransaction.setCompletionBlock { layer.removeFromSuperlayer(); outline.removeFromSuperlayer() }
        place(layer, r)
        animateFrame(layer, from, r, Self.moveDuration, timing)
        if fade {
            layer.opacity = 0
            animate(layer, "opacity", Float(1), Float(0), Self.moveDuration, timing)
        }
        outline.opacity = 0
        animate(outline, "opacity", Float(1), Float(0), Self.moveDuration, timing)
        CATransaction.commit()
    }

    private func currentFrame(_ l: CALayer) -> CGRect {
        let p = l.presentation() ?? l
        return CGRect(x: p.position.x - p.bounds.width / 2, y: p.position.y - p.bounds.height / 2,
                      width: p.bounds.width, height: p.bounds.height)
    }

    private func place(_ l: CALayer, _ r: CGRect) {
        l.bounds = CGRect(origin: .zero, size: r.size)
        l.position = CGPoint(x: r.midX, y: r.midY)
    }

    private func animateFrame(_ l: CALayer, _ from: CGRect, _ to: CGRect, _ d: CFTimeInterval, _ t: CAMediaTimingFunction) {
        animate(l, "position", NSValue(point: NSPoint(x: from.midX, y: from.midY)),
                NSValue(point: NSPoint(x: to.midX, y: to.midY)), d, t)
        animate(l, "bounds", NSValue(rect: NSRect(origin: .zero, size: from.size)),
                NSValue(rect: NSRect(origin: .zero, size: to.size)), d, t)
    }

    private func animate(_ l: CALayer, _ key: String, _ from: Any, _ to: Any, _ d: CFTimeInterval, _ t: CAMediaTimingFunction) {
        let a = CABasicAnimation(keyPath: key)
        a.fromValue = from
        a.toValue = to
        a.duration = d
        a.timingFunction = t
        l.add(a, forKey: key)
    }
}
