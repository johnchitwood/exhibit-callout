import AppKit
import CryptoKit
import Security

extension Notification.Name {
    static let updaterStateChanged = Notification.Name("ExhibitCalloutUpdaterStateChanged")
}

/// Updates from GitHub Releases.
///
/// Rules, because this app runs in front of a jury:
/// - Nothing ever pops up on its own. A background check only downloads and verifies; it never
///   shows an alert, never takes focus and never restarts the app.
/// - No check or download starts while the jury display is open or a window is full screen.
/// - A downloaded update is installed only when John quits the app (if "Install when quitting"
///   is on) or when he picks "Install Update and Relaunch", which is refused while presenting.
/// - The version being replaced is kept, so it can be put back by hand if an update misbehaves.
///
/// The repository is private, so reading its releases needs a GitHub token (a fine-grained
/// token with read-only "Contents" access to this one repository). It is kept in the Keychain.
/// If the repository is made public, no token is needed.
final class Updater: NSObject {
    static let shared = Updater()

    struct Release: Equatable {
        let version: String
        let tag: String
        let notes: String
        let zipAssetURL: URL      // API asset URL (works for private repos with a token)
        let sha256AssetURL: URL?
        let htmlURL: URL?
    }

    enum State: Equatable {
        case idle, checking, upToDate
        case downloading(Release)
        case ready(Release, app: URL)
        case failed(String)
    }

    private(set) var state: State = .idle {
        didSet { NotificationCenter.default.post(name: .updaterStateChanged, object: self) }
    }

    // MARK: settings

