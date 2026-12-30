import AppKit
import ToolboxCore

/// Registers every built tool with the model (the app, the self-test and snapshots all start this way).
enum Tools {
    struct Registered { let zones: ZonesTool; let workspaces: WorkspacesTool; let awake: AwakeTool; let pointer: PointerTool; let filetools: FileToolsTool; let previews: PreviewsTool; let search: SearchTool; let disk: DiskTool; let system: DiagTool; let network: NetworkTool; let presenter: PresenterTool }

    @discardableResult
    static func registerAll(_ model: AppModel, _ controller: AppController) -> Registered {
        let zones = ZonesTool(model: model)
        zones.controller = controller
        zones.reregister = { [weak controller] in controller?.registerShortcuts() }
        model.register(zones)
        let workspaces = WorkspacesTool(model: model)
        workspaces.controller = controller
        workspaces.reregister = { [weak controller] in controller?.registerShortcuts() }
        model.register(workspaces)
        let awake = AwakeTool(model: model)
        awake.controller = controller
        awake.reregister = { [weak controller] in controller?.registerShortcuts() }
        model.register(awake)
        let pointer = PointerTool(model: model)
        pointer.controller = controller
        pointer.reregister = { [weak controller] in controller?.registerShortcuts() }
        model.register(pointer)
        let filetools = FileToolsTool(model: model)
        filetools.controller = controller
        filetools.reregister = { [weak controller] in controller?.registerShortcuts() }
        model.register(filetools)
        let previews = PreviewsTool(model: model)
        previews.controller = controller
        previews.reregister = { [weak controller] in controller?.registerShortcuts() }
        model.register(previews)
        let search = SearchTool(model: model)
        search.controller = controller
        search.reregister = { [weak controller] in controller?.registerShortcuts() }
        controller.windows.externalCount = { [weak search] in search?.visibleWindowCount ?? 0 }
        model.register(search)
        let disk = DiskTool(model: model)
        disk.controller = controller
        disk.reregister = { [weak controller] in controller?.registerShortcuts() }
        model.register(disk)
        let system = DiagTool(model: model)
        system.controller = controller
        system.reregister = { [weak controller] in controller?.registerShortcuts() }
        model.register(system)
        let network = NetworkTool(model: model)
        network.controller = controller
        network.reregister = { [weak controller] in controller?.registerShortcuts() }
        model.register(network)
        let presenter = PresenterTool(model: model)
        presenter.controller = controller
        presenter.reregister = { [weak controller] in controller?.registerShortcuts() }
        model.register(presenter)
        return Registered(zones: zones, workspaces: workspaces, awake: awake, pointer: pointer, filetools: filetools, previews: previews, search: search, disk: disk, system: system, network: network, presenter: presenter)
    }
}

/// Window Zones commands the command-line process answers itself, from the layouts file (the running app watches
/// the file and applies changes at once). Commands that show something need the app running.
enum ZonesLocalCLI {
    static func dataFolder(domain: String?) -> URL {
        if let domain { return FileManager.default.temporaryDirectory.appendingPathComponent(domain) }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent(AppInfo.bundleID)
    }

    /// nil = not handled here (send it to the running app).
    static func run(_ action: String, _ args: [String], domain: String?) -> CLIRunner.Outcome? {
        if ZonesCLI.appActions.contains(action) {
            let running = NSRunningApplication.runningApplications(withBundleIdentifier: AppInfo.bundleID).contains { $0.processIdentifier != getpid() }
            if !running && !System.selfTest { return CLIRunner.Outcome(output: Lf(L("%@ isn't running. Open it first."), AppInfo.name), code: 1) }
            return nil
        }
        let url = dataFolder(domain: domain).appendingPathComponent(ZoneLibrary.folder).appendingPathComponent(ZoneLibrary.fileName)
        var lib: ZoneLibrary
        do { lib = try ZoneLibrary.read(try? Data(contentsOf: url)) } catch { return CLIRunner.Outcome(output: error.localizedDescription, code: 1) }
        let store = SettingsStore(defaults: CLIRunner.defaults(for: domain))
        let s = store.load("settings.tool.zones", default: ZonesSettings())
        let displays = System.displays()
        let spanning = s.spanAllDisplays && displays.count > 1 && Displays.canSpan(displays)
        let r = ZonesCLI.run(action, args, library: &lib, displays: displays, spanning: spanning, pointerDisplay: Displays.at(System.pointer, in: displays))
        if r.changed {
            do { try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true); try lib.encoded().write(to: url, options: .atomic) }
            catch { return CLIRunner.Outcome(output: error.localizedDescription, code: 1) }
        }
        return CLIRunner.Outcome(output: r.output, code: r.code)
    }
}

/// Workspaces from the command line: `list` and `setups` are read from the workspaces file; `launch` asks the running
/// app and waits for its report (Ctrl-C cancels the rest of the launch); other actions go to the running app as links.
enum WorkspacesLocalCLI {
    static func library(domain: String?) -> Result<WorkspaceLibrary, CLIRunner.Outcome> {
        let url = ZonesLocalCLI.dataFolder(domain: domain).appendingPathComponent(WorkspaceLibrary.folder).appendingPathComponent(WorkspaceLibrary.fileName)
        do { return .success(try WorkspaceLibrary.read(try? Data(contentsOf: url))) }
        catch { return .failure(CLIRunner.Outcome(output: error.localizedDescription, code: WorkspaceExit.unreadable.rawValue)) }
    }

