import CoreGraphics
import XCTest
@testable import ToolboxCore

private let laptop = DisplayInfo(key: "L", number: 1, name: "Built-in", frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
                                 visibleFrame: CGRect(x: 0, y: 25, width: 1440, height: 875), scale: 2)
private let studio = DisplayInfo(key: "S", number: 2, name: "Studio", frame: CGRect(x: 1440, y: 0, width: 2560, height: 1440),
                                 visibleFrame: CGRect(x: 1440, y: 0, width: 2560, height: 1440), scale: 2)
private let twinA = DisplayInfo(key: "T1", number: 2, name: "Dell", frame: CGRect(x: 1440, y: 0, width: 1920, height: 1080),
                                visibleFrame: CGRect(x: 1440, y: 0, width: 1920, height: 1080), scale: 1)
private let twinB = DisplayInfo(key: "T2", number: 3, name: "Dell", frame: CGRect(x: 3360, y: 0, width: 1920, height: 1080),
                                visibleFrame: CGRect(x: 3360, y: 0, width: 1920, height: 1080), scale: 1)

private func open(_ key: String, _ bundle: String, _ title: String, _ r: CGRect, order: Int = 0, minimized: Bool = false) -> OpenWindow {
    OpenWindow(key: key, bundleID: bundle, appName: bundle.components(separatedBy: ".").last!, title: title, frame: r, isMinimized: minimized, order: order)
}

final class DisplaySetupTests: XCTestCase {
    func testKeysAndQuality() {
        XCTAssertEqual(DisplaySetup.key([laptop, studio]), DisplaySetup.key([studio, laptop]), "order doesn't matter")
        XCTAssertEqual(DisplaySetup.quality(saved: [laptop, studio], current: [studio, laptop]), .exact)
        var moved = studio; moved.frame.origin = CGPoint(x: -2560, y: 0)
        XCTAssertEqual(DisplaySetup.quality(saved: [laptop, studio], current: [laptop, moved]), .sameDisplays)
        var renamed = studio; renamed.key = "S2"
        XCTAssertEqual(DisplaySetup.quality(saved: [laptop, studio], current: [laptop, renamed]), .similar, "same name and size, new id")
        XCTAssertEqual(DisplaySetup.quality(saved: [laptop, studio], current: [laptop, twinA]), .sameCount)
        XCTAssertEqual(DisplaySetup.quality(saved: [laptop, studio], current: [laptop]), .different)
        XCTAssertEqual(DisplaySetup.defaultName([laptop, studio]), "2 Displays")
        XCTAssertTrue(DisplaySetup.describe(laptop).contains("(main display)"))
    }

    func testIdenticalDisplaysKeepTheirSides() {
        // The twins come back with new ids: matching by side keeps left on left.
        var newA = twinA; newA.key = "N1"
        var newB = twinB; newB.key = "N2"
        let m = DisplaySetup.match(saved: [laptop, twinA, twinB], current: [laptop, newB, newA])
        XCTAssertEqual(m["T1"]?.key, "N1")
        XCTAssertEqual(m["T2"]?.key, "N2")
        XCTAssertEqual(DisplaySetup.identicalPairs([laptop, twinA, twinB]).count, 1)
    }

    func testFramesScaleToAnotherDisplay() {
        let f = CGRect(x: 1440 + 100, y: 100, width: 1280, height: 720)
        // Same display, moved: same size, offset.
        var moved = studio; moved.frame.origin.x = -2560; moved.visibleFrame.origin.x = -2560
        XCTAssertEqual(DisplaySetup.map(f, from: studio, to: moved), CGRect(x: -2560 + 100, y: 100, width: 1280, height: 720))
        // Smaller display: same share of the usable area, inside it.
        let r = DisplaySetup.map(f, from: studio, to: laptop)
        XCTAssertTrue(laptop.visibleFrame.contains(r))
        XCTAssertEqual(r.width, 720, accuracy: 1)
        // Unplugged display: its windows go to the remaining one.
        XCTAssertEqual(DisplaySetup.fallback(for: studio, saved: [laptop, studio], current: [laptop])?.key, "L")
    }

    func testMakeActiveNeedsSameResolutions() {
        var left = studio; left.frame.origin = CGPoint(x: -2560, y: 0)
        let a = DisplaySetup.arrangement(toMatch: [laptop, studio], current: [laptop, left])
        XCTAssertEqual(a?["S"], CGPoint(x: 1440, y: 0))
        XCTAssertNil(DisplaySetup.arrangement(toMatch: [laptop, studio], current: [laptop, twinA]), "different resolution")
        XCTAssertNil(DisplaySetup.arrangement(toMatch: [laptop, studio], current: [laptop]), "different count")
    }
}