    private let defaults = UserDefaults.standard
    var checksAutomatically: Bool {
        get { defaults.object(forKey: "UpdaterChecksAutomatically") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "UpdaterChecksAutomatically"); scheduleBackgroundChecks() }
    }
    var installsOnQuit: Bool {
        get { defaults.object(forKey: "UpdaterInstallsOnQuit") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "UpdaterInstallsOnQuit") }
    }
    private var lastCheck: Date? {
        get { defaults.object(forKey: "UpdaterLastCheck") as? Date }
        set { defaults.set(newValue, forKey: "UpdaterLastCheck") }
    }

    var repo: String {
        Bundle.main.object(forInfoDictionaryKey: "ECUpdateRepository") as? String ?? "johnchitwood/exhibit-callout"
    }
    var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    /// True while anything is being shown to the jury, or the presenter is in full screen.
    var isPresenting: Bool {
        JuryDisplayController.shared != nil || NSApp.windows.contains { $0.styleMask.contains(.fullScreen) }
    }

    private var timer: Timer?
    private var runningTask: Task<Void, Never>?

    // MARK: lifecycle

    /// Called once at launch. The first check waits a minute so it never competes with opening exhibits.
    func start() {
        guard !CommandLine.arguments.contains("--uitest"), !CommandLine.arguments.contains("--selftest") else { return }
        cleanUpOldDownloads()
        scheduleBackgroundChecks()
    }

    private func scheduleBackgroundChecks() {
        timer?.invalidate(); timer = nil
        guard checksAutomatically else { return }
        // Every 15 minutes, see whether a check is due (at most one real check per 12 hours).
        timer = Timer.scheduledTimer(withTimeInterval: 15 * 60, repeats: true) { [weak self] _ in self?.backgroundTick() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) { [weak self] in self?.backgroundTick() }
    }

    private func backgroundTick() {
        guard checksAutomatically, !isPresenting else { return }
        switch state { case .checking, .downloading, .ready: return; default: break }
        if let last = lastCheck, Date().timeIntervalSince(last) < 12 * 3600 { return }
        check(userInitiated: false)
    }

    // MARK: checking

    func check(userInitiated: Bool) {
        runningTask?.cancel()
        state = .checking
        runningTask = Task { @MainActor in
            do {
                let release = try await fetchLatestRelease()
                lastCheck = Date()
                guard Self.isNewer(release.version, than: currentVersion) else {
                    state = .upToDate
                    if userInitiated { inform("Exhibit Callout is up to date.", "You have version \(currentVersion), the newest release.") }
                    return
                }
                if !userInitiated && isPresenting { state = .idle; return }
                state = .downloading(release)
                let app = try await download(release)
                state = .ready(release, app: app)
                if userInitiated { offerInstall(release) }
            } catch is CancellationError {
                state = .idle
            } catch {
                state = .failed(error.localizedDescription)
                if userInitiated { inform("Couldn’t check for updates.", error.localizedDescription) }
            }
        }
    }

    enum UpdateError: LocalizedError {
        case needsToken, http(Int), noAsset, checksumMismatch, badBundle(String), notWritable(String)
        var errorDescription: String? {
            switch self {
            case .needsToken: return "GitHub refused the request. The repository is private, so add a read-only GitHub token in Update Settings."
            case .http(let c): return "GitHub answered with HTTP \(c)."
            case .noAsset: return "The newest release has no ExhibitCallout .zip attached."
            case .checksumMismatch: return "The download did not match its published SHA-256 checksum, so it was thrown away."
            case .badBundle(let why): return "The downloaded app failed verification: \(why)"
            case .notWritable(let path): return "Exhibit Callout can’t replace itself at \(path). Move the app into your Applications folder and try again."
            }
        }
    }

    private func apiRequest(_ url: URL, accept: String) -> URLRequest {
        var r = URLRequest(url: url, timeoutInterval: 60)
        r.setValue(accept, forHTTPHeaderField: "Accept")
        r.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        r.setValue("ExhibitCallout/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        if let t = Keychain.token, !t.isEmpty { r.setValue("Bearer \(t)", forHTTPHeaderField: "Authorization") }
        return r
    }

    private func fetchLatestRelease() async throws -> Release {
        let url = URL(string: "https://api.github.com/repos/\(repo)/releases/latest")!
        let (data, resp) = try await URLSession.shared.data(for: apiRequest(url, accept: "application/vnd.github+json"))
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        // A private repo answers 404 (not 401) to a request without a valid token.
        if code == 401 || code == 403 || (code == 404 && (Keychain.token ?? "").isEmpty) { throw UpdateError.needsToken }
        guard code == 200 else { throw UpdateError.http(code) }
        guard let r = Self.parseRelease(data) else { throw UpdateError.noAsset }
        return r
    }

    /// Picks the app zip (and its .sha256, if any) out of a GitHub "release" JSON object.
    static func parseRelease(_ data: Data) -> Release? {
        guard let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = j["tag_name"] as? String,
              (j["draft"] as? Bool) != true, (j["prerelease"] as? Bool) != true else { return nil }
        let assets = (j["assets"] as? [[String: Any]]) ?? []
        func asset(_ match: (String) -> Bool) -> URL? {
            assets.first { match(($0["name"] as? String ?? "").lowercased()) }
                .flatMap { $0["url"] as? String }.flatMap(URL.init(string:))
        }
        guard let zip = asset({ $0.hasPrefix("exhibitcallout") && $0.hasSuffix(".zip") }) else { return nil }
        let version = tag.hasPrefix("v") || tag.hasPrefix("V") ? String(tag.dropFirst()) : tag
        return Release(version: version, tag: tag, notes: j["body"] as? String ?? "",
                       zipAssetURL: zip,
                       sha256AssetURL: asset({ $0.hasPrefix("exhibitcallout") && $0.hasSuffix(".zip.sha256") }),
                       htmlURL: (j["html_url"] as? String).flatMap(URL.init(string:)))
    }

    /// Numeric dotted-version comparison: 1.10 > 1.9, 1.2 == 1.2.0.
    static func isNewer(_ a: String, than b: String) -> Bool {
        func parts(_ s: String) -> [Int] { s.split(separator: ".").map { Int($0.prefix { $0.isNumber }) ?? 0 } }
        var x = parts(a), y = parts(b)
        while x.count < y.count { x.append(0) }
        while y.count < x.count { y.append(0) }
        return x.lexicographicallyPrecedes(y) == false && x != y
    }

    // MARK: signing

    /// The Apple team that must have signed an update: ECUpdateTeamID in Info.plist if set,
    /// otherwise the team that signed this copy of the app. Nil while the app is only ad-hoc signed.
    var expectedTeamID: String? {
        if let t = Bundle.main.object(forInfoDictionaryKey: "ECUpdateTeamID") as? String, !t.isEmpty { return t }
        return Self.runningTeamID
    }

    static var runningTeamID: String? {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return nil }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let dict = info as? [String: Any] else { return nil }
        return dict[kSecCodeInfoTeamIdentifier as String] as? String
    }

    /// Code requirement: signed through Apple's Developer ID chain by this team.
    static func requirement(team: String) -> String {
        "anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] and certificate leaf[field.1.2.840.113635.100.6.1.13] and certificate leaf[subject.OU] = \"\(team)\""
    }

    // MARK: download + verify

    private var updatesDir: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Exhibit Callout/Updates", isDirectory: true)
    }
    var previousVersionDir: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Exhibit Callout/Previous Version", isDirectory: true)
    }

    private func cleanUpOldDownloads() { try? FileManager.default.removeItem(at: updatesDir) }

    private func download(_ release: Release) async throws -> URL {
        let fm = FileManager.default
        let dir = updatesDir.appendingPathComponent(release.version, isDirectory: true)
        try? fm.removeItem(at: dir)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)

        let redirect = StripAuthOnRedirect()
        let (tmp, resp) = try await URLSession.shared.download(for: apiRequest(release.zipAssetURL, accept: "application/octet-stream"), delegate: redirect)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else { throw code == 401 || code == 403 || code == 404 ? UpdateError.needsToken : UpdateError.http(code) }
        let zip = dir.appendingPathComponent("update.zip")
        try fm.moveItem(at: tmp, to: zip)

        if let shaURL = release.sha256AssetURL {
            let (d, r) = try await URLSession.shared.data(for: apiRequest(shaURL, accept: "application/octet-stream"), delegate: redirect)
            guard (r as? HTTPURLResponse)?.statusCode == 200,
                  let expected = String(data: d, encoding: .utf8)?.split(whereSeparator: { $0 == " " || $0 == "\n" }).first?.lowercased()
            else { throw UpdateError.checksumMismatch }
            let actual = SHA256.hash(data: try Data(contentsOf: zip, options: .mappedIfSafe)).map { String(format: "%02x", $0) }.joined()
            guard actual == expected else { throw UpdateError.checksumMismatch }
        }

        try await run("/usr/bin/ditto", ["-x", "-k", zip.path, dir.path])
        guard let app = try fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil).first(where: { $0.pathExtension == "app" })
        else { throw UpdateError.badBundle("no .app inside the zip") }
        let info = Bundle(url: app)?.infoDictionary ?? [:]
        guard info["CFBundleIdentifier"] as? String == Bundle.main.bundleIdentifier else { throw UpdateError.badBundle("different bundle identifier") }
        guard info["CFBundleShortVersionString"] as? String == release.version else { throw UpdateError.badBundle("version inside the app doesn’t match the release") }
        do { try await run("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path]) }
        catch { throw UpdateError.badBundle("code signature check failed") }
        // Once the app is signed with a Developer ID, only accept updates signed by the same team.
        if let team = expectedTeamID {
            do { try await run("/usr/bin/codesign", ["--verify", "--deep", "--strict", "-R=" + Self.requirement(team: team), app.path]) }
            catch { throw UpdateError.badBundle("it isn’t signed with your Developer ID (team \(team))") }
        }
        // Downloaded by this app, not a browser, so no quarantine flag is expected; remove one anyway.
        _ = try? await run("/usr/bin/xattr", ["-dr", "com.apple.quarantine", app.path])
        return app
    }

    @discardableResult
    private func run(_ tool: String, _ args: [String]) async throws -> Int32 {
        try await withCheckedThrowingContinuation { cont in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: tool)
            p.arguments = args
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            p.terminationHandler = { p in
                p.terminationStatus == 0 ? cont.resume(returning: 0)
                    : cont.resume(throwing: NSError(domain: tool, code: Int(p.terminationStatus)))
            }
            do { try p.run() } catch { cont.resume(throwing: error) }
        }
    }

    // MARK: installing

    /// Can the running app's bundle be swapped out?
    func installBlocker() -> String? {
        let bundle = Bundle.main.bundleURL
        guard bundle.pathExtension == "app" else { return "Exhibit Callout isn’t running from an app bundle." }
        if bundle.path.contains("/AppTranslocation/") { return UpdateError.notWritable(bundle.path).errorDescription }
        let parent = bundle.deletingLastPathComponent().path
        guard FileManager.default.isWritableFile(atPath: parent) else { return UpdateError.notWritable(parent).errorDescription }
        return nil
    }

    @objc func installAndRelaunch(_ sender: Any?) {
        guard case .ready(let release, let app) = state else { check(userInitiated: true); return }
        if isPresenting {
            inform("Finish presenting first.", "Close the jury display and leave full screen, then choose Install Update again. Nothing was changed.")
            return
        }
        if let why = installBlocker() { inform("Can’t install the update.", why); return }
        let a = NSAlert()
        a.messageText = "Install Exhibit Callout \(release.version) and relaunch?"
        a.informativeText = "Your marks are kept only in memory. Save a marked or flattened copy of any exhibit you need before continuing."
        a.addButton(withTitle: "Install and Relaunch")
        a.addButton(withTitle: "Cancel")
        guard a.runModal() == .alertFirstButtonReturn else { return }
        launchInstaller(app: app, relaunch: true)
        NSApp.terminate(nil)
    }

    /// Called from applicationWillTerminate. Installs silently after the app has quit.
    func installOnQuitIfReady() {
        guard installsOnQuit, case .ready(_, let app) = state, installBlocker() == nil else { return }
        launchInstaller(app: app, relaunch: false)
    }

    private var installerLaunched = false

    /// A small shell script waits for this process to exit, moves the current app aside
    /// (kept in Application Support as the previous version), moves the new one into place
    /// and, if asked, reopens it. If the swap fails it puts the old app back.
    private func launchInstaller(app: URL, relaunch: Bool) {
        guard !installerLaunched else { return }
        installerLaunched = true
        let script = """
        PID="$1"; NEW="$2"; DEST="$3"; PREV_DIR="$4"; RELAUNCH="$5"
        for i in $(seq 1 600); do kill -0 "$PID" 2>/dev/null || break; sleep 0.2; done
        mkdir -p "$PREV_DIR"
        PREV="$PREV_DIR/$(basename "$DEST")"
        rm -rf "$PREV"
        if mv "$DEST" "$PREV"; then
          if ! mv "$NEW" "$DEST"; then mv "$PREV" "$DEST"; fi
        fi
        [ "$RELAUNCH" = "1" ] && open "$DEST"
        exit 0
        """
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = ["-c", script, "installer", String(getpid()), app.path, Bundle.main.bundleURL.path,
                       previousVersionDir.path, relaunch ? "1" : "0"]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try? p.run()
    }

    // MARK: UI (only ever shown after John asks for it)

    private func offerInstall(_ r: Release) {
        let a = NSAlert()
        a.messageText = "Exhibit Callout \(r.version) is ready to install."
        a.informativeText = "You have \(currentVersion).\n\n" + String(r.notes.prefix(800)) +
            (installsOnQuit ? "\n\nIf you don’t install now, it installs the next time you quit." : "")
        a.addButton(withTitle: "Install and Relaunch")
        a.addButton(withTitle: "Later")
        if a.runModal() == .alertFirstButtonReturn { installAndRelaunch(nil) }
    }

    private func inform(_ title: String, _ text: String) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        a.runModal()
    }

    @objc func checkForUpdates(_ sender: Any?) {
        if case .ready(let r, _) = state { offerInstall(r); return }
        check(userInitiated: true)
    }

    @objc func showSettings(_ sender: Any?) {
        let a = NSAlert()
        a.messageText = "Update Settings"
        a.informativeText = """
        Updates come from GitHub releases of \(repo). Because that repository is private, paste a fine-grained GitHub token with read-only “Contents” access to just this repository. It is stored in your Keychain. Leave it blank if the repository is public.

        Updates never start while the jury display is open or you are in full screen, and never install while the app is running.
        """
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 340, height: 24))
        field.placeholderString = Keychain.token == nil ? "github_pat_…" : "Token saved (type to replace)"
        let auto = NSButton(checkboxWithTitle: "Check for updates automatically", target: nil, action: nil)
        auto.state = checksAutomatically ? .on : .off
        let onQuit = NSButton(checkboxWithTitle: "Install downloaded updates when I quit", target: nil, action: nil)
        onQuit.state = installsOnQuit ? .on : .off
        let clear = NSButton(checkboxWithTitle: "Remove saved token", target: nil, action: nil)
        clear.isHidden = Keychain.token == nil
        [field, auto, onQuit, clear].forEach(stack.addArrangedSubview)
        field.widthAnchor.constraint(equalToConstant: 340).isActive = true
        stack.frame = NSRect(x: 0, y: 0, width: 340, height: 100)
        a.accessoryView = stack
        a.addButton(withTitle: "Save")
        a.addButton(withTitle: "Cancel")
        a.window.initialFirstResponder = field
        guard a.runModal() == .alertFirstButtonReturn else { return }
        let t = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if clear.state == .on { Keychain.token = nil } else if !t.isEmpty { Keychain.token = t }
        installsOnQuit = onQuit.state == .on
        checksAutomatically = auto.state == .on
    }

    /// Short text for the presenter's status line; nil when there is nothing to say.
    var statusNote: String? {
        if case .ready(let r, _) = state { return installsOnQuit ? "Update \(r.version) installs when you quit" : "Update \(r.version) ready" }
        return nil
    }

    var menuTitle: String {
        if case .ready(let r, _) = state { return "Install Update \(r.version)…" }
        return "Check for Updates…"
    }
}

