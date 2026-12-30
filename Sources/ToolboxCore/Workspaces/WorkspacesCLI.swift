import Foundation

/// How a launch ended for one app.
public enum AppLaunchResult: String, Codable, Sendable {
    /// Its window is in place.
    case arranged
    /// The app was opened but its window wasn't found in time (not confirmed).
    case launched
    case skipped, failed, cancelled
    public var title: String {
        switch self {
        case .arranged: return L("arranged")
        case .launched: return L("launched (window not confirmed)")
        case .skipped: return L("skipped")
        case .failed: return L("failed")
        case .cancelled: return L("cancelled")
        }
    }
}

/// Exit codes of `run workspaces …` (and the overall result of a launch).
public enum WorkspaceExit: Int32, CaseIterable, Sendable {
    case ok = 0, invalidArguments = 1, disabled = 2, notFound = 3, ambiguous = 4, busy = 5, timeout = 6
    case cancelled = 7, partial = 8, failed = 9, notRunning = 10, unreadable = 11, internalError = 12
    public var title: String {
        switch self {
        case .ok: return L("completed")
        case .invalidArguments: return L("invalid arguments")
        case .disabled: return L("Workspaces is switched off")
        case .notFound: return L("workspace not found")
        case .ambiguous: return L("several workspaces have that name")
        case .busy: return L("another launch is in progress")
        case .timeout: return L("timed out")
        case .cancelled: return L("cancelled")
        case .partial: return L("partly done")
        case .failed: return L("failed")
        case .notRunning: return L("the app isn't running")
        case .unreadable: return L("the workspaces file can't be read")
        case .internalError: return L("internal error")
        }
    }
}

/// What a launch did, for the status window, the command line and links.
public struct LaunchReport: Codable, Equatable, Sendable {
    public struct App: Codable, Equatable, Sendable {
        public var name: String
        public var bundleID: String
        public var result: AppLaunchResult
        public var detail: String
        public init(name: String, bundleID: String, result: AppLaunchResult, detail: String = "") {
            self.name = name; self.bundleID = bundleID; self.result = result; self.detail = detail
        }
    }
    public var workspaceID: String
    public var workspace: String
    public var apps: [App]
    public var timedOut: Bool
    public var cancelled: Bool
    public init(workspaceID: String, workspace: String, apps: [App], timedOut: Bool = false, cancelled: Bool = false) {
        self.workspaceID = workspaceID; self.workspace = workspace; self.apps = apps; self.timedOut = timedOut; self.cancelled = cancelled
    }

    /// completed / partial / failed / cancelled / timeout.
    public var overall: WorkspaceExit {
        if cancelled { return .cancelled }
        if timedOut { return .timeout }
        let real = apps.filter { $0.result != .skipped }
        if real.allSatisfy({ $0.result == .arranged }) { return .ok }
        if real.allSatisfy({ $0.result == .failed || $0.result == .cancelled }) { return .failed }
        return .partial
    }

    public func text(json: Bool) -> String {
        if json {
            let o: [String: Any] = ["workspace": workspace, "id": workspaceID, "result": WorkspacesCLI.word(overall),
                                    "apps": apps.map { ["name": $0.name, "bundleID": $0.bundleID, "result": $0.result.rawValue, "detail": $0.detail] }]
            return JSONObject.text(o)
        }
        var lines = [Lf(L("%@: %@"), workspace, overall.title)]
        for a in apps { lines.append("  \(a.name): \(a.result.title)" + (a.detail.isEmpty ? "" : " – \(a.detail)")) }
        return lines.joined(separator: "\n")
    }
}

