import AppKit
import UniformTypeIdentifiers

final class AppDelegate: NSObject, NSApplicationDelegate {
    private(set) var controllers: [DocumentWindowController] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = true
        buildMenu()
        if let (pdf, out) = UITest.requested() {
            UITest.start(controller: newWindow(url: pdf), out: out)
            return
        }
        if controllers.isEmpty { newWindow(url: nil) }
        NSApp.activate(ignoringOtherApps: true)
        Updater.shared.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        Courtroom.appWillTerminate()
        Updater.shared.installOnQuitIfReady()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        urls.forEach(open)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func open(_ url: URL) {
        if let empty = controllers.first(where: { $0.pdfDocument == nil }) {
            empty.load(url: url)
            empty.showWindow(nil)
        } else {
            newWindow(url: url)
        }
    }

    @discardableResult
    func newWindow(url: URL?) -> DocumentWindowController {
        let c = DocumentWindowController()
        c.onClose = { [weak self, weak c] in self?.controllers.removeAll { $0 === c } }
        controllers.append(c)
        if let url { c.load(url: url) }
        c.showWindow(nil)
        return c
    }

    @objc func openDocument(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf, .image]
        panel.allowsMultipleSelection = true
        panel.message = "Choose one or more exhibits: PDFs or photos (each opens in its own tab)"
        guard panel.runModal() == .OK else { return }
        panel.urls.forEach(open)
    }

    // MARK: - Menu

    private func buildMenu() {
        let main = NSMenu()

        func submenu(_ title: String) -> NSMenu {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let menu = NSMenu(title: title)
            item.submenu = menu
            main.addItem(item)
            return menu
        }
        func add(_ menu: NSMenu, _ title: String, _ action: Selector?, _ key: String,
                 _ mods: NSEvent.ModifierFlags = .command, target: AnyObject? = nil) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = mods
            item.target = target
            menu.addItem(item)
        }

        let appMenu = submenu("Exhibit Callout")
        add(appMenu, "About Exhibit Callout", #selector(NSApplication.orderFrontStandardAboutPanel(_:)), "")
        add(appMenu, "Check for Updates…", #selector(Updater.checkForUpdates(_:)), "", target: Updater.shared)
        add(appMenu, "Update Settings…", #selector(Updater.showSettings(_:)), "", target: Updater.shared)
        appMenu.addItem(.separator())
        add(appMenu, "Hide Exhibit Callout", #selector(NSApplication.hide(_:)), "h")
        add(appMenu, "Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option])
        add(appMenu, "Show All", #selector(NSApplication.unhideAllApplications(_:)), "")
        appMenu.addItem(.separator())
        add(appMenu, "Quit Exhibit Callout", #selector(NSApplication.terminate(_:)), "q")

        let file = submenu("File")
        add(file, "Open…", #selector(openDocument(_:)), "o", target: self)
        file.addItem(.separator())
        add(file, "Save Marked Copy…", #selector(DocumentWindowController.saveMarkedCopy(_:)), "s")
        add(file, "Save Flattened Copy (burns in redactions and stamp)…", #selector(DocumentWindowController.saveFlattenedCopy(_:)), "s", [.command, .shift])
        file.addItem(.separator())
        add(file, "Close", #selector(NSWindow.performClose(_:)), "w")

        let edit = submenu("Edit")
        add(edit, "Undo Last Mark", #selector(DocumentWindowController.undoMark(_:)), "z")
        add(edit, "Clear All Marks", #selector(DocumentWindowController.clearMarks(_:)), "k", [.command, .shift])
        edit.addItem(.separator())
        add(edit, "Redact Every Occurrence of…", #selector(DocumentWindowController.redactByText(_:)), "r", [.command, .shift])
        edit.addItem(.separator())
        add(edit, "Find…", #selector(DocumentWindowController.focusSearch(_:)), "f")
        add(edit, "Find Next", #selector(DocumentWindowController.findNext(_:)), "g")
        add(edit, "Find Previous", #selector(DocumentWindowController.findPrevious(_:)), "g", [.command, .shift])
        add(edit, "Callout on Found Line", #selector(DocumentWindowController.calloutOnMatch(_:)), "\r", [])

        let tools = submenu("Tools")
        add(tools, "Callout", #selector(DocumentWindowController.selectCalloutTool(_:)), "c", [])
        add(tools, "Highlight", #selector(DocumentWindowController.selectHighlightTool(_:)), "h", [])
        add(tools, "Draw", #selector(DocumentWindowController.selectPenTool(_:)), "d", [])
        add(tools, "Redact", #selector(DocumentWindowController.selectRedactTool(_:)), "r", [])
        add(tools, "Pan / Scroll", #selector(DocumentWindowController.selectPanTool(_:)), "p", [])
        add(tools, "Laser Pointer", #selector(DocumentWindowController.selectLaserTool(_:)), "l", [])
        add(tools, "Spotlight", #selector(DocumentWindowController.selectSpotlightTool(_:)), "s", [])
        tools.addItem(.separator())
        add(tools, "Close Callout", #selector(DocumentWindowController.closeCalloutAction(_:)), "\u{1b}", [])

        let view = submenu("View")
        add(view, "Show/Hide Page Thumbnails", #selector(DocumentWindowController.toggleThumbnails(_:)), "s", [.command, .control])
        view.addItem(.separator())
        add(view, "Zoom In", #selector(DocumentWindowController.zoomInPDF(_:)), "=")
        add(view, "Zoom Out", #selector(DocumentWindowController.zoomOutPDF(_:)), "-")
        add(view, "Fit Page", #selector(DocumentWindowController.zoomToFit(_:)), "0")
        view.addItem(.separator())
        add(view, "Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control])

        let jury = submenu("Jury")
        add(jury, "Show/Hide Jury Display", #selector(DocumentWindowController.toggleJuryDisplay(_:)), "j", [.command, .shift])
        add(jury, "Blank/Unblank Jury Screen", #selector(DocumentWindowController.toggleJuryBlank(_:)), "b", [])
        add(jury, "Side by Side: Pin This Page on the Left", #selector(DocumentWindowController.toggleSideBySide(_:)), "j", [.command, .shift, .option])
        jury.addItem(.separator())
        add(jury, "Keep Exhibits That Aren’t Admitted Off the Jury Screen", #selector(DocumentWindowController.toggleRequireAdmission(_:)), "")

        let exhibit = submenu("Exhibit")
        add(exhibit, "Set Exhibit Label…", #selector(DocumentWindowController.setExhibitLabel(_:)), "l", [.command, .shift])
        add(exhibit, "Not Admitted", #selector(DocumentWindowController.markNotAdmitted(_:)), "")
        add(exhibit, "Admitted", #selector(DocumentWindowController.markAdmitted(_:)), "a", [.command, .shift])
        add(exhibit, "Demonstrative", #selector(DocumentWindowController.markDemonstrative(_:)), "")
        exhibit.addItem(.separator())
        add(exhibit, "Save Current Callouts as a Step", #selector(DocumentWindowController.saveCalloutStep(_:)), "s", [.command, .option])
        add(exhibit, "Next Saved Callout", #selector(DocumentWindowController.nextStep(_:)), "]", [])
        add(exhibit, "Previous Saved Callout", #selector(DocumentWindowController.previousStep(_:)), "[", [])
        add(exhibit, "Delete Saved Callouts…", #selector(DocumentWindowController.clearSteps(_:)), "")
        exhibit.addItem(.separator())
        add(exhibit, "Exhibit List", #selector(DocumentWindowController.showExhibitList(_:)), "e", [.command, .shift])

        let go = submenu("Go")
        add(go, "Next Page", #selector(DocumentWindowController.nextPage(_:)), String(UnicodeScalar(NSRightArrowFunctionKey)!), [])
        add(go, "Previous Page", #selector(DocumentWindowController.previousPage(_:)), String(UnicodeScalar(NSLeftArrowFunctionKey)!), [])
        add(go, "First Page", #selector(DocumentWindowController.firstPage(_:)), String(UnicodeScalar(NSHomeFunctionKey)!), [])
        add(go, "Last Page", #selector(DocumentWindowController.lastPage(_:)), String(UnicodeScalar(NSEndFunctionKey)!), [])

        let window = submenu("Window")
        add(window, "Minimize", #selector(NSWindow.performMiniaturize(_:)), "m")
        add(window, "Zoom", #selector(NSWindow.performZoom(_:)), "")
        NSApp.windowsMenu = window

        NSApp.mainMenu = main
    }
}
