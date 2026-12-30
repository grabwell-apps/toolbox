import XCTest
@testable import ToolboxCore

/// Fix round 6: the core rules behind the fixes for Sidedesk run 4 (BUG 38, the extension-status note).
final class FixRound6Tests: XCTestCase {
    // MARK: BUG 38: what a rescan may read again

    let whole = [IndexSource(path: "/", kind: .volume)]

    func states(_ map: [String: RescanTarget.DiskState]) -> (String) -> RescanTarget.DiskState { { map[$0] ?? .missing } }

    func testRescanUnderWholeDiskRefusesMissingPaths() {
        // Run 4: File Search indexes "/" and the path doesn't exist.
        let t = RescanTarget.check("/Volumes/NotIndexedRun4", sources: whole, rules: IndexRules(), state: states([:]))
        XCTAssertEqual(t, .missing)
        XCTAssertTrue(t.refusal(for: "/Volumes/NotIndexedRun4")!.contains("doesn't exist"))
        XCTAssertEqual(RescanTarget.check("/Users/me/gone", sources: whole, rules: IndexRules(), state: states([:])), .missing)
    }

    func testRescanOfAnotherDiskUnderWholeDiskIsOutside() {
        // A mounted disk that isn't indexed: "/" never enters /Volumes, so the old error stays.
        let t = RescanTarget.check("/Volumes/Backup/Photos", sources: whole, rules: IndexRules(), state: states(["/Volumes/Backup/Photos": .folder]))
        XCTAssertEqual(t, .outside)
        XCTAssertTrue(t.refusal(for: "/Volumes/Backup/Photos")!.contains("isn't in an indexed place"))
        XCTAssertEqual(RescanTarget.check("/System/Volumes/Data/Users", sources: whole, rules: IndexRules(), state: states(["/System/Volumes/Data/Users": .folder])), .outside)
        // The same disk indexed as its own place: the deepest place holds it.
        let both = whole + [IndexSource(path: "/Volumes/Backup", kind: .volume)]
        XCTAssertEqual(RescanTarget.check("/Volumes/Backup/Photos", sources: both, rules: IndexRules(), state: states(["/Volumes/Backup/Photos": .folder])), .inside("/Volumes/Backup"))
        XCTAssertEqual(RescanTarget.holder(of: "/Volumes/Backup/Photos", in: both)?.path, "/Volumes/Backup")
        XCTAssertEqual(RescanTarget.check("/Volumes/Backup", sources: both, rules: IndexRules(), state: states(["/Volumes/Backup": .folder])), .place("/Volumes/Backup"))
    }

    func testRescanKindsOfRefusal() {
        let s = states(["/Users/me/a.txt": .file, "/Users/other": .unreadable, "/Users/me/Work": .folder, "/elsewhere": .folder, "/Users/me/Junk/x": .folder, "/": .folder])
        let folders = [IndexSource(path: "/Users/me", kind: .folder)]
        var rules = IndexRules()
        rules.excludedFolders = ["/Users/me/Junk"]
        XCTAssertEqual(RescanTarget.check("/Users/me/a.txt", sources: folders, rules: rules, state: s), .notFolder)
        XCTAssertEqual(RescanTarget.check("/Users/other", sources: whole, rules: IndexRules(), state: s), .unreadable)
        XCTAssertEqual(RescanTarget.check("/Users/me/Work", sources: folders, rules: rules, state: s), .inside("/Users/me"))
        XCTAssertEqual(RescanTarget.check("/elsewhere", sources: folders, rules: rules, state: s), .outside)
        XCTAssertEqual(RescanTarget.check("/Users/me/Junk/x", sources: folders, rules: rules, state: s), .leftOut("/Users/me"))
        XCTAssertEqual(RescanTarget.check("/", sources: whole, rules: rules, state: s), .place("/"))
        for t in [RescanTarget.notFolder, .unreadable, .outside, .leftOut("/Users/me")] { XCTAssertNotNil(t.refusal(for: "/p")) }
        XCTAssertNil(RescanTarget.inside("/Users/me").refusal(for: "/p"))
        XCTAssertNil(RescanTarget.place("/").refusal(for: "/p"))
    }

    func testRescanOfFileList() {
        var list = IndexSource(path: "/Users/me/list.efu", kind: .fileList)
        list.watch = false
        XCTAssertEqual(RescanTarget.check("/Users/me/list.efu", sources: [list], rules: IndexRules(), state: states(["/Users/me/list.efu": .file])), .place("/Users/me/list.efu"))
        XCTAssertEqual(RescanTarget.check("/Users/me/list.efu", sources: [list], rules: IndexRules(), state: states([:])), .missing)
        // A file list never holds folders.
        XCTAssertNil(RescanTarget.holder(of: "/Users/me/list.efu/x", in: [list]))
    }

