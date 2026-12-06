import AppKit
import PDFKit
// Synthetic 2-page sample exhibit with real (searchable) text. Page 2 is rotated 90°.
let out = CommandLine.arguments[1]
let data = NSMutableData()
var box = CGRect(x: 0, y: 0, width: 612, height: 792)
let ctx = CGContext(consumer: CGDataConsumer(data: data as CFMutableData)!, mediaBox: &box, nil)!
for n in 1...2 {
    ctx.beginPDFPage(nil)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
    NSColor.white.setFill(); box.fill()
    let s = "EXHIBIT \(n) — PAGE \(n)\nThe witness stated the light was RED at 10:42 p.m.\nCENTER LINE OF TEXT HERE" as NSString
    s.draw(in: NSRect(x: 60, y: 300, width: 500, height: 200), withAttributes: [.font: NSFont.systemFont(ofSize: 22)])
    NSColor.red.setStroke(); NSBezierPath(rect: box.insetBy(dx: 20, dy: 20)).stroke()
    "TOP".draw(at: NSPoint(x: 290, y: 740), withAttributes: [.font: NSFont.boldSystemFont(ofSize: 30)])
    NSGraphicsContext.restoreGraphicsState()
    ctx.endPDFPage()
}
ctx.closePDF()
let doc = PDFDocument(data: data as Data)!
doc.page(at: 1)!.rotation = 90
doc.write(toFile: out)
