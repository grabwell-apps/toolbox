import AppKit
import ToolboxCore

/// Runs a command-line command against the app's settings domain (or the one given with --domain) and tells a
/// running copy to apply the change at once.
enum CLIRunner {
    struct Outcome { var output: String; var code: Int32 }

    static func defaults(for domain: String?) -> UserDefaults {
        if let domain { return UserDefaults(suiteName: domain) ?? .standard }
        if Bundle.main.bundleIdentifier == AppInfo.bundleID { return .standard }
        return UserDefaults(suiteName: AppInfo.bundleID) ?? .standard
    }

    static func run(_ inv: CLIInvocation, managed: ManagedPolicy? = nil) -> Outcome {
        let d = defaults(for: inv.domain)
        let store = SettingsStore(defaults: d)
        var s = store.load(AppSettings.key, default: AppSettings())
        let policy = managed ?? (inv.domain == nil ? ManagedSettings.read() : ManagedPolicy())
        func changed() { store.save(s, key: AppSettings.key); d.synchronize(); System.postToRunningApp("reload") }

        switch inv.command {
        case .help: return Outcome(output: CLIOutput.help(appName: AppInfo.name, cliName: AppInfo.cliName), code: 0)
        case .version: return Outcome(output: "\(AppInfo.name) \(AppInfo.version)", code: 0)
        case .list(let json): return Outcome(output: CLIOutput.list(s, managed: policy, json: json), code: 0)
        case .status(let tool, let json):
            guard let t = ToolCatalog.find(tool) else { return fail(ToolStates.ChangeError.unknownTool(tool).localizedDescription) }
            return Outcome(output: CLIOutput.status(t, s, managed: policy, json: json), code: 0)
        case .enable(let tool), .disable(let tool):
            let on: Bool = { if case .enable = inv.command { return true } else { return false } }()
            do {
                let t = try ToolStates.set(tool, on: on, in: &s, managed: policy)
                changed()
                return Outcome(output: String(format: on ? L("%@ is on.") : L("%@ is off."), t.name), code: 0)
            } catch { return fail(error.localizedDescription) }
        case .get(let address):
            do {
                let (key, path) = try CLIParser.settingAddress(address)
                if let v = store.field(key: key, path: path) { return Outcome(output: JSONObject.text(v), code: 0) }
                if key == AppSettings.key, let v = JSONObject.encode(AppSettings()).flatMap({ obj in path.split(separator: ".").reduce(obj as Any?) { ($0 as? [String: Any])?[String($1)] } }) {
                    return Outcome(output: JSONObject.text(v), code: 0)
                }
                return fail(Lf(L("No setting “%@”."), address))
            } catch { return fail(error.localizedDescription) }
        case .set(let address, let value):
            do {
                let (key, path) = try CLIParser.settingAddress(address)
                if key == AppSettings.key, store.rawText(key) == nil { store.save(AppSettings(), key: key) }
                let before = store.rawText(key)
                try store.setField(key: key, path: path, valueText: value)
                // Check the app can still read it; put it back if not.
                if key == AppSettings.key {
                    let check = SettingsStore(defaults: d)
                    _ = check.load(key, default: AppSettings())
                    if !check.problems.isEmpty {
                        store.setRawText(before, key: key)
                        return fail(Lf(L("“%@” isn't a valid value for %@."), value, address))
                    }
                }
                d.synchronize()
                System.postToRunningApp("reload")
                return Outcome(output: Lf(L("%@ = %@"), address, value), code: 0)
            } catch { return fail(error.localizedDescription) }
        case .apply(let file):
            do {
                let doc = try BackupDocument.decode(Data(contentsOf: URL(fileURLWithPath: file)))
                store.replaceAll(with: doc.settings)
                d.synchronize()
                System.postToRunningApp("reload")
                let note = doc.files.isEmpty ? "" : " " + L("Layouts and other saved files are restored from the app (General › Back up & restore › Import).")
                return Outcome(output: Lf(L("Settings applied from %@."), (file as NSString).lastPathComponent) + note, code: 0)
            } catch { return fail(error.localizedDescription) }
        case .open(let page):
            guard let url = URL(string: "\(AppInfo.scheme)://settings/\(page)") else { return fail(L("That page name can't be used.")) }
            System.open(url)
            return Outcome(output: "", code: 0)
        case .run(let tool, let action, let arguments):
            guard let t = ToolCatalog.find(tool) else { return fail(ToolStates.ChangeError.unknownTool(tool).localizedDescription) }
            guard t.isBuilt else { return fail(ToolStates.ChangeError.notBuilt(t.name).localizedDescription) }
            guard t.cliActions.contains(where: { $0.name == action }) else {
                return fail(Lf(L("%@ has no action “%@”. `status %@` lists them."), t.name, action, t.id))
            }
            if t.id == "zones", let local = ZonesLocalCLI.run(action, arguments, domain: inv.domain) { return local }
            if t.id == "workspaces", let local = WorkspacesLocalCLI.run(action, arguments, domain: inv.domain) { return local }
            if t.id == "awake", let local = AwakeLocalCLI.run(action, arguments, domain: inv.domain) { return local }
            if t.id == "filetools", let local = FileToolsLocalCLI.run(action, arguments, domain: inv.domain) { return local }
            if t.id == "previews", let local = PreviewsLocalCLI.run(action, arguments, domain: inv.domain) { return local }
            if t.id == "search", let local = SearchLocalCLI.run(action, arguments, domain: inv.domain) { return local }
            if t.id == "disk", let local = DiskLocalCLI.run(action, arguments, domain: inv.domain) { return local }
            if t.id == "system", let local = DiagLocalCLI.run(action, arguments, domain: inv.domain) { return local }
            if t.id == "network", let local = NetworkLocalCLI.run(action, arguments, domain: inv.domain) { return local }
            return send(tool: t.id, action: action, arguments: arguments)
        case .selftest, .snapshot:
            return fail(L("Not a settings command."))
        }
    }

    static func fail(_ message: String) -> Outcome { Outcome(output: message, code: 1) }

    /// Sends a tool action to the app as a link (opening the app if it isn't running).
    static func send(tool: String, action: String, arguments: [String]) -> Outcome {
        var c = URLComponents()
        c.scheme = AppInfo.scheme; c.host = "run"; c.path = "/\(tool)/\(action)"
        // Relative paths are taken from the caller's folder (the app runs elsewhere).
        let args = RunArguments.absolutized(arguments, cwd: FileManager.default.currentDirectoryPath) { FileManager.default.fileExists(atPath: $0) }
        let token = UUID().uuidString
        c.queryItems = RunArguments.linkItems(args).map { URLQueryItem(name: $0.0, value: $0.1) } + [URLQueryItem(name: RunReply.parameter, value: token)]
        guard let url = c.url else { return fail(L("Those arguments can't be sent.")) }
        // The app answers with the outcome (BUG 36: an error used to show only as a notification, if at all).
        guard let reply = System.openAndAwaitReply(url, token: token) else {
            return Outcome(output: Lf(L("Sent to %@."), AppInfo.name), code: 0)
        }
        if reply.code == 0 && reply.message.isEmpty { return Outcome(output: Lf(L("Done in %@."), AppInfo.name), code: 0) }
        return Outcome(output: reply.message, code: reply.code)
    }
}
