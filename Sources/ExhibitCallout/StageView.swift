import AppKit
import PDFKit
import QuartzCore

/// A view whose layer we draw into directly; it never takes the mouse.
final class LayerHostView: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        layer = CALayer()
        wantsLayer = true
    }
    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// A callout defined in page space, so the presenter and jury screens can each draw it at their own size.
struct CalloutSpec {
    let page: PDFPage
    let pageRect: CGRect
}

/// A PDF view plus its callout overlay. Used for both the presenter window and the jury display.
final class StageView: NSView {
    let pdfView = PDFView()
    let overlay = CalloutOverlayView()
    private(set) var specs: [CalloutSpec] = []
    /// When false (jury display), the stage ignores the mouse entirely.
    var acceptsMouse = true

    /// Dims everything but one band of the page (below the callout overlay).
    private let spotlightView = LayerHostView()
    private let spotlightLayer = CAShapeLayer()
    /// Above everything: the exhibit stamp and the laser pointer.
    private let topView = LayerHostView()
    private let stampLayer = CATextLayer()
    let pointerLayer = CALayer()

    /// "State's Ex. 12 · p. 3", shown bottom right on this stage. Nil hides it.
    var stampText: String? { didSet { layoutStamp() } }
    /// The spotlighted band, in page space.
    var spotlight: CalloutSpec? { didSet { layoutSpotlight() } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        pdfView.displayMode = .singlePage
        pdfView.displaysPageBreaks = true
        pdfView.displayBox = .cropBox
        pdfView.autoScales = true
        pdfView.backgroundColor = .black
        pdfView.pageShadowsEnabled = false
        overlay.isHidden = true
        for v in [pdfView, spotlightView, overlay, topView] as [NSView] {
            v.frame = bounds
            v.autoresizingMask = [.width, .height]
            addSubview(v)
        }
        let none: [String: CAAction] = ["position": NSNull(), "bounds": NSNull(), "path": NSNull(),
                                        "hidden": NSNull(), "string": NSNull(), "frame": NSNull()]
        spotlightLayer.fillRule = .evenOdd
        spotlightLayer.fillColor = NSColor.black.withAlphaComponent(0.72).cgColor
        spotlightLayer.isHidden = true
        spotlightLayer.actions = none
        spotlightView.layer?.addSublayer(spotlightLayer)

        stampLayer.isHidden = true
        stampLayer.actions = none
        stampLayer.backgroundColor = NSColor.white.cgColor
        stampLayer.foregroundColor = NSColor.black.cgColor
        stampLayer.borderColor = NSColor.black.cgColor
        stampLayer.borderWidth = 1.5
        stampLayer.cornerRadius = 4
        stampLayer.alignmentMode = .center
        stampLayer.contentsScale = 2
        topView.layer?.addSublayer(stampLayer)

        pointerLayer.isHidden = true
        pointerLayer.actions = none
        pointerLayer.bounds = CGRect(x: 0, y: 0, width: 18, height: 18)
        pointerLayer.cornerRadius = 9
        pointerLayer.backgroundColor = NSColor(red: 1, green: 0.1, blue: 0.1, alpha: 0.95).cgColor
        pointerLayer.shadowColor = NSColor.red.cgColor
        pointerLayer.shadowOpacity = 1
        pointerLayer.shadowRadius = 10
        pointerLayer.shadowOffset = .zero
        topView.layer?.addSublayer(pointerLayer)

        NotificationCenter.default.addObserver(self, selector: #selector(viewMoved), name: .PDFViewScaleChanged, object: pdfView)
        NotificationCenter.default.addObserver(self, selector: #selector(viewMoved), name: .PDFViewPageChanged, object: pdfView)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        layoutStamp()
        layoutSpotlight()
    }

    @objc private func viewMoved() { layoutSpotlight() }

    // MARK: - Stamp, spotlight, pointer

    private func layoutStamp() {
        guard let text = stampText, !text.isEmpty else { stampLayer.isHidden = true; return }
        let fontSize = max(13, min(bounds.width, bounds.height) * 0.028)
        let font = NSFont.boldSystemFont(ofSize: fontSize)
        stampLayer.font = font
        stampLayer.fontSize = fontSize
        stampLayer.string = text
        stampLayer.contentsScale = window?.backingScaleFactor ?? 2
        let w = (text as NSString).size(withAttributes: [.font: font]).width + fontSize * 1.2
        let h = fontSize * 1.55
        let m = fontSize * 0.8
        stampLayer.frame = CGRect(x: bounds.maxX - m - w, y: m, width: w, height: h)
        stampLayer.isHidden = false
    }

    private func layoutSpotlight() {
        guard let s = spotlight, pdfView.document != nil else { spotlightLayer.isHidden = true; return }
        let r = convert(pdfView.convert(s.pageRect, from: s.page), from: pdfView)
        let path = CGMutablePath()
        path.addRect(bounds)
        path.addRect(r)
        spotlightLayer.frame = bounds
        spotlightLayer.path = path
        spotlightLayer.isHidden = false
    }

    /// Where a point on a page (page space) appears on this stage right now, following callouts.
    func stagePoint(page: PDFPage, pagePoint: CGPoint) -> CGPoint {
        let q = overlay.convert(pdfView.convert(pagePoint, from: page), from: pdfView)
        guard overlay.isShowing else { return convert(q, from: overlay) }
        for (i, item) in overlay.items.enumerated() where i < specs.count {
            guard specs[i].page === page, specs[i].pageRect.contains(pagePoint) else { continue }
            let t = item.target, src = item.source
            let x = t.minX + (q.x - src.minX) * t.width / max(src.width, 0.001)
            let y = t.minY + (q.y - src.minY) * t.height / max(src.height, 0.001)
            return convert(CGPoint(x: x, y: y), from: overlay)
        }
        return convert(overlay.scaledPoint(q), from: overlay)
    }

    func showPointer(page: PDFPage, at pagePoint: CGPoint) {
        pointerLayer.position = stagePoint(page: page, pagePoint: pagePoint)
        pointerLayer.isHidden = false
    }
    func hidePointer() { pointerLayer.isHidden = true }
    var isPointerVisible: Bool { !pointerLayer.isHidden }

    override func hitTest(_ point: NSPoint) -> NSView? {
        acceptsMouse ? super.hitTest(point) : nil
    }

    var isShowingCallouts: Bool { overlay.isShowing }

    private func sourceRect(_ s: CalloutSpec) -> CGRect {
        overlay.convert(pdfView.convert(s.pageRect, from: s.page), from: pdfView)
    }

    func setCallouts(_ newSpecs: [CalloutSpec], animated: Bool) {
        guard !newSpecs.isEmpty else { dismissCallouts(animated: animated); return }
        specs = newSpecs
        let scale = window?.backingScaleFactor ?? 2
        let b = overlay.bounds
        let sources = newSpecs.map(sourceRect)
        let targets = Self.layout(sources.map(\.size), in: b)
        guard let bg = render(region: b, pixelSize: b.size, scale: scale) else { return }
        var items: [CalloutOverlayView.Item] = []
        for (s, t) in zip(sources, targets) {
            guard let img = render(region: s, pixelSize: t.size, scale: scale) else { return }
            items.append(.init(source: s, target: t, image: img))
        }
        overlay.set(background: bg, items: items, animated: animated)
    }

    /// Redraws callout contents (after marks change) without moving anything.
    func refreshCallouts() {
        if !specs.isEmpty { setCallouts(specs, animated: false) }
    }

    func dismissCallouts(animated: Bool, completion: (() -> Void)? = nil) {
        specs = []
        overlay.dismiss(animated: animated, completion: completion)
    }

    // MARK: - Geometry

    static func fit(_ size: CGSize, in r: CGRect) -> CGRect {
        let k = min(r.width / size.width, r.height / size.height)
        let w = size.width * k, h = size.height * k
        return CGRect(x: r.midX - w / 2, y: r.midY - h / 2, width: w, height: h)
    }

    /// One callout fills the screen; two go side by side or stacked, whichever lets both be larger.
    static func layout(_ sizes: [CGSize], in bounds: CGRect) -> [CGRect] {
        let area = bounds.insetBy(dx: bounds.width * 0.05, dy: bounds.height * 0.06)
        guard sizes.count >= 2 else { return sizes.map { fit($0, in: area) } }
        let gap = max(16, bounds.width * 0.02)
        let halfW = (area.width - gap) / 2, halfH = (area.height - gap) / 2
        let side = [fit(sizes[0], in: CGRect(x: area.minX, y: area.minY, width: halfW, height: area.height)),
                    fit(sizes[1], in: CGRect(x: area.minX + halfW + gap, y: area.minY, width: halfW, height: area.height))]
        let stack = [fit(sizes[0], in: CGRect(x: area.minX, y: area.minY + halfH + gap, width: area.width, height: halfH)),
                     fit(sizes[1], in: CGRect(x: area.minX, y: area.minY, width: area.width, height: halfH))]
        func score(_ r: [CGRect]) -> CGFloat { min(r[0].width * r[0].height, r[1].width * r[1].height) }
        return score(side) >= score(stack) ? side : stack
    }

    // MARK: - Rendering

    /// Renders the visible pages inside `region` (overlay coordinates) into a bitmap of
    /// `pixelSize * scale`. Pages are redrawn from the PDF itself, so callouts stay sharp.
    func render(region: CGRect, pixelSize: CGSize, scale: CGFloat) -> CGImage? {
        let w = Int((pixelSize.width * scale).rounded()), h = Int((pixelSize.height * scale).rounded())
        guard w > 0, h > 0, region.width > 0, region.height > 0, let ctx = CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        ctx.setFillColor(NSColor.black.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.interpolationQuality = .high
        ctx.scaleBy(x: CGFloat(w) / region.width, y: CGFloat(h) / region.height)
        ctx.translateBy(x: -region.minX, y: -region.minY)

        let box = pdfView.displayBox
        for page in pdfView.visiblePages {
            let r = overlay.convert(pdfView.convert(page.bounds(for: box), from: page), from: pdfView)
            guard r.intersects(region) else { continue }
            let rotated = page.bounds(for: box).applying(page.transform(for: box))
            ctx.saveGState()
            ctx.clip(to: r)
            ctx.setFillColor(NSColor.white.cgColor)
            ctx.fill(r)
            ctx.translateBy(x: r.minX, y: r.minY)
            ctx.scaleBy(x: r.width / rotated.width, y: r.height / rotated.height)
            page.draw(with: box, to: ctx)
            ctx.restoreGState()
        }
        return ctx.makeImage()
    }
}
