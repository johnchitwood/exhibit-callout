import AppKit
import PDFKit

/// `ExhibitCallout --uitest in.pdf outdir`: drives the real window with synthesized mouse and
/// keyboard events (through the normal event queue), records state mid-animation and after,
/// saves window snapshots, then quits. Results go to outdir/uitest.log.
enum UITest {
    static var log = ""
    static var out: URL!
    static var c: DocumentWindowController!
    static var failures = 0

    static func requested() -> (URL, URL)? {
        let a = CommandLine.arguments
        guard let i = a.firstIndex(of: "--uitest"), a.count > i + 2 else { return nil }
        return (URL(fileURLWithPath: a[i + 1]), URL(fileURLWithPath: a[i + 2]))
    }

    static func say(_ s: String) { print(s); log += s + "\n" }
    static func check(_ ok: Bool, _ what: String) { say((ok ? "PASS " : "FAIL ") + what); if !ok { failures += 1 } }

    static func start(controller: DocumentWindowController, out o: URL) {
        c = controller; out = o
        c.window?.setFrame(NSRect(x: 100, y: 100, width: 1100, height: 850), display: true)
        say("window key=\(c.window?.isKeyWindow ?? false) appActive=\(NSApp.isActive) stage=\(c.stage.bounds.size)")
        run(steps, 0)
    }

    // MARK: event synthesis (posted to the app's event queue, like real input)

    static func winPoint(_ p: CGPoint) -> CGPoint { c.interactionView.convert(p, to: nil) }
    static func mouse(_ type: NSEvent.EventType, _ p: CGPoint) {
        let e = NSEvent.mouseEvent(with: type, location: winPoint(p), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                   windowNumber: c.window!.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        NSApp.postEvent(e, atStart: false)
    }
    static func drag(_ pts: [CGPoint]) {
        mouse(.leftMouseDown, pts[0])
        for p in pts.dropFirst() { mouse(.leftMouseDragged, p) }
        mouse(.leftMouseUp, pts.last!)
    }
    static func dragRect(_ a: CGPoint, _ b: CGPoint) {
        drag((0...8).map { k in let t = CGFloat(k) / 8; return CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t) })
    }
    static func click(_ p: CGPoint) { mouse(.leftMouseDown, p); mouse(.leftMouseUp, p) }
    static func key(_ chars: String, code: UInt16, mods: NSEvent.ModifierFlags = []) {
        for t in [NSEvent.EventType.keyDown, .keyUp] {
            let e = NSEvent.keyEvent(with: t, location: .zero, modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime,
                                     windowNumber: c.window!.windowNumber, context: nil, characters: chars,
                                     charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code)!
            NSApp.postEvent(e, atStart: false)
        }
    }

    // MARK: snapshots

