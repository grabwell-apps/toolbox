import Foundation

/// The command line: `grabwell-toolbox list`, `enable <tool>` … (also accepted with two dashes: `--list`).
public enum CLICommand: Equatable, Sendable {
    case help, version
    case list(json: Bool)
    case status(tool: String, json: Bool)
    case enable(String), disable(String)
    /// Reads or sets one setting: `get app.updateSchedule`, `set app.updateSchedule weekly`.
    case get(String), set(String, String)
    /// Applies a backup or exported settings file.
    case apply(String)
    /// Opens a Settings page or tool in the running app.
    case open(String)
    /// A tool action: `run <tool> <action> [arguments]`.
    case run(tool: String, action: String, arguments: [String])
    case selftest
    case snapshot(String)
}

public struct CLIInvocation: Equatable, Sendable {
    public var command: CLICommand
    /// Settings domain to use instead of the app's own (tests pass a scratch domain).
    public var domain: String?
}

public enum CLIParser {
    public struct ParseError: Error, Equatable, LocalizedError {
        public var message: String
        public var errorDescription: String? { message }
    }

    static let words: Set<String> = ["help", "version", "list", "status", "enable", "disable", "get", "set", "apply", "open", "run", "selftest", "snapshot"]

    /// nil when the arguments aren't a command (the app was simply opened; macOS may add its own `-psn_…` or
    /// `-NS…` arguments).
    public static func parse(_ args: [String]) throws -> CLIInvocation? {
        var rest = args
        var domain: String?
        var json = false
        if let i = rest.firstIndex(of: "--domain") {
            guard i + 1 < rest.count else { throw ParseError(message: L("--domain needs a name")) }
            domain = rest[i + 1]
            rest.removeSubrange(i...(i + 1))
        }
        if let i = rest.firstIndex(of: "--json") { json = true; rest.remove(at: i) }
        if rest.first == "-h" { rest[0] = "help" }
        guard let first = rest.first else { return json || domain != nil ? CLIInvocation(command: .help, domain: domain) : nil }
        let word = first.hasPrefix("--") ? String(first.dropFirst(2)) : first
        guard words.contains(word) else {
            if first.hasPrefix("-") { return nil }
            throw ParseError(message: Lf(L("Unknown command “%@”. Try `help`."), first))
        }
        let a = Array(rest.dropFirst())
        func need(_ n: Int, _ usage: String) throws {
            if a.count < n { throw ParseError(message: Lf(L("Usage: %@"), usage)) }
        }
        let cmd: CLICommand
        switch word {
        case "help": cmd = .help
        case "version": cmd = .version
        case "list": cmd = .list(json: json)
        case "status": try need(1, "status <tool>"); cmd = .status(tool: a[0], json: json)
        case "enable": try need(1, "enable <tool>"); cmd = .enable(a[0])
        case "disable": try need(1, "disable <tool>"); cmd = .disable(a[0])
        case "get": try need(1, "get <area.setting>"); cmd = .get(a[0])
        case "set": try need(2, "set <area.setting> <value>"); cmd = .set(a[0], a[1...].joined(separator: " "))
        case "apply": try need(1, "apply <file>"); cmd = .apply(a[0])
        case "open": cmd = .open(a.first ?? "home")
        case "run":
            try need(2, "run <tool> <action> [arguments]")
            // --json belongs to the tool's action here (e.g. run previews formats --json).
            cmd = .run(tool: a[0], action: a[1], arguments: Array(a.dropFirst(2)) + (json ? ["--json"] : []))
        case "selftest": cmd = .selftest
        default: try need(1, "snapshot <folder>"); cmd = .snapshot(a[0])
        }
        return CLIInvocation(command: cmd, domain: domain)
    }

    /// "app.updateSchedule" → ("settings.app", "updateSchedule"); "zones.gap" → ("settings.tool.zones", "gap").
    public static func settingAddress(_ text: String) throws -> (key: String, path: String) {
        let parts = text.split(separator: ".", maxSplits: 1).map(String.init)
        guard parts.count == 2, !parts[1].isEmpty else {
            throw ParseError(message: L("Name a setting as area.setting, e.g. app.updateSchedule or zones.gap"))
        }
        if parts[0] == "app" { return (AppSettings.key, parts[1]) }
        guard let t = ToolCatalog.find(parts[0]) else { throw ParseError(message: Lf(L("There is no tool called “%@”. `list` shows them all."), parts[0])) }
        return (t.settingsKey, parts[1])
    }
}

/// What the command line prints.
public enum CLIOutput {
    public static func help(appName: String, cliName: String) -> String {
        """
        \(appName) command line

        Usage: \(cliName) <command> [arguments] [--json]

          list                      every tool, its group and whether it is on
          status <tool>             one tool: on or off, managed, permissions it needs
          enable <tool>             switch a tool on (the running app applies it at once)
          disable <tool>            switch a tool off
          get <area.setting>        print one setting, e.g. get app.updateSchedule
          set <area.setting> <v>    change one setting, e.g. set app.updateSchedule weekly
          apply <file>              apply a backup or exported settings file
          open [page|tool]          open Settings at a page (home, general, keyboard …) or a tool
          run <tool> <action> …     run a tool action (each tool lists its actions in `status`)
          version                   print the version
          help                      this text

        Exit code 0 when it worked, 1 when it didn't (the reason is printed).
        """
    }

