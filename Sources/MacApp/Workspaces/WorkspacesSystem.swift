import AppKit
import ApplicationServices
import ToolboxCore

/// The parts of the `System` gateway Workspaces uses: listing every app window (also minimised ones and hidden
/// apps), minimising, launching and hiding apps, arranging displays, running a display setup's scripts and telling a
/// waiting command line the result. In the self-test all of it is recorded and answered from stubs: no app is
/// launched, no window moves, no display changes and no script runs.
extension System {
    // MARK: Stubs

    /// Self-test: called instead of launching (adds fake windows to `stubWindows`). Returns an error text to fail.
    static var stubLaunch: ((String) -> String?)?
    /// Self-test: apps that aren't installed.
    static var stubMissingApps: Set<String> = []
    /// Self-test: apps that are running.
    static var stubRunning: [(bundleID: String, name: String)] = []

    // MARK: Windows

    /// Self-test: apps whose window list doesn't answer in time (by app name).
    static var stubSlowApps: Set<String> = []
    /// Apps whose windows didn't answer in time at the last listing (BUG 50); a capture names them.
    static var lastUnanswered: [String] = []

    /// Standard windows of every regular app on the current Space, also minimised ones and those of hidden apps.
    /// `patient` (a capture the user asked for): an app that misses the short time limit is asked again with a
    /// longer one; apps that still don't answer are listed in `lastUnanswered`, never just dropped (BUG 50).
    static func appWindows(patient: Bool = false) -> [WindowHandle] {
        if selfTest {
            lastUnanswered = stubSlowApps.sorted()
            return stubWindows.filter { $0.isAlive && !stubSlowApps.contains($0.appName) }
        }
        var out: [WindowHandle] = []
        var unanswered: [String] = []
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular && app.processIdentifier != getpid() {
            let a = AXUIElementCreateApplication(app.processIdentifier)
            var list: [AXUIElement]?
            var failed = false
            for limit in (patient ? [0.3, 1.5] : [0.3]) as [Float] {
                AXUIElementSetMessagingTimeout(a, limit)
                var v: CFTypeRef?
                let err = AXUIElementCopyAttributeValue(a, kAXWindowsAttribute as CFString, &v)
                if err == .success { list = v as? [AXUIElement]; failed = false; break }
                // "No windows" answers; anything else (no answer in time, a failure on a busy Mac) is asked again,
                // then named (run 10: every app came back empty without a word).
                failed = !(err == .noValue || err == .attributeUnsupported || err == .notImplemented)
                if !failed { break }
            }
            if failed { unanswered.append(app.localizedName ?? "?"); continue }
            var unread = false
            for el in list ?? [] {
                let w = AXWindow(el, pid: app.processIdentifier)
                if patient { AXUIElementSetMessagingTimeout(el, 1.5) }
                var sub: CFTypeRef?
                let err = AXUIElementCopyAttributeValue(el, kAXSubroleAttribute as CFString, &sub)
                if err == .success { if (sub as? String) == "AXStandardWindow" { out.append(w) } }
                else if !(err == .noValue || err == .attributeUnsupported || err == .invalidUIElement) { unread = true }
            }
            if unread { unanswered.append(app.localizedName ?? "?") }
        }
        lastUnanswered = unanswered
        return out
    }

    /// Every app window with its front-to-back place, as the planners want them.
    static func openWindows(patient: Bool = false) -> [(handle: WindowHandle, info: OpenWindow)] {
        let handles = appWindows(patient: patient)
        let order = frontToBackBounds()
        var unread: [String] = []
        defer { for n in unread where !lastUnanswered.contains(n) { lastUnanswered.append(n) } }
        return handles.compactMap { h in
            guard !systemApps.contains(h.bundleID ?? "") else { return nil }
            guard let f = h.frame else { unread.append(h.appName); return nil }
            let rank = order.firstIndex { $0.pid == h.pid && abs($0.bounds.minX - f.minX) < 2 && abs($0.bounds.minY - f.minY) < 2
                && abs($0.bounds.width - f.width) < 2 } ?? (10_000 + handles.count)
            let path = NSRunningApplication(processIdentifier: h.pid)?.bundleURL?.path ?? ""
            return (h, OpenWindow(key: h.key, bundleID: h.bundleID ?? "", appName: h.appName, appPath: selfTest ? "" : path, title: h.title,
                                  frame: f, isMinimized: h.isMinimized, isFullScreen: h.isFullScreen, isStandard: h.isStandard,
                                  canMove: h.canMove, order: rank))
        }
    }

