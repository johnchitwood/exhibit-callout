import AppKit
import PDFKit
import UniformTypeIdentifiers

private extension NSToolbarItem.Identifier {
    static let tool = Self("tool")
    static let prev = Self("prev")
    static let next = Self("next")
    static let page = Self("page")
    static let undo = Self("undo")
    static let clear = Self("clear")
    static let thumbs = Self("thumbs")
    static let jury = Self("jury")
    static let blank = Self("blank")
    static let fullScreen = Self("fullScreen")
    static let search = Self("search")
    static let exhibits = Self("exhibits")
    static let sideBySide = Self("sideBySide")
}

final class DocumentWindowController: NSWindowController, NSWindowDelegate, NSToolbarDelegate, NSMenuItemValidation, NSSearchFieldDelegate {
    let stage = StageView()
    var pdfView: PDFView { stage.pdfView }
    let thumbnailView = PDFThumbnailView()
    let interactionView = InteractionView()
    private let placeholder = NSTextField(labelWithString: "Drag a PDF exhibit here, or press ⌘O to open one")

    private(set) var pdfDocument: PDFDocument?
    var onClose: (() -> Void)?

    var tool: Tool = .callout { didSet { applyTool() } }

    /// The callouts on screen (at most two).
    private(set) var callouts: [CalloutSpec] = []
    /// Marks live in memory only. The PDF on disk is never modified; use Save Marked/Flattened Copy.
    private var marks: [(page: PDFPage, annotation: PDFAnnotation, isRedaction: Bool)] = []
    var redactionCount: Int { marks.filter(\.isRedaction).count }

    /// Label, admission status and saved callouts for this exhibit (remembered by file contents).
    private(set) var info = ExhibitInfo()
    private(set) var exhibitKey: String?
    /// The band being spotlighted, if any.
    private(set) var spotlight: CalloutSpec?
    /// Which saved callout step is showing (-1 = none yet).
    private(set) var stepIndex = -1
    /// Text search results; Return makes a callout around the current one.
    private(set) var matches: [PDFSelection] = []
    private(set) var matchIndex = -1
    let searchField = NSSearchField()
    private var keyMonitor: Any?
    private var thumbWidth: NSLayoutConstraint!
    private let toolControl = NSSegmentedControl()
    private let pageLabel = NSTextField(labelWithString: "")

    /// The jury display, if it is currently showing this window's exhibit.
    private var jury: JuryDisplayController? {
        guard let j = JuryDisplayController.shared, j.source === self else { return nil }
        return j
    }