    public static func list(_ s: AppSettings, managed: ManagedPolicy, json: Bool) -> String {
        let tools = ToolCatalog.all
        if json {
            let arr: [[String: Any]] = tools.map { t in
                ["id": t.id, "name": t.name, "group": t.group.rawValue, "enabled": ToolStates.isEnabled(t, in: s, managed: managed),
                 "active": ToolStates.isActive(t, in: s, managed: managed), "available": t.isBuilt, "managed": managed.isLocked(t.id)]
            }
            return JSONObject.text(arr)
        }
        let w = (tools.map(\.id.count).max() ?? 8) + 2
        var lines = tools.map { t -> String in
            let state = !t.isBuilt ? L("coming in a later version") : ToolStates.isEnabled(t, in: s, managed: managed) ? L("on") : L("off")
            let extra = managed.isLocked(t.id) ? " (" + L("managed") + ")" : ""
            return t.id.padding(toLength: w, withPad: " ", startingAt: 0) + t.name.padding(toLength: 22, withPad: " ", startingAt: 0) + state + extra
        }
        if s.paused { lines.append(L("All tools are paused.")) }
        return lines.joined(separator: "\n")
    }

    public static func status(_ t: ToolDescriptor, _ s: AppSettings, managed: ManagedPolicy, json: Bool) -> String {
        let on = ToolStates.isEnabled(t, in: s, managed: managed)
        if json {
            let o: [String: Any] = ["id": t.id, "name": t.name, "group": t.group.rawValue, "enabled": on,
                                    "active": ToolStates.isActive(t, in: s, managed: managed), "available": t.isBuilt,
                                    "managed": managed.isLocked(t.id), "permissions": t.permissions.map(\.rawValue),
                                    "actions": t.cliActions.map(\.name)]
            return JSONObject.text(o)
        }
        var lines = ["\(t.name) (\(t.id))", "  " + t.summary]
        lines.append("  " + (!t.isBuilt ? L("Coming in a later version.") : on ? L("On.") : L("Off.")) + (managed.isLocked(t.id) ? " " + L("Managed by your organisation.") : ""))
        if !t.permissions.isEmpty { lines.append("  " + L("Needs:") + " " + t.permissions.map(\.title).joined(separator: ", ")) }
        if !t.cliActions.isEmpty {
            lines.append("  " + L("Actions:"))
            for a in t.cliActions { lines.append("    run \(t.id) \(a.name) \(a.arguments)".trimmingCharacters(in: .whitespaces) + "  " + a.summary) }
        }
        return lines.joined(separator: "\n")
    }
}

/// The app's answer to a `run` command (BUG 36). The command line adds a token to the link (`_reply=<token>`) and
/// waits a few seconds for a distributed notification named `<bundle id>.reply` whose object is that token and
/// whose user info holds the exit code and the message; then it prints the message and exits with the code. Links
/// without a token (from other apps or the Finder extension) get no reply; their errors show as notifications.
public enum RunReply {
    public static let parameter = "_reply"
    /// How long the command line waits for the answer (the app may have to start first).
    public static let timeout: TimeInterval = 15

    public static func notificationName(bundleID: String) -> String { bundleID + ".reply" }

    /// The link's parameters without the reply token, and the token.
    public static func split(_ params: [String: String]) -> (params: [String: String], token: String?) {
        var p = params
        let t = p.removeValue(forKey: parameter)
        return (p, t.flatMap { $0.isEmpty ? nil : $0 })
    }

    public static func userInfo(code: Int32, message: String) -> [String: Any] { ["code": Int(code), "message": message] }

    public static func decode(_ info: [AnyHashable: Any]?) -> (code: Int32, message: String)? {
        guard let info, let code = info["code"] as? Int else { return nil }
        return (Int32(clamping: code), info["message"] as? String ?? "")
    }
}

/// Tool action arguments between the command line and the app. The command line sends positional arguments as
/// `arg00=…`, `arg01=…` (so their order survives sorted link parameters) and `key=value` arguments by name; a word
/// counts as `key=value` only when the key is a plain name, so a path such as `/a/b=c.txt` stays one argument.
public struct RunArguments: Equatable, Sendable {
    public var positional: [String] = []
    public var named: [String: String] = [:]

    /// Splits what a tool's `run` receives: `argNN=v` and plain words (flags included) are positional, in order.
    public init(_ arguments: [String]) {
        for a in arguments {
            if let (k, v) = Self.keyValue(a) {
                if Self.isPositionalKey(k) { positional.append(v) } else { named[k] = v }
            } else { positional.append(a) }
        }
    }

    /// Positional arguments without flags (`--json`, `-n`).
    public var words: [String] { positional.filter { !$0.hasPrefix("-") } }

