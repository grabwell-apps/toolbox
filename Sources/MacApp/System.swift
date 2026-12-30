import AppKit
import ApplicationServices
import Carbon.HIToolbox
import IOKit.hid
import ServiceManagement
import ToolboxCore
import UserNotifications

/// Everything that reaches outside the app goes through here: opening links, files and System Settings, revealing
/// in Finder, the clipboard, sounds, notifications, admin prompts, login items, the Dock icon, the menu bar item,
/// global shortcuts, web requests, writes outside the app's own folders, relaunching. While the self-test or
/// snapshot runs, it only records (and answers from stubs), so tests never touch the Mac.
enum System {
    static var selfTest = false
    static private(set) var recorded: [String] = []
    static func record(_ s: String) { recorded.append(s) }
    static func resetRecorded() { recorded = [] }
    static func didRecord(_ prefix: String) -> Bool { recorded.contains { $0.hasPrefix(prefix) } }

    /// The clipboard: the real one, or a private pasteboard during the self-test.
    static var pasteboard: NSPasteboard = .general
    /// During the self-test, files may only be written under this folder.
    static var scratchRoot: URL?

    // MARK: Stubs for the self-test
    static var stubPermissions: [Permission: PermissionStatus] = [:]
    static var stubFetch: ((URL) throws -> Data)?
    static var stubAnswers: [String: Int] = [:]
    static var stubLoginItem: LoginItemStatus = .off
    static var stubAdminResult: Result<String, AdminError> = .success("")

    // MARK: Opening things

    static func open(_ url: URL) {
        if selfTest { return record("open \(url.isFileURL ? url.lastPathComponent : url.absoluteString)") }
        NSWorkspace.shared.open(url)
    }

    static func reveal(_ url: URL) {
        if selfTest { return record("reveal \(url.lastPathComponent)") }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    enum Pane: String, CaseIterable {
        case accessibility = "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        case inputMonitoring = "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent"
        case screenRecording = "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
        case fullDiskAccess = "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"
        case localNetwork = "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork"
        case notifications = "x-apple.systempreferences:com.apple.Notifications-Settings.extension"
        case loginItems = "x-apple.systempreferences:com.apple.LoginItems-Settings.extension"
        case keyboardShortcuts = "x-apple.systempreferences:com.apple.Keyboard-Settings.extension?Shortcuts"
        case language = "x-apple.systempreferences:com.apple.Localization-Settings.extension"
        case battery = "x-apple.systempreferences:com.apple.Battery-Settings.extension"

        static func forPermission(_ p: Permission) -> Pane {
            switch p {
            case .accessibility: return .accessibility
            case .inputMonitoring: return .inputMonitoring
            case .screenRecording: return .screenRecording
            case .fullDiskAccess: return .fullDiskAccess
            case .localNetwork: return .localNetwork
            case .notifications: return .notifications
            }
        }
    }

    static func open(_ pane: Pane) {
        // Going to grant Full Disk Access: its answer is read again when the user comes back (fix round 7).
        if pane == .fullDiskAccess { Permissions.fullDiskAccessMayChange() }
        if selfTest { return record("open pane \(pane)") }
        if let url = URL(string: pane.rawValue) { NSWorkspace.shared.open(url) }
    }

    // MARK: Clipboard and sounds

    static func copy(_ text: String) {
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        if selfTest { record("copy \(text.prefix(40))") }
    }

    static func play(_ name: String) {
        if selfTest { return record("sound \(name)") }
        NSSound(named: NSSound.Name(name))?.play()
    }

    // MARK: Questions

    /// Shows an alert and returns the index of the button pressed (0 = first). With `suppressionID`, a "Don't show
    /// again" box is offered; once ticked the alert is skipped and `0` is returned. In the self-test the answer comes
    /// from `stubAnswers[id]` (default 0) and nothing is shown.
    @discardableResult
    static func ask(_ id: String, title: String, text: String, buttons: [String], style: NSAlert.Style = .warning,
                    suppression: (isHidden: Bool, hide: () -> Void)? = nil) -> Int {
        if let s = suppression, s.isHidden { return 0 }
        if selfTest {
            record("ask \(id): \(title)")
            return stubAnswers[id] ?? 0
        }
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        a.alertStyle = style
        for b in buttons { a.addButton(withTitle: b) }
        if suppression != nil {
            a.showsSuppressionButton = true
            a.suppressionButton?.title = L("Don't show again")
        }
        NSApp.activate()
        let r = a.runModal()
        if let s = suppression, a.suppressionButton?.state == .on, r == .alertFirstButtonReturn { s.hide() }
        return r.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
    }

    static func showWindow(_ w: NSWindow, name: String) {
        if selfTest { return record("window \(name)") }
        bringToFront(w)
    }

    /// Brings a window in front of other apps. Asked from the menu bar menu (still tracking) or just before the Dock
    /// icon is switched on (activation policy .accessory → .regular), macOS can drop the activation and leave the
    /// window behind the app that was in front (BUG 40). So it is asked again on the next turn of the main loop, once
    /// the menu has closed and the policy change has settled, if the window still isn't the key window of the active app.
    static func bringToFront(_ w: NSWindow) {
        NSApp.activate()
        w.makeKeyAndOrderFront(nil)
        // macOS can drop the activation (from a closing menu, on a busy Mac): ask again on the next turn of the main
        // loop, then after 0.2, 0.5 and 1 s while the window shows but isn't the active app's key window (BUG 40).
        for delay in bringToFrontRetries {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                guard w.isVisible, !(NSApp.isActive && w.isKeyWindow) else { return }
                NSApp.activate()
                w.makeKeyAndOrderFront(nil)
                w.orderFrontRegardless()
            }
        }
    }
    static let bringToFrontRetries: [TimeInterval] = [0, 0.2, 0.5, 1.0]

