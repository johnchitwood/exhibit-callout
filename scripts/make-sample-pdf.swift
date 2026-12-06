import AppKit
import PDFKit
let out = CommandLine.arguments[1]
let doc = PDFDocument()
for n in 1...2 {
    let img = NSImage(size: NSSize(width: 612, height: 792), flipped: false) { r in
        NSColor.white.setFill(); r.fill()
        let s = "EXHIBIT \(n) — PAGE \(n)\nThe witness stated the light was RED at 10:42 p.m.\nCENTER LINE OF TEXT HERE" as NSString
        s.draw(in: NSRect(x: 60, y: 300, width: 500, height: 200), withAttributes: [.font: NSFont.systemFont(ofSize: 22)])
        NSColor.red.setStroke(); NSBezierPath(rect: r.insetBy(dx: 20, dy: 20)).stroke()
        "TOP".draw(at: NSPoint(x: 290, y: 740), withAttributes: [.font: NSFont.boldSystemFont(ofSize: 30)])
        return true
    }
    let page = PDFPage(image: img)!
    if n == 2 { page.rotation = 90 }
    doc.insert(page, at: n - 1)
}
doc.write(toFile: out)