    /// `key=value` when the key is a plain name (letters, digits, `-`, `_`, `.`, starting with a letter).
    public static func keyValue(_ a: String) -> (String, String)? {
        guard !a.hasPrefix("-"), let eq = a.firstIndex(of: "=") else { return nil }
        let k = String(a[..<eq])
        guard let f = k.unicodeScalars.first, CharacterSet.letters.contains(f),
              k.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) || "-_.".unicodeScalars.contains($0) }) else { return nil }
        return (k, String(a[a.index(after: eq)...]))
    }

    public static func isPositionalKey(_ k: String) -> Bool { k.count >= 4 && k.hasPrefix("arg") && Int(k.dropFirst(3)) != nil }

    /// What the app hands a tool for a link's parameters: positional values first (in their order, without the
    /// `argNN=` wrapper), then `key=value` for the named ones, sorted by key.
    public static func fromLink(_ params: [String: String]) -> [String] {
        let pos = params.filter { isPositionalKey($0.key) }.sorted { (Int($0.key.dropFirst(3)) ?? 0) < (Int($1.key.dropFirst(3)) ?? 0) }.map(\.value)
        let rest = params.filter { !isPositionalKey($0.key) }.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
        return pos + rest
    }

    /// The command line runs in the caller's folder; the app doesn't. Relative paths that name an existing item in
    /// `cwd` become absolute before they are sent (`rename/*.txt` from Terminal). Flags, `key=value` words, absolute
    /// and `~` paths, and words that name nothing there are left as they are.
    public static func absolutized(_ arguments: [String], cwd: String, exists: (String) -> Bool) -> [String] {
        arguments.map { a in
            guard !a.isEmpty, !a.hasPrefix("-"), !a.hasPrefix("/"), !a.hasPrefix("~"), keyValue(a) == nil else { return a }
            let full = URL(fileURLWithPath: a, relativeTo: URL(fileURLWithPath: cwd, isDirectory: true)).standardizedFileURL.path
            return exists(full) ? full : a
        }
    }

    /// Link parameters for `arguments` as the command line sends them.
    public static func linkItems(_ arguments: [String]) -> [(String, String)] {
        arguments.enumerated().map { i, a in keyValue(a) ?? (String(format: "arg%02d", i), a) }
    }
}

/// Links into the app: grabwell-toolbox://settings/general, …/tool/awake, …/enable/zones,
/// …/run/awake/start?minutes=30, …/quick-access, …/whats-new, …/welcome, …/help/permissions, …/check-updates, …/about.
public enum URLCommand: Equatable, Sendable {
    case settings(page: String)
    case tool(String)
    case enable(String), disable(String)
    case run(tool: String, action: String, parameters: [String: String])
    case quickAccess, whatsNew, welcome, checkUpdates, about, bugReport
    case help(String?)

    public static func parse(_ url: URL, scheme: String) -> URLCommand? {
        guard url.scheme?.lowercased() == scheme.lowercased() else { return nil }
        let host = (url.host ?? "").lowercased()
        let path = url.pathComponents.filter { $0 != "/" }
        var params: [String: String] = [:]
        for q in URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [] { params[q.name] = q.value ?? "" }
        switch host {
        case "", "settings": return .settings(page: path.first ?? "home")
        case "tool": return path.first.map { .tool($0) }
        case "enable": return path.first.map { .enable($0) }
        case "disable": return path.first.map { .disable($0) }
        case "run": return path.count >= 2 ? .run(tool: path[0], action: path[1], parameters: params) : nil
        case "quick-access": return .quickAccess
        case "whats-new": return .whatsNew
        case "welcome": return .welcome
        case "check-updates": return .checkUpdates
        case "about": return .about
        case "bug-report": return .bugReport
        case "help": return .help(path.first)
        default: return nil
        }
    }

    /// For the General page's list of links.
    public static func reference(scheme: String) -> [(String, String)] {
        [("\(scheme)://settings/general", L("Open Settings at a page (home, general, keyboard, or a tool's id)")),
         ("\(scheme)://tool/awake", L("Open a tool's page, or its window when it has one")),
         ("\(scheme)://enable/awake", L("Switch a tool on (disable/… switches it off)")),
         ("\(scheme)://run/<tool>/<action>?…", L("Run a tool action")),
         ("\(scheme)://quick-access", L("Show quick access")),
         ("\(scheme)://check-updates", L("Check for updates")),
         ("\(scheme)://help/permissions", L("Open help at a topic"))]
    }
}

/// A prefilled GitHub issue link (Report a bug, crash reports).
public enum IssueLink {
    public static func make(repo: String, title: String, body: String, maxLength: Int = 6000) -> URL? {
        guard !repo.isEmpty, var c = URLComponents(string: repo.hasSuffix("/") ? repo + "issues/new" : repo + "/issues/new") else { return nil }
        var b = body
        while true {
            c.queryItems = [URLQueryItem(name: "title", value: title), URLQueryItem(name: "body", value: b)]
            guard let u = c.url else { return nil }
            if u.absoluteString.count <= maxLength || b.isEmpty { return u }
            b = String(b.prefix(max(0, b.count - max(200, u.absoluteString.count - maxLength)))) + (b.hasSuffix("…") ? "" : "…")
            if b.count <= 1 { b = "" }
        }
    }
}
