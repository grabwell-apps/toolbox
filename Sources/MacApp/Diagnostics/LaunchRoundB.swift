import AppKit
import SwiftUI
import ToolboxCore

/// Launch items round B: layouts (list, icons, timeline), tags, the disabled list, share and go to, the change
/// watcher remembering what it saw between runs, dropped task files and the script editor window.
extension System {
    /// Shows the share menu for files (recorded in the self-test).
    static func share(_ urls: [URL]) {
        if selfTest { return record("share \(urls.map(\.lastPathComponent).joined(separator: ", "))") }
        guard let w = NSApp.keyWindow, let v = w.contentView else { return }
        let picker = NSSharingServicePicker(items: urls)
        let p = v.convert(w.mouseLocationOutsideOfEventStream, from: nil)
        picker.show(relativeTo: NSRect(x: p.x, y: p.y, width: 1, height: 1), of: v, preferredEdge: .minY)
    }

    /// Writes a small app bundle (scratch only in the self-test) and marks its program executable.
    static func writeScriptApp(_ files: [(path: String, data: Data, executable: Bool)], to app: URL) throws {
        if selfTest, !isScratch(app) { return record("script app \(app.lastPathComponent)") }
        for f in files {
            let u = app.appendingPathComponent(f.path)
            try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            try f.data.write(to: u, options: .atomic)
            if f.executable { try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: u.path) }
        }
    }
}

extension StartupSession {
    var watchFile: URL { tool.folder.appendingPathComponent("launch watch.json") }

    func saveWatchSnapshot() {
        guard settings.changeWatcher, let d = try? JSONEncoder().encode(watchSnapshot.mapValues(\.timeIntervalSince1970)) else { return }
        System.writeOwn(d, to: watchFile)
    }

    /// Compares what the watcher saw last time with now: changes made while the app wasn't running.
    func noticeChangesWhileAway() {
        defer { saveWatchSnapshot() }
        guard let d = try? Data(contentsOf: watchFile), let old = try? JSONDecoder().decode([String: Double].self, from: d) else { return }
        var lines: [String] = []
        for (p, t) in watchSnapshot {
            if let o = old[p] { if abs(o - t.timeIntervalSince1970) > 0.5 { lines.append(Lf(L("Changed: %@"), (p as NSString).lastPathComponent)) } }
            else { lines.append(Lf(L("Added: %@"), (p as NSString).lastPathComponent)) }
        }
        for p in old.keys where watchSnapshot[p] == nil && !settings.unwatched.contains(p) { lines.append(Lf(L("Removed: %@"), (p as NSString).lastPathComponent)) }
        guard !lines.isEmpty else { return }
        System.notify(Lf(L("Changed while %@ wasn't running"), AppInfo.name), body: lines.sorted().joined(separator: "\n"))
    }

    func setWatched(_ i: LaunchItem, _ on: Bool) {
        update { if on { $0.unwatched.remove(i.path) } else { $0.unwatched.insert(i.path) } }
        watchSnapshot = folderSnapshot()
        saveWatchSnapshot()
    }

    func editTags(_ i: LaunchItem) {
        let now = (settings.tags[i.id] ?? []).joined(separator: ", ")
        guard let typed = System.askText("diag.launch-tags", title: L("Tags"), text: Lf(L("Tags for “%@”, separated by commas:"), i.name), value: now) else { return }
        let tags = typed.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        update { $0.tags[i.id] = tags.isEmpty ? nil : Array(NSOrderedSet(array: tags)) as? [String] }
    }

    var allTags: [String] { Array(Set(settings.tags.values.flatMap { $0 })).sorted { $0.localizedStandardCompare($1) == .orderedAscending } }

    /// Opens the folder that holds the item (Lingon's "Go to").
    func goTo(_ i: LaunchItem) { System.open(URL(fileURLWithPath: (i.path as NSString).deletingLastPathComponent)) }
}

extension DiagTool {
    /// A property list dropped on the app: opens it as a new task (false when it isn't a launchd task).
    func importDropped(_ url: URL) -> Bool {
        guard let d = try? Data(contentsOf: url),
              let dict = (try? PropertyListSerialization.propertyList(from: d, format: nil)) as? [String: Any], dict["Label"] is String,
              dict["Program"] != nil || dict["ProgramArguments"] != nil, let t = LaunchTask.read(d) else { return false }
        openTaskEditor(task: t, path: nil)
        return true
    }