    // MARK: Permissions

    /// Asks macOS for a permission the way the system expects, so the app is added to that permission's list in
    /// Privacy & Security (only then can the user turn it on). Already granted: nothing is asked.
    static func requestPermission(_ p: Permission) {
        if selfTest { return record("request \(p)") }
        switch p {
        case .accessibility:
            _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
        case .inputMonitoring:
            // Can wait on the system prompt: kept off the main thread.
            DispatchQueue.global(qos: .userInitiated).async { _ = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent) }
        case .screenRecording:
            if !CGPreflightScreenCaptureAccess() { _ = CGRequestScreenCaptureAccess() }
        case .notifications:
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        case .fullDiskAccess, .localNetwork:
            break   // No request call exists: the user adds the app by hand (Full Disk Access guide).
        }
    }

    static func permissionStatus(_ p: Permission) -> PermissionStatus {
        if selfTest { return stubPermissions[p] ?? (p.statusIsReadable ? .notGranted : .unknown) }
        switch p {
        case .accessibility: return AXIsProcessTrusted() ? .granted : .notGranted
        case .inputMonitoring:
            switch IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) {
            case kIOHIDAccessTypeGranted: return .granted
            case kIOHIDAccessTypeDenied: return .notGranted
            default: return .notAsked
            }
        case .screenRecording: return CGPreflightScreenCaptureAccess() ? .granted : .notGranted
        case .fullDiskAccess: return Permissions.fullDiskAccessGranted() ? .granted : .notGranted
        case .localNetwork: return .unknown
        case .notifications:
            let sem = DispatchSemaphore(value: 0)
            var status: PermissionStatus = .unknown
            UNUserNotificationCenter.current().getNotificationSettings { s in
                switch s.authorizationStatus {
                case .authorized, .provisional, .ephemeral: status = .granted
                case .denied: status = .notGranted
                case .notDetermined: status = .notAsked
                @unknown default: status = .unknown
                }
                sem.signal()
            }
            _ = sem.wait(timeout: .now() + 1)
            return status
        }
    }

    static var isSecureInputOn: Bool { selfTest ? false : IsSecureEventInputEnabled() }

    // MARK: Notifications

    static func notify(_ title: String, body: String, id: String = UUID().uuidString, category: String? = nil, userInfo: [String: String] = [:]) {
        if selfTest { return record("notify \(title)") }
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { ok, _ in
            guard ok else { return }
            let c = UNMutableNotificationContent()
            c.title = title
            c.body = body
            c.userInfo = userInfo
            if let category { c.categoryIdentifier = category }
            center.add(UNNotificationRequest(identifier: id, content: c, trigger: nil))
        }
    }

    // MARK: Admin prompt (one-off, no helper)

    struct AdminError: Error, LocalizedError {
        var message: String
        var cancelled = false
        var errorDescription: String? { message }
    }

    /// Runs one shell command with administrator rights after macOS's own password prompt.
    static func runAsAdmin(_ command: String, reason: String) -> Result<String, AdminError> {
        if selfTest { record("admin \(command)"); return stubAdminResult }
        let escaped = command.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let prompt = reason.replacingOccurrences(of: "\"", with: "'")
        var err: NSDictionary?
        let script = NSAppleScript(source: "do shell script \"\(escaped)\" with prompt \"\(prompt)\" with administrator privileges")
        let out = script?.executeAndReturnError(&err)
        if let err {
            let code = err[NSAppleScript.errorNumber] as? Int ?? 0
            return .failure(AdminError(message: err[NSAppleScript.errorMessage] as? String ?? L("The command failed."), cancelled: code == -128))
        }
        return .success(out?.stringValue ?? "")
    }

    // MARK: Login item, Dock icon, menu bar item, relaunch

    enum LoginItemStatus: Equatable { case on, off, needsApproval, unavailable }

    static var loginItemStatus: LoginItemStatus {
        if selfTest { return stubLoginItem }
        switch SMAppService.mainApp.status {
        case .enabled: return .on
        case .requiresApproval: return .needsApproval
        case .notFound: return .unavailable
        default: return .off
        }
    }

    static func setLoginItem(_ on: Bool) throws {
        if selfTest { record("login item \(on ? "on" : "off")"); stubLoginItem = on ? .on : .off; return }
        if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
    }

    static func setDockIcon(_ visible: Bool) {
        if selfTest { return record("dock icon \(visible ? "on" : "off")") }
        let policy: NSApplication.ActivationPolicy = visible ? .regular : .accessory
        guard NSApp.activationPolicy() != policy else { return }
        NSApp.setActivationPolicy(policy)
        // Switching the Dock icon on can push the window that was just shown behind the app in front (BUG 40):
        // put the key window back in front once the change has settled.
        if visible, let w = NSApp.keyWindow ?? NSApp.mainWindow, !(w is NSPanel) {
            DispatchQueue.main.async { bringToFront(w) }
        }
    }

    /// A menu bar item that keeps its place under `autosave` (macOS remembers where the user ⌘-dragged it).
    static func makeStatusItem(autosave: String) -> NSStatusItem? {
        if selfTest { record("status item \(autosave)"); return nil }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.autosaveName = autosave
        return item
    }

    static func relaunch() {
        if selfTest { return record("relaunch") }
        let path = Bundle.main.bundlePath
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "sleep 1; /usr/bin/open \"$0\"", path]
        try? p.run()
        NSApp.terminate(nil)
    }

    static func launch(appAt url: URL) {
        if selfTest { return record("launch \(url.lastPathComponent)") }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }

    // MARK: Global shortcuts

    static func registerHotKey(_ sc: Shortcut, action: @escaping () -> Void) -> HotKey.Result {
        if selfTest { record("hotkey \(sc.display)"); return .registered(HotKey(action: action)) }
        let hk = HotKey(action: action)
        if let problem = hk.register(sc) { hk.dispose(); return .failed(problem) }
        return .registered(hk)
    }

    // MARK: Other processes, files and the network

    static let commandNotification = Notification.Name("app.grabwell.toolbox.command")

    /// Tells a running copy of the app to reload its settings or open a page.
    /// Opens a `run` link and waits for the app's answer (BUG 36). The listener is in place before the link goes,
    /// so a quick answer isn't missed. nil = no answer in time (an older copy of the app, or one that is busy).
    /// The self-test records the link and gets `stubRunReply`.
    static var stubRunReply: (code: Int32, message: String)?
    static func openAndAwaitReply(_ url: URL, token: String, timeout: TimeInterval = RunReply.timeout) -> (code: Int32, message: String)? {
        if selfTest { record("open \(url.absoluteString)"); return stubRunReply }
        var got: (code: Int32, message: String)?
        let center = DistributedNotificationCenter.default()
        let observer = center.addObserver(forName: Notification.Name(RunReply.notificationName(bundleID: AppInfo.bundleID)), object: token, queue: nil) { n in
            got = RunReply.decode(n.userInfo)
        }
        defer { center.removeObserver(observer) }
        NSWorkspace.shared.open(url)
        let end = Date().addingTimeInterval(timeout)
        while got == nil && Date() < end { RunLoop.current.run(mode: .default, before: min(end, Date().addingTimeInterval(0.2))) }
        return got
    }

    /// The app's answer to a `run` link from the command line.
    static func postRunReply(_ token: String, code: Int32, message: String) {
        if selfTest { return record("reply \(code) \(message)") }
        DistributedNotificationCenter.default().postNotificationName(
            Notification.Name(RunReply.notificationName(bundleID: AppInfo.bundleID)), object: token,
            userInfo: RunReply.userInfo(code: code, message: message), deliverImmediately: true)
    }

    static func postToRunningApp(_ message: String) {
        if selfTest { return record("post \(message)") }
        DistributedNotificationCenter.default().postNotificationName(
            Notification.Name((Bundle.main.bundleIdentifier ?? AppInfo.bundleID) + ".command"), object: message,
            userInfo: nil, deliverImmediately: true)
    }

    /// Writes a file where the user asked (backups, exports, bug reports). In the self-test only under scratchRoot.
    static func write(_ data: Data, to url: URL) throws {
        if selfTest, !isScratch(url) { return record("write \(url.lastPathComponent)") }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    static func copyItem(_ src: URL, to dst: URL) throws {
        if selfTest, !isScratch(dst) { return record("copy file \(dst.lastPathComponent)") }
        try? FileManager.default.removeItem(at: dst)
        try FileManager.default.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: src, to: dst)
    }

    static func trash(_ url: URL) throws {
        if selfTest {
            record("trash \(url.lastPathComponent)")
            if isScratch(url) { try FileManager.default.removeItem(at: url) }
            return
        }
        try FileManager.default.trashItem(at: url, resultingItemURL: nil)
    }

    static func symlink(_ link: URL, to target: URL) throws {
        if selfTest, !isScratch(link) { return record("link \(link.path)") }
        try? FileManager.default.removeItem(at: link)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
    }

    static func isScratch(_ url: URL) -> Bool {
        guard let root = scratchRoot else { return false }
        return url.standardizedFileURL.path.hasPrefix(root.standardizedFileURL.path + "/")
    }

    /// Runs a command-line tool and waits (zip for bug reports). In the self-test only when it writes to scratch.
    @discardableResult
    static func run(_ tool: String, _ args: [String], writesTo: URL) -> Int32 {
        if selfTest, !isScratch(writesTo) { record("run \(tool)"); return 0 }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return -1 }
        p.waitUntilExit()
        return p.terminationStatus
    }

    /// A web request (update checks and release notes only).
    static func fetch(_ url: URL, timeout: TimeInterval) async throws -> Data {
        if selfTest {
            record("fetch \(url.absoluteString)")
            guard let stub = stubFetch else { throw URLError(.notConnectedToInternet) }
            return try stub(url)
        }
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, resp) = try await URLSession.shared.data(for: req)
        if let h = resp as? HTTPURLResponse, !(200..<300).contains(h.statusCode) { throw URLError(.badServerResponse) }
        return data
    }
}