final class WindowMatchingTests: XCTestCase {
    let windows = [
        open("1", "com.apple.Safari", "Apple – Start", CGRect(x: 100, y: 100, width: 800, height: 600), order: 0),
        open("2", "com.apple.Safari", "News", CGRect(x: 1500, y: 50, width: 1000, height: 800), order: 1),
        open("3", "com.apple.Notes", "Notes", CGRect(x: 0, y: 25, width: 1440, height: 875), order: 2),
        open("4", "com.apple.TextEdit", "Draft", CGRect(x: 10, y: 10, width: 300, height: 300), order: 3, minimized: true),
    ]

    func testCaptureRecordsAppWindows() {
        let (set, skipped) = Capture.windows(windows + [open("5", "", "?", CGRect(x: 0, y: 0, width: 10, height: 10))],
                                             displays: [laptop, studio], includeMinimized: true, ignored: { $0 == "com.apple.Notes" })
        XCTAssertEqual(set.windows.map(\.appName), ["Safari", "Safari", "TextEdit"], "ignored apps left out")
        XCTAssertEqual(set.windows.map(\.number), [1, 2, 1], "several windows of one app are numbered")
        XCTAssertEqual(set.windows[1].displayKey, "S")
        XCTAssertEqual(set.windows[2].state, .minimized)
        XCTAssertEqual(skipped.count, 1, "an app that can't be identified is reported")
        let notes = Capture.windows(windows, displays: [laptop, studio], includeMinimized: false, ignored: { _ in false }).set
        XCTAssertEqual(notes.windows.first { $0.appName == "Notes" }?.state, .maximized, "a window filling the display is saved as filling it")
        XCTAssertFalse(notes.windows.contains { $0.appName == "TextEdit" }, "minimised windows left out unless asked")
    }

    func testMatchingByTitleThenOrder() {
        let saved = Capture.windows(windows, displays: [laptop, studio], includeMinimized: false, ignored: { _ in false }).set
        // Later: titles changed a little, windows moved.
        let now = [
            open("a", "com.apple.Safari", "News – Today", CGRect(x: 0, y: 30, width: 400, height: 400), order: 0),
            open("b", "com.apple.Safari", "Apple – Start Page", CGRect(x: 0, y: 30, width: 400, height: 400), order: 1),
            open("c", "com.apple.Notes", "Shopping", CGRect(x: 0, y: 30, width: 400, height: 400), order: 2),
        ]
        let plan = WindowMatcher.plan(saved, open: now, current: [laptop, studio])
        let byKey = Dictionary(uniqueKeysWithValues: plan.targets.map { ($0.windowKey, $0) })
        XCTAssertEqual(byKey["b"]?.frame, CGRect(x: 100, y: 100, width: 800, height: 600), "title likeness wins over order")
        XCTAssertEqual(byKey["a"]?.displayKey, "S")
        XCTAssertEqual(byKey["c"]?.frame, laptop.visibleFrame, "one window of an app follows even with a new title")
        XCTAssertTrue(plan.unmatched.isEmpty)
    }

    func testPatternLinksAndOnlyApp() {
        var s = SavedWindow(bundleID: "com.apple.finder", appName: "Finder", title: "Downloads", displayKey: "L", frame: CGRect(x: 50, y: 50, width: 600, height: 400))
        s.titlePattern = "^Doc"
        let set = WindowSet(displays: [laptop], windows: [s])
        let now = [open("x", "com.apple.finder", "Documents", .zero), open("y", "com.apple.finder", "Docs 2", .zero)]
        let plan = WindowMatcher.plan(set, open: now, current: [laptop])
        XCTAssertEqual(Set(plan.targets.map(\.windowKey)), ["x", "y"], "a pattern serves every matching window")
        var only = s; only.titlePattern = "^Nope"; only.patternOnly = true
        XCTAssertTrue(WindowMatcher.plan(WindowSet(displays: [laptop], windows: [only]), open: now, current: [laptop]).targets.isEmpty, "pattern only: nothing else matches")
        var linked = only; linked.links = ["Docs 2"]
        XCTAssertEqual(WindowMatcher.plan(WindowSet(displays: [laptop], windows: [linked]), open: now, current: [laptop]).targets.map(\.windowKey), ["y"], "a link wins")
        XCTAssertFalse(WindowMatcher.isValidPattern("(["))
    }