    func openScriptEditor() {
        guard let c = controller, let s = taskSession else { return }
        _ = c.windows.show("diag-script", title: Lf(L("Script: %@"), s.task.label.isEmpty ? L("New task") : s.task.label), size: CGSize(width: 760, height: 560), min: CGSize(width: 520, height: 380)) {
            ScriptEditorView(session: s)
        }
    }
}

// MARK: Layouts

struct LaunchGrid: View {
    @ObservedObject var session: StartupSession
    let rows: [LaunchItem]
    let menu: (LaunchItem) -> NSMenu
    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), spacing: 10)], spacing: 12) {
                ForEach(rows) { i in
                    let on = session.selection.contains(i.id)
                    VStack(spacing: 4) {
                        Image(nsImage: LaunchGrid.icon(i)).resizable().frame(width: 40, height: 40).opacity(i.disabled ? 0.4 : 1)
                        Text(i.name).font(.caption).lineLimit(2).truncationMode(.middle).minimumScaleFactor(0.8).multilineTextAlignment(.center).foregroundStyle(i.disabled ? .secondary : .primary)
                        if !(session.settings.tags[i.id] ?? []).isEmpty { Text((session.settings.tags[i.id] ?? []).joined(separator: ", ")).font(.caption2).foregroundStyle(.secondary).lineLimit(1) }
                    }
                    .frame(width: 104, height: 92).padding(4)
                    .background(RoundedRectangle(cornerRadius: 8).fill(on ? Color.accentColor.opacity(0.25) : i.flagged ? Color.red.opacity(0.2) : i.programMissing ? Color.yellow.opacity(0.2) : Color.clear))
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) { session.detail = i }
                    .onTapGesture { session.selection = [i.id] }
                    .contextMenu { ForEach(Array(menu(i).items.enumerated()), id: \.offset) { _, m in if m.isSeparatorItem { Divider() } else { Button(m.title) { (m as? ClosureMenuItem)?.fire() } } } }
                    .help(i.details)
                }
            }.padding(10).frame(maxWidth: .infinity, alignment: .topLeading)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    static func icon(_ i: LaunchItem) -> NSImage {
        let symbol: String
        switch i.category {
        case .loginItems, .backgroundItems: symbol = "person.crop.circle.badge.checkmark"
        case .userAgents, .globalAgents: symbol = "gearshape"
        case .daemons: symbol = "gearshape.2"
        case .cronJobs, .periodicScripts: symbol = "clock"
        case .browserExtensions: symbol = "puzzlepiece.extension"
        case .kernelExtensions, .systemExtensions: symbol = "cpu"
        default: symbol = "shippingbox"
        }
        return NSImage(systemSymbolName: symbol, accessibilityDescription: i.category.title) ?? NSImage()
    }
}

/// The next week of scheduled runs, grouped by day.
struct LaunchTimelineView: View {
    @ObservedObject var session: StartupSession
    let rows: [LaunchItem]
    var now = Date()
    var body: some View {
        let runs = LaunchTimeline.runs(rows, from: now)
        let days = Dictionary(grouping: runs) { Calendar.current.startOfDay(for: $0.date) }.sorted { $0.key < $1.key }
        let unscheduled = rows.filter { $0.calendar.isEmpty && ($0.interval ?? 0) == 0 }.count
        return ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if runs.isEmpty { EmptyState(symbol: "calendar", title: L("Nothing scheduled in the next week"), detail: L("Items that run at log-in, stay running or wait for a file don't show here.")) }
                ForEach(days, id: \.key) { day, list in
                    Text(DateFormatter.localizedString(from: day, dateStyle: .full, timeStyle: .none)).font(.headline)
                    ForEach(Array(list.prefix(60).enumerated()), id: \.offset) { _, r in
                        HStack {
                            Text(DateFormatter.localizedString(from: r.date, dateStyle: .none, timeStyle: .short)).monospacedDigit().frame(width: 70, alignment: .trailing)
                            Image(nsImage: LaunchGrid.icon(r.item)).resizable().frame(width: 14, height: 14)
                            Text(r.item.name).lineLimit(1)
                            Text(r.item.schedule).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            Spacer()
                        }
                        .padding(.vertical, 1).contentShape(Rectangle())
                        .background(session.selection.contains(r.item.id) ? Color.accentColor.opacity(0.2) : Color.clear)
                        .onTapGesture { session.selection = [r.item.id] }
                    }
                    if list.count > 60 { Text(Lf(L("and %d more runs"), list.count - 60)).font(.caption).foregroundStyle(.secondary) }
                }
                if unscheduled > 0 { Text(Lf(L("%d items without a schedule (they run at log-in, stay running or wait for an event)."), unscheduled)).font(.caption).foregroundStyle(.secondary) }
            }.padding(10).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: Script editor

/// A script editor: colours shell syntax, finds and replaces (the standard find bar), wraps lines on request, runs
/// the whole script or the selection, offers writing help, and wraps the script as a small app.
struct ScriptEditorView: View {
    @ObservedObject var session: TaskSession
    @ObservedObject var tool: DiagTool
    @State private var selection = NSRange(location: 0, length: 0)
    @State private var output = ""
    @State private var showHelp = false
    init(session: TaskSession) { self.session = session; tool = session.tool }