/// `grabwell-toolbox run workspaces <action> …`. Listing reads the workspaces file; launching asks the running app and
/// waits for its report.
public enum WorkspacesCLI {
    public static let actions: [CLIAction] = [
        CLIAction("list", arguments: "[<id|name>] [--details] [--json]", summary: L("List workspaces (or one) with their apps")),
        CLIAction("launch", arguments: "<id|name> [--timeout 1-600] [--json]", summary: L("Launch a workspace and wait for its result")),
        CLIAction("apply", arguments: "<id|name>", summary: L("Arrange open windows as a workspace says, without launching apps")),
        CLIAction("editor", summary: L("Open or close the Workspaces editor")),
        CLIAction("save", arguments: "[app=<bundle id>] [replace=yes]", summary: L("Store window positions for these displays (all apps or one)")),
        CLIAction("store-window", arguments: "[replace=yes]", summary: L("Store the active window's position")),
        CLIAction("restore", arguments: "[app=<bundle id>]", summary: L("Put stored windows back (all apps or one)")),
        CLIAction("profile", arguments: "<name>", summary: L("Switch the display setup's profile and restore it")),
        CLIAction("setups", summary: L("List saved display setups")),
        CLIAction("make-active", arguments: "<setup name>", summary: L("Arrange the displays as a saved setup (same displays and resolutions)")),
        CLIAction("settings", summary: L("Open the Workspaces settings")),
        CLIAction("windows", summary: L("Write what macOS reports about every app window to the app log (diagnostics)")),
    ]

    /// Actions the command-line process answers itself from the file.
    public static let localActions: Set<String> = ["list", "setups"]

    public static let defaultTimeout = 120
    public static let timeoutRange = 1...600

    public static func word(_ e: WorkspaceExit) -> String {
        switch e {
        case .ok: return "completed"
        case .partial: return "partial"
        case .failed: return "failed"
        case .cancelled: return "cancelled"
        case .timeout: return "timeout"
        default: return "error"
        }
    }

    public struct LaunchArguments: Equatable, Sendable {
        public var target: String
        public var timeout: Int
        public var json: Bool
    }

    public struct Failure: Error, Equatable, LocalizedError {
        public var code: WorkspaceExit
        public var message: String
        public var errorDescription: String? { message }
        public init(_ code: WorkspaceExit, _ message: String) { self.code = code; self.message = message }
    }

    /// `launch <id|name> [--timeout N] [--json]` (also `name=…`, `timeout=…` from links).
    public static func parseLaunch(_ args: [String]) throws -> LaunchArguments {
        var target: [String] = []
        var timeout = defaultTimeout
        var json = false
        var i = 0
        while i < args.count {
            let a = args[i]
            func number(_ s: String) throws -> Int {
                guard let n = Int(s), timeoutRange.contains(n) else {
                    throw Failure(.invalidArguments, Lf(L("The timeout must be a number of seconds from %d to %d."), timeoutRange.lowerBound, timeoutRange.upperBound))
                }
                return n
            }
            if a == "--json" || a == "json=true" { json = true }
            else if a == "--timeout" {
                guard i + 1 < args.count else { throw Failure(.invalidArguments, L("--timeout needs a number of seconds.")) }
                timeout = try number(args[i + 1]); i += 1
            }
            else if a.hasPrefix("--timeout=") { timeout = try number(String(a.dropFirst(10))) }
            else if a.hasPrefix("timeout=") { timeout = try number(String(a.dropFirst(8))) }
            else if a.hasPrefix("name=") || a.hasPrefix("id=") { target.append(String(a.split(separator: "=", maxSplits: 1)[1])) }
            else if a.hasPrefix("arg"), let eq = a.firstIndex(of: "=") { target.append(String(a[a.index(after: eq)...])) }
            else if a.hasPrefix("--") { throw Failure(.invalidArguments, Lf(L("Unknown option %@."), a)) }
            else { target.append(a) }
            i += 1
        }
        let name = target.joined(separator: " ").trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { throw Failure(.invalidArguments, L("Name the workspace to launch (its name or ID; `run workspaces list` shows them).")) }
        return LaunchArguments(target: name, timeout: timeout, json: json)
    }