    func testUnmatchedReasonsAndIgnored() {
        let set = WindowSet(displays: [laptop], windows: [
            SavedWindow(bundleID: "com.a", appName: "A", title: "x", displayKey: "L", frame: CGRect(x: 0, y: 30, width: 100, height: 100)),
            SavedWindow(bundleID: "com.b", appName: "B", title: "y", displayKey: "L", frame: CGRect(x: 0, y: 30, width: 100, height: 100)),
            SavedWindow(bundleID: "com.c", appName: "C", title: "z", displayKey: "L", frame: CGRect(x: 0, y: 30, width: 100, height: 100)),
        ])
        var fs = open("f", "com.b", "y", .zero); fs.isFullScreen = true
        let plan = WindowMatcher.plan(set, open: [fs, open("c", "com.c", "z", .zero)], current: [laptop], ignored: { $0 == "com.c" })
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: plan.unmatched.map { ($0.appName, $0.reason) }), ["A": .appNotOpen, "B": .fullScreen, "C": .ignored])
        XCTAssertTrue(WindowMatcher.isPlaced(CGRect(x: 2, y: 30, width: 110, height: 100), CGRect(x: 0, y: 30, width: 100, height: 100)))
        XCTAssertFalse(WindowMatcher.isPlaced(CGRect(x: 200, y: 30, width: 100, height: 100), CGRect(x: 0, y: 30, width: 100, height: 100)))
    }

    func testAnyAppSlots() {
        let slots = [SavedWindow(bundleID: "", appName: "", displayKey: "L", frame: CGRect(x: 0, y: 25, width: 720, height: 875), number: 1),
                     SavedWindow(bundleID: "", appName: "", displayKey: "L", frame: CGRect(x: 720, y: 25, width: 720, height: 875), number: 2)]
        let set = WindowSet(displays: [laptop], windows: slots)
        let now = [open("r", "com.x", "R", CGRect(x: 900, y: 100, width: 300, height: 300), order: 0),
                   open("l", "com.y", "L", CGRect(x: 100, y: 100, width: 300, height: 300), order: 1),
                   open("z", "com.z", "Z", CGRect(x: 100, y: 100, width: 300, height: 300), order: 2)]
        let front = WindowMatcher.plan(set, open: now, current: [laptop], mode: .frontmost)
        XCTAssertEqual(front.targets.first { $0.windowKey == "r" }?.frame.minX, 0, "front window to slot 1")
        let nearest = WindowMatcher.plan(set, open: now, current: [laptop], mode: .nearestFrontmost)
        XCTAssertEqual(nearest.targets.first { $0.windowKey == "r" }?.frame.minX, 720, "front window to its nearest slot")
        XCTAssertFalse(nearest.targets.contains { $0.windowKey == "z" }, "only as many windows as slots")
        XCTAssertEqual(WindowMatcher.plan(set, open: now, current: [laptop], mode: .nearest).targets.count, 2)
    }

    func testMissingDisplayAdapts() {
        let set = WindowSet(displays: [laptop, studio], windows: [
            SavedWindow(bundleID: "com.a", appName: "A", title: "x", displayKey: "S", frame: CGRect(x: 1440, y: 0, width: 1280, height: 1440))])
        let plan = WindowMatcher.plan(set, open: [open("a", "com.a", "x", .zero)], current: [laptop])
        XCTAssertEqual(plan.missingDisplays, ["S"])
        XCTAssertEqual(plan.targets.first?.adapted, true)
        XCTAssertEqual(plan.targets.first?.frame, CGRect(x: 0, y: 25, width: 720, height: 875), "left half of the studio becomes the laptop's left half")
    }
}

final class WorkspaceTests: XCTestCase {
    func makeSet() -> WindowSet {
        var set = WindowSet(displays: [laptop], windows: [
            SavedWindow(bundleID: "com.apple.Safari", appName: "Safari", title: "Start", displayKey: "L", frame: CGRect(x: 0, y: 25, width: 700, height: 800), order: 0),
            SavedWindow(bundleID: "com.apple.Notes", appName: "Notes", title: "Notes", displayKey: "L", frame: CGRect(x: 700, y: 25, width: 700, height: 800), order: 1),
        ])
        set.renumber()
        return set
    }