    var body: some View {
        VStack(spacing: 0) {
            WrapRow {
                Button { run(all: true) } label: { Label(L("Run"), systemImage: "play.fill") }.keyboardShortcut("r")
                Button(L("Run Selection")) { run(all: false) }.disabled(selection.length == 0).keyboardShortcut("r", modifiers: [.command, .shift])
                Toggle(L("Wrap Lines"), isOn: Binding(get: { tool.settings.launch.scriptWrap }, set: { v in tool.update { $0.launch.scriptWrap = v } })).toggleStyle(.checkbox)
                Button { ScriptTextView.findBar() } label: { Label(L("Find and Replace"), systemImage: "magnifyingglass") }.keyboardShortcut("f")
                Button(L("Save as App…")) { saveAsApp() }
                Button { showHelp.toggle() } label: { Image(systemName: "questionmark.circle") }.help(L("Writing help"))
                    .popover(isPresented: $showHelp) { ScriptHelp().frame(width: 380).padding(14) }
            }.padding(8).fixedSize(horizontal: false, vertical: true)
            Divider()
            VSplitView {
                ScriptTextView(text: $session.script, selection: $selection, wrap: tool.settings.launch.scriptWrap, fontSize: tool.settings.launch.editorFontSize).frame(minHeight: 160)
                ScrollView { Text(output.isEmpty ? L("Output appears here.") : output).font(.system(size: 11, design: .monospaced)).foregroundStyle(output.isEmpty ? .secondary : .primary).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(8) }
                    .frame(minHeight: 70, idealHeight: 120)
            }
            Divider()
            HStack {
                Text(Lf(L("%d lines"), session.script.components(separatedBy: "\n").count)).font(.caption).foregroundStyle(.secondary)
                Spacer()
                if session.dirty { Text(L("Not saved")).font(.caption).foregroundStyle(.orange) }
                Button(L("Save Task")) { _ = session.save() }.disabled(!session.dirty)
            }.padding(.horizontal, 10).padding(.vertical, 5)
        }
    }

    func run(all: Bool) {
        let ns = session.script as NSString
        let text = all || selection.length == 0 || NSMaxRange(selection) > ns.length ? session.script : ns.substring(with: selection)
        output = L("Running…")
        let work = {
            let r = System.runNow(["/bin/sh", "-c", text])
            let done = { output = Lf(L("Exit code %d"), r.code) + "\n" + r.output }
            if Thread.isMainThread { done() } else { DispatchQueue.main.async(execute: done) }
        }
        if System.selfTest { work() } else { DispatchQueue.global(qos: .utility).async(execute: work) }
    }

