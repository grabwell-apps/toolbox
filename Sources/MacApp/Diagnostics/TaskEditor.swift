import AppKit
import SwiftUI
import ToolboxCore
import UniformTypeIdentifiers

/// The task editor for launch agents and daemons: a simple form, every launchd key in the advanced list, save and
/// reload (or save only), discard, earlier revisions, import and export, a test run, the task's log and status.
final class TaskSession: ObservableObject {
    unowned let tool: DiagTool
    @Published var task: LaunchTask
    @Published var script = ""
    @Published var describe = ""
    @Published var message = ""
    @Published var testOutput = ""
    @Published var log = ""
    @Published var logMinutes = 60
    @Published var status = ""
    @Published var quarantined = false
    @Published var advanced = false
    @Published var newKey = ""
    @Published var newValue = ""
    private(set) var original: LaunchTask
    private(set) var originalScript = ""
    private(set) var path: String?
    private var statusTimer: Timer?

    init(tool: DiagTool, task: LaunchTask, path: String?) {
        self.tool = tool
        self.task = task
        original = task
        self.path = path
        if task.what == .script || (path != nil && task.target.hasPrefix("/bin/sh ")) {
            let sp = task.target.replacingOccurrences(of: "/bin/sh ", with: "")
            if let d = FileManager.default.contents(atPath: (sp as NSString).expandingTildeInPath), let s = String(data: d, encoding: .utf8) { script = s; originalScript = s }
        }
        if let p = path, let prog = LaunchTask.words(task.target).first, prog.hasPrefix("/") { quarantined = System.isQuarantined(prog) || System.isQuarantined(p) }
    }

    var dirty: Bool { task != original || script != originalScript }
    var isNew: Bool { path == nil }

    var fileURL: URL {
        if let path { return URL(fileURLWithPath: path) }
        let folder = task.scope == .me ? LaunchScanner.path("~/Library/LaunchAgents") : LaunchScanner.path(task.scope.folder)
        return URL(fileURLWithPath: folder).appendingPathComponent(task.label + ".plist")
    }
    var scriptURL: URL { tool.folder.appendingPathComponent("Scripts").appendingPathComponent(task.label + ".sh") }
    var domain: String { task.scope == .root ? "system" : "gui/\(getuid())" }