enum PermissionStatus: Equatable {
    case granted, notGranted, notAsked, unknown
    var title: String {
        switch self {
        case .granted: return L("Granted")
        case .notGranted: return L("Not granted")
        case .notAsked: return L("Not granted yet")
        case .unknown: return L("Asked on first use")
        }
    }
    var symbol: String {
        switch self {
        case .granted: return "checkmark.circle.fill"
        case .notGranted: return "exclamationmark.triangle.fill"
        case .notAsked: return "exclamationmark.triangle.fill"
        case .unknown: return "questionmark.circle"
        }
    }
}

/// The app's name, version and links, from Info.plist (written by build-app.sh from app.env). The fallbacks are
/// only used by the bare development binary, which has no Info.plist.
enum AppInfo {
    static func value(_ key: String) -> String? { Bundle.main.object(forInfoDictionaryKey: key) as? String }
    static var name: String { value("CFBundleDisplayName") ?? "Grabwell Toolbox" }
    static var version: String { value("CFBundleShortVersionString") ?? "0.0.0-dev" }
    static var bundleID: String { Bundle.main.bundleIdentifier ?? "app.grabwell.toolbox" }
    static var executable: String { value("CFBundleExecutable") ?? "GrabwellToolbox" }
    static var scheme: String { value("ToolboxURLScheme") ?? "grabwell-toolbox" }
    static var cliName: String { value("ToolboxCLIName") ?? "grabwell-toolbox" }
    static var backupExtension: String { value("ToolboxBackupExtension") ?? "toolboxbackup" }
    static var copyright: String { value("NSHumanReadableCopyright") ?? "" }
    static var homeURL: URL? { value("AppHomePage").flatMap { $0.isEmpty ? nil : URL(string: $0) } }
    static var repoURL: String { value("AppRepository") ?? "" }
    static var updateURL: URL? { value("UpdateFeedURL").flatMap { $0.isEmpty ? nil : URL(string: $0) } }
    static var isBundled: Bool { Bundle.main.bundleURL.pathExtension == "app" }
    static var currentVersion: AppVersion { AppVersion(version) ?? AppVersion("0.0.0")! }
}