    func saveAsApp() {
        let name = session.task.label.isEmpty ? L("My Script") : session.task.label
        guard let url = System.chooseSaveURL(name: name + ".app", type: .applicationBundle) else { return }
        do {
            try System.writeScriptApp(ScriptApp.files(name: url.deletingPathExtension().lastPathComponent, script: session.script, bundleID: AppInfo.bundleID + ".script." + (session.task.label.isEmpty ? "untitled" : session.task.label)), to: url)
            output = Lf(L("Saved %@. Open it once to allow it in Privacy & Security; a task can then run it."), url.lastPathComponent)
            System.reveal(url)
        } catch { output = error.localizedDescription }
    }
}

struct ScriptHelp: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L("Writing a script for a task")).font(.headline)
            ForEach([L("The first line picks the shell, for example #!/bin/zsh. Without it /bin/sh runs the script."),
                     L("launchd starts scripts with a short PATH: write full paths (/usr/bin/curl) or set PATH at the top."),
                     L("Write output to a log with >> \"$HOME/Library/Logs/mytask.log\" 2>&1 so you can read it later."),
                     L("A script that needs access to protected folders works best saved as an app, so it gets its own entry in Privacy & Security."),
                     L("Run tries the script now, in this window, with your rights. The task itself runs when launchd starts it.")], id: \.self) { t in
                Label(t, systemImage: "lightbulb").font(.callout).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// NSTextView with shell colouring, the standard find bar and optional wrapping.
struct ScriptTextView: NSViewRepresentable {
    @Binding var text: String
    @Binding var selection: NSRange
    var wrap: Bool
    var fontSize: Double

    static func findBar() {
        let item = NSMenuItem(); item.tag = NSTextFinder.Action.showReplaceInterface.rawValue
        NSApp.sendAction(#selector(NSResponder.performTextFinderAction(_:)), to: nil, from: item)
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        let tv = scroll.documentView as! NSTextView
        tv.isRichText = false
        tv.allowsUndo = true
        tv.usesFindBar = true
        tv.isIncrementalSearchingEnabled = true
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.isAutomaticSpellingCorrectionEnabled = false
        tv.delegate = context.coordinator
        tv.string = text
        context.coordinator.textView = tv
        apply(tv, scroll)
        context.coordinator.colour()
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let tv = scroll.documentView as? NSTextView else { return }
        if tv.string != text { tv.string = text; context.coordinator.colour() }
        apply(tv, scroll)
    }

    func apply(_ tv: NSTextView, _ scroll: NSScrollView) {
        tv.font = .monospacedSystemFont(ofSize: fontSize, weight: .regular)
        scroll.hasHorizontalScroller = !wrap
        tv.isHorizontallyResizable = !wrap
        tv.textContainer?.widthTracksTextView = wrap
        if wrap { tv.textContainer?.containerSize = NSSize(width: scroll.contentSize.width, height: .greatestFiniteMagnitude); tv.frame.size.width = scroll.contentSize.width }
        else { tv.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude) }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ScriptTextView
        weak var textView: NSTextView?
        init(_ p: ScriptTextView) { parent = p }
        func textDidChange(_ n: Notification) {
            guard let tv = textView else { return }
            parent.text = tv.string
            colour()
        }
        func textViewDidChangeSelection(_ n: Notification) { if let tv = textView { parent.selection = tv.selectedRange() } }

        /// Colours from our own highlighter's tokens (offsets are Unicode scalars, mapped to UTF-16 here).
        func colour() {
            guard let tv = textView, let storage = tv.textStorage, let lang = SyntaxLanguages.language("shell") else { return }
            let s = tv.string
            let scalars = Array(s.unicodeScalars)
            var utf16: [Int] = [0]; utf16.reserveCapacity(scalars.count + 1)
            for u in scalars { utf16.append(utf16.last! + (u.value > 0xFFFF ? 2 : 1)) }
            storage.beginEditing()
            storage.removeAttribute(.foregroundColor, range: NSRange(location: 0, length: storage.length))
            storage.addAttribute(.foregroundColor, value: NSColor.textColor, range: NSRange(location: 0, length: storage.length))
            for t in SyntaxHighlighter.tokens(s, language: lang) where t.start < t.end && t.end < utf16.count {
                let r = NSRange(location: utf16[t.start], length: utf16[t.end] - utf16[t.start])
                guard NSMaxRange(r) <= storage.length else { continue }
                storage.addAttribute(.foregroundColor, value: Coordinator.colour(t.kind), range: r)
            }
            storage.endEditing()
        }
        static func colour(_ k: TokenKind) -> NSColor {
            switch k {
            case .keyword: return .systemPink
            case .string: return .systemRed
            case .comment: return .systemGreen
            case .number, .literal: return .systemPurple
            case .variable: return .systemTeal
            case .function, .type: return .systemBlue
            default: return .textColor
            }
        }
    }
}

// MARK: VirusTotal upload

extension System {
    static var stubVirusTotalUpload: Result<String, Refused> = .success("stub-analysis")
    /// Uploads a file to VirusTotal with the user's key (files up to 32 MB); answers the analysis id.
    static func virusTotalUpload(_ file: URL, key: String) async -> Result<String, Refused> {
        if selfTest { record("virustotal upload \(file.lastPathComponent)"); return stubVirusTotalUpload }
        guard let data = try? Data(contentsOf: file) else { return .failure(Refused(reason: L("The file can't be read."))) }
        guard data.count <= 32 * 1024 * 1024 else { return .failure(Refused(reason: L("Files over 32 MB can't be uploaded this way."))) }
        let boundary = "gw-" + UUID().uuidString
        var body = Data()
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(file.lastPathComponent.replacingOccurrences(of: "\"", with: "_"))\"\r\nContent-Type: application/octet-stream\r\n\r\n".utf8))
        body.append(data)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        var req = URLRequest(url: URL(string: "https://www.virustotal.com/api/v3/files")!, timeoutInterval: 120)
        req.httpMethod = "POST"
        req.setValue(key, forHTTPHeaderField: "x-apikey")
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        do {
            let (d, resp) = try await URLSession.shared.upload(for: req, from: body)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if code == 429 { return .failure(Refused(reason: L("VirusTotal's limit is reached; try again later."))) }
            guard code == 200, let o = try JSONSerialization.jsonObject(with: d) as? [String: Any], let id = (o["data"] as? [String: Any])?["id"] as? String else {
                return .failure(Refused(reason: Lf(L("VirusTotal answered %d."), code)))
            }
            return .success(id)
        } catch { return .failure(Refused(reason: error.localizedDescription)) }
    }
}

