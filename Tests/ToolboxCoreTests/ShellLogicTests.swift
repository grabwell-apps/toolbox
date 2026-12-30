import XCTest
@testable import ToolboxCore

final class ShortcutTests: XCTestCase {
    let c = Shortcut.control, o = Shortcut.option, s = Shortcut.shift, m = Shortcut.command

    func testValidation() {
        XCTAssertEqual(Shortcut(keyCode: 0, modifiers: s, keyLabel: "A").issues, [.needsModifier])
        XCTAssertEqual(Shortcut(keyCode: 0, modifiers: 0, keyLabel: "A").issues, [.needsModifier])
        XCTAssertEqual(Shortcut(keyCode: 0, modifiers: o, keyLabel: "A").issues, [.optionTypesCharacters])
        XCTAssertEqual(Shortcut(keyCode: 0, modifiers: o | s, keyLabel: "A").issues, [.optionTypesCharacters])
        XCTAssertEqual(Shortcut(keyCode: 0, modifiers: c | o | m, keyLabel: "A").issues, [])
        XCTAssertEqual(Shortcut(keyCode: 122, modifiers: 0, keyLabel: "F1").issues, [], "function keys may stand alone")
        XCTAssertEqual(Shortcut(keyCode: 0, modifiers: c | o | s | m, keyLabel: "A").display, "⌃⌥⇧⌘A")
    }

    func testOverridesAndClearing() {
        let cmd = ShortcutCommand(id: "x", title: "X", owner: "app", defaultShortcut: Shortcut(keyCode: 1, modifiers: c | o | m, keyLabel: "S"))
        var st = AppSettings()
        XCTAssertEqual(cmd.current(in: st)?.keyLabel, "S")
        st.setShortcut(Shortcut(keyCode: 2, modifiers: c | m, keyLabel: "D"), for: cmd)
        XCTAssertEqual(cmd.current(in: st)?.keyLabel, "D")
        st.setShortcut(nil, for: cmd)
        XCTAssertNil(cmd.current(in: st))
        st.resetShortcut(for: cmd)
        XCTAssertEqual(cmd.current(in: st)?.keyLabel, "S")
        st.setShortcut(Shortcut(keyCode: 1, modifiers: c | o | m, keyLabel: "S"), for: cmd)
        XCTAssertTrue(st.shortcuts.isEmpty, "choosing the default stores nothing")
    }

    func testConflicts() {
        let k = Shortcut(keyCode: 5, modifiers: c | o | m, keyLabel: "G")
        let a = ShortcutCommand(id: "a", title: "A", owner: "zones", defaultShortcut: k)
        let b = ShortcutCommand(id: "b", title: "B", owner: "awake", defaultShortcut: k)
        let spot = ShortcutCommand(id: "c", title: "C", owner: "search", defaultShortcut: Shortcut(keyCode: 49, modifiers: m, keyLabel: "Space"))
        var st = AppSettings()
        var found = ShortcutConflicts.find([a, b, spot], settings: st, reserved: ReservedShortcuts.builtIn)
        XCTAssertEqual(found.count, 2)
        XCTAssertEqual(found.first { $0.shortcut.keyCode == 5 }?.commands.map(\.id), ["a", "b"])
        XCTAssertEqual(found.first { $0.shortcut.keyCode == 49 }?.reserved.first?.title, "Spotlight")
        st.ignoredConflicts = ["\(k.keysID)|b"]
        found = ShortcutConflicts.find([a, b], settings: st, reserved: [])
        XCTAssertTrue(found.isEmpty, "ignoring one entry ends the clash")
        XCTAssertEqual(ShortcutConflicts.clash(for: k, command: a, among: [a, b], settings: AppSettings(), reserved: []), "Used by another tool: B")
        XCTAssertEqual(ShortcutConflicts.clash(for: spot.defaultShortcut!, command: a, among: [a], settings: st, reserved: ReservedShortcuts.builtIn),
                       "Used by a macOS shortcut: Spotlight")
        XCTAssertEqual(ShortcutConflicts.countText(0), "No conflicts")
        XCTAssertEqual(ShortcutConflicts.countText(1), "1 conflict")
        XCTAssertEqual(ShortcutConflicts.countText(3), "3 conflicts")
    }

