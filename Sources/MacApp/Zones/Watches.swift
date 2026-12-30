import AppKit
import ApplicationServices
import ToolboxCore

/// Notices new windows of every regular app (and of apps launched later) through Accessibility. Shared by Window
/// Zones (open in the last zone) and Workspaces (restore an app's windows when it launches). Never runs in the
/// self-test: tests call the tools' handlers directly.
final class NewWindowWatch {
    /// A new window, about 0.15 s after it appeared (so its frame is set).
    var onWindow: ((WindowHandle) -> Void)?
    /// An app was launched (before its windows appear).
    var onLaunch: ((NSRunningApplication) -> Void)?
    private var observers: [pid_t: AXObserver] = [:]
    /// Apps launched lately that haven't reported a new window yet: their first window may have appeared before the
    /// watch was in place, so it is looked for a few times (BUG 52: most launches left no trace).
    private var awaitingFirst: Set<pid_t> = []
    static let catchUpDelays: [TimeInterval] = [0.6, 1.5, 3.0, 6.0]
    private var launchObserver: NSObjectProtocol?
    private(set) var running = false

    func start() {
        stop()
        running = true
        guard !System.selfTest else { return System.record("window watch") }
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular { watch(app.processIdentifier) }
        launchObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] n in
            guard let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            guard let self else { return }
            self.onLaunch?(app)
            let pid = app.processIdentifier
            self.awaitingFirst.insert(pid)
            self.watch(pid)
            for d in NewWindowWatch.catchUpDelays {
                DispatchQueue.main.asyncAfter(deadline: .now() + d) { [weak self] in self?.catchUp(pid) }
            }
        }
    }

    func stop() {
        running = false
        for (_, o) in observers { CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(o), .defaultMode) }
        observers = [:]
        awaitingFirst = []
        if let o = launchObserver { NSWorkspace.shared.notificationCenter.removeObserver(o) }
        launchObserver = nil
    }

    /// A launched app's window that came before the watch: reported as new (once), and the watch tried again if
    /// macOS didn't take it while the app was starting.
    private func catchUp(_ pid: pid_t) {
        guard running, awaitingFirst.contains(pid) else { return }
        if observers[pid] == nil { watch(pid) }
        let a = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(a, 0.5)
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(a, kAXWindowsAttribute as CFString, &v) == .success,
              let first = (v as? [AXUIElement])?.first else { return }
        awaitingFirst.remove(pid)
        onWindow?(AXWindow(first, pid: pid))
    }

    private func watch(_ pid: pid_t) {
        guard observers[pid] == nil, pid != getpid() else { return }
        var obs: AXObserver?
        guard AXObserverCreate(pid, { _, element, _, refcon in
            guard let refcon else { return }
            let watch = Unmanaged<NewWindowWatch>.fromOpaque(refcon).takeUnretainedValue()
            var pid: pid_t = 0
            AXUIElementGetPid(element, &pid)
            let w = AXWindow(element, pid: pid)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { watch.awaitingFirst.remove(pid); watch.onWindow?(w) }
        }, &obs) == .success, let obs else { return }
        let app = AXUIElementCreateApplication(pid)
        // A just-launched app can refuse this until it is ready: not kept then, so a catch-up tries again.
        guard AXObserverAddNotification(obs, app, kAXWindowCreatedNotification as CFString, Unmanaged.passUnretained(self).toOpaque()) == .success else { return }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .defaultMode)
        observers[pid] = obs
    }

    deinit { stop() }
}

/// Display changes: `onBegin` as soon as macOS starts reconfiguring (before it moves windows off a display that goes
/// away), `onSettled` once the display list has stayed the same for `settle` seconds (several notifications arrive for
/// one change). With `stableCheck`, the list is read again until two reads agree (at most 10 s).
final class DisplayChangeWatch {
    var settle: TimeInterval
    var stableCheck: Bool
    var onBegin: (() -> Void)?
    var onSettled: (() -> Void)?
    private var observer: NSObjectProtocol?
    private var timer: Timer?
    private var registered = false
    private(set) var pending = false

    init(settle: TimeInterval, stableCheck: Bool = false) {
        self.settle = settle
        self.stableCheck = stableCheck
    }

    func start() {
        stop()
        guard !System.selfTest else { return System.record("display watch") }
        observer = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            self?.changed()
        }
        CGDisplayRegisterReconfigurationCallback(displayCallback, Unmanaged.passUnretained(self).toOpaque())
        registered = true
    }

    func stop() {
        if let o = observer { NotificationCenter.default.removeObserver(o) }
        observer = nil
        timer?.invalidate(); timer = nil
        if registered { CGDisplayRemoveReconfigurationCallback(displayCallback, Unmanaged.passUnretained(self).toOpaque()) }
        registered = false
        pending = false
    }

    /// A change is under way (also used by the self-test to stand in for macOS).
    func changed() {
        if !pending { pending = true; onBegin?() }
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: settle, repeats: false) { [weak self] _ in self?.check(previous: nil, tries: 0) }
    }

    private func check(previous: String?, tries: Int) {
        let now = DisplaySetup.key(System.displays())
        if stableCheck && previous != now && tries < 20 {
            timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: false) { [weak self] _ in self?.check(previous: now, tries: tries + 1) }
            return
        }
        pending = false
        onSettled?()
    }

    /// The self-test's stand-in for a settled change.
    func simulateSettled() {
        if !pending { onBegin?() }
        pending = false
        onSettled?()
    }

    deinit { stop() }
}

private func displayCallback(_ display: CGDirectDisplayID, _ flags: CGDisplayChangeSummaryFlags, _ info: UnsafeMutableRawPointer?) {
    guard let info else { return }
    let watch = Unmanaged<DisplayChangeWatch>.fromOpaque(info).takeUnretainedValue()
    if flags.contains(.beginConfigurationFlag) {
        DispatchQueue.main.async { watch.changed() }
    }
}
