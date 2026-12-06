import AppKit

JuryGuard.runIfRequested()   // separate black-screen helper process; never returns when requested

let app = NSApplication.shared
let appDelegate = AppDelegate()
app.delegate = appDelegate
app.setActivationPolicy(.regular)
SelfTest.runIfRequested()
app.run()