    init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 820),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.title = "Exhibit Callout"
        window.tabbingMode = .preferred
        window.tabbingIdentifier = "ExhibitCallout"
        window.collectionBehavior.insert(.fullScreenPrimary)
        window.backgroundColor = .black
        window.minSize = NSSize(width: 640, height: 420)
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
        buildContent()
        buildToolbar()
        window.center()
        applyTool()
        installKeyMonitor()
        NotificationCenter.default.addObserver(self, selector: #selector(pageChanged),
                                               name: .PDFViewPageChanged, object: pdfView)
        NotificationCenter.default.addObserver(self, selector: #selector(updatePageLabel),
                                               name: .juryStateChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(updatePageLabel),
                                               name: .updaterStateChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(updatePageLabel),
                                               name: .exhibitInfoChanged, object: nil)
        window.acceptsMouseMovedEvents = true
    }
    required init?(coder: NSCoder) { fatalError() }

    // MARK: - Layout

    private func buildContent() {
        let container = DropContainerView()
        container.wantsLayer = true
        container.layer?.backgroundColor = NSColor.black.cgColor
        container.onDropURLs = { [weak self] urls in self?.handleDrop(urls) }
        window!.contentView = container

        thumbnailView.pdfView = pdfView
        thumbnailView.thumbnailSize = CGSize(width: 110, height: 140)
        thumbnailView.backgroundColor = NSColor(white: 0.13, alpha: 1)
        thumbnailView.isHidden = true

        interactionView.controller = self
        placeholder.textColor = NSColor(white: 0.6, alpha: 1)
        placeholder.font = .systemFont(ofSize: 18, weight: .medium)

        for v in [thumbnailView, stage, interactionView, placeholder] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(v)
        }
        thumbWidth = thumbnailView.widthAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([
            thumbWidth,
            thumbnailView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            thumbnailView.topAnchor.constraint(equalTo: container.topAnchor),
            thumbnailView.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            stage.leadingAnchor.constraint(equalTo: thumbnailView.trailingAnchor),
            stage.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            stage.topAnchor.constraint(equalTo: container.topAnchor),
            stage.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            interactionView.leadingAnchor.constraint(equalTo: stage.leadingAnchor),
            interactionView.trailingAnchor.constraint(equalTo: stage.trailingAnchor),
            interactionView.topAnchor.constraint(equalTo: stage.topAnchor),
            interactionView.bottomAnchor.constraint(equalTo: stage.bottomAnchor),
            placeholder.centerXAnchor.constraint(equalTo: stage.centerXAnchor),
            placeholder.centerYAnchor.constraint(equalTo: stage.centerYAnchor),
        ])
    }

    private func buildToolbar() {
        let tb = NSToolbar(identifier: "ExhibitCalloutToolbar")
        tb.delegate = self
        tb.displayMode = .iconOnly
        tb.allowsUserCustomization = false
        window!.toolbar = tb
        window!.toolbarStyle = .unified
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.thumbs, .exhibits, .prev, .page, .next, .flexibleSpace, .tool, .flexibleSpace, .search, .undo, .clear, .jury, .sideBySide, .blank, .fullScreen]
    }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        let item = NSToolbarItem(itemIdentifier: id)
        func button(_ symbol: String, _ label: String, _ action: Selector) {
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
            item.label = label
            item.toolTip = label
            item.target = self
            item.action = action
            item.isBordered = true
        }
        switch id {
        case .tool:
            let segs: [(String, String, String)] = [
                ("rectangle.dashed", "Callout", "Callout (C): drag a box to enlarge it. Drag again for a second callout."),
                ("highlighter", "Highlight", "Highlight (H): drag a box, on the page or on a callout"),
                ("pencil.tip", "Draw", "Draw (D): freehand red pen, on the page or on a callout"),
                ("square.fill", "Redact", "Redact (R): drag a black box to cover text"),
                ("hand.raised", "Pan", "Pan (P): scroll and zoom the page"),
                ("smallcircle.filled.circle", "Laser", "Laser pointer (L): a red dot that the jury sees too"),
                ("flashlight.on.fill", "Spotlight", "Spotlight (S): drag a band; everything else dims. Click to clear.")]
            toolControl.segmentCount = segs.count
            for (i, s) in segs.enumerated() {
                toolControl.setImage(NSImage(systemSymbolName: s.0, accessibilityDescription: s.1), forSegment: i)
                toolControl.setToolTip(s.2, forSegment: i)
                toolControl.setImageScaling(.scaleProportionallyDown, forSegment: i)
            }
            toolControl.trackingMode = .selectOne
            toolControl.target = self
            toolControl.action = #selector(toolChanged(_:))
            toolControl.selectedSegment = tool.rawValue
            item.view = toolControl
            item.label = "Tool"
        case .prev: button("chevron.left", "Previous Page", #selector(previousPage(_:)))
        case .next: button("chevron.right", "Next Page", #selector(nextPage(_:)))
        case .page:
            pageLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
            pageLabel.textColor = .secondaryLabelColor
            pageLabel.alignment = .center
            pageLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 210).isActive = true
            item.view = pageLabel
            item.label = "Page"
        case .undo: button("arrow.uturn.backward", "Undo Last Mark (⌘Z)", #selector(undoMark(_:)))
        case .clear: button("eraser", "Clear All Marks (⇧⌘K)", #selector(clearMarks(_:)))
        case .thumbs: button("sidebar.left", "Page Thumbnails", #selector(toggleThumbnails(_:)))
        case .jury: button("tv", "Show/Hide Jury Display (⇧⌘J)", #selector(toggleJuryDisplay(_:)))
        case .blank: button("eye.slash", "Blank Jury Screen (B)", #selector(toggleJuryBlank(_:)))
        case .search:
            searchField.placeholderString = "Find (⌘F)"
            searchField.sendsWholeSearchString = true
            searchField.target = self
            searchField.action = #selector(searchFieldSubmitted(_:))
            searchField.delegate = self
            searchField.widthAnchor.constraint(equalToConstant: 170).isActive = true
            item.view = searchField
            item.label = "Find"
        case .exhibits: button("list.bullet.rectangle", "Exhibit List (⇧⌘E)", #selector(showExhibitList(_:)))
        case .sideBySide: button("rectangle.split.2x1", "Side by Side on Jury Display (⌥⇧⌘J)", #selector(toggleSideBySide(_:)))
        case .fullScreen:
            button("arrow.up.left.and.arrow.down.right", "Full Screen", #selector(NSWindow.toggleFullScreen(_:)))
            item.target = nil
        default: return nil
        }
        return item
    }

    // MARK: - Documents

    func load(url: URL) {
        let isImage = (UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) ?? false)
        guard let doc = isImage ? Self.imageDocument(url) : PDFDocument(url: url) else {
            showAlert("Could not open \(url.lastPathComponent)",
                      isImage ? "The file is not a readable image." : "The file is not a readable PDF.")
            return
        }
        if doc.isLocked && !unlock(doc, name: url.lastPathComponent) { return }
        closeCallouts(animated: false)
        marks.removeAll()
        spotlight = nil
        clearSearch()
        exhibitKey = ExhibitStore.key(for: url)
        info = exhibitKey.flatMap(ExhibitStore.load) ?? ExhibitInfo()
        info.fileName = url.lastPathComponent
        stepIndex = -1
        pdfDocument = doc
        pdfView.document = doc
        pdfView.autoScales = true
        placeholder.isHidden = true
        window?.title = url.lastPathComponent
        window?.representedURL = url
        updatePageLabel()
        jury?.attach(self)
        NotificationCenter.default.post(name: .exhibitInfoChanged, object: self)
    }

    /// A photo (JPG, PNG, HEIC, TIFF…) as a one-page exhibit, upright per its orientation tag,
    /// at full resolution so callouts stay sharp.
    static func imageDocument(_ url: URL) -> PDFDocument? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let pw = props[kCGImagePropertyPixelWidth] as? Int, let ph = props[kCGImagePropertyPixelHeight] as? Int
        else { return nil }
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                     kCGImageSourceCreateThumbnailWithTransform: true,
                                     kCGImageSourceThumbnailMaxPixelSize: max(pw, ph)]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        let k = 1000 / CGFloat(max(cg.width, cg.height))
        let size = CGSize(width: (CGFloat(cg.width) * k).rounded(), height: (CGFloat(cg.height) * k).rounded())
        guard let page = PDFPage(image: NSImage(cgImage: cg, size: size), options: [
            .mediaBox: NSValue(rect: CGRect(origin: .zero, size: size)), .compressionQuality: 0.95])
        else { return nil }
        let doc = PDFDocument()
        doc.insert(page, at: 0)
        return doc
    }

    // MARK: - Exhibit label, admission, stamp

    private func updateInfo(_ change: (inout ExhibitInfo) -> Void) {
        change(&info)
        if let k = exhibitKey { ExhibitStore.save(info, key: k) }
        NotificationCenter.default.post(name: .exhibitInfoChanged, object: self)
        updateStamp()
    }

    var mayShowJury: Bool { pdfDocument == nil || info.status.mayShowJury }

    func stampText(for page: PDFPage?) -> String? {
        guard let doc = pdfDocument, let page else { return nil }
        return Stamp.text(label: info.label, page: doc.index(for: page) + 1, of: doc.pageCount)
    }

    private func updateStamp() {
        stage.stampText = stampText(for: pdfView.currentPage)
        if jury != nil || JuryDisplayController.shared?.pinnedSource === self {
            JuryDisplayController.shared?.refreshStampsAndHolds()
        }
    }

    func setLabel(_ label: String) { updateInfo { $0.label = label } }
    func setStatus(_ status: AdmissionStatus) { updateInfo { $0.status = status } }

    @objc func setExhibitLabel(_ sender: Any?) {
        guard pdfDocument != nil else { NSSound.beep(); return }
        let a = NSAlert()
        a.messageText = "Exhibit label"
        a.informativeText = "Shown as a stamp on the jury display and burned into flattened copies, e.g. “State’s Ex. 12” or “Def. Ex. A”. Leave blank for no stamp."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.stringValue = info.label
        field.placeholderString = "State’s Ex. 12"
        a.accessoryView = field
        a.addButton(withTitle: "OK")
        a.addButton(withTitle: "Cancel")
        a.window.initialFirstResponder = field
        guard a.runModal() == .alertFirstButtonReturn else { return }
        setLabel(field.stringValue.trimmingCharacters(in: .whitespaces))
    }

    @objc func markNotAdmitted(_ sender: Any?) { setStatus(.notAdmitted) }
    @objc func markAdmitted(_ sender: Any?) { setStatus(.admitted) }
    @objc func markDemonstrative(_ sender: Any?) { setStatus(.demonstrative) }
    @objc func toggleAdmitted(_ sender: Any?) {
        guard pdfDocument != nil else { NSSound.beep(); return }
        setStatus(info.status == .admitted ? .notAdmitted : .admitted)
    }
    @objc func showExhibitList(_ sender: Any?) { ExhibitListPanel.shared.show() }
    @objc func toggleRequireAdmission(_ sender: Any?) { Settings.requireAdmission.toggle() }

    // MARK: - Saved callout steps

    @objc func saveCalloutStep(_ sender: Any?) {
        guard let doc = pdfDocument, !callouts.isEmpty else { NSSound.beep(); return }
        let step = SavedStep(boxes: callouts.map {
            .init(page: doc.index(for: $0.page), x: $0.pageRect.minX, y: $0.pageRect.minY, w: $0.pageRect.width, h: $0.pageRect.height)
        })
        updateInfo { $0.steps.append(step) }
        stepIndex = info.steps.count - 1
        updatePageLabel()
    }

    @objc func nextStep(_ sender: Any?) { goToStep(stepIndex + 1) }
    @objc func previousStep(_ sender: Any?) { goToStep(stepIndex - 1) }
    @objc func clearSteps(_ sender: Any?) {
        guard !info.steps.isEmpty else { NSSound.beep(); return }
        let a = NSAlert()
        a.messageText = "Delete the \(info.steps.count) saved callout\(info.steps.count == 1 ? "" : "s") for this exhibit?"
        a.addButton(withTitle: "Delete")
        a.addButton(withTitle: "Cancel")
        guard a.runModal() == .alertFirstButtonReturn else { return }
        updateInfo { $0.steps = [] }
        stepIndex = -1
        updatePageLabel()
    }

    func goToStep(_ i: Int) {
        guard let doc = pdfDocument, info.steps.indices.contains(i) else { NSSound.beep(); return }
        let specs: [CalloutSpec] = info.steps[i].boxes.compactMap { b in
            doc.page(at: b.page).map { CalloutSpec(page: $0, pageRect: CGRect(x: b.x, y: b.y, width: b.w, height: b.h)) }
        }
        guard let first = specs.first else { NSSound.beep(); return }
        stepIndex = i
        let show = { [weak self] in
            guard let self else { return }
            self.callouts = []
            for sp in specs where sp.page === first.page { self.addCallout(sp) }
            self.updatePageLabel()
        }
        if pdfView.currentPage === first.page {
            if stage.isShowingCallouts { closeCallouts(animated: false) }
            show()
        } else {
            closeCallouts(animated: false)
            pdfView.go(to: first.page)
            DispatchQueue.main.async(execute: show)
        }
    }

    // MARK: - Laser pointer and spotlight

    func handlePointer(at p: CGPoint) {
        guard pdfDocument != nil else { return }
        let s = surface(at: p)
        let q = pdfPoint(p, via: s)
        guard let page = pdfView.page(for: q, nearest: true) else { return }
        let pp = pdfView.convert(q, to: page)
        stage.showPointer(page: page, at: pp)
        jury?.stage.showPointer(page: page, at: pp)
    }

    func hidePointer() {
        stage.hidePointer()
        jury?.stage.hidePointer()
    }

    func setSpotlight(_ spec: CalloutSpec?) {
        spotlight = spec
        stage.spotlight = spec
        jury?.stage.spotlight = spec
    }

    // MARK: - Find

    @objc func focusSearch(_ sender: Any?) { window?.makeFirstResponder(searchField) }

    @objc func searchFieldSubmitted(_ sender: NSSearchField) {
        find(sender.stringValue)
        window?.makeFirstResponder(interactionView)   // so Return now makes a callout
    }

    /// Finds every match (case-insensitive) and shows the first. Returns the number found.
    @discardableResult
    func find(_ text: String) -> Int {
        let t = text.trimmingCharacters(in: .whitespaces)
        pdfView.highlightedSelections = nil
        guard let doc = pdfDocument, !t.isEmpty else { clearSearch(); return 0 }
        matches = doc.findString(t, withOptions: [.caseInsensitive])
        matchIndex = matches.isEmpty ? -1 : 0
        if matches.isEmpty { NSSound.beep() } else { showMatch() }
        updatePageLabel()
        return matches.count
    }

    private func clearSearch() {
        matches = []
        matchIndex = -1
        pdfView.highlightedSelections = nil
    }

    @objc func findNext(_ sender: Any?) {
        guard !matches.isEmpty else { focusSearch(nil); return }
        matchIndex = (matchIndex + 1) % matches.count
        showMatch()
    }
    @objc func findPrevious(_ sender: Any?) {
        guard !matches.isEmpty else { focusSearch(nil); return }
        matchIndex = (matchIndex - 1 + matches.count) % matches.count
        showMatch()
    }

    private func showMatch() {
        guard matches.indices.contains(matchIndex) else { return }
        let sel = matches[matchIndex]
        sel.color = NSColor.systemOrange.withAlphaComponent(0.6)
        let go = { [weak self] in
            guard let self else { return }
            if let p = sel.pages.first, p !== self.pdfView.currentPage { self.pdfView.go(to: p) }
            self.pdfView.highlightedSelections = [sel]   // presenter only; the jury never sees it
            self.updatePageLabel()
        }
        if stage.isShowingCallouts { closeCallouts(animated: false) }
        go()
    }

    /// Callout around the whole line containing the current match.
    @objc func calloutOnMatch(_ sender: Any?) {
        guard matches.indices.contains(matchIndex), let page = matches[matchIndex].pages.first else { NSSound.beep(); return }
        var r = matches[matchIndex].bounds(for: page)
        if let line = page.selectionForLine(at: CGPoint(x: r.midX, y: r.midY))?.bounds(for: page), !line.isEmpty {
            r = r.union(line)
        }
        r = r.insetBy(dx: -max(10, r.height * 0.5), dy: -max(5, r.height * 0.45))
            .intersection(page.bounds(for: pdfView.displayBox))
        guard r.width > 6, r.height > 6 else { NSSound.beep(); return }
        pdfView.highlightedSelections = nil
        if page !== pdfView.currentPage { pdfView.go(to: page) }
        addCallout(CalloutSpec(page: page, pageRect: r))
    }

    // MARK: - Redaction helpers

    /// Black boxes over every occurrence of `text`. Returns how many boxes were added.
    @discardableResult
    func redactAll(matching text: String) -> Int {
        guard let doc = pdfDocument, !text.trimmingCharacters(in: .whitespaces).isEmpty else { return 0 }
        var pages: [PDFPage] = []
        var n = 0
        for sel in doc.findString(text, withOptions: [.caseInsensitive]) {
            for page in sel.pages {
                for line in sel.selectionsByLine() where line.pages.contains(page) {
                    let r = line.bounds(for: page).insetBy(dx: -1.5, dy: -1.5)
                    guard r.width > 0, r.height > 0 else { continue }
                    let a = Self.box(r, fill: .black)
                    page.addAnnotation(a)
                    marks.append((page, a, true))
                    pages.append(page)
                    n += 1
                }
            }
        }
        if n > 0 { marksChanged(on: pages) }
        return n
    }

    @objc func redactByText(_ sender: Any?) {
        guard pdfDocument != nil else { NSSound.beep(); return }
        let a = NSAlert()
        a.messageText = "Redact every occurrence of…"
        a.informativeText = "Adds a black box over each match on every page (case-insensitive). Scanned pages have no searchable text, so they won’t match unless the PDF was OCR’d. Check the result before you save."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.placeholderString = "e.g. a name or a date of birth"
        a.accessoryView = field
        a.addButton(withTitle: "Redact")
        a.addButton(withTitle: "Cancel")
        a.window.initialFirstResponder = field
        guard a.runModal() == .alertFirstButtonReturn else { return }
        let n = redactAll(matching: field.stringValue)
        showAlert(n == 0 ? "No matches found" : "Added \(n) redaction box\(n == 1 ? "" : "es")",
                  n == 0 ? "Nothing was redacted." : "Use Save Flattened Copy to remove the text underneath permanently. ⌘Z removes boxes one at a time.")
    }

    /// Asks for the password of an encrypted PDF (up to three tries).
    private func unlock(_ doc: PDFDocument, name: String) -> Bool {
        for attempt in 0..<3 {
            let a = NSAlert()
            a.messageText = "“\(name)” is password-protected"
            a.informativeText = attempt == 0 ? "Enter the password to open it." : "That password didn't work. Try again."
            let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
            a.accessoryView = field
            a.addButton(withTitle: "Open")
            a.addButton(withTitle: "Cancel")
            a.window.initialFirstResponder = field
            guard a.runModal() == .alertFirstButtonReturn else { return false }
            if doc.unlock(withPassword: field.stringValue) { return true }
        }
        showAlert("Could not unlock \(name)", "The password was not accepted.")
        return false
    }

    private func handleDrop(_ urls: [URL]) {
        var remaining = urls[...]
        if pdfDocument == nil, let first = remaining.popFirst() { load(url: first) }
        for u in remaining { (NSApp.delegate as? AppDelegate)?.newWindow(url: u) }
    }

    private func showAlert(_ title: String, _ text: String) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        if let w = window, w.isVisible { a.beginSheetModal(for: w) } else { a.runModal() }
    }

    @objc func saveMarkedCopy(_ sender: Any?) {
        let n = redactionCount
        guard n > 0 else { save(flatten: false); return }
        let a = NSAlert()
        a.alertStyle = .warning
        a.messageText = "This exhibit has \(n) redaction box\(n == 1 ? "" : "es")."
        a.informativeText = "In a marked copy the text under a redaction box is still there: anyone can remove the box, or copy the text out. To remove that text for good, save a flattened copy instead."
        a.addButton(withTitle: "Save Flattened Copy")
        a.addButton(withTitle: "Save Marked Copy Anyway")
        a.addButton(withTitle: "Cancel")
        switch a.runModal() {
        case .alertFirstButtonReturn: save(flatten: true)
        case .alertSecondButtonReturn: save(flatten: false)
        default: break
        }
    }
    @objc func saveFlattenedCopy(_ sender: Any?) { save(flatten: true) }

    private func save(flatten: Bool) {
        guard let doc = pdfDocument, let window else { NSSound.beep(); return }
        let base = window.representedURL?.deletingPathExtension().lastPathComponent ?? "Exhibit"
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = base + (flatten ? " (flattened).pdf" : " (marked).pdf")
        panel.directoryURL = window.representedURL?.deletingLastPathComponent()
        panel.message = flatten
            ? "Each page is saved as an image with your marks burned in. Text under redaction boxes is permanently removed. Your original file is not changed."
            : "Saves a copy with your highlights, drawings and redaction boxes as PDF annotations. Redaction boxes here do NOT remove the text underneath (use Save Flattened Copy for that). Your original file is not changed."
        let box = pdfView.displayBox
        let label = info.label
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            let ok = flatten ? (Self.flattened(doc, box: box, stampLabel: label)?.write(to: url) ?? false) : doc.write(to: url)
            if !ok { self?.showAlert("Could not save \(url.lastPathComponent)", "Check that the folder is writable.") }
        }
    }

    /// Rebuilds the document with every page rendered to an image at `dpi`, marks included.
    static func flattened(_ doc: PDFDocument, box: PDFDisplayBox, dpi: CGFloat = 200, stampLabel: String? = nil) -> PDFDocument? {
        let out = PDFDocument()
        let k = dpi / 72
        for i in 0..<doc.pageCount {
            guard let page = doc.page(at: i) else { return nil }
            let size = page.bounds(for: box).applying(page.transform(for: box)).size
            let w = Int((size.width * k).rounded()), h = Int((size.height * k).rounded())
            guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
            else { return nil }
            ctx.setFillColor(NSColor.white.cgColor)
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            ctx.interpolationQuality = .high
            ctx.scaleBy(x: k, y: k)
            page.draw(with: box, to: ctx)
            if let t = Stamp.text(label: stampLabel ?? "", page: i + 1, of: doc.pageCount) {
                Stamp.draw(t, in: ctx, pageSize: size)
            }
            guard let cg = ctx.makeImage(),
                  let newPage = PDFPage(image: NSImage(cgImage: cg, size: size), options: [
                    .mediaBox: NSValue(rect: CGRect(origin: .zero, size: size)),
                    .compressionQuality: 0.85])
            else { return nil }
            out.insert(newPage, at: out.pageCount)
        }
        return out
    }

    // MARK: - Mouse input from the interaction view

    private enum Surface { case page, background, callout(Int) }

    /// What part of the screen a point (interaction-view coordinates) lands on.
    private func surface(at p: CGPoint) -> Surface {
        let o = stage.overlay
        guard o.isShowing else { return .page }
        let q = o.convert(p, from: interactionView)
        for (i, item) in o.items.enumerated().reversed() where item.target.contains(q) { return .callout(i) }
        return .background
    }

    /// Maps a screen point, through whatever surface it is on, back to the undimmed page in PDF-view coordinates.
    private func pdfPoint(_ p: CGPoint, via s: Surface) -> CGPoint {
        let o = stage.overlay
        let q = o.convert(p, from: interactionView)
        let r: CGPoint
        switch s {
        case .page: r = q
        case .background: r = o.unscaledPoint(q)
        case .callout(let i):
            let it = o.items[i]
            r = CGPoint(x: it.source.minX + (q.x - it.target.minX) * it.source.width / it.target.width,
                        y: it.source.minY + (q.y - it.target.minY) * it.source.height / it.target.height)
        }
        return pdfView.convert(r, from: o)
    }

    /// Screen points per PDF unit on a surface (keeps pen lines the same on-screen thickness).
    private func zoom(for s: Surface) -> CGFloat {
        switch s {
        case .page: return pdfView.scaleFactor
        case .background: return pdfView.scaleFactor * CalloutOverlayView.backgroundScale
        case .callout(let i):
            let it = stage.overlay.items[i]
            return pdfView.scaleFactor * it.target.width / it.source.width
        }
    }

    func handleClick(at p: CGPoint) {
        if stage.isShowingCallouts { closeCallouts(animated: true) }
        else if spotlight != nil { setSpotlight(nil) }
    }

    func handleRect(from a: CGPoint, to b: CGPoint) {
        guard pdfDocument != nil else { return }
        let s = surface(at: a)
        let pa = pdfPoint(a, via: s), pb = pdfPoint(b, via: s)
        let r = CGRect(x: min(pa.x, pb.x), y: min(pa.y, pb.y), width: abs(pa.x - pb.x), height: abs(pa.y - pb.y))
        guard let page = pdfView.page(for: CGPoint(x: r.midX, y: r.midY), nearest: true) else { return }
        let pr = pdfView.convert(r, to: page).intersection(page.bounds(for: pdfView.displayBox))
        guard pr.width > 2, pr.height > 2 else { return }
        switch tool {
        case .callout:
            guard r.width > 6, r.height > 6 else { return }
            addCallout(CalloutSpec(page: page, pageRect: pr))
        case .highlight:
            addMark(Self.box(pr, fill: NSColor.systemYellow.withAlphaComponent(0.4)), on: page)
        case .redact:
            addMark(Self.box(pr, fill: .black), on: page, isRedaction: true)
        case .spotlight:
            setSpotlight(CalloutSpec(page: page, pageRect: pr))
        case .pen, .pan, .laser:
            break
        }
    }

    func handleStroke(_ pts: [CGPoint]) {
        guard pdfDocument != nil, pts.count >= 2 else { return }
        let s = surface(at: pts[0])
        let inView = pts.map { pdfPoint($0, via: s) }
        guard let page = pdfView.page(for: inView[0], nearest: true) else { return }
        let onPage = inView.map { pdfView.convert($0, to: page) }
        addMark(Self.ink(onPage, lineWidth: 3.5 / zoom(for: s)), on: page)
    }

    static func box(_ r: CGRect, fill: NSColor) -> PDFAnnotation {
        let a = PDFAnnotation(bounds: r, forType: .square, withProperties: nil)
        a.color = fill          // matching stroke color avoids PDFKit's default black outline
        a.interiorColor = fill
        let border = PDFBorder()
        border.lineWidth = 0
        a.border = border
        return a
    }

    private static func ink(_ pts: [CGPoint], lineWidth: CGFloat) -> PDFAnnotation {
        var minX = pts[0].x, minY = pts[0].y, maxX = minX, maxY = minY
        for p in pts { minX = min(minX, p.x); minY = min(minY, p.y); maxX = max(maxX, p.x); maxY = max(maxY, p.y) }
        let pad = lineWidth * 2
        let bounds = CGRect(x: minX - pad, y: minY - pad, width: maxX - minX + 2 * pad, height: maxY - minY + 2 * pad)
        let path = NSBezierPath()
        path.move(to: CGPoint(x: pts[0].x - bounds.minX, y: pts[0].y - bounds.minY))
        for p in pts.dropFirst() { path.line(to: CGPoint(x: p.x - bounds.minX, y: p.y - bounds.minY)) }
        path.lineWidth = lineWidth
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        let a = PDFAnnotation(bounds: bounds, forType: .ink, withProperties: nil)
        a.color = .systemRed
        let border = PDFBorder()
        border.lineWidth = lineWidth
        a.border = border
        a.add(path)
        return a
    }

    // MARK: - Callouts and marks

    func addCallout(_ spec: CalloutSpec) {
        if callouts.count >= 2 { callouts[1] = spec } else { callouts.append(spec) }
        stage.setCallouts(callouts, animated: true)
        jury?.stage.setCallouts(callouts, animated: true)
    }

    func closeCallouts(animated: Bool, completion: (() -> Void)? = nil) {
        callouts = []
        jury?.stage.dismissCallouts(animated: animated)
        stage.dismissCallouts(animated: animated, completion: completion)
    }
    @objc func closeCalloutAction(_ sender: Any?) { closeCallouts(animated: true) }

    private func addMark(_ a: PDFAnnotation, on page: PDFPage, isRedaction: Bool = false) {
        page.addAnnotation(a)
        marks.append((page, a, isRedaction))
        marksChanged(on: [page])
    }

    private func marksChanged(on pages: [PDFPage]) {
        for p in pages {
            pdfView.annotationsChanged(on: p)
            jury?.stage.pdfView.annotationsChanged(on: p)
            JuryDisplayController.shared?.refreshPinned(page: p)
        }
        stage.refreshCallouts()
        jury?.stage.refreshCallouts()
    }

    @objc func undoMark(_ sender: Any?) {
        guard let last = marks.popLast() else { NSSound.beep(); return }
        last.page.removeAnnotation(last.annotation)
        marksChanged(on: [last.page])
    }
    @objc func clearMarks(_ sender: Any?) {
        let pages = marks.map(\.page)
        for m in marks { m.page.removeAnnotation(m.annotation) }
        marks.removeAll()
        marksChanged(on: pages)
    }

    // MARK: - Navigation and view

    private func navigate(_ go: @escaping () -> Void) {
        if stage.isShowingCallouts { closeCallouts(animated: true) { go() } } else { go() }
    }
    @objc func previousPage(_ sender: Any?) { navigate { self.pdfView.goToPreviousPage(nil) } }
    @objc func nextPage(_ sender: Any?) { navigate { self.pdfView.goToNextPage(nil) } }
    @objc func firstPage(_ sender: Any?) { navigate { self.pdfView.goToFirstPage(nil) } }
    @objc func lastPage(_ sender: Any?) { navigate { self.pdfView.goToLastPage(nil) } }

    @objc func toolChanged(_ sender: NSSegmentedControl) { tool = Tool(rawValue: sender.selectedSegment) ?? .callout }
    @objc func selectCalloutTool(_ sender: Any?) { tool = .callout }
    @objc func selectHighlightTool(_ sender: Any?) { tool = .highlight }
    @objc func selectPenTool(_ sender: Any?) { tool = .pen }
    @objc func selectRedactTool(_ sender: Any?) { tool = .redact }
    @objc func selectPanTool(_ sender: Any?) { tool = .pan }
    @objc func selectLaserTool(_ sender: Any?) { tool = .laser }
    @objc func selectSpotlightTool(_ sender: Any?) { tool = .spotlight }

    private func applyTool() {
        toolControl.selectedSegment = tool.rawValue
        interactionView.tool = tool
    }

    @objc func toggleThumbnails(_ sender: Any?) {
        closeCallouts(animated: false)
        let show = thumbnailView.isHidden
        thumbnailView.isHidden = !show
        thumbWidth.constant = show ? 150 : 0
    }
    @objc func zoomInPDF(_ sender: Any?) { closeCallouts(animated: false); pdfView.zoomIn(nil) }
    @objc func zoomOutPDF(_ sender: Any?) { closeCallouts(animated: false); pdfView.zoomOut(nil) }
    @objc func zoomToFit(_ sender: Any?) { closeCallouts(animated: false); pdfView.autoScales = true }

    @objc func toggleJuryDisplay(_ sender: Any?) { JuryDisplayController.toggle(from: self) }
    @objc func toggleSideBySide(_ sender: Any?) {
        guard let j = JuryDisplayController.shared else { NSSound.beep(); return }
        j.togglePin(from: self)
    }
    @objc func toggleJuryBlank(_ sender: Any?) {
        guard let j = JuryDisplayController.shared else { NSSound.beep(); return }
        j.isBlank.toggle()
    }

    @objc private func pageChanged() {
        if let s = spotlight, s.page !== pdfView.currentPage { setSpotlight(nil) }
        hidePointer()
        updatePageLabel()
        if let p = pdfView.currentPage { jury?.stage.pdfView.go(to: p) }
        updateStamp()
    }

    @objc private func updatePageLabel() {
        var parts: [String] = []
        if let doc = pdfDocument, let page = pdfView.currentPage {
            parts.append("Page \(doc.index(for: page) + 1) of \(doc.pageCount)")
            if !info.label.isEmpty { parts.append(info.label) }
            parts.append(info.status.title)
        }
        if let j = JuryDisplayController.shared {
            let state: String
            if j.source !== self { state = "other tab" }
            else if j.isBlank { state = "BLANK" }
            else if j.isHeld { state = "HELD (not admitted)" }
            else { state = "LIVE" }
            parts.append("Jury: \(state)" + (j.isSideBySide ? " · side by side" : ""))
        } else if let note = Updater.shared.statusNote {
            // Presenter's window only, and never while the jury display is up.
            parts.append(note)
        }
        if matches.indices.contains(matchIndex) { parts.append("Match \(matchIndex + 1) of \(matches.count) (Return = callout)") }
        if !info.steps.isEmpty { parts.append("Saved \(stepIndex >= 0 ? "\(stepIndex + 1)/" : "")\(info.steps.count) ([ ])") }
        pageLabel.stringValue = parts.joined(separator: "  ·  ")
        pageLabel.toolTip = pageLabel.stringValue
    }

    // MARK: - Keyboard

    private func installKeyMonitor() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.window === self.window else { return event }
            return self.handleKey(event) ? nil : event
        }
    }

    /// True while the user is typing in a text field (the search box), so single-key shortcuts stay off.
    private var isTyping: Bool {
        if let tv = window?.firstResponder as? NSTextView, tv.isEditable { return true }
        return false
    }

    private func handleKey(_ e: NSEvent) -> Bool {
        if !e.modifierFlags.intersection([.command, .control, .option]).isEmpty { return false }
        if isTyping { return false }
        switch e.keyCode {
        case 36, 76: // Return / Enter: callout on the current search match
            if matches.indices.contains(matchIndex) { calloutOnMatch(nil); return true }
            return false
        case 53: // Esc
            if stage.isShowingCallouts { closeCallouts(animated: true); return true }
            return false
        case 123, 126, 116: previousPage(nil); return true   // ← ↑ PageUp
        case 124, 125, 121, 49: nextPage(nil); return true   // → ↓ PageDown Space
        case 115: firstPage(nil); return true                // Home
        case 119: lastPage(nil); return true                 // End
        default: break
        }
        switch e.charactersIgnoringModifiers?.lowercased() {
        case "c": tool = .callout
        case "h": tool = .highlight
        case "d": tool = .pen
        case "r": tool = .redact
        case "p": tool = .pan
        case "l": tool = .laser
        case "s": tool = .spotlight
        case "b": toggleJuryBlank(nil)
        case "]": nextStep(nil)
        case "[": previousStep(nil)
        default: return false
        }
        return true
    }

    // MARK: - Menu validation

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        // Single-key shortcuts (C, H, arrows, Esc…) must not fire while typing in the search box.
        let bare = !item.keyEquivalent.isEmpty && item.keyEquivalentModifierMask.intersection([.command, .control, .option]).isEmpty
        if bare && isTyping { return false }
        guard let action = item.action else { return true }
        switch action {
        case #selector(markNotAdmitted(_:)): item.state = info.status == .notAdmitted ? .on : .off
        case #selector(markAdmitted(_:)): item.state = info.status == .admitted ? .on : .off
        case #selector(markDemonstrative(_:)): item.state = info.status == .demonstrative ? .on : .off
        case #selector(toggleRequireAdmission(_:)): item.state = Settings.requireAdmission ? .on : .off
        case #selector(toggleSideBySide(_:)):
            item.state = JuryDisplayController.shared?.isSideBySide == true ? .on : .off
            return JuryDisplayController.shared != nil
        case #selector(saveCalloutStep(_:)): return !callouts.isEmpty
        case #selector(nextStep(_:)), #selector(previousStep(_:)), #selector(clearSteps(_:)): return !info.steps.isEmpty
        case #selector(calloutOnMatch(_:)): return matches.indices.contains(matchIndex)
        default: break
        }
        if pdfDocument == nil, [#selector(setExhibitLabel(_:)), #selector(markAdmitted(_:)), #selector(markNotAdmitted(_:)),
                                #selector(markDemonstrative(_:)), #selector(toggleAdmitted(_:)), #selector(redactByText(_:)),
                                #selector(saveMarkedCopy(_:)), #selector(saveFlattenedCopy(_:))].contains(action) {
            return false
        }
        return true
    }

    // MARK: - Window delegate

    func windowDidBecomeKey(_ notification: Notification) {
        if let j = JuryDisplayController.shared, j.source !== self { j.attach(self) }
        updatePageLabel()
    }
    func windowDidResize(_ notification: Notification) { closeCallouts(animated: false) }

    func window(_ window: NSWindow, willUseFullScreenPresentationOptions proposedOptions: NSApplication.PresentationOptions = []) -> NSApplication.PresentationOptions {
        [.fullScreen, .autoHideToolbar, .autoHideMenuBar]
    }

    func windowWillClose(_ notification: Notification) {
        if let m = keyMonitor { NSEvent.removeMonitor(m) }
        keyMonitor = nil
        NotificationCenter.default.removeObserver(self)
        jury?.attach(nil)
        if JuryDisplayController.shared?.pinnedSource === self { JuryDisplayController.shared?.unpin() }
        onClose?()
        NotificationCenter.default.post(name: .exhibitInfoChanged, object: nil)
    }
}
