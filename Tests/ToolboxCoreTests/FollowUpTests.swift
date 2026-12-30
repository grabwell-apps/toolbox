import CoreGraphics
import XCTest
@testable import ToolboxCore

private let laptop = DisplayInfo(key: "L", number: 1, name: "Built-in", frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
                                 visibleFrame: CGRect(x: 0, y: 25, width: 1440, height: 875), scale: 2)

/// The follow-up rows for Window Zones, Workspaces, Keep Awake, Pointer Tools and the shell (forward pass).
final class GrabFollowUpTests: XCTestCase {
    func testHoldGrabsAtOnceAfterTheFirstGrab() {
        var h = GrabHold()
        XCTAssertTrue(h.mayGrab)
        h.modifier(held: true)
        XCTAssertEqual(h.state, .fresh)
        XCTAssertFalse(h.grabsAtOnce, "the first press waits for the drag distance")
        h.grabbed()
        XCTAssertTrue(h.grabsAtOnce, "later presses in the same hold grab at once")
        h.passedThrough(countsForHold: true)
        XCTAssertTrue(h.mayGrab, "after a grab the hold keeps grabbing")
        h.modifier(held: false)
        XCTAssertEqual(h.state, .idle)
    }

    func testHoldPassesThroughOnceAClickWentToTheApp() {
        var h = GrabHold()
        h.modifier(held: true)
        h.passedThrough(countsForHold: false)
        XCTAssertTrue(h.mayGrab, "a press on a system surface or an excluded app doesn't count")
        h.passedThrough(countsForHold: true)
        XCTAssertFalse(h.mayGrab, "the rest of the hold passes through")
        h.modifier(held: false); h.modifier(held: true)
        XCTAssertTrue(h.mayGrab, "pressing the modifier again starts over")
        h.otherKey()
        XCTAssertFalse(h.mayGrab, "another key before a grab hands the modifier to the app")
        var g = GrabHold()
        g.modifier(held: true); g.grabbed(); g.otherKey()
        XCTAssertTrue(g.mayGrab, "a key after a grab doesn't stop it")
    }

    func testRevertMemoryFollowsHandMoves() {
        var r = RevertMemory()
        let a = CGRect(x: 10, y: 10, width: 400, height: 300), ours = CGRect(x: 0, y: 25, width: 720, height: 875)
        r.willChange("w", current: a); r.didChange("w", to: ours)
        r.willChange("w", current: CGRect(x: 2, y: 27, width: 720, height: 875)); r.didChange("w", to: CGRect(x: 720, y: 25, width: 720, height: 875))
        XCTAssertEqual(r.original("w"), a, "still where we put it: the first place is kept")
        let hand = CGRect(x: 300, y: 300, width: 500, height: 500)
        r.willChange("w", current: hand)
        XCTAssertEqual(r.original("w"), hand, "moved by hand since: that place is the new 'before'")
        r.setOriginal("w", nil)
        XCTAssertNil(r.original("w"))
        r.willChange("x", current: a)
        r.keepOnly(["w"])
        XCTAssertNil(r.original("x"), "closed windows are forgotten")
    }

    func testTypedLines() {
        let text = "  Safari \n\ncom.apple.Terminal\nPicture in Picture"
        XCTAssertEqual(TextMatch.lines(text), ["Safari", "com.apple.Terminal", "Picture in Picture"])
        XCTAssertTrue(TextMatch.matches(text, appName: "safari", bundleID: nil, title: nil), "app names ignore case")
        XCTAssertTrue(TextMatch.matches(text, appName: "Terminal", bundleID: "com.apple.Terminal", title: ""))
        XCTAssertTrue(TextMatch.matches(text, appName: "Music", bundleID: "com.apple.Music", title: "picture in picture – video"), "titles match on part")
        XCTAssertFalse(TextMatch.matches(text, appName: "Safari Technology Preview", bundleID: "com.apple.SafariTechnologyPreview", title: "Start"),
                       "an app name must match whole")
        var g = GrabSettings()
        g.excludedText = "Finder"
        XCTAssertTrue(g.isExcluded(appName: "Finder", bundleID: "com.apple.finder", title: "Downloads"))
        XCTAssertFalse(g.isUntouched(appName: "Finder", bundleID: "com.apple.finder", title: "Downloads"))
    }
}

final class ShellFollowUpTests: XCTestCase {
    func testWatchStateText() {
        XCTAssertEqual(EventWatchState(tool: "Zones", phase: .running, permission: .accessibility).text, L("watching"))
        XCTAssertTrue(EventWatchState(tool: "Zones", phase: .refused, permission: .accessibility).text.contains(Permission.accessibility.title))
        let paused = EventWatchState(tool: "Pointer", phase: .limited, permission: .inputMonitoring, reenabled: 2).text
        XCTAssertTrue(paused.contains(Permission.inputMonitoring.title) && paused.contains("2"))
        XCTAssertFalse(EventWatchState(tool: "Zones", phase: .off, permission: .accessibility, reenabled: 3).text.contains("3"), "no pause count while off")
    }