    /// By ID, else by whole name ignoring case.
    public static func find(_ text: String, in lib: WorkspaceLibrary) throws -> Workspace {
        if let w = lib.workspace(text) { return w }
        let named = lib.workspaces.filter { $0.name.caseInsensitiveCompare(text) == .orderedSame }
        if named.count == 1 { return named[0] }
        if named.count > 1 {
            throw Failure(.ambiguous, Lf(L("Several workspaces are called “%@”. Select one by ID: %@"), text, named.map(\.id).joined(separator: ", ")))
        }
        throw Failure(.notFound, Lf(L("Workspace “%@” not found."), text))
    }

    public static func list(_ lib: WorkspaceLibrary, target: String?, details: Bool, json: Bool, sort: WorkspaceSort, now: Date = Date()) throws -> String {
        var items = lib.sorted(lib.workspaces, by: sort)
        if let t = target { items = [try find(t, in: lib)] }
        if json {
            let arr: [[String: Any]] = items.map { w in
                var o: [String: Any] = ["id": w.id, "name": w.name, "apps": w.apps.map(\.appName), "setups": w.sets.count]
                if let d = w.lastLaunched { o["lastLaunched"] = ISO8601DateFormatter().string(from: d) }
                if details {
                    var ws: [[String: Any]] = []
                    for s in w.sets.first?.windows ?? [] {
                        var x: [String: Any] = ["app": s.appName, "bundleID": s.bundleID, "title": s.title]
                        x["included"] = s.included
                        x["state"] = s.state.rawValue
                        let f: [Int] = [Int(s.frame.minX), Int(s.frame.minY), Int(s.frame.width), Int(s.frame.height)]
                        x["frame"] = f
                        x["arguments"] = s.arguments
                        x["open"] = s.openItem
                        ws.append(x)
                    }
                    o["windows"] = ws
                }
                return o
            }
            return JSONObject.text(arr)
        }
        if items.isEmpty { return L("There are no saved workspaces.") }
        var lines: [String] = []
        for w in items {
            lines.append("\(w.name)  (\(w.id))  \(w.appCountText)  \(LastLaunchedText.text(w.lastLaunched, now: now))")
            if details, let set = w.sets.first {
                for s in set.windows {
                    let f = s.frame
                    var line = "    \(s.name(numbered: set.isNumbered(s)))  \(s.state == .normal ? "\(Int(f.minX)),\(Int(f.minY)) \(Int(f.width))×\(Int(f.height))" : s.state.title)"
                    if !s.included { line += "  " + L("(removed)") }
                    if !s.arguments.isEmpty { line += "  " + s.arguments }
                    if !s.openItem.isEmpty { line += "  " + s.openItem }
                    lines.append(line)
                }
            }
        }
        return lines.joined(separator: "\n")
    }

    public static func setups(_ lib: WorkspaceLibrary, current: [DisplayInfo], json: Bool) -> String {
        let currentKey = DisplaySetup.key(current)
        if json {
            var arr: [[String: Any]] = []
            for c in lib.configurations {
                var o: [String: Any] = ["id": c.id, "name": c.name, "current": c.key == currentKey]
                o["displays"] = c.displays.map(DisplaySetup.describe)
                o["profiles"] = c.profiles.map(\.name)
                o["activeProfile"] = c.profile.name
                o["stored"] = c.profile.windows.count
                o["remembered"] = c.lastKnown.count
                arr.append(o)
            }
            return JSONObject.text(arr)
        }
        if lib.configurations.isEmpty { return L("No display setups saved yet.") }
        var lines: [String] = []
        for c in lib.configurations {
            let mark = c.key == currentKey ? "* " : "  "
            let shown = c.displays.map(DisplaySetup.describe).joined(separator: "; ")
            let counts = Lf(L("profile %@, %d stored, %d remembered"), c.profile.name, c.profile.windows.count, c.lastKnown.count)
            lines.append(mark + c.name + ": " + shown + "  " + counts)
        }
        return lines.joined(separator: "\n")
    }

    /// One line per exit code (for `status workspaces` and help).
    public static var exitCodes: String {
        WorkspaceExit.allCases.map { "\($0.rawValue)  \($0.title)" }.joined(separator: "\n")
    }
}
