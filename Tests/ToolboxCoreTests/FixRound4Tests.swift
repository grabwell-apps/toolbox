import XCTest
@testable import ToolboxCore

/// Fix round 4: the core rules behind the fixes for Sidedesk run 2 (BUG 19-33 and the minor notes).
final class FixRound4Tests: XCTestCase {
    // BUG 19 / BUG 29: arguments between the command line and the app.
    func testRunArguments() {
        XCTAssertNil(RunArguments.keyValue("/Users/x/a=b.txt"), "a path with = is not key=value")
        XCTAssertNil(RunArguments.keyValue("--to=x"))
        XCTAssertEqual(RunArguments.keyValue("preset=small")?.0, "preset")
        XCTAssertEqual(RunArguments.fromLink(["arg10": "k", "arg02": "c", "arg00": "a", "zeta": "1", "alpha": "2"]), ["a", "c", "k", "alpha=2", "zeta=1"])
        let p = RunArguments(["arg00=/a/b.txt", "--json", "files=x", "plain"])
        XCTAssertEqual(p.positional, ["/a/b.txt", "--json", "plain"])
        XCTAssertEqual(p.words, ["/a/b.txt", "plain"])
        XCTAssertEqual(p.named, ["files": "x"])
        let items = RunArguments.linkItems(["/x/a=b.txt", "preset=small", "--json"])
        XCTAssertEqual(items.map(\.0), ["arg00", "preset", "arg02"])
        XCTAssertEqual(items.map(\.1), ["/x/a=b.txt", "small", "--json"])
    }

    func testRelativePathsBecomeAbsolute() {
        let have: Set<String> = ["/w/rename/Holiday Photo 1.txt", "/w/out", "/w/notes.md"]
        let r = RunArguments.absolutized(["rename/Holiday Photo 1.txt", "notes.md", "missing.txt", "--to", "out", "~/x", "/abs", "k=v", "../w/out"],
                                         cwd: "/w") { have.contains($0) }
        XCTAssertEqual(r, ["/w/rename/Holiday Photo 1.txt", "/w/notes.md", "missing.txt", "--to", "/w/out", "~/x", "/abs", "k=v", "/w/out"])
    }

    // BUG 22: template names keep the template's extension.
    func testTemplateNameKeepsExtension() {
        XCTAssertEqual(Templates.keepingExtension("Run2 note", of: "Markdown note.md"), "Run2 note.md")
        XCTAssertEqual(Templates.keepingExtension("Run2 note.txt", of: "Markdown note.md"), "Run2 note.txt")
        XCTAssertEqual(Templates.keepingExtension("v1.2 draft", of: "Markdown note.md"), "v1.2 draft.md", "a dot inside a name is not an extension")
        XCTAssertEqual(Templates.keepingExtension(".env", of: "Markdown note.md"), ".env.md")
        XCTAssertEqual(Templates.keepingExtension("Notes", of: "Folder"), "Notes", "no extension to keep")
    }

    // BUG 32: the spare pool rule.
    func testSpareAtOrAboveLimitIsHealthy() {
        let t = DriveThresholds(alarmTemperature: 60, lifeCaution: 10)
        XCTAssertFalse(t.spareIsNear(spare: 100, threshold: 99), "Apple SSD: full pool, 99 % limit")
        XCTAssertFalse(t.spareIsNear(spare: 99, threshold: 99), "at the limit: no margin is possible")
        XCTAssertFalse(t.spareIsNear(spare: 100, threshold: 10), "a full pool is never near")
        XCTAssertTrue(t.spareIsNear(spare: 18, threshold: 10), "dropping and within the margin")
        XCTAssertFalse(t.spareIsNear(spare: 25, threshold: 10))
        XCTAssertFalse(t.spareIsNear(spare: 8, threshold: 10), "below the limit is Bad, not near")
    }

    // BUG 23: what the check can know about who previews a file.
    func testPreviewCheckTellsTheTruth() {
        let s = PreviewSettings()
        XCTAssertEqual(PreviewCheck.verdict(fileName: "a.svg", typeID: "public.svg-image", conforms: ["public.image"], settings: s, bundleID: "b", systemMajor: 27).kind, .systemFirst)
        XCTAssertEqual(PreviewCheck.verdict(fileName: "a.svg", typeID: "public.svg-image", conforms: ["public.image"], settings: s, bundleID: "b", systemMajor: 15).kind, .ours)
        XCTAssertEqual(PreviewCheck.verdict(fileName: "t.csv", typeID: "public.comma-separated-values-text", conforms: ["public.plain-text"], settings: s, bundleID: "b", systemMajor: 27).kind, .systemFirst)
        XCTAssertEqual(PreviewCheck.verdict(fileName: "c.stl", typeID: "public.standard-tesselated-geometry-format", conforms: ["public.3d-content"], settings: s, bundleID: "b", systemMajor: 27).kind, .systemFirst)
        XCTAssertEqual(PreviewCheck.verdict(fileName: "h.rs", typeID: "org.rust-lang.rust-script", conforms: ["public.source-code"], settings: s, bundleID: "b", systemMajor: 27).kind, .ours)
        XCTAssertEqual(PreviewCheck.verdict(fileName: "h.rs", typeID: "com.example.rust", conforms: ["public.source-code", "public.plain-text"], settings: s, bundleID: "b", systemMajor: 27).kind, .systemLikely)
        XCTAssertEqual(PreviewCheck.verdict(fileName: "h.swift", typeID: "public.swift-source", conforms: ["public.source-code"], settings: s, bundleID: "b", systemMajor: 27).kind, .ours)
        XCTAssertEqual(PreviewCheck.verdict(fileName: "n.md", typeID: "net.daringfireball.markdown", conforms: ["public.plain-text"], settings: s, bundleID: "b", systemMajor: 27).kind, .ours)
        let code = PreviewFormats.all.first { $0.id == "code" }!
        for t in ["org.rust-lang.rust-script", "com.barebones.bbedit.rust-source", "org.golang.go-script", "com.microsoft.typescript", "public.bash-script"] {
            XCTAssertTrue(code.types.contains(t), t)
        }
        XCTAssertEqual(Set(PreviewFormats.all.filter(\.keptBySystem).map(\.id)), ["csv", "tsv", "svg", "stl", "obj"])
    }

