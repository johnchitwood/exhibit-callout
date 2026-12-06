import AppKit
import PDFKit

extension Notification.Name {
    static let juryStateChanged = Notification.Name("ExhibitCalloutJuryStateChanged")
}

/// Borderless window on the second display (TV/projector) that shows only the exhibit
/// and callouts: no toolbar, no thumbnails, no cursor tools. Mirrors the active exhibit tab.
/// Exhibits that aren't admitted are held back (the jury sees black) unless that safeguard is off.
/// Side by side: a page can be pinned on the left while the active tab keeps showing on the right.
final class JuryDisplayController: NSWindowController, NSWindowDelegate {
    private(set) static var shared: JuryDisplayController?

    let stage = StageView()
    /// Left half in side-by-side mode: a pinned page of any open exhibit.
    let pinnedStage = StageView()
    private let blankView = NSView()
    private let holdView = NSView()
    private let pinnedHoldView = NSView()
    private(set) weak var source: DocumentWindowController?
    private(set) weak var pinnedSource: DocumentWindowController?
    private(set) var pinnedPage: PDFPage?
    let isExternal: Bool

    var isBlank = false {
        didSet {
            blankView.isHidden = !isBlank
            NotificationCenter.default.post(name: .juryStateChanged, object: nil)
        }
    }

    /// True when the active exhibit is being kept off the jury screen because it isn't admitted.
    var isHeld: Bool { !holdView.isHidden }
    var isSideBySide: Bool { pinnedPage != nil }

    static func toggle(from presenter: DocumentWindowController) {
        if let j = shared { j.close(); return }
        let j = JuryDisplayController(avoiding: presenter.window?.screen)
        shared = j
        j.window?.orderFront(nil)
        j.attach(presenter)
        Courtroom.juryDisplayOpened(on: j.window?.screen, external: j.isExternal)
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
        pinnedStage.acceptsMouse = false
        pinnedStage.isHidden = true
        for v in [blankView, holdView, pinnedHoldView] {
            v.wantsLayer = true
            v.layer?.backgroundColor = NSColor.black.cgColor
            v.isHidden = true
        }
        for v in [pinnedStage, stage, pinnedHoldView, holdView, blankView] as [NSView] {
            v.frame = content.bounds
            content.addSubview(v)
        }
        blankView.autoresizingMask = [.width, .height]
        layoutStages()
        NotificationCenter.default.addObserver(self, selector: #selector(screensChanged),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(infoChanged),
                                               name: .exhibitInfoChanged, object: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    /// Shows the given presenter's exhibit, page and callouts.
    func attach(_ presenter: DocumentWindowController?) {
        source = presenter
        stage.dismissCallouts(animated: false)
        stage.spotlight = nil
        stage.hidePointer()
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
        stage.spotlight = presenter?.spotlight
        refreshStampsAndHolds()
    }

    // MARK: Side by side

    /// Pins the presenter's current page on the left; the active tab keeps showing on the right.
    /// Called again (with the same page) it un-pins.
    func togglePin(from presenter: DocumentWindowController) {
        if isSideBySide { unpin(); return }
        guard let page = presenter.pdfView.currentPage else { NSSound.beep(); return }
        pinnedSource = presenter
        pinnedPage = page
        pinnedStage.pdfView.document = presenter.pdfDocument
        pinnedStage.pdfView.autoScales = true
        pinnedStage.isHidden = false
        layoutStages()
        pinnedStage.layoutSubtreeIfNeeded()
        pinnedStage.pdfView.layoutDocumentView()
        pinnedStage.pdfView.go(to: page)
        refreshStampsAndHolds()
    }

    func unpin() {
        pinnedSource = nil
        pinnedPage = nil
        pinnedStage.pdfView.document = nil
        pinnedStage.isHidden = true
        layoutStages()
        refreshStampsAndHolds()
    }

    private func layoutStages() {
        guard let b = window?.contentView?.bounds else { return }
        if isSideBySide {
            let gap = max(12, b.width * 0.015)
            let half = (b.width - gap) / 2
            pinnedStage.frame = CGRect(x: b.minX, y: b.minY, width: half, height: b.height)
            stage.frame = CGRect(x: b.minX + half + gap, y: b.minY, width: half, height: b.height)
        } else {
            stage.frame = b
            pinnedStage.frame = b
        }
        holdView.frame = stage.frame
        pinnedHoldView.frame = pinnedStage.frame
        stage.pdfView.autoScales = true
        pinnedStage.pdfView.autoScales = true
        stage.refreshCallouts()
    }

    /// The pinned page needs redrawing (its marks changed).
    func refreshPinned(page: PDFPage) {
        if page === pinnedPage { pinnedStage.pdfView.annotationsChanged(on: page) }
    }

    // MARK: Admission and stamps

    @objc private func infoChanged() { refreshStampsAndHolds() }

    func refreshStampsAndHolds() {
        let require = Settings.requireAdmission
        holdView.isHidden = !(require && source != nil && source?.mayShowJury == false)
        pinnedHoldView.isHidden = !(isSideBySide && require && pinnedSource?.mayShowJury == false)
        stage.stampText = source?.stampText(for: stage.pdfView.currentPage)
        pinnedStage.stampText = pinnedSource?.stampText(for: pinnedPage)
        NotificationCenter.default.post(name: .juryStateChanged, object: nil)
    }

    // MARK: Window

    @objc private func screensChanged() {
        // The TV was unplugged: close rather than leave a window on a missing screen.
        if isExternal && (window?.screen == nil || NSScreen.screens.count < 2) { close() }
    }

    func windowDidResize(_ notification: Notification) {
        layoutStages()
    }

    func windowWillClose(_ notification: Notification) {
        NotificationCenter.default.removeObserver(self)
        if Self.shared === self { Self.shared = nil }
        Courtroom.juryDisplayClosed(external: isExternal)
        NotificationCenter.default.post(name: .juryStateChanged, object: nil)
    }
}