    static func snap(_ name: String) {
        let v = c.stage
        let w = Int(v.bounds.width), h = Int(v.bounds.height)
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return }
        if v.overlay.isHidden {
            if let img = v.render(region: v.bounds, pixelSize: v.bounds.size, scale: 1) { ctx.draw(img, in: v.bounds) }
        } else {
            v.overlay.renderPresentation(into: ctx)
        }
        if let img = ctx.makeImage(), let d = NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:]) {
            try? d.write(to: out.appendingPathComponent(name))
        }
    }

    // MARK: script

    typealias Step = (delay: Double, action: () -> Void)
    static func run(_ s: [Step], _ i: Int) {
        guard i < s.count else { finish(); return }
        DispatchQueue.main.asyncAfter(deadline: .now() + s[i].delay) { s[i].action(); run(s, i + 1) }
    }

    static var b: CGRect { c.interactionView.bounds }
    static var itemTargets: [CGRect] { c.stage.overlay.items.map(\.target) }
    static func annotationCount() -> Int { c.pdfView.currentPage?.annotations.count ?? -1 }

    static let steps: [Step] = [
        (0.8, { say("page loaded: \(c.pdfView.currentPage?.label ?? "?")"); key("c", code: 8) }),
        (0.2, { check(c.tool == .callout, "C key selects Callout tool")
                dragRect(CGPoint(x: b.midX - 270, y: b.midY + 50), CGPoint(x: b.midX + 290, y: b.midY + 140)) }),
        (0.15, { say("mid-open:  " + c.stage.overlay.debugState); snap("ui1_opening_midway.png")
                 check(c.stage.overlay.items.count == 1, "mouse drag opened a callout") }),
        (0.6, { say("open:      " + c.stage.overlay.debugState); snap("ui2_callout_open.png") }),
        (0.1, { let t = itemTargets[0]
                dragRect(CGPoint(x: b.midX - 90, y: b.maxY - 75), CGPoint(x: b.midX + 90, y: b.maxY - 30))
                _ = t }),
        (0.15, { say("mid-second:" + c.stage.overlay.debugState); snap("ui3_second_midway.png") }),
        (0.6, { check(c.stage.overlay.items.count == 2, "second drag on dimmed page added a second callout")
                say("two:       " + c.stage.overlay.debugState); snap("ui4_two_callouts.png")
                key("h", code: 4) }),
        (0.2, { check(c.tool == .highlight, "H key selects Highlight")
                let t = itemTargets[0]
                dragRect(CGPoint(x: t.minX + 15, y: t.midY - 5), CGPoint(x: t.minX + t.width * 0.55, y: t.midY + 30)) }),
        (0.3, { check(annotationCount() == 1, "highlight drawn on a callout was added to the page")
                key("d", code: 2) }),
        (0.2, { check(c.tool == .pen, "D key selects Draw")
                let t = itemTargets[0]
                drag((0...14).map { k in CGPoint(x: t.minX + 40 + CGFloat(k) * 40, y: t.minY + 25 + CGFloat(k % 2) * 12) }) }),
        (0.3, { check(annotationCount() == 2, "pen stroke on a callout was added to the page")
                key("r", code: 15) }),
        (0.2, { check(c.tool == .redact, "R key selects Redact")
                let t = itemTargets[0]
                dragRect(CGPoint(x: t.maxX - t.width * 0.3, y: t.minY + 8), CGPoint(x: t.maxX - 8, y: t.minY + t.height * 0.4)) }),
        (0.3, { check(annotationCount() == 3, "redaction box added")
                snap("ui5_marks_on_callouts.png")
                c.setLabel("State's Ex. 12")
                c.toggleJuryDisplay(nil) }),
        (0.8, { let j = JuryDisplayController.shared
                check(j != nil, "jury display opened")
                check(j?.source === c, "jury display follows this exhibit")
                check(j?.isHeld == true, "exhibit not yet admitted is held off the jury screen")
                check(Courtroom.isKeepingAwake, "Mac kept awake while the jury display is open")
                c.markAdmitted(nil) }),
        (0.3, { let j = JuryDisplayController.shared
                check(j?.isHeld == false, "marking it admitted shows it to the jury")
                check(j?.stage.stampText == "State's Ex. 12  ·  p. 1 of 2", "jury display shows the exhibit stamp")
                check(c.stage.stampText == j?.stage.stampText, "presenter shows the same stamp")
                check((j?.stage.overlay.items.count ?? 0) == 2, "jury display shows both callouts")
                check(Updater.shared.isPresenting, "updater treats an open jury display as presenting (no checks or installs)")
                say("jury window: external=\(j?.isExternal ?? false) frame=\(j?.window?.frame ?? .zero) visible=\(j?.window?.isVisible ?? false)")
                key("b", code: 11) }),
        (0.2, { check(JuryDisplayController.shared?.isBlank == true, "B key blanks the jury screen")
                key("b", code: 11) }),
        (0.2, { check(JuryDisplayController.shared?.isBlank == false, "B key unblanks it")
                click(CGPoint(x: b.midX, y: b.minY + 20)) }),
        (0.15, { say("mid-close: " + c.stage.overlay.debugState); snap("ui6_closing_midway.png")
                 check(c.stage.overlay.items.isEmpty, "click (no drag) closed the callouts") }),
        (0.6, { check(c.stage.overlay.isHidden, "overlay hidden after close animation")
                check(JuryDisplayController.shared?.stage.overlay.items.isEmpty == true, "jury callouts closed too")
                snap("ui7_page_with_marks.png")
                key("\u{F703}", code: 124) }),
        (0.5, { check(c.pdfDocument?.index(for: c.pdfView.currentPage!) == 1, "→ key moved to page 2")
                check(JuryDisplayController.shared?.stage.pdfView.currentPage === c.pdfView.currentPage, "jury followed to page 2")
                key("c", code: 8) }),
        (0.2, { dragRect(CGPoint(x: b.midX - 150, y: b.midY - 100), CGPoint(x: b.midX + 150, y: b.midY + 100)) }),
        (0.7, { check(c.stage.overlay.items.count == 1, "callout on rotated page 2"); snap("ui8_rotated_callout.png")
                key("\u{1b}", code: 53) }),
        (0.6, { check(!c.stage.isShowingCallouts, "Esc closed the callout")
                key("z", code: 6, mods: .command) }),
        (0.3, { say("(⌘Z goes through the menu; marks on page 1 now: \(c.pdfDocument?.page(at: 0)?.annotations.count ?? -1))")
                key("\u{F702}", code: 123) }),
        (0.5, { check(c.pdfDocument?.index(for: c.pdfView.currentPage!) == 0, "← key back to page 1")
                key("l", code: 37) }),
        // Laser pointer
        (0.2, { check(c.tool == .laser, "L key selects the laser pointer")
                drag((0...6).map { k in CGPoint(x: b.midX - 120 + CGFloat(k) * 40, y: b.midY + 80) }) }),
        (0.3, { check(c.stage.isPointerVisible, "laser dot shows on the presenter screen")
                check(JuryDisplayController.shared?.stage.isPointerVisible == true, "laser dot shows on the jury screen")
                key("s", code: 1) }),
        // Spotlight
        (0.2, { check(c.tool == .spotlight, "S key selects Spotlight")
                check(JuryDisplayController.shared?.stage.isPointerVisible == false, "laser dot goes away with another tool")
                dragRect(CGPoint(x: b.midX - 250, y: b.midY + 40), CGPoint(x: b.midX + 250, y: b.midY + 110)) }),
        (0.3, { check(c.spotlight != nil, "drag made a spotlight band")
                check(JuryDisplayController.shared?.stage.spotlight != nil, "jury sees the spotlight")
                snapWindow("ui9_spotlight.png")
                click(CGPoint(x: b.midX, y: b.minY + 20)) }),
        (0.3, { check(c.spotlight == nil && JuryDisplayController.shared?.stage.spotlight == nil, "click clears the spotlight")
                key("c", code: 8)
                check(c.find("10:42") == 2, "search finds the phrase on both pages")
                window(c).makeFirstResponder(c.interactionView) }),
        (0.2, { key("\r", code: 36) }),
        (0.7, { check(c.stage.overlay.items.count == 1, "Return made a callout on the found line")
                check(JuryDisplayController.shared?.stage.overlay.items.count == 1, "jury sees the search callout")
                snap("ui10_search_callout.png")
                c.saveCalloutStep(nil)
                check(c.info.steps.count == 1, "callout saved as step 1")
                key("\u{1b}", code: 53) }),
        (0.6, { key("\u{F703}", code: 124) }),
        (0.6, { check(c.pdfDocument?.index(for: c.pdfView.currentPage!) == 1, "on page 2 for the second step")
                dragRect(CGPoint(x: b.midX - 120, y: b.midY - 80), CGPoint(x: b.midX + 120, y: b.midY + 80)) }),
        (0.7, { c.saveCalloutStep(nil)
                check(c.info.steps.count == 2, "callout saved as step 2")
                key("\u{1b}", code: 53) }),
        (0.6, { key("[", code: 33) }),
        (0.8, { check(c.stepIndex == 0 && c.pdfDocument?.index(for: c.pdfView.currentPage!) == 0, "[ key went back to step 1 on page 1")
                check(c.stage.overlay.items.count == 1, "step 1 callout is showing")
                check(JuryDisplayController.shared?.stage.pdfView.currentPage === c.pdfView.currentPage, "jury followed the step")
                key("]", code: 30) }),
        (0.8, { check(c.stepIndex == 1 && c.pdfDocument?.index(for: c.pdfView.currentPage!) == 1, "] key went to step 2 on page 2")
                check(c.stage.overlay.items.count == 1, "step 2 callout is showing")
                key("\u{1b}", code: 53) }),
        // Side by side: pin page 2 on the left, go back to page 1 on the right
        (0.6, { c.toggleSideBySide(nil)
                key("\u{F702}", code: 123) }),
        (0.6, { let j = JuryDisplayController.shared
                check(j?.isSideBySide == true, "side by side is on")
                check(j?.pinnedPage === c.pdfDocument?.page(at: 1), "page 2 pinned on the left")
                check(j?.stage.pdfView.currentPage === c.pdfDocument?.page(at: 0), "page 1 live on the right")
                check((j?.pinnedStage.frame.maxX ?? 1) <= (j?.stage.frame.minX ?? 0), "the two halves sit side by side")
                say("side by side: left=\(j?.pinnedStage.frame ?? .zero) right=\(j?.stage.frame ?? .zero)")
                c.toggleSideBySide(nil) }),
        (0.3, { check(JuryDisplayController.shared?.isSideBySide == false, "side by side turned off")
                c.setStatus(.notAdmitted) }),
        (0.2, { check(JuryDisplayController.shared?.isHeld == true, "un-admitting holds it again")
                c.setStatus(.admitted)
                c.toggleJuryDisplay(nil) }),
        (0.3, { check(JuryDisplayController.shared == nil, "jury display closed")
                check(!Courtroom.isKeepingAwake, "Mac allowed to sleep again")
                check(!Updater.shared.isPresenting, "updater sees presenting has ended")
                featureChecks()
                updaterChecks()
                openPhoto() }),
        (0.8, { photoChecks() }),
    ]

    static func window(_ c: DocumentWindowController) -> NSWindow { c.window! }

    /// Snapshot of the whole window content (includes spotlight and stamp layers).
    static func snapWindow(_ name: String) {
        guard let v = c.window?.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: rep)
        if let d = rep.representation(using: .png, properties: [:]) { try? d.write(to: out.appendingPathComponent(name)) }
    }

    /// Redaction by text, the redaction warning's trigger, flattened stamp, and the exhibit list.
    static func featureChecks() {
        let before = c.redactionCount
        let n = c.redactAll(matching: "10:42")
        check(n == 2 && c.redactionCount == before + 2, "redact by text boxed both occurrences")
        check(c.redactionCount > 0, "a marked copy would trigger the redaction warning")
        guard let doc = c.pdfDocument else { return }
        func darkPixelsBottomRight(_ d: PDFDocument?) -> Int {
            guard let page = d?.page(at: 0) else { return -1 }
            let size = page.bounds(for: .cropBox).size
            let w = Int(size.width), h = Int(size.height)
            guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return -1 }
            ctx.setFillColor(NSColor.white.cgColor)
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            page.draw(with: .cropBox, to: ctx)
            guard let px = ctx.data?.assumingMemoryBound(to: UInt8.self) else { return -1 }
            var count = 0
            for y in 0..<Int(Double(h) * 0.12) {          // CG memory row 0 is the top; flip
                let row = h - 1 - y
                for x in Int(Double(w) * 0.5)..<w {
                    let i = row * w * 4 + x * 4
                    if px[i] < 90 && px[i + 1] < 90 && px[i + 2] < 90 { count += 1 }
                }
            }
            return count
        }
        let plain = DocumentWindowController.flattened(doc, box: .cropBox, dpi: 72)
        let stamped = DocumentWindowController.flattened(doc, box: .cropBox, dpi: 72, stampLabel: "State's Ex. 12")
        let a = darkPixelsBottomRight(plain), z = darkPixelsBottomRight(stamped)
        say("stamp pixels: plain=\(a) stamped=\(z)")
        check(stamped?.pageCount == 2 && z > a + 30, "flattened copy has the exhibit stamp burned in")
        ExhibitListPanel.shared.show()
        check(ExhibitListPanel.shared.rows.count == 1 && ExhibitListPanel.shared.table.numberOfRows == 1, "exhibit list shows the open exhibit")
        ExhibitListPanel.shared.close()
        check(Updater.requirement(team: "ABCDE12345").hasSuffix("= \"ABCDE12345\""), "updater requires your Developer ID team once signed")
    }

    static var photoController: DocumentWindowController?
    static func openPhoto() {
        let url = out.appendingPathComponent("sample-photo.png")
        let img = NSImage(size: NSSize(width: 800, height: 600), flipped: false) { r in
            NSColor.systemTeal.setFill(); r.fill()
            "SAMPLE PHOTO".draw(at: NSPoint(x: 260, y: 290), withAttributes: [.font: NSFont.boldSystemFont(ofSize: 40)])
            return true
        }
        if let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) { try? png.write(to: url) }
        photoController = (NSApp.delegate as? AppDelegate)?.newWindow(url: url)
    }
    static func photoChecks() {
        let p = photoController
        let size = p?.pdfDocument?.page(at: 0)?.bounds(for: .cropBox).size ?? .zero
        check(p?.pdfDocument?.pageCount == 1, "a photo opens as a one-page exhibit")
        check(abs(size.width / max(size.height, 1) - 800.0 / 600.0) < 0.01, "photo keeps its shape")
        check(ExhibitListPanel.shared.rows.count == 2 || { ExhibitListPanel.shared.reload(); return ExhibitListPanel.shared.rows.count == 2 }(),
              "exhibit list includes the photo")
        p?.window?.close()
    }

    /// Offline checks of the updater's decisions (no network, nothing installed).
    static func updaterChecks() {
        check(Updater.shared.state == .idle, "updater stays idle in test mode (no background check)")
        check(Updater.isNewer("1.10.0", than: "1.9.3") && Updater.isNewer("1.0.1", than: "1.0")
              && !Updater.isNewer("1.0", than: "1.0.0") && !Updater.isNewer("0.9", than: "1.0"), "updater version comparison")
        let json = #"""
        {"tag_name":"v1.2.0","draft":false,"prerelease":false,"body":"notes","html_url":"https://github.com/x/y/releases/tag/v1.2.0",
         "assets":[{"name":"ExhibitCallout-1.2.0.zip.sha256","url":"https://api.github.com/repos/x/y/releases/assets/2"},
                   {"name":"ExhibitCallout-1.2.0.zip","url":"https://api.github.com/repos/x/y/releases/assets/1"}]}
        """#
        let r = Updater.parseRelease(Data(json.utf8))
        check(r?.version == "1.2.0" && r?.zipAssetURL.lastPathComponent == "1" && r?.sha256AssetURL?.lastPathComponent == "2",
              "updater picks the app zip and checksum from a release")
        let pre = json.replacingOccurrences(of: "\"prerelease\":false", with: "\"prerelease\":true")
        check(Updater.parseRelease(Data(pre.utf8)) == nil, "updater ignores pre-releases")
        check(Updater.shared.menuTitle == "Check for Updates…", "app menu offers Check for Updates")
    }

    static func finish() {
        say(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")
        try? log.write(to: out.appendingPathComponent("uitest.log"), atomically: true, encoding: .utf8)
        NSApp.terminate(nil)
    }
}