    func startStatus() {
        refreshStatus()
        guard !System.selfTest, statusTimer == nil else { return }
        statusTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in self?.refreshStatus() }
    }
    func stopStatus() { statusTimer?.invalidate(); statusTimer = nil }
    func refreshStatus() { status = task.label.isEmpty || isNew ? L("Not saved yet") : System.launchStatus(task.label) }

    /// Fills the form from a plain sentence ("run ~/backup.sh every day at 9:00").
    func applyDescription() {
        guard var t = TaskPhrase.parse(describe) else { message = L("That couldn't be understood. Try “run ~/backup.sh every day at 9:00” or “open Mail at login”."); return }
        t.scope = task.scope
        if t.label.isEmpty { t.label = task.label }
        task = t
        message = ""
    }

    /// Saves; with `reload` launchd unloads and loads it again. Earlier versions are kept as revisions.
    @discardableResult
    func save(reload: Bool = true) -> Bool {
        let problems = task.problems(appExists: { System.selfTest || FileManager.default.fileExists(atPath: $0) })
        if let p = problems.first { message = p.message; return false }
        if task.what == .command && LaunchTask.looksTooComplex(task.target) {
            let a = System.ask("diag.task-complex", title: L("Make this a shell script?"),
                               text: L("launchd runs one program with its arguments; pipes, redirection, variables and several commands need a shell. Grabwell Toolbox can save the command as a small script and run that."),
                               buttons: [L("Make a Script"), L("Save As Is"), L("Cancel")], style: .informational)
            if a == 2 { return false }
            if a == 0 { script = "#!/bin/sh\n" + task.target + "\n"; task.what = .script }
        }
        if task.scope.needsAdmin {
            let a = System.ask("diag.task-admin", title: L("Save for every user?"), text: L("Tasks for every user or for the system are saved with your administrator password."), buttons: [L("Continue"), L("Cancel")], style: .informational)
            if a != 0 { return false }
        }
        let url = fileURL
        do {
            var scriptPath: String?
            if task.what == .script {
                try FileManager.default.createDirectory(at: scriptURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data(script.utf8).write(to: scriptURL, options: .atomic)
                scriptPath = scriptURL.path
            }
            if tool.settings.launch.keepRevisions, let old = FileManager.default.contents(atPath: url.path) {
                let rev = tool.revisionsFolder.appendingPathComponent(LaunchTask.revisionName(original.label.isEmpty ? task.label : original.label, date: Date()))
                System.writeOwn(old, to: rev)
            }
            try System.writeLaunchFile(task.plistData(scriptPath: scriptPath), to: url)
            if let prog = LaunchTask.words(task.target).first, prog.hasPrefix("/"), quarantined { _ = System.removeQuarantine(prog); quarantined = false }
            if reload && task.enabled {
                _ = System.launchctl(["bootout", "\(domain)/\(original.label.isEmpty ? task.label : original.label)"], admin: task.scope.needsAdmin)
                let r = System.launchctl(["bootstrap", domain, url.path], admin: task.scope.needsAdmin)
                if !r.ok { message = Lf(L("Saved, but launchd didn't load it: %@"), r.output.trimmingCharacters(in: .whitespacesAndNewlines)) }
                else { message = L("Saved and loaded.") }
            } else { message = reload ? L("Saved (disabled, so not loaded).") : L("Saved without reloading.") }
            path = url.path
            original = task
            originalScript = script
            refreshStatus()
            tool.launch.scan()
            return true
        } catch { message = error.localizedDescription; return false }
    }

    func discard() { task = original; script = originalScript; message = "" }

    var revisions: [(name: String, date: Date)] {
        let label = original.label.isEmpty ? task.label : original.label
        guard !label.isEmpty else { return [] }
        return ((try? FileManager.default.contentsOfDirectory(atPath: tool.revisionsFolder.path)) ?? []).compactMap { n in LaunchTask.revisionDate(n, label: label).map { (n, $0) } }.sorted { $0.date > $1.date }
    }

    func revert(to name: String) {
        guard let d = FileManager.default.contents(atPath: tool.revisionsFolder.appendingPathComponent(name).path), var t = LaunchTask.read(d, scope: task.scope) else { message = L("That revision can't be read."); return }
        t.scope = task.scope
        task = t
        message = L("Earlier revision loaded. Save to use it.")
    }

    func duplicate() {
        var t = task
        t.label = task.label + ".copy"
        tool.openTaskEditor(task: t, path: nil)
    }

    func export() {
        guard let url = System.chooseSaveURL(name: task.label + ".plist", type: .propertyList) else { return }
        try? System.write(task.plistData(scriptPath: task.what == .script ? scriptURL.path : nil), to: url)
    }

    /// Runs the task's command now and shows what it printed (the task itself isn't started by launchd).
    func test() {
        let args: [String]
        switch task.what {
        case .command: args = LaunchTask.words(task.target)
        case .script: args = ["/bin/sh", "-c", script]
        case .app: args = ["/usr/bin/open", task.target]
        case .shortcut: args = ["/usr/bin/shortcuts", "run", task.target]
        }
        guard !args.isEmpty else { return }
        testOutput = L("Running…")
        let work = { [weak self] in
            let r = System.runNow(args)
            let done: () -> Void = { self?.testOutput = Lf(L("Exit code %d"), r.code) + "\n" + r.output }
            if Thread.isMainThread { done() } else { DispatchQueue.main.async(execute: done) }
        }
        if System.selfTest { work() } else { DispatchQueue.global(qos: .utility).async(execute: work) }
    }

    func loadLog() {
        let prog = LaunchTask.words(task.target).first ?? task.label
        let minutes = logMinutes
        let work = { [weak self] in
            let out = System.taskLog(prog, minutes: minutes)
            let done: () -> Void = { self?.log = out.isEmpty ? L("No log entries in that time.") : out }
            if Thread.isMainThread { done() } else { DispatchQueue.main.async(execute: done) }
        }
        if System.selfTest { work() } else { DispatchQueue.global(qos: .utility).async(execute: work) }
    }

    func addKey() {
        guard let k = LaunchKey.all.first(where: { $0.key == newKey }) else { return }
        let v: PlistValue
        switch k.kind {
        case .bool: v = .bool(["1", "true", "yes", "on"].contains(newValue.lowercased()))
        case .int: v = .int(Int(newValue) ?? 0)
        case .array: v = .array(newValue.split(separator: ",").map { .string($0.trimmingCharacters(in: .whitespaces)) })
        case .dict: v = .dict(Dictionary(uniqueKeysWithValues: newValue.split(separator: ",").compactMap { pair -> (String, PlistValue)? in
            let kv = pair.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            return kv.count == 2 ? (kv[0], .string(kv[1])) : nil
        }))
        case .string: v = .string(newValue)
        }
        task.extra[k.key] = v
        newKey = ""; newValue = ""
    }
}