    func testAutomaticBackups() {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(AutoBackups.name(base: "windows", date: t0), "windows-20270115-080000.json")
        let first = AutoBackups.plan(base: "windows", existing: [], now: t0)
        XCTAssertEqual(first.write, "windows-20270115-080000.json")
        XCTAssertTrue(first.remove.isEmpty)
        XCTAssertNil(AutoBackups.plan(base: "windows", existing: [first.write!], now: t0.addingTimeInterval(1800)).write, "at most one an hour")
        let ten = (0..<10).map { AutoBackups.name(base: "windows", date: t0.addingTimeInterval(Double($0) * 7200)) }
        let next = AutoBackups.plan(base: "windows", existing: ten + ["other-20270101-000000.json"], now: t0.addingTimeInterval(30 * 3600))
        XCTAssertNotNil(next.write)
        XCTAssertEqual(next.remove, [ten[0]], "the newest 10 are kept; other files are left alone")
    }

    func testWorkspacesLinksHelp() {
        let topics = HelpTopics.all(appName: "App", cliName: "app", scheme: "app")
        let t = topics.first { $0.id == "workspaces-links" }
        XCTAssertNotNil(t)
        for a in ["save", "store-window", "restore", "launch", "apply", "profile", "make-active"] { XCTAssertTrue(t!.body.contains("  " + a), a) }
        XCTAssertTrue(t!.body.contains("app://run/workspaces/save?replace=yes"))
    }
}

final class WorkspacesFollowUpTests: XCTestCase {
    func testRestoreGateRestoresOncePerChange() {
        var g = RestoreGate()
        let t = Date(timeIntervalSince1970: 1_000)
        g.started(key: "A", at: t)
        XCTAssertEqual(g.displaysSettled(key: "AB", autoRestore: true, hasAutoLayouts: false, now: t.addingTimeInterval(1)), .skip(L("still starting")))
        XCTAssertEqual(g.displaysSettled(key: "AB", autoRestore: true, hasAutoLayouts: false, now: t.addingTimeInterval(10)),
                       .skip(L("the displays didn't really change")), "the same setup twice restores once")
        XCTAssertEqual(g.displaysSettled(key: "A", autoRestore: true, hasAutoLayouts: false, now: t.addingTimeInterval(20)), .restore)
        XCTAssertEqual(g.displaysSettled(key: "AB", autoRestore: false, hasAutoLayouts: false, now: t.addingTimeInterval(30)),
                       .skip(L("putting windows back automatically is off")))
        XCTAssertEqual(g.displaysSettled(key: "A", autoRestore: false, hasAutoLayouts: true, now: t.addingTimeInterval(40)), .restore, "an automatic workspace still applies")
    }

    func testRestoreGateWakeAndLock() {
        var g = RestoreGate()
        g.started(key: "AB", at: .distantPast)
        g.willSleep(key: "AB")
        XCTAssertEqual(g.woke(key: "AB", restoreOnWake: true), .skip(L("the displays didn't change during sleep")))
        g.willSleep(key: "AB")
        g.changeBegan()
        XCTAssertEqual(g.displaysSettled(key: "A", autoRestore: true, hasAutoLayouts: false, now: Date()), .skip(L("asleep: the wake restores")))
        g.locked = true
        XCTAssertEqual(g.woke(key: "AB", restoreOnWake: true), .wait, "woken but locked: the unlock decides")
        g.locked = false
        XCTAssertEqual(g.woke(key: "AB", restoreOnWake: true), .restore, "a dock that dropped off and came back during sleep")
        XCTAssertEqual(g.woke(key: "AB", restoreOnWake: true), .skip(L("wasn't asleep")))
    }

    func testFullScreenWindowsAreSavedAndLeftAloneOtherwise() {
        let fs = OpenWindow(key: "f", bundleID: "com.apple.Safari", appName: "Safari", title: "Movie", frame: laptop.frame, isFullScreen: true)
        let set = Capture.windows([fs], displays: [laptop], includeMinimized: false, ignored: { _ in false }).set
        XCTAssertEqual(set.windows.first?.state, .fullScreen, "a full-screen window is saved as full screen")
        XCTAssertEqual(set.windows.first?.frame, laptop.frame)
        let plan = WindowMatcher.plan(set, open: [fs], current: [laptop])
        XCTAssertEqual(plan.targets.map(\.windowKey), ["f"], "saved full screen: the full-screen window is matched")
        let normal = WindowSet(displays: [laptop], windows: [SavedWindow(bundleID: "com.apple.Safari", appName: "Safari", title: "Movie", displayKey: "L",
                                                                           frame: CGRect(x: 0, y: 25, width: 600, height: 400))])
        let p2 = WindowMatcher.plan(normal, open: [fs], current: [laptop])
        XCTAssertTrue(p2.targets.isEmpty, "a window the user made full screen is left alone")
        XCTAssertEqual(p2.unmatched.first?.reason, .fullScreen)
    }

