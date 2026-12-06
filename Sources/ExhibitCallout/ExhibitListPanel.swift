import AppKit

/// Floating list of every open exhibit: its label (editable), file, and admission status.
/// Double-click a row to bring that exhibit to the front.
final class ExhibitListPanel: NSWindowController, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
    static let shared = ExhibitListPanel()

    let table = NSTableView()
    private let requireBox = NSButton(checkboxWithTitle: "Keep exhibits that aren’t admitted off the jury screen", target: nil, action: nil)
    private(set) var rows: [DocumentWindowController] = []

    private init() {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 560, height: 320),
                            styleMask: [.titled, .closable, .resizable, .utilityWindow],
                            backing: .buffered, defer: false)
        panel.title = "Exhibit List"
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.isReleasedWhenClosed = false
        super.init(window: panel)

        for (id, title, width) in [("label", "Exhibit", 150.0), ("file", "File", 230.0), ("status", "Status", 140.0)] {
            let col = NSTableColumn(identifier: .init(id))
            col.title = title
            col.width = width
            table.addTableColumn(col)
        }
        table.dataSource = self
        table.delegate = self
        table.rowHeight = 26
        table.usesAlternatingRowBackgroundColors = true
        table.doubleAction = #selector(rowDoubleClicked)
        table.target = self

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        requireBox.target = self
        requireBox.action = #selector(requireToggled)

        let content = NSView()
        for v in [scroll, requireBox] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(v)
        }
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: content.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: requireBox.topAnchor, constant: -8),
            requireBox.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            requireBox.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -10),
        ])
        panel.contentView = content
        NotificationCenter.default.addObserver(self, selector: #selector(reload), name: .exhibitInfoChanged, object: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    func show() {
        reload()
        if window?.isVisible != true { window?.center() }
        window?.orderFront(nil)
    }

    @objc func reload() {
        let all = (NSApp.delegate as? AppDelegate)?.controllers ?? []
        rows = all.filter { $0.pdfDocument != nil }
        requireBox.state = Settings.requireAdmission ? .on : .off
        // Don't clobber a label that is being typed.
        if let editing = window?.firstResponder as? NSTextView, editing.isFieldEditor, window?.isKeyWindow == true { return }
        table.reloadData()
    }

    @objc private func requireToggled() { Settings.requireAdmission = requireBox.state == .on }

    @objc private func rowDoubleClicked() {
        guard rows.indices.contains(table.clickedRow), let w = rows[table.clickedRow].window else { return }
        w.makeKeyAndOrderFront(nil)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, viewFor col: NSTableColumn?, row: Int) -> NSView? {
        let c = rows[row]
        switch col?.identifier.rawValue {
        case "label":
            let f = NSTextField(string: c.info.label)
            f.placeholderString = "Set label…"
            f.isBordered = false
            f.drawsBackground = false
            f.tag = row
            f.delegate = self
            return f
        case "file":
            let f = NSTextField(labelWithString: c.info.fileName)
            f.lineBreakMode = .byTruncatingMiddle
            f.textColor = .secondaryLabelColor
            return f
        default:
            let p = NSPopUpButton(frame: .zero, pullsDown: false)
            p.controlSize = .small
            for s in AdmissionStatus.allCases { p.addItem(withTitle: s.title); p.lastItem?.representedObject = s.rawValue }
            p.selectItem(at: AdmissionStatus.allCases.firstIndex(of: c.info.status) ?? 0)
            p.tag = row
            p.target = self
            p.action = #selector(statusPicked(_:))
            return p
        }
    }

    @objc private func statusPicked(_ p: NSPopUpButton) {
        guard rows.indices.contains(p.tag), let raw = p.selectedItem?.representedObject as? String,
              let s = AdmissionStatus(rawValue: raw) else { return }
        rows[p.tag].setStatus(s)
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        guard let f = obj.object as? NSTextField, rows.indices.contains(f.tag) else { return }
        rows[f.tag].setLabel(f.stringValue.trimmingCharacters(in: .whitespaces))
    }
}