extension Updater: NSMenuItemValidation {
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(checkForUpdates(_:)) {
            item.title = menuTitle
            switch state { case .checking, .downloading: return false; default: return true }
        }
        return true
    }
}

/// GitHub answers an asset download with a redirect to a signed storage URL; that host rejects
/// requests that still carry the GitHub token, and the token shouldn't leave github.com anyway.
private final class StripAuthOnRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        var r = request
        if r.url?.host != "api.github.com" { r.setValue(nil, forHTTPHeaderField: "Authorization") }
        return r
    }
}

/// The GitHub token, in the login Keychain.
enum Keychain {
    private static let service = "law.chitwood.ExhibitCallout.github-token"
    private static let account = "updates"

    static var token: String? {
        get {
            let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecAttrAccount as String: account, kSecReturnData as String: true,
                                    kSecMatchLimit as String: kSecMatchLimitOne]
            var out: CFTypeRef?
            guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
            return String(data: d, encoding: .utf8)
        }
        set {
            let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecAttrAccount as String: account]
            SecItemDelete(q as CFDictionary)
            guard let v = newValue, let d = v.data(using: .utf8) else { return }
            var add = q
            add[kSecValueData as String] = d
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            SecItemAdd(add as CFDictionary, nil)
        }
    }
}