    static func setMinimized(_ w: WindowHandle, _ on: Bool) {
        if selfTest {
            record("minimize \(w.title) \(on)")
            (w as? FakeWindow)?.isMinimized = on
            return
        }
        guard let a = w as? AXWindow else { return }
        AXUIElementSetAttributeValue(a.element, kAXMinimizedAttribute as CFString, on as CFBoolean)
    }

    // MARK: Apps

    /// Where an app is installed (by bundle id, else the saved path); nil when it can't be found.
    static func appURL(bundleID: String, path: String) -> URL? {
        if selfTest { return stubMissingApps.contains(bundleID) ? nil : URL(fileURLWithPath: "/Applications/\(bundleID).app") }
        if !bundleID.isEmpty, let u = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) { return u }
        if !path.isEmpty, FileManager.default.fileExists(atPath: path) { return URL(fileURLWithPath: path) }
        return nil
    }

    static func appIcon(bundleID: String, path: String) -> NSImage {
        if !selfTest, let u = appURL(bundleID: bundleID, path: path) { return NSWorkspace.shared.icon(forFile: u.path) }
        return NSImage(systemSymbolName: bundleID.isEmpty ? "macwindow" : "app.dashed", accessibilityDescription: nil) ?? NSImage()
    }

    static func isRunning(_ bundleID: String) -> Bool {
        if selfTest { return stubRunning.contains { $0.bundleID == bundleID } || stubWindows.contains { $0.bundleID == bundleID && $0.isAlive } }
        return !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
    }

    /// The front app (not us).
    static var frontApp: (bundleID: String, name: String)? {
        if selfTest { return stubFocused.map { ($0.bundleID ?? "", $0.appName) } }
        guard let a = NSWorkspace.shared.frontmostApplication, a.processIdentifier != getpid() else { return nil }
        return (a.bundleIdentifier ?? "", a.localizedName ?? "?")
    }

    /// Opens an app (a running single-instance app is brought forward, and asked to reopen a window), with launch
    /// arguments for a fresh start and an item (web address or file) to open. `done` gets an error text or nil.
    static func launchApp(bundleID: String, path: String, arguments: [String], openItem: String, activate: Bool, done: @escaping (String?) -> Void) {
        if selfTest {
            record("launch app \(bundleID)" + (arguments.isEmpty ? "" : " " + arguments.joined(separator: " ")) + (openItem.isEmpty ? "" : " open \(openItem)"))
            done(stubLaunch?(bundleID))
            return
        }
        guard let app = appURL(bundleID: bundleID, path: path) else { return done(L("The app can't be found.")) }
        let config = NSWorkspace.OpenConfiguration()
        config.arguments = arguments
        config.activates = activate
        config.createsNewApplicationInstance = false
        let finish: (NSRunningApplication?, Error?) -> Void = { _, error in DispatchQueue.main.async { done(error?.localizedDescription) } }
        if !openItem.isEmpty {
            let item = openItem.contains("://") ? URL(string: openItem) : URL(fileURLWithPath: (openItem as NSString).expandingTildeInPath)
            if let item {
                NSWorkspace.shared.open([item], withApplicationAt: app, configuration: config, completionHandler: finish)
                return
            }
        }
        NSWorkspace.shared.openApplication(at: app, configuration: config, completionHandler: finish)
    }

    /// Self-test: apps that are hidden.
    static var stubHiddenApps: Set<String> = []

    /// Whether an app is hidden (⌘H). Its windows can't be placed reliably until it is shown.
    static func isAppHidden(_ bundleID: String) -> Bool {
        if selfTest { return stubHiddenApps.contains(bundleID) }
        return NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first?.isHidden ?? false
    }

    /// Shows or hides an app again (around a restore of its windows).
    static func setAppHidden(_ bundleID: String, _ hidden: Bool) {
        if selfTest {
            record("\(hidden ? "hide" : "unhide") \(bundleID)")
            if hidden { stubHiddenApps.insert(bundleID) } else { stubHiddenApps.remove(bundleID) }
            return
        }
        guard let a = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first else { return }
        if hidden { a.hide() } else { a.unhide() }
    }

    /// ⇧ held right now (flips "bring windows to the front" for one use).
    static var shiftHeldNow: Bool { modifierFlagsNow & 0x20000 != 0 }

    /// Hides every regular app except the given ones (and us).
    static func hideApps(except keep: Set<String>) {
        if selfTest { return record("hide others except \(keep.sorted().joined(separator: ","))") }
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular && app.processIdentifier != getpid() {
            if !keep.contains(app.bundleIdentifier ?? "") { app.hide() }
        }
    }

    /// Brings our own app forward isn't wanted here; this activates another app (after a restore with "bring to front").
    static func activate(bundleID: String) {
        if selfTest { return record("activate \(bundleID)") }
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first?.activate()
    }

    // MARK: Displays

    /// Arranges the displays (top-left origins by display id). Changes the Mac's display arrangement.
    @discardableResult
    static func arrangeDisplays(_ origins: [String: CGPoint]) -> Bool {
        if selfTest { record("arrange displays \(origins.count)"); return true }
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(16, &ids, &count) == .success else { return false }
        var config: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&config) == .success, let config else { return false }
        for id in ids.prefix(Int(count)) {
            guard let uuid = CGDisplayCreateUUIDFromDisplayID(id).map({ CFUUIDCreateString(nil, $0.takeRetainedValue()) as String }),
                  let p = origins[uuid] else { continue }
            CGConfigureDisplayOrigin(config, id, Int32(p.x), Int32(p.y))
        }
        return CGCompleteDisplayConfiguration(config, .permanently) == .success
    }

    // MARK: Display setup scripts

    /// Runs a display setup's action. Returns an error text, or nil when it ran.
    static func runSetupAction(_ a: SetupAction) -> String? {
        if selfTest { record("run action \(a.kind.rawValue) \(a.name)"); return nil }
        switch a.kind {
        case .appleScript:
            var err: NSDictionary?
            NSAppleScript(source: a.text)?.executeAndReturnError(&err)
            return err.map { ($0[NSAppleScript.errorMessage] as? String) ?? L("The script failed.") }
        case .shell, .shortcut:
            let p = Process()
            if a.kind == .shell {
                p.executableURL = URL(fileURLWithPath: "/bin/zsh")
                p.arguments = ["-c", a.text]
            } else {
                p.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
                p.arguments = ["run", a.text.trimmingCharacters(in: .whitespacesAndNewlines)]
            }
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            do { try p.run() } catch { return error.localizedDescription }
            return nil
        }
    }

    /// Checks an AppleScript without running it. Returns the error text, or nil when it compiles.
    static func compileAppleScript(_ text: String) -> String? {
        if selfTest { record("compile script"); return text.contains("@@") ? "Syntax error" : nil }
        var err: NSDictionary?
        guard let s = NSAppleScript(source: text) else { return L("The script can't be read.") }
        if !s.compileAndReturnError(&err) { return (err?[NSAppleScript.errorMessage] as? String) ?? L("The script doesn't compile.") }
        return nil
    }

    // MARK: Files and the command line

    /// Renames or moves a file we made (launchers). In the self-test only under scratchRoot.
    static func moveFile(_ src: URL, to dst: URL) throws {
        if selfTest, !isScratch(dst) { return record("move file \(dst.lastPathComponent)") }
        try FileManager.default.moveItem(at: src, to: dst)
    }

    static func fileExists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    /// Tells a waiting command line how a launch ended.
    static func postResult(_ text: String) {
        if selfTest { return record("result \(text)") }
        DistributedNotificationCenter.default().postNotificationName(Notification.Name(AppInfo.bundleID + ".result"), object: text,
                                                                     userInfo: nil, deliverImmediately: true)
    }
}
