import Foundation

/// Keep Awake from the command line and links:
/// `run awake start [duration] [--screen] [--until <time>] [--pid <n>|--parent] [--app <bundle id>] [--file <path>] [--settings]`,
/// `stop`, `toggle`, `extend [duration]`, `status [--json]`. Links: `…/run/awake/start?minutes=30&screen=1`.
public enum AwakeCLI {
    public static let actions: [CLIAction] = [
        CLIAction("start", arguments: "[duration] [--screen] [--until <time>] [--pid <n>|--parent] [--app <id>] [--file <path>] [--settings]",
                  summary: L("keep awake (no arguments: indefinitely)")),
        CLIAction("stop", summary: L("allow sleep again")),
        CLIAction("toggle", summary: L("start with the default duration, or stop")),
        CLIAction("extend", arguments: "[duration]", summary: L("add time to the session")),
        CLIAction("status", arguments: "[--json]", summary: L("what Keep Awake is doing")),
    ]

    /// A parsed start request.
    public struct Request: Equatable, Sendable {
        public var seconds: Int?
        public var until: Date?
        public var screen: Bool?
        public var pid: Int32?
        public var parent = false
        public var app: String?
        public var file: String?
        /// Follow the saved settings (mode, screen); beats everything else.
        public var followSettings = false
        public init() {}
    }

    public struct Failure: Error, Equatable, LocalizedError {
        public var message: String
        public var errorDescription: String? { message }
        public init(_ m: String) { message = m }
    }

    public static let badTime = Failure(L("The time limit isn't valid. Use minutes (30), or 1h30m, 45s, 2:30."))
    public static let badPID = Failure(L("The process ID isn't valid."))
    public static let badDate = Failure(L("The end date and time isn't valid. Use 18:30 or 2027-01-31 18:30."))
    public static let pastDate = Failure(L("That end time has already passed, so nothing was kept awake."))
    public static let ownPID = Failure(L("The process ID is this app's own."))
    public static let noProcess = Failure(L("No process with that ID is running."))
    public static let noParent = Failure(L("The parent process couldn't be found."))

    /// Turns arguments into positional words and options. Links arrive as "key=value" (and positional words as
    /// "arg0=…"); both forms are accepted. Of seconds=, minutes= and hours= only one counts (seconds before minutes
    /// before hours), rounded up to a whole second. Unknown keys become options, which `parseStart` reports.
    public static func normalise(_ args: [String]) -> [String] {
        var out: [String] = []
        var durations: [String: String] = [:]
        for a in args {
            if let eq = a.firstIndex(of: "="), !a.hasPrefix("-") {
                let k = String(a[..<eq]), v = String(a[a.index(after: eq)...])
                if k.hasPrefix("arg") && Int(k.dropFirst(3)) != nil { out.append(v); continue }
                switch k {
                case "seconds", "minutes", "hours": durations[k] = v
                case "screen", "display": if ["1", "true", "yes", "on"].contains(v.lowercased()) { out.append("--screen") } else { out.append("--no-screen") }
                default: out += ["--" + k, v]
                }
            } else {
                out.append(a)
            }
        }
        if let (unit, v) = [("seconds", 1.0), ("minutes", 60.0), ("hours", 3600.0)].lazy.compactMap({ key, u in durations[key].map { (u, $0) } }).first {
            guard let n = Double(v), n > 0, n.isFinite else { return out + ["--duration", "x"] }
            out += ["--duration", "\(Int((n * unit).rounded(.up)))s"]
        }
        return out
    }

    /// Actions that take no parameters (`stop`, `toggle`; `status` takes only --json): anything else is reported, so a
    /// mistyped link never stops or changes the session by accident.
    public static func checkNoParameters(_ args: [String], allowed: Set<String> = []) throws {
        if let a = normalise(args).first(where: { !allowed.contains($0) }) {
            throw Failure(Lf(L("Unknown parameter %@."), a.hasPrefix("--") ? String(a.dropFirst(2)) : a))
        }
    }

    public static func parseStart(_ raw: [String], now: Date, calendar: Calendar = .current) throws -> Request {
        let args = normalise(raw)
        var r = Request()
        var i = 0
        func value() throws -> String {
            i += 1
            guard i < args.count else { throw Failure(Lf(L("%@ needs a value."), args[i - 1])) }
            return args[i]
        }
        while i < args.count {
            let a = args[i]
            switch a {
            case "--screen", "-d", "--display-on": r.screen = true
            case "--no-screen": r.screen = false
            case "--settings", "-c", "--use-settings": r.followSettings = true
            case "--duration", "-t", "--time-limit":
                guard let s = AwakeDuration.parse(try value()) else { throw badTime }
                r.seconds = s
            case "--until", "-e", "--expire-at":
                r.until = try parseDate(try value(), now: now, calendar: calendar)
            case "--pid", "-p":
                guard let p = Int32(try value()), p > 0 else { throw badPID }
                r.pid = p
            case "--parent", "-u", "--use-parent-pid": r.parent = true
            case "--app": r.app = try value()
            case "--file": r.file = try value()
            case "--json": break
            default:
                if a.hasPrefix("-") { throw Failure(Lf(L("Unknown option %@."), a)) }
                guard r.seconds == nil, let s = AwakeDuration.parse(a) else { throw badTime }
                r.seconds = s
            }
            i += 1
        }
        // Precedence: settings beat everything; a given process beats the parent; an end time beats a time limit.
        if r.followSettings { r.seconds = nil; r.until = nil; r.pid = nil; r.parent = false; r.app = nil; r.file = nil }
        if r.pid != nil { r.parent = false }
        if r.until != nil { r.seconds = nil }
        if let u = r.until, u <= now { throw pastDate }
        return r
    }

    /// "18:30" (today, or tomorrow if already past), "2027-01-31 18:30", "2027-01-31T18:30", or seconds since 1970.
    public static func parseDate(_ text: String, now: Date, calendar: Calendar = .current) throws -> Date {
        let t = text.trimmingCharacters(in: .whitespaces)
        if let n = Double(t), n > 1_000_000_000 { return Date(timeIntervalSince1970: n) }
        let parts = t.split(separator: ":")
        if parts.count == 2, let h = Int(parts[0]), let m = Int(parts[1]), (0..<24).contains(h), (0..<60).contains(m) {
            var d = calendar.date(bySettingHour: h, minute: m, second: 0, of: now) ?? now
            if d <= now { d = calendar.date(byAdding: .day, value: 1, to: d) ?? d }
            return d
        }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        for format in ["yyyy-MM-dd HH:mm", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd'T'HH:mm:ss"] {
            f.dateFormat = format
            if let d = f.date(from: t) { return d }
        }
        throw badDate
    }

    /// `status` output.
    public static func status(_ state: AwakeState, settings: AwakeSettings, json: Bool, now: Date) -> String {
        if json {
            var o: [String: Any] = ["active": state.session != nil, "mode": state.session?.kind.rawValue ?? "off",
                                    "screenOn": state.session?.screenOn ?? false]
            if let r = state.session?.remaining(at: now) { o["secondsLeft"] = r }
            if let e = state.session?.end { o["endsAt"] = ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: e)) }
            if let t = state.session?.target, !t.isEmpty { o["target"] = t }
            return JSONObject.text(o)
        }
        return AwakeText.state(state.session, now: now)
    }
}