    func testNamesSearchSortAndWords() {
        var lib = WorkspaceLibrary()
        XCTAssertEqual(lib.nextName(), "Workspace 1")
        lib.save(Workspace(name: "Workspace 4", created: Date(timeIntervalSince1970: 10), sets: [makeSet()]))
        var b = Workspace(name: "Coding", created: Date(timeIntervalSince1970: 20))
        b.lastLaunched = Date(timeIntervalSince1970: 5)
        lib.save(b)
        XCTAssertEqual(lib.nextName(), "Workspace 5", "one more than the highest number")
        XCTAssertEqual(lib.filtered("notes").map(\.name), ["Workspace 4"], "search finds app names, ignoring case")
        XCTAssertEqual(lib.filtered("COD").map(\.name), ["Coding"])
        XCTAssertEqual(lib.sorted(lib.workspaces, by: .name).map(\.name), ["Coding", "Workspace 4"])
        XCTAssertEqual(lib.sorted(lib.workspaces, by: .created).map(\.name), ["Coding", "Workspace 4"])
        XCTAssertEqual(lib.sorted(lib.workspaces, by: .lastLaunched).first?.name, "Coding", "launched before beats never")
        let now = Date(timeIntervalSince1970: 1_000_000)
        XCTAssertEqual(LastLaunchedText.text(nil), "Last launched: never")
        XCTAssertEqual(LastLaunchedText.ago(now.addingTimeInterval(-30), now: now), "just now")
        XCTAssertEqual(LastLaunchedText.ago(now.addingTimeInterval(-90), now: now), "a minute ago")
        XCTAssertEqual(LastLaunchedText.ago(now.addingTimeInterval(-600), now: now), "10 minutes ago")
        XCTAssertEqual(LastLaunchedText.ago(now.addingTimeInterval(-3 * 3600), now: now), "3 hours ago")
        XCTAssertEqual(LastLaunchedText.ago(now.addingTimeInterval(-30 * 3600), now: now), "yesterday")
        XCTAssertEqual(LastLaunchedText.ago(now.addingTimeInterval(-5 * 86400), now: now), "5 days ago")
        XCTAssertEqual(LastLaunchedText.ago(now.addingTimeInterval(-800 * 86400), now: now), "2 years ago")
    }

    func testSaveChecks() {
        var w = Workspace(name: " ", sets: [makeSet()])
        XCTAssertEqual(w.problems(in: w.sets[0]), [.emptyName])
        w.name = "Work"
        var set = w.sets[0]
        set.windows[0].frame.size.width = 0
        XCTAssertEqual(w.problems(in: set), [.badSize("Safari")])
        set.windows[0].frame.size.width = 10
        set.windows[1].displayKey = "gone"
        XCTAssertEqual(w.problems(in: set), [.unknownDisplay])
        set.remap(display: "gone", to: "L")
        XCTAssertTrue(w.problems(in: set).isEmpty, "mapping the missing display fixes it")
        for i in set.windows.indices { set.windows[i].included = false }
        XCTAssertEqual(w.problems(in: set), [.noApps])
    }

    func testRecaptureKeepsPerAppSettingsAndMergeAdds() {
        var old = makeSet()
        old.windows[0].arguments = "--private"
        old.windows[1].included = false
        var new = makeSet()
        new.windows[0].frame.origin.x = 40
        new.windows.append(SavedWindow(bundleID: "com.apple.Mail", appName: "Mail", title: "Inbox", displayKey: "L", frame: CGRect(x: 0, y: 25, width: 500, height: 500), order: 2))
        let r = old.replaced(by: new)
        XCTAssertEqual(r.windows[0].arguments, "--private")
        XCTAssertEqual(r.windows[0].frame.minX, 40)
        XCTAssertFalse(r.windows[1].included)
        XCTAssertEqual(r.windows.count, 3)
        let small = WindowSet(displays: [laptop], windows: [new.windows[2]])
        let m = old.merged(with: small)
        XCTAssertEqual(m.windows.count, 3, "merge adds, removes none")
        var w = Workspace(name: "W", sets: [old])
        var other = makeSet(); other.displays = [laptop, studio]
        w.store(other)
        XCTAssertEqual(w.sets.count, 2, "a capture on other displays adds a set")
        XCTAssertEqual(w.bestSet(for: [laptop, studio])?.displays.count, 2)
        XCTAssertEqual(w.bestSet(for: [laptop])?.displays.count, 1)
    }