    func testChangedOnDiskAndMovedApps() {
        var lib = WorkspaceLibrary()
        var notes = SavedWindow(bundleID: "com.apple.Notes", appName: "Notes", displayKey: "L", frame: CGRect(x: 700, y: 25, width: 700, height: 800))
        notes.included = false
        var w = Workspace(name: "Write", sets: [WindowSet(displays: [laptop], windows: [
            SavedWindow(bundleID: "com.apple.Pages", appName: "Pages", appPath: "/Applications/Pages.app", displayKey: "L", frame: CGRect(x: 0, y: 25, width: 700, height: 800)),
            notes,
        ])])
        lib.save(w)
        let original = w
        XCTAssertFalse(WorkspaceLibrary.changedOnDisk(original: original, disk: lib, id: w.id))
        w.lastLaunched = Date()
        lib.save(w)
        XCTAssertFalse(WorkspaceLibrary.changedOnDisk(original: original, disk: lib, id: w.id), "a launch from the menu meanwhile doesn't count")
        w.name = "Writing"
        lib.save(w)
        XCTAssertTrue(WorkspaceLibrary.changedOnDisk(original: original, disk: lib, id: w.id), "changed elsewhere")
        lib.delete(w.id)
        XCTAssertTrue(WorkspaceLibrary.changedOnDisk(original: original, disk: lib, id: w.id), "deleted elsewhere")
        lib.save(w)
        XCTAssertTrue(lib.updateAppPath(workspace: w.id, bundleID: "com.apple.Pages", path: "/Applications/Utilities/Pages.app"))
        XCTAssertEqual(lib.workspace(w.id)?.sets[0].windows[0].appPath, "/Applications/Utilities/Pages.app")
        XCTAssertFalse(lib.updateAppPath(workspace: w.id, bundleID: "com.apple.Pages", path: "/Applications/Utilities/Pages.app"), "nothing new")
        XCTAssertEqual(w.appCountText, L("1 app"), "only included apps are counted")
    }
}

final class AwakeFollowUpTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testBatteryLimitOverrideAndFloor() {
        var s = AwakeSettings()
        s.stopBelowBattery = true; s.batteryLevel = 30
        var c = AwakeConditions(now: now)
        c.onPower = false; c.batteryLevel = 30
        XCTAssertTrue(AwakeEngine.startsBelowBattery(c, s), "starting at the level counts as below it")
        XCTAssertFalse(AwakeEngine.belowBatteryLimit(c, s))
        c.batteryLevel = 29
        XCTAssertTrue(AwakeEngine.belowBatteryLimit(c, s))
        s.batteryLevel = 2
        XCTAssertEqual(AwakeEngine.batteryLimit(s), 10, "never below 10 %")
        c.batteryLevel = 9
        XCTAssertTrue(AwakeEngine.belowBatteryLimit(c, s))
        c.hasBattery = false
        XCTAssertFalse(AwakeEngine.belowBatteryLimit(c, s), "no battery, no limit")
    }

    func testLowPowerStopsOnlyWhenSwitchedOn() {
        var s = AwakeSettings()
        s.stopOnLowPower = true
        let session = AwakeSession(kind: .indefinite, started: now, screenOn: false)
        var c = AwakeConditions(now: now)
        c.lowPower = true
        XCTAssertNil(AwakeEngine.shouldEnd(session, c, s), "already on when it started: keeps running")
        c.lowPowerTurnedOn = true
        XCTAssertEqual(AwakeEngine.shouldEnd(session, c, s), .lowPower)
    }
}