    // BUG 2 / BUG 27: the previews read nothing in other apps' private folders.
    func testPreviewsStayOutOfAppContainers() {
        XCTAssertTrue(PreviewRequest.isInAppPrivateFolder("/Users/a/Library/Containers/com.x/Data/pic.png"))
        XCTAssertTrue(PreviewRequest.isInAppPrivateFolder("/Users/a/Library/Group Containers/g.x/pic.png"))
        XCTAssertFalse(PreviewRequest.isInAppPrivateFolder("/Users/a/Documents/Containers/pic.png"))
    }

    // BUG 25: unread folders in places macOS doesn't guard are tried again by automatic work.
    func testUnreadFoldersRetriedOnlyInUnguardedPlaces() {
        XCTAssertTrue(PrivateData.mayRetryUnread("/Users/Shared/GrabwellToolboxTest/samples", readable: { _ in true }))
        XCTAssertFalse(PrivateData.mayRetryUnread("/Users/Shared/GrabwellToolboxTest/samples", readable: { _ in false }), "permissions still refuse it")
        XCTAssertFalse(PrivateData.mayRetryUnread("/Users/someone/Library/Biome", readable: { _ in true }))
        XCTAssertFalse(PrivateData.mayRetryUnread("/Users/someone/Desktop", readable: { _ in true }), "home folders stay rescan-only")
        XCTAssertFalse(PrivateData.mayRetryUnread("/Users/SharedStuff", readable: { _ in true }))
    }

    // BUG 33: the index state before anything loaded it.
    func testIndexStatusBeforeLoading() {
        var s = IndexStatus()
        s.phase = .notBuilt
        XCTAssertFalse(s.line.contains("Starting"))
        s.phase = .unloaded
        XCTAssertTrue(s.line.contains("loaded again when you search"))
    }

    // Run 2 minor notes.
    func testDisplayNames() {
        XCTAssertEqual(Displays.displayName(" (AirPlay)", number: 2), "Display 2 (AirPlay)")
        XCTAssertEqual(Displays.displayName("", number: 1), "Display 1")
        XCTAssertEqual(Displays.displayName("Studio Display", number: 1), "Studio Display")
        let d = Displays.numbered([DisplayInfo(key: "a", number: 0, name: " (AirPlay)", frame: CGRect(x: 0, y: 0, width: 10, height: 10), visibleFrame: .zero)])
        XCTAssertEqual(d.first?.name, "Display 1 (AirPlay)")
    }

    func testSensorNames() {
        XCTAssertEqual(SensorNames.friendly("PMU tdie10"), "CPU die 10")
        XCTAssertEqual(SensorNames.friendly("PMU tdie1", duplicate: 1), "CPU die 1 #2")
        XCTAssertEqual(SensorNames.friendly("gas gauge battery", duplicate: 5), "Battery #6")
        XCTAssertEqual(SensorNames.friendly("NAND CH0 temp"), "SSD channel 0")
        XCTAssertEqual(SensorNames.friendly("GPU MTR Temp Sensor1"), "GPU 1")
        XCTAssertEqual(SensorNames.friendly("Mystery sensor"), "Mystery sensor")
        XCTAssertEqual(SensorReading.group(for: "PMU tdie3"), "CPU")
    }

    func testPermissionReasonsPerTool() {
        XCTAssertFalse(Permission.screenRecording.why(forTool: "presenter").contains("pinned"))
        XCTAssertTrue(Permission.screenRecording.why(forTool: "zones").contains("pinned"))
        XCTAssertEqual(Permission.notifications.why(forTool: "presenter"), Permission.notifications.why)
    }

    func testSunburstCentreLines() {
        XCTAssertEqual(MapRenderer.centreLines("GrabwellToolboxTest"), ["Grabwell", "ToolboxTest"])
        XCTAssertEqual(MapRenderer.centreLines("My Documents Folder"), ["My Documents", "Folder"])
        XCTAssertEqual(MapRenderer.centreLines("abc"), ["abc"])
    }
}