    func testLaunchPlanReusesOpenApps() {
        let w = Workspace(name: "W", sets: [makeSet()])
        let openNow = [open("s", "com.apple.Safari", "Other page", CGRect(x: 300, y: 300, width: 500, height: 500))]
        let p = LaunchPlanner.plan(w, set: w.sets[0], open: openNow, current: [laptop])
        XCTAssertEqual(p.steps.map(\.action), [.arrange, .launch], "an open app's window is moved; the missing app is launched")
        XCTAssertEqual(p.steps[0].windowKey, "s")
        var fresh = w; fresh.moveExisting = false
        XCTAssertEqual(LaunchPlanner.plan(fresh, set: w.sets[0], open: openNow, current: [laptop]).steps.map(\.action), [.launch, .launch])
        var layout = w; layout.launchApps = false
        XCTAssertEqual(LaunchPlanner.plan(layout, set: w.sets[0], open: openNow, current: [laptop]).steps.map(\.action), [.arrange, .skip])
        var removed = w.sets[0]; removed.windows[1].included = false
        XCTAssertEqual(LaunchPlanner.plan(w, set: removed, open: [], current: [laptop]).steps.map(\.action), [.launch, .skip])
    }

    func testStoringProfilesAndLinks() {
        var c = SavedConfiguration(displays: [laptop])
        let set = makeSet()
        XCTAssertEqual(c.storeAll(set.windows, replace: false), .stored)
        XCTAssertEqual(c.storeAll(set.windows, replace: false), .alreadyStored, "asks before replacing")
        var moved = set.windows[0]; moved.frame.origin.x = 99
        XCTAssertEqual(c.storeWindow(moved, replace: false), .alreadyStored, "an identical stored window exists")
        XCTAssertEqual(c.storeWindow(moved, replace: true), .stored)
        XCTAssertEqual(c.profile.windows.first { $0.bundleID == "com.apple.Safari" }?.frame.minX, 99)
        XCTAssertEqual(c.storeApp("com.apple.Notes", [], replace: true), .stored)
        XCTAssertEqual(c.profile.windows.count, 1, "storing one app leaves others alone")
        let id = c.profile.windows[0].id
        XCTAssertTrue(c.link(title: "Weird title", to: id, replace: false))
        c.profiles.append(WindowProfile(name: "Work"))
        c.activeProfile = c.profiles[1].id
        XCTAssertFalse(c.hasStored, "each profile has its own windows")
        var lib = WorkspaceLibrary()
        XCTAssertTrue(lib.remember(set.windows, displays: [laptop]))
        XCTAssertFalse(lib.remember(set.windows, displays: [laptop]), "nothing changed, nothing written")
        XCTAssertEqual(lib.configurations.count, 1)
        _ = lib.ensureConfiguration(for: [laptop, studio])
        _ = lib.ensureConfiguration(for: [laptop, twinA])
        XCTAssertEqual(lib.configurations.map(\.name), ["1 Display", "2 Displays", "2 Displays (2)"])
        XCTAssertEqual(lib.configuration(for: [laptop])?.lastKnown.count, 2)
    }

    func testAutoApplyAndUnobstructed() {
        let set = makeSet()
        XCTAssertTrue(AutoApply(kind: .displayCount, count: 1).fires(for: [laptop], set: nil))
        XCTAssertFalse(AutoApply(kind: .displayCount, count: 2).fires(for: [laptop], set: nil))
        XCTAssertTrue(AutoApply(kind: .matchingSetup).fires(for: [laptop], set: set))
        XCTAssertFalse(AutoApply(kind: .matchingSetup).fires(for: [laptop, studio], set: set))
        var over = set
        over.windows.append(SavedWindow(bundleID: "com.x", appName: "X", displayKey: "L", frame: CGRect(x: 10, y: 30, width: 100, height: 100), order: 5))
        XCTAssertTrue(over.hasOverlaps)
        XCTAssertEqual(over.unobstructed().windows.count, 2, "a window hidden behind others is dropped")
    }

    func testExtractAndCompile() {
        let set = makeSet()
        let folder = LayoutActions.extractAll(set, name: "W")
        XCTAssertEqual(folder.children.count, 2)
        XCTAssertEqual(folder.children[0].rect.x, 0, accuracy: 0.001)
        XCTAssertEqual(folder.children[1].rect.x, 700.0 / 1440, accuracy: 0.01)
        let w = LayoutActions.compile(folder.children, on: laptop, name: "Two")
        XCTAssertEqual(w?.matching, .nearestFrontmost)
        XCTAssertEqual(w?.launchApps, false)
        XCTAssertEqual(w?.sets.first?.windows.count, 2)
        XCTAssertNil(LayoutActions.compile([CustomAction(name: "c", kind: .center)], on: laptop, name: "x"))
        var a = CustomAction(name: "L", kind: .layout)
        XCTAssertEqual(ActionEngine.outcome(a, ActionContext(window: .zero, display: laptop, displays: [laptop])), .nothing)
        a.layoutID = "w1"
        XCTAssertEqual(ActionEngine.outcome(a, ActionContext(window: .zero, display: laptop, displays: [laptop])), .applyLayout("w1"))
    }