final class PointerFollowUpTests: XCTestCase {
    func testDoublePressNeedsAStillPointerAndNoBounce() {
        var d = DoublePressDetector(interval: 0.5)
        XCTAssertFalse(d.keyDown(matches: true, commandHeld: false, requireCommand: false, at: 1, point: CGPoint(x: 10, y: 10)))
        XCTAssertTrue(d.keyDown(matches: true, commandHeld: false, requireCommand: false, at: 1.2, point: CGPoint(x: 12, y: 11)), "a few points of jitter is still")
        XCTAssertFalse(d.keyDown(matches: true, commandHeld: false, requireCommand: false, at: 2, point: CGPoint(x: 10, y: 10)))
        XCTAssertFalse(d.keyDown(matches: true, commandHeld: false, requireCommand: false, at: 2.2, point: CGPoint(x: 60, y: 10)), "the pointer moved: a ⌃-drag")
        d.interrupt()
        XCTAssertFalse(d.keyDown(matches: true, commandHeld: false, requireCommand: false, at: 3, point: .zero))
        d.moved(to: CGPoint(x: 40, y: 0))
        XCTAssertFalse(d.keyDown(matches: true, commandHeld: false, requireCommand: false, at: 3.2, point: CGPoint(x: 40, y: 0)), "moving in between starts over")
        var b = DoublePressDetector(interval: 0.5)
        XCTAssertEqual(b.minimumGap, 0.05, accuracy: 0.0001)
        XCTAssertFalse(b.keyDown(matches: true, commandHeld: false, requireCommand: false, at: 5))
        XCTAssertFalse(b.keyDown(matches: true, commandHeld: false, requireCommand: false, at: 5.01), "a bounce isn't a second press")
        XCTAssertTrue(b.keyDown(matches: true, commandHeld: false, requireCommand: false, at: 5.2))
    }

    func testRippleShortPressAndHold() {
        let h = HighlighterSettings()
        guard case .ripple = EffectCurves.rippleLook(down: 0, up: 0.1, now: 0.15, h) else { return XCTFail("a short press is one ripple") }
        XCTAssertNil(EffectCurves.rippleLook(down: 0, up: 0.1, now: Double(h.rippleMs) / 1000 + 0.01, h), "and gone after the ripple time")
        guard case .ring(_, let a)? = EffectCurves.rippleLook(down: 0, up: nil, now: 3, h) else { return XCTFail("held: a ring") }
        XCTAssertEqual(a, min(1, h.rippleIntensity), accuracy: 0.001, "full while held, however long")
        guard case .ring(_, let fading)? = EffectCurves.rippleLook(down: 0, up: 3, now: 3 + Double(h.rippleMs) / 2000, h) else { return XCTFail("fades after release") }
        XCTAssertLessThan(fading, a)
        XCTAssertNil(EffectCurves.rippleLook(down: 0, up: 3, now: 3 + Double(h.rippleMs) / 1000 + 0.01, h))
        var e = PointerEffects(pointer: .zero)
        e.highlighterOn = true
        e.marks = [ClickMark(point: CGPoint(x: 50, y: 50), secondary: false, down: 0)]
        let ring = PointerScene.shapes(e, PointerSettings(), display: laptop.frame, now: 1, reduceMotion: false).first { $0.kind == .stroke }
        XCTAssertEqual(ring?.glow, true, "the held ring glows")
    }

    func testWrapTreatsNearbyDisplaysAsInner() {
        let a = CGRect(x: 0, y: 0, width: 1440, height: 900), b = CGRect(x: 1470, y: 0, width: 1920, height: 1080)
        XCTAssertNil(WrapMath.wrap(CGPoint(x: 1439, y: 300), delta: CGVector(dx: 5, dy: 0), displays: [a, b], orientation: .both),
                     "a display 30 points away: the edge is inner")
        let far = CGRect(x: 1600, y: 0, width: 1920, height: 1080)
        XCTAssertEqual(WrapMath.wrap(CGPoint(x: 1439, y: 300), delta: CGVector(dx: 5, dy: 0), displays: [a, far], orientation: .both), CGPoint(x: 1, y: 300),
                       "160 points away: an outer edge")
        var g = WrapGuard()
        XCTAssertTrue(g.mayWrap(at: .zero))
        g.wrapped(to: CGPoint(x: 1, y: 300))
        XCTAssertFalse(g.mayWrap(at: CGPoint(x: 0, y: 300)), "not again right after landing")
        XCTAssertTrue(g.mayWrap(at: CGPoint(x: 60, y: 300)), "after moving 50 points")
    }

    func testGlidingStartsLeftAndRestartsAtTheEdge() {
        var g = GlidingCursor(area: CGRect(x: 0, y: 0, width: 100, height: 100))
        _ = g.press()
        XCTAssertEqual(g.x, 0)
        XCTAssertEqual(g.y, 50, "starts at the left edge, mid-height")
        _ = g.press()
        XCTAssertEqual(g.phase, .xSlow)
        g.tick(30, speed: 25, slowSpeed: 5)
        XCTAssertEqual(g.x, 0, "the far edge: starts again at the near edge")
        XCTAssertEqual(g.phase, .xFast, "at full speed")
    }
}