extension DiagTool {
    func openTaskEditor(_ item: LaunchItem?, describe: Bool = false) {
        if let i = item, let d = System.readLaunchFile(i.path) {
            let scope: LaunchTask.Scope = i.category == .daemons ? .root : (i.category == .globalAgents ? .everyone : .me)
            guard let t = LaunchTask.read(d, scope: scope) else { launch.message = L("The property list can't be read."); return }
            openTaskEditor(task: t, path: i.path)
        } else {
            var t = LaunchTask()
            t.label = "com.\(NSUserName().lowercased().filter { $0.isLetter || $0.isNumber }).task"
            openTaskEditor(task: t, path: nil, describe: describe)
        }
    }

    func openTaskEditor(task: LaunchTask, path: String?, describe: Bool = false) {
        guard let c = controller else { return }
        if let s = taskSession, s.dirty, c.windows.isVisible("diag-task") {
            let a = System.ask("diag.task-switch", title: L("Discard your changes?"), text: L("Your changes will be lost if you don't save them."), buttons: [L("Discard"), L("Cancel")])
            if a != 0 { return }
        }
        c.windows.forget("diag-task")
        let s = TaskSession(tool: self, task: task, path: path)
        if describe { s.describe = " " }
        taskSession = s
        _ = c.windows.show("diag-task", title: path == nil ? L("New Task") : task.label, size: CGSize(width: 728, height: 564), min: CGSize(width: 600, height: 480)) { TaskEditorView(session: s) }
        c.windows.shouldClose["diag-task"] = { [weak s] in
            guard let s else { return true }
            if s.dirty {
                let a = System.ask("diag.task-close", title: L("Save your changes?"), text: L("Your changes will be lost if you don't save them."), buttons: [L("Save"), L("Don't Save"), L("Cancel")])
                if a == 2 { return false }
                if a == 0 && !s.save() { return false }
            }
            s.stopStatus()
            return true
        }
        s.startStatus()
    }

    func importTask() {
        guard let url = System.chooseFiles(title: L("Choose a launchd property list"), types: [.propertyList], folders: false).first,
              let d = try? Data(contentsOf: url), let t = LaunchTask.read(d) else { return }
        openTaskEditor(task: t, path: nil)
    }

    func newSmartFolder() {
        guard let c = controller else { return }
        c.windows.forget("diag-smart")
        _ = c.windows.show("diag-smart", title: L("New Smart Folder"), size: CGSize(width: 520, height: 360), min: CGSize(width: 440, height: 300)) { SmartFolderEditor(tool: self) }
    }
}

struct TaskEditorView: View {
    @ObservedObject var session: TaskSession
    @State private var tab = 0