    /// nil = not handled here (sent to the running app).
    static func run(_ action: String, _ args: [String], domain: String?) -> CLIRunner.Outcome? {
        let json = args.contains("--json")
        switch action {
        case "list", "setups":
            let lib: WorkspaceLibrary
            switch library(domain: domain) { case .success(let l): lib = l; case .failure(let o): return o }
            let s = SettingsStore(defaults: CLIRunner.defaults(for: domain)).load("settings.tool.workspaces", default: WorkspacesSettings())
            if action == "setups" { return CLIRunner.Outcome(output: WorkspacesCLI.setups(lib, current: System.displays(), json: json), code: 0) }
            let target = args.first { !$0.hasPrefix("--") }
            do { return CLIRunner.Outcome(output: try WorkspacesCLI.list(lib, target: target, details: args.contains("--details"), json: json, sort: s.sort), code: 0) }
            catch let f as WorkspacesCLI.Failure { return CLIRunner.Outcome(output: f.message, code: f.code.rawValue) }
            catch { return CLIRunner.Outcome(output: error.localizedDescription, code: WorkspaceExit.internalError.rawValue) }
        case "launch":
            let a: WorkspacesCLI.LaunchArguments
            do { a = try WorkspacesCLI.parseLaunch(args) } catch let f as WorkspacesCLI.Failure { return CLIRunner.Outcome(output: f.message, code: f.code.rawValue) }
            catch { return CLIRunner.Outcome(output: error.localizedDescription, code: 1) }
            let lib: WorkspaceLibrary
            switch library(domain: domain) { case .success(let l): lib = l; case .failure(let o): return o }
            let w: Workspace
            do { w = try WorkspacesCLI.find(a.target, in: lib) } catch let f as WorkspacesCLI.Failure { return CLIRunner.Outcome(output: f.message, code: f.code.rawValue) }
            catch { return CLIRunner.Outcome(output: error.localizedDescription, code: 12) }
            let settings = SettingsStore(defaults: CLIRunner.defaults(for: domain)).load(AppSettings.key, default: AppSettings())
            if let t = ToolCatalog.tool("workspaces"), !ToolStates.isActive(t, in: settings, managed: ManagedPolicy()) {
                return CLIRunner.Outcome(output: L("Workspaces is switched off."), code: WorkspaceExit.disabled.rawValue)
            }
            if System.selfTest { return CLIRunner.Outcome(output: "launch \(w.id)", code: 0) }
            let running = NSRunningApplication.runningApplications(withBundleIdentifier: AppInfo.bundleID).contains { $0.processIdentifier != getpid() }
            guard running else { return CLIRunner.Outcome(output: Lf(L("%@ isn't running. Open it first."), AppInfo.name), code: WorkspaceExit.notRunning.rawValue) }
            return wait(for: w, timeout: a.timeout, json: a.json)
        default:
            return nil
        }
    }

    /// Sends the launch to the running app and waits for its answer (the app keeps the deadline; this waits a little
    /// longer in case the app doesn't answer at all).
    private static func wait(for w: Workspace, timeout: Int, json: Bool) -> CLIRunner.Outcome {
        let request = UUID().uuidString
        var answer: CLIRunner.Outcome?
        let center = DistributedNotificationCenter.default()
        let token = center.addObserver(forName: Notification.Name(AppInfo.bundleID + ".result"), object: nil, queue: .main) { n in
            guard let text = n.object as? String, let o = JSONObject.parse(text), o["request"] as? String == request else { return }
            answer = CLIRunner.Outcome(output: o["output"] as? String ?? "", code: Int32(o["code"] as? Int ?? 12))
        }
        defer { center.removeObserver(token) }
        signal(SIGINT, SIG_IGN)
        let sigint = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
        var cancelledAt: Date?
        sigint.setEventHandler {
            cancelledAt = Date()
            System.postToRunningApp("tool:workspaces:cancel \(request)")
        }
        sigint.resume()
        defer { sigint.cancel() }
        System.postToRunningApp("tool:workspaces:launch \(request) \(json ? -timeout : timeout) \(w.id)")
        let end = Date().addingTimeInterval(Double(timeout) + 15)
        // After Ctrl-C the app has 2 s to answer with what it cancelled.
        while answer == nil && Date() < end {
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            if let c = cancelledAt, Date().timeIntervalSince(c) > 2 { break }
        }
        if let a = answer { return a }
        if cancelledAt != nil { return CLIRunner.Outcome(output: WorkspaceExit.cancelled.title, code: WorkspaceExit.cancelled.rawValue) }
        return CLIRunner.Outcome(output: Lf(L("%@ didn't answer in time."), AppInfo.name), code: WorkspaceExit.timeout.rawValue)
    }
}

/// A command-line outcome can stand for a failure (the workspaces file couldn't be read).
extension CLIRunner.Outcome: Error {}