    func testLibraryFileAndArguments() throws {
        var lib = WorkspaceLibrary()
        lib.save(Workspace(name: "A", sets: [makeSet()]))
        let back = try WorkspaceLibrary.read(lib.encoded())
        XCTAssertEqual(back.workspaces.first?.sets, lib.workspaces.first?.sets.map { s in var s = s; s.captured = back.workspaces[0].sets[0].captured; return s })
        XCTAssertEqual(try WorkspaceLibrary.read(back.encoded()), back, "reads back what it writes")
        XCTAssertThrowsError(try WorkspaceLibrary.read(Data("{broken".utf8)))
        XCTAssertThrowsError(try WorkspaceLibrary.read(Data("{\"version\": 9}".utf8)))
        XCTAssertEqual(try WorkspaceLibrary.read(Data("{\"workspaces\":[{\"name\":\"Old\"}]}".utf8)).workspaces.first?.moveExisting, true, "missing keys get defaults")
        XCTAssertEqual(ArgumentSplitter.split("--a \"two words\" 'x y' z\\ w"), ["--a", "two words", "x y", "z w"])
        XCTAssertNil(SetupAction.importedText(Data([0x41, 0x00])))
        XCTAssertEqual(SetupAction.importedText(Data("say hi".utf8)), "say hi")
    }
}

final class WorkspacesCLITests: XCTestCase {
    func testParseFindAndReports() throws {
        let a = try WorkspacesCLI.parseLaunch(["Daily", "work", "--timeout", "30", "--json"])
        XCTAssertEqual(a, WorkspacesCLI.LaunchArguments(target: "Daily work", timeout: 30, json: true))
        XCTAssertEqual(try WorkspacesCLI.parseLaunch(["name=Daily"]).timeout, 120)
        XCTAssertThrowsError(try WorkspacesCLI.parseLaunch(["x", "--timeout", "0"])) { XCTAssertEqual(($0 as? WorkspacesCLI.Failure)?.code, .invalidArguments) }
        XCTAssertThrowsError(try WorkspacesCLI.parseLaunch([]))
        var lib = WorkspaceLibrary()
        lib.save(Workspace(id: "a1", name: "Daily"))
        lib.save(Workspace(id: "b2", name: "Twin"))
        lib.save(Workspace(id: "c3", name: "twin"))
        XCTAssertEqual(try WorkspacesCLI.find("DAILY", in: lib).id, "a1", "whole name, ignoring case")
        XCTAssertEqual(try WorkspacesCLI.find("c3", in: lib).name, "twin")
        XCTAssertThrowsError(try WorkspacesCLI.find("Twin", in: lib)) { XCTAssertEqual(($0 as? WorkspacesCLI.Failure)?.code, .ambiguous) }
        XCTAssertThrowsError(try WorkspacesCLI.find("Dai", in: lib)) { XCTAssertEqual(($0 as? WorkspacesCLI.Failure)?.code, .notFound) }
        XCTAssertTrue(try WorkspacesCLI.list(lib, target: nil, details: true, json: false, sort: .name).contains("Daily"))
        XCTAssertTrue(try WorkspacesCLI.list(lib, target: "a1", details: false, json: true, sort: .name).contains("\"id\":\"a1\""))

        var r = LaunchReport(workspaceID: "a1", workspace: "Daily", apps: [.init(name: "A", bundleID: "a", result: .arranged),
                                                                             .init(name: "B", bundleID: "b", result: .skipped)])
        XCTAssertEqual(r.overall, .ok)
        r.apps.append(.init(name: "C", bundleID: "c", result: .launched))
        XCTAssertEqual(r.overall, .partial)
        r.apps = [.init(name: "C", bundleID: "c", result: .failed)]
        XCTAssertEqual(r.overall, .failed)
        r.cancelled = true
        XCTAssertEqual(r.overall, .cancelled)
        XCTAssertTrue(r.text(json: true).contains("\"result\":\"cancelled\""))
        XCTAssertEqual(WorkspaceExit.allCases.map(\.rawValue), Array(0...12))
    }
}