    func testSymbolicHotKeys() {
        let dict: [String: Any] = [
            "64": ["enabled": true, "value": ["parameters": [32, 49, 1_048_576], "type": "standard"]],
            "60": ["enabled": false, "value": ["parameters": [32, 49, 262_144], "type": "standard"]],
            "999": ["enabled": 1, "value": ["parameters": [107, 40, 1_179_648], "type": "standard"]],
        ]
        let r = ReservedShortcuts.fromSymbolicHotKeys(dict)
        XCTAssertEqual(r.count, 2)
        XCTAssertEqual(r.first { $0.title == "Spotlight" }?.shortcut.display, "⌘Space")
        XCTAssertEqual(r.first { $0.shortcut.keyCode == 40 }?.shortcut.display, "⇧⌘K")
    }
}

final class UpdateTests: XCTestCase {
    func testVersions() {
        XCTAssertTrue(AppVersion("0.1.0")! < AppVersion("v0.2.0")!)
        XCTAssertTrue(AppVersion("1.0.0-beta.2")! < AppVersion("1.0.0")!)
        XCTAssertTrue(AppVersion("1.0.0-beta.2")! < AppVersion("1.0.0-beta.10")!)
        XCTAssertEqual(AppVersion("1.0")!, AppVersion("1.0.0")!)
        XCTAssertEqual(Set([AppVersion("1.0")!, AppVersion("1.0.0")!]).count, 1)
        XCTAssertNil(AppVersion("nightly"))
        XCTAssertTrue(AppVersion("2.0.0-rc1")!.isPrerelease)
    }

    let feed = """
    [{"tag_name":"v0.3.0-beta.1","name":"","prerelease":true,"draft":false,"body":"beta","html_url":"https://example.com/b","published_at":"2027-01-10T10:00:00Z","assets":[]},
     {"tag_name":"v0.2.0","name":"Toolbox 0.2.0","prerelease":false,"draft":false,"body":"notes","html_url":"https://example.com/r","published_at":"2027-01-02T10:00:00Z",
      "assets":[{"name":"Toolbox-0.2.0.dmg","browser_download_url":"https://example.com/t.dmg"}]},
     {"tag_name":"v9.9.9","draft":true},
     {"tag_name":"latest-nightly","draft":false}]
    """

