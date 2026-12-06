import AppKit
import PDFKit

extension Notification.Name {
    static let juryStateChanged = Notification.Name("ExhibitCalloutJuryStateChanged")
}

/// Borderless window on the second display (TV/projector) that shows only the exhibit
/// and callouts: no toolbar, no thumbnails, no cursor tools. Mirrors the active exhibit tab.
final class JuryDisplayController: NSWindowController, NSWindowDelegate {
    private(set) static var shared: JuryDisplayController?

    let stage = StageView()
    private let blankView = NSView()
    private(set) weak var source: DocumentWindowController?
    let isExternal: Bool

    var isBlank = false {
        didSet {
            blankView.isHidden = !isBlank
            NotificationCenter.default.post(name: .juryStateChanged, object: nil)
        }
    }

    static func toggle(from presenter: DocumentWindowController) {
        if let j = shared { j.close(); return }
        let j = JuryDisplayController(avoiding: presenter.window?.screen)
        shared = j
        j.window?.orderFront(nil)
        j.attach(presenter)
        NotificationCenter.default.post(name: .juryStateChanged, object: nil)
    }

    private init(avoiding presenterScreen: NSScreen?) {
        let external = NSScreen.screens.first { $0.frame != presenterScreen?.frame }
        let window: NSWindow
        if let screen = external {
            window = NSWindow(contentRect: NSRect(origin: .zero, size: screen.frame.size),
                              styleMask: [.borderless], backing: .buffered, defer: false, screen: screen)
            window.setFrame(screen.frame, display: true)
            window.level = .statusBar
            window.collectionBehavior = [.fullScreenAuxiliary, .stationary, .ignoresCycle]
            window.hidesOnDeactivate = false
        } else {
            window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 960, height: 600),
                              styleMask: [.titled, .closable, .resizable, .miniaturizable],
                              backing: .buffered, defer: false)
            window.title = "Jury Display — preview (connect a TV or projector for full-screen output)"
            window.center()
            window.setFrameOrigin(NSPoint(x: window.frame.minX + 60, y: window.frame.minY - 60))
        }
        isExternal = external != nil
        window.backgroundColor = .black
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self

        let content = NSView()
        content.wantsLayer = true
        content.layer?.backgroundColor = NSColor.black.cgColor
        window.contentView = content
        stage.acceptsMouse = false
        blankView.wantsLayer = true
        blankView.layer?.backgroundColor = NSColor.black.cgColor
        blankView.isHidden = true
        for v in [stage, blankView] as [NSView] {
            v.frame = content.bounds
            v.autoresizingMask = [.width, .height]
            content.addSubview(v)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(screensChanged),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    /// Shows the given presenter's exhibit, page and callouts.
    func attach(_ presenter: DocumentWindowController?) {
        source = presenter
        stage.dismissCallouts(animated: false)
        stage.pdfView.document = presenter?.pdfDocument
        stage.pdfView.autoScales = true
        if let p = presenter?.pdfView.currentPage { stage.pdfView.go(to: p) }
        let specs = presenter?.callouts ?? []
        if !specs.isEmpty {
            DispatchQueue.main.async { [weak self] in
                self?.stage.layoutSubtreeIfNeeded()
                self?.stage.setCallouts(specs, animated: false)
            }
        }
        NotificationCenter.default.post(name: .juryStateChanged, object: nil)
    }

    @objc private func screensChanged() {
        // The TV was unplugged: close rather than leave a window on a missing screen.
        if isExternal && (window?.screen == nil || NSScreen.screens.count < 2) { close() }
    }

    func windowDidResize(_ notification: Notification) {
        stage.refreshCallouts()
    }

    func windowWillClose(_ notification: Notification) {
        NotificationCenter.default.removeObserver(self)
        if Self.shared === self { Self.shared = nil }
        NotificationCenter.default.post(name: .juryStateChanged, object: nil)
    }
}