    func testDiskStateOnRealFiles() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("toolbox-fr6-\(UUID().uuidString)")
        let locked = base.appendingPathComponent("Locked")
        try fm.createDirectory(at: locked, withIntermediateDirectories: true)
        defer { chmod(locked.path, 0o755); try? fm.removeItem(at: base) }
        fm.createFile(atPath: base.appendingPathComponent("f.txt").path, contents: Data("x".utf8))
        XCTAssertEqual(RescanTarget.diskState(base.path), .folder)
        XCTAssertEqual(RescanTarget.diskState(base.appendingPathComponent("f.txt").path), .file)
        XCTAssertEqual(RescanTarget.diskState(base.appendingPathComponent("none").path), .missing)
        chmod(locked.path, 0)
        if getuid() != 0 { XCTAssertEqual(RescanTarget.diskState(locked.path), .unreadable) }
    }

    // MARK: Extension state from the plug-in registry

    let installed = "/Users/Shared/GrabwellToolboxTest/PowerToys for Mac.app"

    func line(_ tag: String, _ id: String, _ app: String, appex: String = "X.appex") -> String {
        "\(tag)    \(id)(0.1.0)\t064923C3-82FA-54BE-A0BF-95FB844311CB\t2026-12-28 07:38:00 +0000\t\(app)/Contents/PlugIns/\(appex)"
    }

    func testParsePluginkitLines() {
        let text = [
            line("+", "app.grabwell.toolbox.finder", installed, appex: "GrabwellToolboxFinder.appex"),
            line("-", "app.grabwell.toolbox.preview.code", installed),
            line(" ", "app.grabwell.toolbox.thumbnails", installed),
            line("=", "app.grabwell.toolbox.preview.markdown", "/Applications/PowerToys for Mac.app"),
            line("?", "app.grabwell.toolbox.preview.models", installed),
            "     com.apple.share.Mail.compose(871)",
            "",
            " (1 plug-in)",
        ].joined(separator: "\n")
        let rows = ExtensionRegistry.parse(text)
        XCTAssertEqual(rows.map(\.election), [.use, .ignore, .none, .superseded, .none, .none])
        XCTAssertEqual(rows[0].id, "app.grabwell.toolbox.finder")
        XCTAssertEqual(rows[0].version, "0.1.0")
        XCTAssertEqual(rows[0].path, installed + "/Contents/PlugIns/GrabwellToolboxFinder.appex")
        XCTAssertEqual(rows[0].appPath, installed)
        XCTAssertEqual(rows[5].path, "")
        XCTAssertEqual(ExtensionRegistry.ours(rows, bundleID: "app.grabwell.toolbox").count, 5)
        XCTAssertEqual(ExtensionRegistry.ours(ExtensionRegistry.parse(line("+", "app.grabwell.toolboxer.x", installed)), bundleID: "app.grabwell.toolbox").count, 0)
    }

    func testStateForRunningCopy() {
        let id = "app.grabwell.toolbox.preview.code"
        func state(_ lines: [String], running: String = "/Users/Shared/GrabwellToolboxTest/PowerToys for Mac.app", defaultOn: Bool = true) -> ExtensionRegistry.State {
            ExtensionRegistry.state(id: id, rows: ExtensionRegistry.parse(lines.joined(separator: "\n")), runningApp: running, defaultOn: defaultOn)
        }
        // No choice made: the extension point's default (run 4's Quick Look rows were read as off before).
        XCTAssertEqual(state([line(" ", id, installed)]), .on)
        XCTAssertEqual(state([line(" ", id, installed)], defaultOn: false), .off)
        XCTAssertEqual(state([line("+", id, installed)], defaultOn: false), .on)
        XCTAssertEqual(state([line("!", id, installed)], defaultOn: false), .on)
        XCTAssertEqual(state([line("-", id, installed)]), .off)
        XCTAssertEqual(state([]), .notRegistered)
        XCTAssertEqual(state([line("+", "app.grabwell.toolbox.finder", installed)]), .notRegistered)
        // Only another copy registered (a development build running, its own extensions unregistered).
        let dev = "/Users/someone/Projects/GrabwellToolbox/build/app.noindex/PowerToys for Mac.app"
        XCTAssertEqual(state([line(" ", id, installed)], running: dev), .otherCopy(installed))
        // Our copy superseded by another: macOS uses the other one.
        XCTAssertEqual(state([line("=", id, installed), line(" ", id, "/Applications/PowerToys for Mac.app")]), .otherCopy("/Applications/PowerToys for Mac.app"))
        // Two copies registered, ours listed second: ours decides.
        XCTAssertEqual(state([line("=", id, "/Applications/PowerToys for Mac.app"), line("-", id, installed)]), .off)
        // The same copy under another name: data volume prefix, trailing slash, case.
        XCTAssertEqual(state([line(" ", id, "/System/Volumes/Data" + installed)]), .on)
        XCTAssertEqual(state([line(" ", id, installed.lowercased())], running: installed + "/"), .on)
        // A translocated copy matches its registered place by the bundle's name.
        let moved = "/private/var/folders/xy/T/AppTranslocation/1234/d/PowerToys for Mac.app"
        XCTAssertEqual(state([line(" ", id, installed)], running: moved), .on)
    }

    func testNormalizedPaths() {
        XCTAssertEqual(ExtensionRegistry.normalized("/System/Volumes/Data/Users/Shared/A.app/"), "/users/shared/a.app")
        XCTAssertEqual(ExtensionRegistry.normalized("/private/var/folders/x"), "/var/folders/x")
        XCTAssertEqual(ExtensionRegistry.normalized("/private/tmp/A.app"), "/tmp/a.app")
        XCTAssertEqual(ExtensionRegistry.normalized("/"), "/")
    }
}