    func testFeedAndNewest() throws {
        let rs = try ReleaseFeed.parse(Data(feed.utf8))
        XCTAssertEqual(rs.map(\.version.description), ["0.3.0-beta.1", "0.2.0"])
        XCTAssertEqual(rs[1].downloadURL?.absoluteString, "https://example.com/t.dmg")
        XCTAssertEqual(rs[0].name, "v0.3.0-beta.1", "empty names fall back to the tag")
        let cur = AppVersion("0.1.0")!
        XCTAssertEqual(UpdatePolicy.newest(rs, current: cur, channel: .stable)?.version.description, "0.2.0")
        XCTAssertEqual(UpdatePolicy.newest(rs, current: cur, channel: .prerelease)?.version.description, "0.3.0-beta.1")
        // A pre-release user switching back to Stable is never offered an older version.
        XCTAssertNil(UpdatePolicy.newest(rs, current: AppVersion("0.3.0-beta.1")!, channel: .stable))
        XCTAssertThrowsError(try ReleaseFeed.parse(Data("{}".utf8)))
        let single = try ReleaseFeed.parse(Data(#"{"tag_name":"v1.0.0","body":"x"}"#.utf8))
        XCTAssertEqual(single.count, 1)
    }

    func testSchedule() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        XCTAssertTrue(UpdatePolicy.isDue(now: now, lastCheck: nil, lastFailed: false, schedule: .daily, atLaunch: false))
        XCTAssertFalse(UpdatePolicy.isDue(now: now, lastCheck: now.addingTimeInterval(-3600), lastFailed: false, schedule: .daily, atLaunch: false))
        XCTAssertTrue(UpdatePolicy.isDue(now: now, lastCheck: now.addingTimeInterval(-86_400), lastFailed: false, schedule: .daily, atLaunch: false))
        XCTAssertTrue(UpdatePolicy.isDue(now: now, lastCheck: now.addingTimeInterval(-7300), lastFailed: true, schedule: .daily, atLaunch: false), "2 h after a failure")
        XCTAssertFalse(UpdatePolicy.isDue(now: now, lastCheck: nil, lastFailed: false, schedule: .never, atLaunch: true))
        XCTAssertTrue(UpdatePolicy.isDue(now: now, lastCheck: now, lastFailed: false, schedule: .atStart, atLaunch: true))
        XCTAssertFalse(UpdatePolicy.isDue(now: now, lastCheck: now, lastFailed: false, schedule: .atStart, atLaunch: false))
        XCTAssertEqual(UpdatePolicy.nextCheck(lastCheck: now, lastFailed: false, schedule: .weekly, now: now), now.addingTimeInterval(7 * 86_400))
    }

    func testRetrying() async throws {
        var tries = 0
        var waited: [TimeInterval] = []
        let v: Int = try await Retrying.run(sleep: { waited.append($0) }) {
            tries += 1
            if tries < 3 { throw URLError(.timedOut) }
            return 7
        }
        XCTAssertEqual(v, 7)
        XCTAssertEqual(waited, [1, 2])
        tries = 0
        do {
            let _: Int = try await Retrying.run(sleep: { _ in }) { tries += 1; throw URLError(.notConnectedToInternet) }
            XCTFail("should fail")
        } catch { XCTAssertEqual(tries, 3, "three tries in all") }
    }
}

final class BackupTests: XCTestCase {
    func testRoundTripAndCompare() throws {
        let d = BackupDocument(appVersion: "0.1.0", createdAt: Date(timeIntervalSince1970: 100), sourceMac: "Mac",
                               settings: ["settings.app": #"{"a":1,"b":2}"#], files: ["Layouts/one.json": Data("x".utf8)])
        let back = try BackupDocument.decode(d.encoded())
        XCTAssertEqual(back, d)
        var e = d
        e.createdAt = Date(); e.sourceMac = "Other"
        e.settings["settings.app"] = #"{"b":2,"a":1}"#
        XCTAssertTrue(d.sameContent(as: e), "time, Mac and key order don't count")
        e.settings["settings.app"] = #"{"a":2}"#
        XCTAssertFalse(d.sameContent(as: e))
        XCTAssertThrowsError(try BackupDocument.decode(Data("{}".utf8)))
        var newer = try JSONSerialization.jsonObject(with: d.encoded()) as! [String: Any]
        newer["formatVersion"] = 2
        XCTAssertThrowsError(try BackupDocument.decode(JSONSerialization.data(withJSONObject: newer))) { err in
            XCTAssertTrue(err.localizedDescription.contains("newer version"))
        }
        XCTAssertTrue(d.excluding(folders: ["Layouts"]).files.isEmpty)
    }

    func testFilesCollectAndRestore() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("tb-backup-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let src = tmp.appendingPathComponent("src"), dst = tmp.appendingPathComponent("dst")
        try FileManager.default.createDirectory(at: src.appendingPathComponent("Layouts"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: src.appendingPathComponent("Logs"), withIntermediateDirectories: true)
        try Data("L".utf8).write(to: src.appendingPathComponent("Layouts/a.json"))
        try Data("log".utf8).write(to: src.appendingPathComponent("Logs/x.log"))
        try Data("t".utf8).write(to: src.appendingPathComponent("top.txt"))
        let files = BackupDocument.collectFiles(in: src, skipping: ["Logs"])
        XCTAssertEqual(Set(files.keys), ["Layouts/a.json", "top.txt"])
        try FileManager.default.createDirectory(at: dst.appendingPathComponent("Logs"), withIntermediateDirectories: true)
        try Data("old".utf8).write(to: dst.appendingPathComponent("stale.txt"))
        var doc = BackupDocument(appVersion: "0.1.0", createdAt: Date(), sourceMac: "", settings: [:], files: files)
        doc.files["../escape.txt"] = Data("no".utf8)
        try doc.restoreFiles(into: dst, skipping: ["Logs"])
        XCTAssertEqual(try String(contentsOf: dst.appendingPathComponent("Layouts/a.json"), encoding: .utf8), "L")
        XCTAssertFalse(FileManager.default.fileExists(atPath: dst.appendingPathComponent("stale.txt").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: dst.appendingPathComponent("Logs").path), "skipped folders stay")
        XCTAssertFalse(FileManager.default.fileExists(atPath: tmp.appendingPathComponent("escape.txt").path))
    }

    func testPruning() {
        let now = Date(timeIntervalSince1970: 100 * 86_400)
        let backups = (0..<15).map { i in (url: URL(fileURLWithPath: "/b\(i)"), date: now.addingTimeInterval(-Double(i) * 10 * 86_400)) }
        // Newest 10 kept (0–9); of the rest, 10–14 are 100–140 days old → pruned.
        XCTAssertEqual(BackupFiles.toPrune(backups, now: now).map(\.path), ["/b10", "/b11", "/b12", "/b13", "/b14"])
        let young = (0..<15).map { i in (url: URL(fileURLWithPath: "/y\(i)"), date: now.addingTimeInterval(-Double(i) * 86_400)) }
        XCTAssertTrue(BackupFiles.toPrune(young, now: now).isEmpty, "anything under 60 days stays")
        XCTAssertTrue(BackupFiles.name(appName: "Toolbox", date: now, ext: "toolboxbackup").hasSuffix(".toolboxbackup"))
    }

    func testActivity() {
        var a = ActivityTotals()
        XCTAssertTrue(a.isEmpty)
        let cal = Calendar(identifier: .gregorian)
        let now = cal.date(from: DateComponents(year: 2027, month: 3, day: 10))!
        let last = cal.date(from: DateComponents(year: 2027, month: 2, day: 10))!
        a.record(.spaceFreed, 100, at: now, calendar: cal)
        a.record(.spaceFreed, 50, at: last, calendar: cal)
        XCTAssertEqual(a.thisMonth(.spaceFreed, now: now, calendar: cal), 100)
        XCTAssertEqual(a.lastMonth(.spaceFreed, now: now, calendar: cal), 50)
        XCTAssertEqual(a.total(.spaceFreed), 150)
        XCTAssertFalse(a.isEmpty)
    }
}

final class AutomationTests: XCTestCase {
    func testParse() throws {
        XCTAssertNil(try CLIParser.parse([]))
        XCTAssertNil(try CLIParser.parse(["-psn_0_12345"]))
        XCTAssertNil(try CLIParser.parse(["-NSDocumentRevisionsDebugMode", "YES"]))
        XCTAssertEqual(try CLIParser.parse(["--list"])?.command, .list(json: false))
        XCTAssertEqual(try CLIParser.parse(["list", "--json"])?.command, .list(json: true))
        XCTAssertEqual(try CLIParser.parse(["run", "previews", "formats", "--json"])?.command, .run(tool: "previews", action: "formats", arguments: ["--json"]))
        XCTAssertEqual(try CLIParser.parse(["--enable", "awake"])?.command, .enable("awake"))
        XCTAssertEqual(try CLIParser.parse(["disable", "zones", "--domain", "x.y"]), CLIInvocation(command: .disable("zones"), domain: "x.y"))
        XCTAssertEqual(try CLIParser.parse(["set", "app.theme", "dark"])?.command, .set("app.theme", "dark"))
        XCTAssertEqual(try CLIParser.parse(["run", "awake", "start", "30"])?.command, .run(tool: "awake", action: "start", arguments: ["30"]))
        XCTAssertEqual(try CLIParser.parse(["--snapshot", "/tmp/s"])?.command, .snapshot("/tmp/s"))
        XCTAssertEqual(try CLIParser.parse(["-h"])?.command, .help)
        XCTAssertThrowsError(try CLIParser.parse(["enable"]))
        XCTAssertThrowsError(try CLIParser.parse(["frobnicate"]))
    }

    func testSettingAddress() throws {
        XCTAssertEqual(try CLIParser.settingAddress("app.theme").key, "settings.app")
        XCTAssertEqual(try CLIParser.settingAddress("zones.gap").key, "settings.tool.zones")
        XCTAssertEqual(try CLIParser.settingAddress("keep-awake.mode").path, "mode")
        XCTAssertThrowsError(try CLIParser.settingAddress("theme"))
        XCTAssertThrowsError(try CLIParser.settingAddress("bogus.x"))
    }

    func testOutput() {
        let s = AppSettings()
        let text = CLIOutput.list(s, managed: .init(), json: false)
        XCTAssertTrue(text.contains("awake") && !text.contains("coming in a later version"), "every planned tool is built")
        ToolCatalog.all.append(ToolDescriptor(id: "standin", group: .everyday, name: "Stand-in", symbol: "star", summary: "", intro: "", milestone: 11))
        XCTAssertTrue(CLIOutput.list(s, managed: .init(), json: false).contains("coming in a later version"))
        ToolCatalog.all.removeAll { $0.id == "standin" }
        let json = CLIOutput.list(s, managed: ManagedPolicy(forcedTools: ["disk": false]), json: true)
        let arr = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [[String: Any]]
        XCTAssertEqual(arr?.count, ToolCatalog.all.count)
        XCTAssertEqual(arr?.first { $0["id"] as? String == "disk" }?["managed"] as? Bool, true)
        let st = CLIOutput.status(ToolCatalog.tool("search")!, s, managed: .init(), json: false)
        XCTAssertTrue(st.contains("Full Disk Access"))
        XCTAssertTrue(CLIOutput.help(appName: "T", cliName: "t").contains("enable <tool>"))
    }

    func testURLCommands() {
        func p(_ s: String) -> URLCommand? { URLCommand.parse(URL(string: s)!, scheme: "grabwell-toolbox") }
        XCTAssertEqual(p("grabwell-toolbox://settings/general"), .settings(page: "general"))
        XCTAssertEqual(p("grabwell-toolbox://"), .settings(page: "home"))
        XCTAssertEqual(p("grabwell-toolbox://tool/awake"), .tool("awake"))
        XCTAssertEqual(p("grabwell-toolbox://enable/zones"), .enable("zones"))
        XCTAssertEqual(p("grabwell-toolbox://run/awake/start?minutes=30"), .run(tool: "awake", action: "start", parameters: ["minutes": "30"]))
        XCTAssertEqual(p("grabwell-toolbox://help/permissions"), .help("permissions"))
        XCTAssertEqual(p("grabwell-toolbox://quick-access"), .quickAccess)
        XCTAssertNil(p("grabwell-toolbox://run/awake"))
        XCTAssertNil(p("other://settings"))
        XCTAssertNil(p("grabwell-toolbox://nonsense"))
    }

    func testIssueLink() {
        let u = IssueLink.make(repo: "https://github.com/o/r", title: "Bug", body: String(repeating: "x", count: 10_000))
        XCTAssertNotNil(u)
        XCTAssertLessThanOrEqual(u!.absoluteString.count, 6000)
        XCTAssertTrue(u!.absoluteString.hasPrefix("https://github.com/o/r/issues/new?title=Bug"))
        XCTAssertNil(IssueLink.make(repo: "", title: "a", body: "b"))
    }
}

final class SupportTests: XCTestCase {
    func testSearch() {
        let entries = [
            SettingEntry(id: "updates", title: "Check for updates", page: "general", pageTitle: "General", symbol: "", keywords: ["version"]),
            SettingEntry(id: "login", title: "Launch at login", page: "general", pageTitle: "General", symbol: "", keywords: ["startup"]),
            SettingEntry(id: "theme", title: "Theme", page: "general", pageTitle: "General", symbol: "", keywords: ["dark", "light"]),
            SettingEntry(id: "zones", title: "Window Zones", page: "zones", pageTitle: "Window Zones", symbol: ""),
        ]
        XCTAssertEqual(SettingsSearch.search("upd", in: entries).first?.id, "updates")
        XCTAssertEqual(SettingsSearch.search("dark", in: entries).first?.id, "theme")
        XCTAssertEqual(SettingsSearch.search("startup", in: entries).map(\.id), ["login"])
        XCTAssertEqual(SettingsSearch.search("lnch", in: entries).first?.id, "login", "letters in order")
        XCTAssertTrue(SettingsSearch.search("zzz", in: entries).isEmpty)
        XCTAssertEqual(SettingsSearch.search("e", in: entries, limit: 2).count, 2)
        let g = SettingsSearch.grouped(SettingsSearch.search("w", in: entries))
        XCTAssertEqual(g.first?.page, "zones")
        let topics = HelpTopics.all(appName: "T", cliName: "t", scheme: "s")
        XCTAssertEqual(topics.filter { $0.matches("full disk") }.first?.id, "permissions")
        XCTAssertEqual(topics.count, 9 + ToolCatalog.all.count)
    }

    func testRotatingLog() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tb-log-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let log = RotatingLog(folder: dir, maxBytes: 200, keep: 2)
        log.startSession(version: "0.1.0")
        for i in 0..<30 { log.log("line \(i) with some padding text") }
        XCTAssertEqual(log.files.count, 3, "current plus two rotated copies")
        for f in log.files { XCTAssertLessThanOrEqual(try Data(contentsOf: f).count, 200) }
        log.clear()
        log.startSession(version: "0.1.0")
        log.log("first")
        log.startSession(version: "0.1.1")
        log.log("second")
        let s = log.sessions()
        XCTAssertEqual(s.count, 2)
        XCTAssertTrue(s[0].title.contains("0.1.1") && s[0].text.contains("second"))
    }

    func testInstallLocation() {
        let h = "/Users/someone"
        XCTAssertEqual(InstallLocation.classify("/Applications/T.app", home: h), .applications)
        XCTAssertEqual(InstallLocation.classify(h + "/Applications/T.app", home: h), .userApplications)
        XCTAssertEqual(InstallLocation.classify(h + "/Downloads/T.app", home: h), .downloads)
        XCTAssertEqual(InstallLocation.classify("/Volumes/T/T.app", home: h), .diskImage)
        XCTAssertEqual(InstallLocation.classify("/private/var/folders/x/AppTranslocation/ABC/d/T.app", home: h), .translocated)
        XCTAssertTrue(InstallLocation.downloads.offersMove)
        XCTAssertFalse(InstallLocation.applications.offersMove)
    }

    func testCrashReportsAndBugReport() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tb-crash-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for n in ["GrabwellToolbox-2027-01-01-100000.ips", "Other-2027-01-01-100000.ips", "GrabwellToolbox-2027-01-02-100000.ips"] {
            try Data().write(to: dir.appendingPathComponent(n))
        }
        let found = CrashReports.find(in: dir, executable: "GrabwellToolbox", since: nil)
        XCTAssertEqual(found.map(\.lastPathComponent), ["GrabwellToolbox-2027-01-02-100000.ips", "GrabwellToolbox-2027-01-01-100000.ips"])
        XCTAssertTrue(CrashReports.find(in: dir, executable: "GrabwellToolbox", since: Date().addingTimeInterval(60)).isEmpty)

        let log = dir.appendingPathComponent("x.log")
        try Data("opened /Users/someone/Documents/a".utf8).write(to: log)
        let stage = dir.appendingPathComponent("report")
        try BugReportContents.stage(into: stage, logs: [log], settings: ["settings.app": #"{"grantedFolders":["/Users/someone/Pictures"]}"#],
                                    about: "v", home: "/Users/someone")
        let settings = try String(contentsOf: stage.appendingPathComponent("settings.json"), encoding: .utf8)
        XCTAssertTrue(settings.contains("~/Pictures") && !settings.contains("someone"))
        XCTAssertEqual(try String(contentsOf: stage.appendingPathComponent("Logs/x.log"), encoding: .utf8), "opened ~/Documents/a")
    }

    func testRelativeDates() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let now = cal.date(from: DateComponents(year: 2027, month: 1, day: 5, hour: 12))!
        let loc = Locale(identifier: "en_GB")
        XCTAssertTrue(Formatting.relative(now.addingTimeInterval(-3600), now: now, calendar: cal, locale: loc).hasPrefix("Today at"))
        XCTAssertTrue(Formatting.relative(now.addingTimeInterval(-86_400), now: now, calendar: cal, locale: loc).hasPrefix("Yesterday at"))
        XCTAssertFalse(Formatting.relative(now.addingTimeInterval(-5 * 86_400), now: now, calendar: cal, locale: loc).hasPrefix("Yesterday"))
    }
}
