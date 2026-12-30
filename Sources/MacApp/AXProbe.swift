import AppKit
import ApplicationServices

/// Read-only Accessibility diagnostics for the command line (`run workspaces windows`, `run zones probe X Y`): what
/// macOS answers, with its error codes, so a run on a real Mac can tell "no answer in time" from "no windows" from
/// "not allowed" (Sidedesk runs 9-10: Capture found no windows, drags found no window). Nothing is changed.
enum AXProbe {
    static func name(_ e: AXError) -> String {
        switch e {
        case .success: return "ok"
        case .cannotComplete: return "cannotComplete(no answer in time)"
        case .apiDisabled: return "apiDisabled(not trusted)"
        case .invalidUIElement: return "invalidUIElement"
        case .attributeUnsupported: return "attributeUnsupported"
        case .noValue: return "noValue"
        case .notImplemented: return "notImplemented"
        case .illegalArgument: return "illegalArgument"
        case .failure: return "failure"
        default: return "error \(e.rawValue)"
        }
    }

    private static func read(_ el: AXUIElement, _ attr: String) -> (AXError, CFTypeRef?) {
        var v: CFTypeRef?
        let e = AXUIElementCopyAttributeValue(el, attr as CFString, &v)
        return (e, v)
    }

    private static func timed<T>(_ f: () -> T) -> (T, Int) {
        let t = Date(); let r = f(); return (r, Int(Date().timeIntervalSince(t) * 1000))
    }

    /// Every regular app's window list and each window's subrole and frame read, with times.
    static func windows(limit: Float = 1.5) -> String {
        var out = ["trusted: \(AXIsProcessTrusted()), main thread: \(Thread.isMainThread), limit: \(limit) s"]
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular && app.processIdentifier != getpid() {
            let a = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(a, limit)
            let ((e, v), ms) = timed { read(a, kAXWindowsAttribute) }
            let list = (v as? [AXUIElement]) ?? []
            out.append("\(app.localizedName ?? "?") [\(app.processIdentifier)] hidden=\(app.isHidden): windows \(name(e)) \(ms) ms, \(list.count)")
            for (i, w) in list.enumerated() {
                AXUIElementSetMessagingTimeout(w, limit)
                let ((se, sv), sms) = timed { read(w, kAXSubroleAttribute) }
                let ((pe, _), pms) = timed { read(w, kAXPositionAttribute) }
                let (te, tv) = read(w, kAXTitleAttribute)
                out.append("  #\(i) subrole \(name(se)) \((sv as? String) ?? "-") \(sms) ms · position \(name(pe)) \(pms) ms · title \(name(te)) “\((tv as? String) ?? "")”")
            }
        }
        let (fw, fms) = timed { System.focusedWindow() }
        out.append("focused window: \(fw.map { "\($0.appName) “\($0.title)”" } ?? "none") \(fms) ms")
        return out.joined(separator: "\n")
    }

    /// How an app answered for its windows when a drag found none of them (run 12: every miss came while macOS
    /// answered each window of every app as the app itself: no place, the app's name as title).
    enum AppAnswer: Equatable {
        /// The window list read, but no window has a place: each answers as the app.
        case appOnly
        case noAnswer
        case noWindows
        /// Windows with places, none at the pressed window's place.
        case noMatch(Int)
        case error(String)
    }

    static func appAnswer(pid: pid_t) -> AppAnswer {
        let a = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(a, 1.0)
        let (e, v) = read(a, kAXWindowsAttribute)
        if e == .cannotComplete { return .noAnswer }
        guard e == .success, let list = v as? [AXUIElement] else { return e == .noValue ? .noWindows : .error(name(e)) }
        if list.isEmpty { return .noWindows }
        var placed = 0, unsupported = 0, late = 0
        for w in list {
            AXUIElementSetMessagingTimeout(w, 1.0)
            switch read(w, kAXPositionAttribute).0 {
            case .success: placed += 1
            case .attributeUnsupported: unsupported += 1
            case .cannotComplete: late += 1
            default: break
            }
        }
        if placed == 0 && unsupported == list.count { return .appOnly }
        if placed == 0 && late > 0 { return .noAnswer }
        return .noMatch(placed)
    }

    /// The same probes run by a second copy of the app's program, started by the app (so macOS gives it the app's
    /// Accessibility permission): tells whether a wrong answer is this process's or what every program gets. Nothing
    /// is changed; at most one a minute unless asked for.
    private static var lastSeparate = Date.distantPast
    static func inSeparateProcess(_ p: CGPoint, force: Bool = false, done: @escaping (String) -> Void) {
        guard !System.selfTest, let exe = Bundle.main.executableURL else { return }
        guard force || Date().timeIntervalSince(lastSeparate) > 60 else { return }
        lastSeparate = Date()
        DispatchQueue.global(qos: .utility).async {
            let task = Process()
            task.executableURL = exe
            task.arguments = [childFlag, "\(Int(p.x))", "\(Int(p.y))"]
            let pipe = Pipe()
            task.standardOutput = pipe
            task.standardError = FileHandle.nullDevice
            do { try task.run() } catch {
                DispatchQueue.main.async { done("couldn't start: \(error.localizedDescription)") }
                return
            }
            let stop = DispatchWorkItem { if task.isRunning { task.terminate() } }
            DispatchQueue.global().asyncAfter(deadline: .now() + 8, execute: stop)
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            task.waitUntilExit()
            stop.cancel()
            let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            DispatchQueue.main.async { done("pid \(task.processIdentifier), exit \(task.terminationStatus)\n" + text) }
        }
    }

    static let childFlag = "--ax-probe-child"

    /// The second copy's side: both probes, printed.
    static func runChild(_ args: [String]) -> Int32 {
        print(windows())
        let n = args.compactMap { Double($0) }
        if n.count >= 2 { print(probe(CGPoint(x: n[0], y: n[1]))) }
        return 0
    }

    /// The element and window under a point, as a drag's look reads them.
    static func probe(_ p: CGPoint) -> String {
        var out = ["trusted: \(AXIsProcessTrusted()), point \(Int(p.x)),\(Int(p.y))"]
        let sys = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(sys, 1.5)
        var el: AXUIElement?
        let (e, ms) = timed { AXUIElementCopyElementAtPosition(sys, Float(p.x), Float(p.y), &el) }
        out.append("element at point: \(name(e)) \(ms) ms")
        if let el {
            var pid: pid_t = 0; AXUIElementGetPid(el, &pid)
            let (re, rv) = read(el, kAXRoleAttribute)
            out.append("  app \(NSRunningApplication(processIdentifier: pid)?.localizedName ?? "?") [\(pid)], role \(name(re)) \((rv as? String) ?? "-")")
        }
        let (t, tms) = timed { System.target(at: p) }
        out.append("look (as a drag does): \(t.map { "\($0.window.appName) “\($0.window.title)”" } ?? "nil") \(tms) ms")
        if let t {
            let (f, fms) = timed { t.window.facts }
            out.append("  facts: \(f.map { "subrole \($0.subrole), full screen \($0.isFullScreen), can move \($0.canMove), frame \(Int($0.frame.minX)),\(Int($0.frame.minY)) \(Int($0.frame.width))×\(Int($0.frame.height))" } ?? "nil (a read didn't answer)") \(fms) ms")
        }
        let b = System.windowBounds(at: p)
        out.append("window server: \(b.map { "pid \($0.pid) \(Int($0.bounds.minX)),\(Int($0.bounds.minY)) \(Int($0.bounds.width))×\(Int($0.bounds.height))" } ?? "none")")
        return out.joined(separator: "\n")
    }
}