    var body: some View {
        VStack(spacing: 0) {
            if session.quarantined {
                Text(L("This task is quarantined and may not run. Save to remove the quarantine attribute.")).font(.callout).padding(8).frame(maxWidth: .infinity, alignment: .leading).background(Color.orange.opacity(0.15))
            }
            Picker("", selection: $tab) { Text(L("Task")).tag(0); Text(L("All Keys")).tag(1); Text(L("Test and Log")).tag(2) }.pickerStyle(.segmented).labelsHidden().padding(10).fixedSize()
            ScrollView {
                Group {
                    switch tab {
                    case 0: simple
                    case 1: advancedKeys
                    default: testAndLog
                    }
                }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            HStack(spacing: 8) {
                Text(session.status).font(.caption).foregroundStyle(.secondary)
                if !session.message.isEmpty { Text(session.message).font(.caption).foregroundStyle(.orange).lineLimit(2) }
                Spacer()
                Menu(L("More")) {
                    Button(L("Duplicate")) { session.duplicate() }.disabled(session.isNew)
                    Button(L("Export…")) { session.export() }
                    Menu(L("Revert To")) {
                        ForEach(session.revisions, id: \.name) { r in Button(DiagFormat.dateTime(r.date)) { session.revert(to: r.name) } }
                    }.disabled(session.revisions.isEmpty)
                    if !session.isNew { Button(L("Reveal in Finder")) { System.reveal(session.fileURL) } }
                }.fixedSize()
                Button(L("Discard")) { session.discard() }.disabled(!session.dirty)
                Button(L("Save Only")) { session.save(reload: false) }.help(L("Save without reloading the task"))
                Button(L("Save")) { session.save() }.keyboardShortcut("s").buttonStyle(.borderedProminent)
            }.padding(10)
        }
    }

    var simple: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !session.describe.isEmpty || session.isNew {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L("Describe the task")).font(.headline)
                    HStack {
                        TextField(L("e.g. run ~/backup.sh every day at 9:00"), text: $session.describe).textFieldStyle(.roundedBorder)
                        Button(L("Fill In")) { session.applyDescription() }.disabled(session.describe.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
                Divider()
            }
            Form {
                Toggle(L("Enabled"), isOn: $session.task.enabled)
                TextField(L("Name"), text: $session.task.label)
                Picker(L("For"), selection: $session.task.scope) { ForEach(LaunchTask.Scope.allCases, id: \.self) { Text($0.title).tag($0) } }.disabled(!session.isNew)
                Picker(L("Runs"), selection: $session.task.what) { ForEach(LaunchTask.What.allCases, id: \.self) { Text($0.title).tag($0) } }
                switch session.task.what {
                case .script:
                    TextEditor(text: $session.script).font(.system(size: session.tool.settings.launch.editorFontSize, design: .monospaced)).frame(minHeight: 120)
                    Button(L("Open in Script Editor…")) { session.tool.openScriptEditor() }.help(L("Colouring, find and replace, run all or part, save as an app"))
                case .app:
                    HStack { TextField(L("App"), text: $session.task.target); Button(L("Choose…")) { if let u = System.chooseFiles(title: L("Choose an app"), types: [.application], folders: false).first { session.task.target = u.path } } }
                default:
                    TextField(session.task.what == .shortcut ? L("Shortcut name") : L("Command"), text: $session.task.target)
                }
                Toggle(L("At load (log-in or start-up)"), isOn: $session.task.runAtLoad)
                Toggle(L("Keep running"), isOn: $session.task.keepAlive)
                Toggle(L("Start again if it crashes"), isOn: $session.task.relaunchOnCrash)
                HStack {
                    Toggle(L("Every"), isOn: Binding(get: { session.task.interval != nil }, set: { session.task.interval = $0 ? 3600 : nil }))
                    TextField("", value: Binding(get: { session.task.interval ?? 3600 }, set: { session.task.interval = $0 }), format: .number).frame(width: 80).disabled(session.task.interval == nil)
                    Text(L("seconds"))
                }
                HStack {
                    Toggle(L("Daily at"), isOn: Binding(get: { !session.task.calendar.isEmpty }, set: { session.task.calendar = $0 ? [["Hour": 9, "Minute": 0]] : [] }))
                    Stepper(value: Binding(get: { session.task.calendar.first?["Hour"] ?? 9 }, set: { v in if !session.task.calendar.isEmpty { session.task.calendar[0]["Hour"] = v } }), in: 0...23) {
                        Text(String(format: "%02d:%02d", session.task.calendar.first?["Hour"] ?? 9, session.task.calendar.first?["Minute"] ?? 0))
                    }.disabled(session.task.calendar.isEmpty)
                    Stepper("", value: Binding(get: { session.task.calendar.first?["Minute"] ?? 0 }, set: { v in if !session.task.calendar.isEmpty { session.task.calendar[0]["Minute"] = v } }), in: 0...59, step: 5).labelsHidden().disabled(session.task.calendar.isEmpty)
                }
                TextField(L("When these change"), text: Binding(get: { session.task.watchPaths.joined(separator: ", ") }, set: { session.task.watchPaths = $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }), prompt: Text(L("Paths, separated by commas")))
                Toggle(L("When a disk is mounted"), isOn: $session.task.startOnMount)
                TextField(L("Output file"), text: $session.task.standardOut)
                TextField(L("Error file"), text: $session.task.standardError)
            }
        }
    }

