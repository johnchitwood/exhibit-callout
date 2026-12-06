import AppKit
import CryptoKit
import PDFKit

/// Whether an exhibit may be shown to the jury.
enum AdmissionStatus: String, Codable, CaseIterable {
    case notAdmitted, admitted, demonstrative

    var title: String {
        switch self {
        case .notAdmitted: return "Not admitted"
        case .admitted: return "Admitted"
        case .demonstrative: return "Demonstrative"
        }
    }
    var mayShowJury: Bool { self != .notAdmitted }
}

/// One saved callout "step": up to two boxes, each on a page (stored by page index, PDF page space).
struct SavedStep: Codable, Equatable {
    struct Box: Codable, Equatable { var page: Int; var x, y, w, h: Double }
    var boxes: [Box]
}

/// What the app remembers about one exhibit file: its label, admission status and saved callouts.
/// Kept in ~/Library/Application Support/Exhibit Callout/Exhibits/<sha256 of the file>.json, so it
/// follows the file's contents (not its name or folder) and the exhibit itself is never modified.
struct ExhibitInfo: Codable, Equatable {
    var fileName: String = ""
    var label: String = ""
    var status: AdmissionStatus = .notAdmitted
    var steps: [SavedStep] = []
}

enum ExhibitStore {
    static var folder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Exhibit Callout/Exhibits", isDirectory: true)
    }

    /// Test mode keeps its records in memory only.
    static var inMemory = CommandLine.arguments.contains("--uitest") || CommandLine.arguments.contains("--selftest")
    private static var memory: [String: ExhibitInfo] = [:]

    static func key(for url: URL) -> String? {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func load(_ key: String) -> ExhibitInfo? {
        if inMemory { return memory[key] }
        let url = folder.appendingPathComponent(key + ".json")
        guard let d = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(ExhibitInfo.self, from: d)
    }

    static func save(_ info: ExhibitInfo, key: String) {
        if inMemory { memory[key] = info; return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if let d = try? JSONEncoder().encode(info) {
            try? d.write(to: folder.appendingPathComponent(key + ".json"), options: .atomic)
        }
    }
}

extension Notification.Name {
    /// Posted when any open exhibit's label, status or saved steps change.
    static let exhibitInfoChanged = Notification.Name("ExhibitCalloutExhibitInfoChanged")
}

enum Settings {
    /// Keep exhibits that are not admitted off the jury display. On by default.
    static var requireAdmission: Bool {
        get { UserDefaults.standard.object(forKey: "RequireAdmission") as? Bool ?? true }
        set {
            UserDefaults.standard.set(newValue, forKey: "RequireAdmission")
            NotificationCenter.default.post(name: .exhibitInfoChanged, object: nil)
        }
    }
}

/// Draws the exhibit stamp ("State's Ex. 12 · p. 3") into a page-sized context, bottom right.
enum Stamp {
    static func text(label: String, page: Int, of count: Int) -> String? {
        let l = label.trimmingCharacters(in: .whitespaces)
        guard !l.isEmpty else { return nil }
        return count > 1 ? "\(l)  ·  p. \(page) of \(count)" : l
    }

    /// `size` is the page size in points; the context's origin is the page's lower left.
    static func draw(_ text: String, in ctx: CGContext, pageSize size: CGSize) {
        let fontSize = max(9, min(size.width, size.height) * 0.022)
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.boldSystemFont(ofSize: fontSize), .foregroundColor: NSColor.black]
        let str = NSAttributedString(string: text, attributes: attrs)
        let ts = str.size()
        let pad = fontSize * 0.45, margin = fontSize * 2.4
        let box = CGRect(x: size.width - margin - ts.width - 2 * pad, y: margin,
                         width: ts.width + 2 * pad, height: ts.height + pad)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSColor.white.setFill()
        let path = NSBezierPath(roundedRect: box, xRadius: 3, yRadius: 3)
        path.fill()
        NSColor.black.setStroke()
        path.lineWidth = max(1, fontSize * 0.08)
        path.stroke()
        str.draw(at: CGPoint(x: box.minX + pad, y: box.minY + pad / 2))
        NSGraphicsContext.restoreGraphicsState()
    }
}
