import AppKit
import ToolboxCore

/// Keep Awake from the command line: `status` is read from the saved state; `start` is checked here first (so a bad
/// time, process or end time is refused with a non-zero exit and nothing is kept awake), `--parent` becomes the
/// shell's process ID, then the request goes to the app as a link.
enum AwakeLocalCLI {
    /// nil = not handled here (sent to the running app as it is).
    static func run(_ action: String, _ args: [String], domain: String?) -> CLIRunner.Outcome? {
        let store = SettingsStore(defaults: CLIRunner.defaults(for: domain))
        switch action {
        case "status":
            let state = store.load(AwakeState.key, default: AwakeState())
            let s = store.load("settings.tool.awake", default: AwakeSettings())
            return CLIRunner.Outcome(output: AwakeCLI.status(state, settings: s, json: args.contains("--json"), now: Date()), code: 0)
        case "start":
            var r: AwakeCLI.Request
            do { r = try AwakeCLI.parseStart(args, now: Date()) } catch { return CLIRunner.fail(error.localizedDescription) }
            var out = args.filter { $0 != "--parent" && $0 != "-u" && $0 != "--use-parent-pid" }
            if r.parent {
                let parent = getppid()
                guard parent > 1, System.isProcessAlive(parent) || System.selfTest else { return CLIRunner.fail(AwakeCLI.noParent.message) }
                r.pid = parent
                out += ["--pid", "\(parent)"]
            }
            if let p = r.pid {
                if p == getpid() || NSRunningApplication.runningApplications(withBundleIdentifier: AppInfo.bundleID).contains(where: { $0.processIdentifier == p }) {
                    return CLIRunner.fail(AwakeCLI.ownPID.message)
                }
                if !System.isProcessAlive(p) && !(System.selfTest && r.parent) { return CLIRunner.fail(AwakeCLI.noProcess.message) }
            }
            return CLIRunner.send(tool: "awake", action: action, arguments: out)
        case "extend":
            if let w = AwakeCLI.normalise(args).first(where: { !$0.hasPrefix("-") }), AwakeDuration.parse(w) == nil { return CLIRunner.fail(AwakeCLI.badTime.message) }
            return nil
        default:
            return nil
        }
    }
}