    var advancedKeys: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("Extra keys (kept as they are)")).font(.headline)
            if session.task.extra.isEmpty { Text(L("None")).foregroundStyle(.secondary) }
            ForEach(session.task.extra.keys.sorted(), id: \.self) { k in
                HStack { Text(k).bold(); Text(String(describing: session.task.extra[k]!.any)).lineLimit(1).foregroundStyle(.secondary); Spacer(); Button(L("Remove")) { session.task.extra[k] = nil } }
            }
            Divider()
            HStack {
                Picker(L("Add key"), selection: $session.newKey) {
                    Text(L("Choose…")).tag("")
                    ForEach(LaunchKey.all.filter { !["Label", "ProgramArguments", "Program"].contains($0.key) }, id: \.key) { Text("\($0.group): \($0.key)").tag($0.key) }
                }.frame(maxWidth: 320)
                TextField(L("Value"), text: $session.newValue).textFieldStyle(.roundedBorder)
                Button(L("Add")) { session.addKey() }.disabled(session.newKey.isEmpty)
            }
            if let k = LaunchKey.all.first(where: { $0.key == session.newKey }) { Text(k.help).font(.caption).foregroundStyle(.secondary) }
            Divider()
            Text(L("Every key")).font(.headline)
            ForEach(Array(Dictionary(grouping: LaunchKey.all, by: \.group).keys.sorted()), id: \.self) { g in
                Text(g).font(.subheadline).foregroundStyle(.secondary)
                ForEach(LaunchKey.all.filter { $0.group == g }, id: \.key) { k in
                    VStack(alignment: .leading, spacing: 1) { Text(k.key).font(.callout.monospaced()); Text(k.help).font(.caption).foregroundStyle(.secondary) }
                }
            }
        }
    }

    var testAndLog: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack { Text(L("Test")).font(.headline); Spacer(); Button(L("Run Now")) { session.test() } }
            Text(session.testOutput.isEmpty ? L("Runs the task's command once and shows what it printed.") : session.testOutput)
                .font(.system(.caption, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(6).background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.04)))
            Divider()
            HStack {
                Text(L("Log")).font(.headline)
                Spacer()
                Picker(L("Last"), selection: $session.logMinutes) {
                    Text(L("1 minute")).tag(1); Text(L("10 minutes")).tag(10); Text(L("1 hour")).tag(60); Text(L("8 hours")).tag(480); Text(L("1 day")).tag(1440)
                }.fixedSize()
                Button(L("Refresh")) { session.loadLog() }
            }
            Text(session.log.isEmpty ? L("Shows the system log of the task's program.") : session.log)
                .font(.system(.caption, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(6).background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.04)))
        }
    }
}

/// A smart folder: name, any/all/none, rules, with a live count.
struct SmartFolderEditor: View {
    @ObservedObject var tool: DiagTool
    @State private var folder = TaskSmartFolder(name: L("My tasks"), rules: [TaskSmartFolder.Rule(kind: .enabled)])
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField(L("Name"), text: $folder.name).textFieldStyle(.roundedBorder)
            Picker(L("Match"), selection: $folder.match) { ForEach(TaskSmartFolder.Match.allCases, id: \.self) { Text($0.title).tag($0) } }.pickerStyle(.segmented)
            Text(folder.header).font(.caption).foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment: .leading) {
                    ForEach(folder.rules.indices, id: \.self) { i in
                        HStack {
                            Picker("", selection: $folder.rules[i].kind) { ForEach(TaskSmartFolder.Rule.Kind.allCases, id: \.self) { Text($0.title).tag($0) } }.labelsHidden().fixedSize()
                            if folder.rules[i].kind.needsValue { TextField(folder.rules[i].kind == .hasTag ? L("Tag") : L("Value"), text: $folder.rules[i].value).textFieldStyle(.roundedBorder) }
                            Button { folder.rules.remove(at: i) } label: { Image(systemName: "minus.circle") }.buttonStyle(.plain)
                        }
                    }
                }
            }
            let matching = tool.launch.items.filter { folder.matches($0, tags: tool.settings.launch.tags[$0.id] ?? []) }
            if !matching.isEmpty {
                Text(L("Preview")).font(.caption.bold())
                ScrollView { VStack(alignment: .leading, spacing: 1) { ForEach(matching.prefix(30)) { i in Text(i.name).font(.caption).lineLimit(1) } }.frame(maxWidth: .infinity, alignment: .leading) }
                    .frame(maxHeight: 90)
            }
            HStack {
                Button(L("Add Rule")) { folder.rules.append(TaskSmartFolder.Rule(kind: .nameContains)) }
                Spacer()
                Text(Lf(L("%d items match"), tool.launch.items.filter { folder.matches($0, tags: tool.settings.launch.tags[$0.id] ?? []) }.count)).font(.caption).foregroundStyle(.secondary)
                Button(L("Save")) { tool.update { $0.launch.smartFolders.append(folder) }; tool.controller?.windows.forget("diag-smart") }.keyboardShortcut(.defaultAction).disabled(folder.name.isEmpty || folder.rules.isEmpty)
            }
        }.padding(16)
    }
}