extension StartupSession {
    /// Uploads the chosen unknown items (asks once), marks each result and opens each report in the browser.
    func uploadToVirusTotal(_ list: [LaunchItem], key: String) {
        guard !list.isEmpty else { return }
        let a = System.ask("diag.vt-upload", title: list.count == 1 ? Lf(L("Upload “%@” to VirusTotal?"), list[0].name) : Lf(L("Upload %d files to VirusTotal?"), list.count),
                           text: L("Uploaded files are shared with VirusTotal's security partners. Don't upload files that hold private data."), buttons: [L("Upload"), L("Cancel")], style: .informational)
        guard a == 0 else { return }
        for i in list {
            let file = URL(fileURLWithPath: LaunchScanner.target(i))
            submitResults[i.id] = L("Uploading…")
            Task { @MainActor [weak self] in
                let r = await System.virusTotalUpload(file, key: key)
                switch r {
                case .success:
                    self?.submitResults[i.id] = L("Submitted")
                    if let h = i.hashes["SHA-256"] { System.open(URL(string: "https://www.virustotal.com/gui/file/\(h)")!) }
                case .failure(let e): self?.submitResults[i.id] = e.reason
                }
            }
        }
    }
}

/// Items VirusTotal doesn't know: tick the ones to submit; each shows its result.
struct UnknownItemsSheet: View {
    @ObservedObject var session: StartupSession
    @State private var chosen: Set<String> = []
    @Environment(\.dismiss) private var dismiss
    var hasKey: Bool { session.settings.virusTotal && !(System.keychainKey("virustotal") ?? "").isEmpty }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("Unknown to VirusTotal")).font(.headline)
            Text(hasKey ? L("Submit uploads the ticked files with your key (after asking) and opens each report in your browser.")
                        : L("Without a VirusTotal key, Submit opens VirusTotal's upload page and shows the file in Finder.")).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            List(session.unknown) { i in
                HStack {
                    Toggle("", isOn: Binding(get: { chosen.contains(i.id) }, set: { v in if v { chosen.insert(i.id) } else { chosen.remove(i.id) } })).labelsHidden()
                    Text(i.name).lineLimit(1)
                    Spacer()
                    Text(session.submitResults[i.id] ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    if !hasKey { Button(L("Submit…")) { session.submit(i) } }
                }
            }
            HStack {
                Button(L("Select All")) { chosen = Set(session.unknown.map(\.id)) }
                Spacer()
                if hasKey { Button(L("Submit")) { session.uploadToVirusTotal(session.unknown.filter { chosen.contains($0.id) }, key: System.keychainKey("virustotal") ?? "") }.disabled(chosen.isEmpty) }
                Button(L("Close")) { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }.padding(16).frame(minWidth: 520, minHeight: 340)
    }
}
