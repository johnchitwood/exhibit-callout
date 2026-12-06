import AppKit
import PDFKit

/// Developer check: `ExhibitCallout --selftest in.pdf outdir` exercises callouts, marks,
/// the jury display and saving, writing PNG/PDF results to outdir, then exits.
enum SelfTest {
    static func runIfRequested() {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--selftest"), args.count > i + 2 else { return }
        let url = URL(fileURLWithPath: args[i + 1]), out = URL(fileURLWithPath: args[i + 2])
        func png(_ img: CGImage?, _ name: String) {
            guard let img, let d = NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:]) else {
                print("FAILED \(name)"); return
            }
            try? d.write(to: out.appendingPathComponent(name)); print("wrote \(name)")
        }
        func snapshot(_ v: NSView) -> CGImage? {
            let w = Int(v.bounds.width), h = Int(v.bounds.height)
            guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
            else { return nil }
            v.layer?.render(in: ctx)
            return ctx.makeImage()
        }

        let c = DocumentWindowController()
        c.load(url: url)
        c.window?.setContentSize(NSSize(width: 1000, height: 800))
        c.window?.contentView?.layoutSubtreeIfNeeded()
        c.pdfView.layoutDocumentView()
        let b = c.interactionView.bounds
        print("stage", b)

        // Two callouts: the text block and the "TOP" heading.
        c.tool = .callout
        c.handleRect(from: CGPoint(x: b.midX - 260, y: b.midY + 60), to: CGPoint(x: b.midX + 280, y: b.midY + 140))
        c.handleRect(from: CGPoint(x: b.midX - 80, y: b.maxY - 70), to: CGPoint(x: b.midX + 80, y: b.maxY - 20))
        print("callouts:", c.callouts.count, c.stage.overlay.items.map { $0.target })
        png(snapshot(c.stage.overlay), "1_two_callouts.png")

        // Marks drawn through the callouts and on the dimmed background.
        let items = c.stage.overlay.items
        let t0 = items[0].target, t1 = items[1].target
        c.tool = .highlight
        c.handleRect(from: CGPoint(x: t0.minX + 10, y: t0.midY - 10), to: CGPoint(x: t0.minX + t0.width * 0.6, y: t0.midY + 25))
        c.tool = .pen
        c.handleStroke((0...20).map { k in CGPoint(x: t1.minX + 20 + CGFloat(k) * (t1.width - 40) / 20, y: t1.minY + 15 + 8 * sin(CGFloat(k))) })
        c.tool = .redact
        c.handleRect(from: CGPoint(x: t0.maxX - t0.width * 0.35, y: t0.minY + 5), to: CGPoint(x: t0.maxX - 5, y: t0.minY + t0.height * 0.45))
        png(snapshot(c.stage.overlay), "2_marks_on_callouts.png")

        // Jury display mirrors the same callouts at its own size.
        JuryDisplayController.toggle(from: c)
        if let j = JuryDisplayController.shared {
            j.window?.contentView?.layoutSubtreeIfNeeded()
            j.stage.pdfView.layoutDocumentView()
            j.stage.setCallouts(c.callouts, animated: false)
            print("jury external:", j.isExternal, "size", j.stage.bounds.size, "callouts", j.stage.overlay.items.count)
            png(snapshot(j.stage.overlay), "3_jury_display.png")
        }

        c.closeCallouts(animated: false)
        let sb = c.stage.bounds
        png(c.stage.render(region: sb, pixelSize: sb.size, scale: 1), "4_page_with_marks.png")

        // Saving
        let doc = c.pdfDocument!
        let marked = out.appendingPathComponent("marked.pdf"), flat = out.appendingPathComponent("flattened.pdf")
        print("marked saved:", doc.write(to: marked), "annotations on p1:",
              PDFDocument(url: marked)?.page(at: 0)?.annotations.count ?? -1)
        let f = DocumentWindowController.flattened(doc, box: .cropBox)
        print("flattened saved:", f?.write(to: flat) ?? false)
        if let fd = PDFDocument(url: flat) {
            for p in 0..<fd.pageCount {
                let pg = fd.page(at: p)!
                print("  flat page \(p + 1): size \(pg.bounds(for: .cropBox).size) rotation \(pg.rotation) text chars \(pg.string?.count ?? 0)")
            }
            png(fd.page(at: 0)?.thumbnail(of: NSSize(width: 600, height: 800), for: .cropBox).cgImage(forProposedRect: nil, context: nil, hints: nil), "5_flattened_p1.png")
        }
        exit(0)
    }
}
