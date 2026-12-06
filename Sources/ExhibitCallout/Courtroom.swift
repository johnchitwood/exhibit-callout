import AppKit

/// Safety measures that run while the jury display is open:
/// - keeps the Mac and both screens awake,
/// - optionally runs a Shortcut to turn on Do Not Disturb (and another to turn it off),
/// - starts a "jury guard": a separate, tiny process that keeps a black window behind the jury
///   display. If Exhibit Callout ever crashes, the TV shows black instead of the desktop.
enum Courtroom {
    private static var activity: NSObjectProtocol?
    private static var guardProcess: Process?

    static let focusOnShortcut = "Exhibit Callout Presenting On"
    static let focusOffShortcut = "Exhibit Callout Presenting Off"

    static var isKeepingAwake: Bool { activity != nil }
    static var isGuarding: Bool { guardProcess?.isRunning == true }

    static func juryDisplayOpened(on screen: NSScreen?, external: Bool) {
        if activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(
                options: [.idleDisplaySleepDisabled, .idleSystemSleepDisabled, .userInitiated],
                reason: "Jury display is open")
        }
        guard external, !UITestFlag.active else { return }
        runShortcut(focusOnShortcut)
        if let screen { startGuard(frame: screen.frame) }
    }

    static func juryDisplayClosed(external: Bool) {
        if let a = activity { ProcessInfo.processInfo.endActivity(a) }
        activity = nil
        stopGuard()
        if external && !UITestFlag.active { runShortcut(focusOffShortcut) }
    }

    /// Called at quit: a clean exit takes the guard down with it.
    static func appWillTerminate() { stopGuard() }

    // MARK: Do Not Disturb, through the Shortcuts app

    /// macOS has no public way for an app to switch Focus on, so we run a Shortcut the user made
    /// (Shortcuts ▸ new shortcut ▸ "Set Focus" ▸ Do Not Disturb ▸ On), if it exists.
    private static func runShortcut(_ name: String) {
        DispatchQueue.global(qos: .utility).async {
            let list = Process()
            list.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
            list.arguments = ["list"]
            let pipe = Pipe()
            list.standardOutput = pipe
            list.standardError = FileHandle.nullDevice
            guard (try? list.run()) != nil else { return }
            let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            list.waitUntilExit()
            guard out.split(separator: "\n").contains(where: { $0.trimmingCharacters(in: .whitespaces) == name }) else { return }
            let run = Process()
            run.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
            run.arguments = ["run", name]
            run.standardOutput = FileHandle.nullDevice
            run.standardError = FileHandle.nullDevice
            try? run.run()
        }
    }

    // MARK: Jury guard

    private static var pidFile: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Exhibit Callout/jury-guard.pid")
    }

    private static func startGuard(frame: CGRect) {
        stopGuard()
        killStaleGuard()
        guard let exe = Bundle.main.executableURL else { return }
        let p = Process()
        p.executableURL = exe
        p.arguments = ["--jury-guard", String(getpid()),
                       "\(frame.minX),\(frame.minY),\(frame.width),\(frame.height)"]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return }
        guardProcess = p
        try? FileManager.default.createDirectory(at: pidFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? String(p.processIdentifier).write(to: pidFile, atomically: true, encoding: .utf8)
    }

    private static func stopGuard() {
        if let p = guardProcess, p.isRunning { p.terminate() }
        guardProcess = nil
        try? FileManager.default.removeItem(at: pidFile)
    }

    /// A guard left over from a crash keeps the TV black until the jury display opens again.
    private static func killStaleGuard() {
        guard let s = try? String(contentsOf: pidFile, encoding: .utf8), let pid = Int32(s.trimmingCharacters(in: .whitespacesAndNewlines)),
              pid > 0 else { return }
        // Only kill it if it is really one of ours.
        if commandLine(of: pid).contains("--jury-guard") { kill(pid, SIGTERM) }
    }

    private static func commandLine(of pid: Int32) -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/ps")
        p.arguments = ["-p", String(pid), "-o", "args="]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return "" }
        let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        p.waitUntilExit()
        return out
    }
}

enum UITestFlag {
    static let active = CommandLine.arguments.contains("--uitest") || CommandLine.arguments.contains("--selftest")
}

/// `ExhibitCallout --jury-guard <parent pid> <x,y,w,h>`: a separate background process that keeps a
/// black window on the jury screen, below the real jury display. It quits when the parent quits
/// normally (the parent terminates it). If the parent dies instead, the black window stays up,
/// so the jury sees black and not the desktop, until the jury display is opened again or
/// someone clicks the black screen.
enum JuryGuard {
    static func runIfRequested() {
        let a = CommandLine.arguments
        guard let i = a.firstIndex(of: "--jury-guard"), a.count > i + 2, let parent = Int32(a[i + 1]) else { return }
        let n = a[i + 2].split(separator: ",").compactMap { Double($0) }
        guard n.count == 4 else { exit(1) }
        let frame = CGRect(x: n[0], y: n[1], width: n[2], height: n[3])

        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)    // no Dock icon or menu bar
        let w = GuardWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        w.setFrame(frame, display: true)
        w.backgroundColor = .black
        w.level = .floating                    // below the jury display (status-bar level)
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        w.hidesOnDeactivate = false
        w.isReleasedWhenClosed = false
        w.orderFrontRegardless()

        final class Flag { var parentGone = false }
        let flag = Flag()
        Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in
            if !flag.parentGone && kill(parent, 0) != 0 {
                flag.parentGone = true
                w.level = .statusBar           // now nothing else is there; keep the TV black
                w.orderFrontRegardless()
                w.onClick = { exit(0) }
            }
            if !NSScreen.screens.contains(where: { $0.frame.intersects(frame) }) { exit(0) }  // TV unplugged
        }
        signal(SIGTERM, SIG_DFL)
        app.run()
        exit(0)
    }

    final class GuardWindow: NSWindow {
        var onClick: (() -> Void)?
        override var canBecomeKey: Bool { false }
        override func mouseDown(with event: NSEvent) { onClick?() }
    }
}
