import AppKit
import ToolboxCore

/// Fix round 4 (Sidedesk run 2, BUG 19-33): the app-side checks. Everything runs on scratch files and stubs.
extension SelfTest {
    static func fixRound4Checks(_ model: AppModel, _ c: AppController, _ tools: Tools.Registered, _ sc: Scratch) {
        let fm = FileManager.default
        let root = sc.root.appendingPathComponent("FixRound4")
        try? fm.createDirectory(at: root, withIntermediateDirectories: true)

        // BUG 19 / BUG 29: positional arguments reach every tool without their arg00= wrapper, in order; relative
        // paths from the command line are made absolute against the caller's folder before they are sent.
        let args = RunArguments.fromLink(["arg01": "b.txt", "arg00": "/x/a=b.txt", "preset": "small"])
        check(args == ["/x/a=b.txt", "b.txt", "preset=small"], "links: positional values first, in order, unwrapped (\(args))")
        let parsed = RunArguments(args)
        check(parsed.positional == ["/x/a=b.txt", "b.txt"] && parsed.named == ["preset": "small"], "links: a path with = stays one positional argument")
        let rel = RunArguments.absolutized(["rename/One.txt", "--to", "out", "k=v", "/abs"], cwd: "/Users/Shared/Test") { $0 != "/Users/Shared/Test/out" }
        check(rel == ["/Users/Shared/Test/rename/One.txt", "--to", "out", "k=v", "/abs"], "command line: relative paths that exist become absolute (\(rel))")
        let disk = tools.disk
        System.resetRecorded()
        _ = try? disk.run("open", arguments: RunArguments.fromLink(["arg00": root.path]))
        let doc = disk.documents.last
        check(doc.map { c.windows.isVisible(disk.windowName($0)) } == true, "disk: run disk open <folder> opens a scan window")
        check(!(doc?.message ?? "").contains("arg00=") && doc?.roots == [root.path], "disk: the folder is scanned, not read as “arg00=…” (BUG 29) (\(doc?.message ?? ""))")

        // BUG 20 / BUG 21: Undo stays reachable after a rename and the list follows it.
        let ft = tools.filetools
        let rdir = root.appendingPathComponent("Rename")
        try? fm.createDirectory(at: rdir, withIntermediateDirectories: true)
        for n in ["Holiday Photo 1.txt", "Holiday Photo 2.txt"] { fm.createFile(atPath: rdir.appendingPathComponent(n).path, contents: Data("x".utf8)) }
        let rm = ft.renameModel
        rm.clear()
        rm.add([rdir.appendingPathComponent("Holiday Photo 1.txt"), rdir.appendingPathComponent("Holiday Photo 2.txt")])
        var o = RenameOptions(); o.search = "Holiday Photo"; o.replace = "Trip"
        rm.options = o
        check(rm.apply(), "rename (BUG 20): apply")
        check(!rm.preview.canApply && ft.history.lastUndoable != nil, "rename (BUG 20): with nothing left to apply, Undo Last Rename is still offered")
        ft.undoLastRename()
        check(rm.rows.map(\.info.name).sorted() == ["Holiday Photo 1.txt", "Holiday Photo 2.txt"], "rename (BUG 21): after Undo the list shows the old names again (\(rm.rows.map(\.info.name)))")
        check(rm.preview.canApply && rm.preview.outcomes.compactMap { $0.willRename ? $0.newName : nil }.sorted() == ["Trip 1.txt", "Trip 2.txt"],
              "rename (BUG 21): and the preview is ready to apply again")
        rm.clear()

        // BUG 22: a name given without an extension keeps the template's.
        let tdir = root.appendingPathComponent("New")
        try? fm.createDirectory(at: tdir, withIntermediateDirectories: true)
        if let md = ft.templates().first(where: { $0.url.pathExtension == "md" }) {
            let made = ft.create(md, in: tdir, name: "Run2 note")
            check(made?.lastPathComponent == "Run2 note.md", "templates (BUG 22): “Run2 note” from a .md template is “Run2 note.md” (\(made?.lastPathComponent ?? "nil"))")
            let typed = ft.create(md, in: tdir, name: "plain.txt")
            check(typed?.lastPathComponent == "plain.txt", "templates: a typed extension is kept as typed")
        } else { check(false, "templates: the examples include a Markdown note") }

        // BUG 31: a press on Stop right after the scan began (the button took Scan's place) doesn't stop it.
        let launch = tools.system.launch
        launch.scan()
        check(!launch.scanning, "launch items: the self-test scan finishes at once")
        check(StartupSession.stopGrace >= 1, "launch items (BUG 31): Stop presses in the first moment are ignored")

        // BUG 32: an Apple SSD with a full spare pool (100 %, limit 99 %) is healthy, and so is the overall health.
        var apple = DriveInfo(id: "disk0", model: "APPLE SSD AP0512Z")
        apple.smartStatus = "Verified"
        apple.apply(log: FakeNVMe.log(spare: 100, threshold: 99), identify: nil)
        let health = DriveRules.health(apple, thresholds: DriveThresholds.defaults(for: apple))
        check(health == .good, "drives (BUG 32): spare 100 % with a 99 % limit is Good (\(health))")
        check(HealthScore.level(batteryCondition: "Normal", batteryCapacity: 95, drives: [health]) == .excellent, "drives (BUG 32): it no longer pulls the overall health down")

        // BUG 33: with the index not loaded, the menu says so instead of "Starting…".
        check(IndexStatus.Phase.notBuilt.rawValue == "notBuilt" && { var s = IndexStatus(); s.phase = .notBuilt; return !s.line.contains("Starting") }(),
              "search (BUG 33): an index not built yet has its own words")

        // BUG 23: the check tells the truth about types macOS keeps.
        let ps = PreviewSettings()
        let svg = PreviewCheck.verdict(fileName: "shape.svg", typeID: "public.svg-image", conforms: ["public.image"], settings: ps, bundleID: AppInfo.bundleID, systemMajor: 27)
        check(svg.kind == .systemFirst, "previews (BUG 23): SVG on macOS 27 is macOS's own (\(svg.kind))")
        let rs = PreviewCheck.verdict(fileName: "hello.rs", typeID: "org.rust-lang.rust-script", conforms: ["public.source-code", "public.plain-text"], settings: ps, bundleID: AppInfo.bundleID, systemMajor: 27)
        check(rs.kind == .ours, "previews (BUG 23): Rust's common type is listed, so ours answers (\(rs.kind))")

        // Run 2 minor notes.
        check(Displays.displayName(" (AirPlay)", number: 2) == "Display 2 (AirPlay)", "zones: a display without a name is “Display N”")
        check(Permission.screenRecording.why(forTool: "presenter").contains("Presenter") && !Permission.screenRecording.why(forTool: "presenter").contains("pinned"),
              "presenter: the Screen Recording card speaks of Presenter Tools only")
        check(SensorNames.friendly("PMU tdie10", duplicate: 1) == "CPU die 10 #2", "sensors: friendly names for raw sensor names")
        try? fm.removeItem(at: root)
    }
}
