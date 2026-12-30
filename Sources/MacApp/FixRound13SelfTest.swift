import AppKit
import ToolboxCore

/// Fix round 13 (Sidedesk run 12: BUG 52 "0 windows put back", BUG 42 misses logged as "didn't answer in time"): the
/// app-side checks. Fake windows only; nothing on the Mac moves and no other program starts.
extension SelfTest {
    static func fixRound13Checks(_ model: AppModel, _ c: AppController, _ tools: Tools.Registered, _ sc: Scratch) {
        appOpenPlaceChecks(model, tools.workspaces)
        missReasonChecks(model, tools.zones)
        System.resetRecorded()
    }

    // BUG 52: an app opens again where it was when it quit, even when it quit soon after a move and a remember ran
    // while it was closed.
    static func appOpenPlaceChecks(_ model: AppModel, _ tool: WorkspacesTool) {
        let keep = System.stubWindows
        let wasActive = tool.active
        System.stubPermissions[.accessibility] = .granted
        if !tool.active { _ = model.setEnabled("workspaces", true) }
        defer { System.stubWindows = keep; if !wasActive { _ = model.setEnabled("workspaces", false) } }
        tool.refreshDisplays()
        guard let d = tool.displays.first else { return check(false, "BUG 52 (round 13): displays") }
        let v = d.visibleFrame
        let home = CGRect(x: v.minX + 300, y: v.minY + 120, width: 230, height: 400)
        let moved = CGRect(x: v.minX + 900, y: v.minY + 200, width: 230, height: 400)
        let calc = FakeWindow(key: "calc13", app: "Calculator", bundleID: "com.apple.calculator", title: "Calculator", frame: home)
        let finder = FakeWindow(key: "finder13", app: "Finder", bundleID: "com.apple.finder", title: "Docs",
                                frame: CGRect(x: v.minX + 20, y: v.minY + 20, width: 400, height: 300))
        System.stubWindows = [finder, calc]
        tool.rememberNow()
        func remembered() -> CGRect? {
            tool.library.configuration(for: tool.displays)?.lastKnown.first { $0.bundleID == "com.apple.calculator" }?.frame
        }
        check(remembered() == home, "BUG 52 (round 13): a window's place is remembered (\(String(describing: remembered())))")
        // Moved, then a few seconds later: the window server's places changed and held, so the new place is remembered.
        tool.layoutTick()
        calc.frame = moved
        tool.layoutTick()
        check(remembered() == home, "BUG 52 (round 13): a place still changing isn't remembered yet")
        tool.layoutTick()
        check(remembered() == moved, "BUG 52 (round 13): a moved window's place is remembered within a few seconds, not only every half minute")
        // Quit: the next looks and remembers don't forget it.
        System.stubWindows = [finder]
        tool.layoutTick(); tool.layoutTick()
        tool.rememberNow()
        check(remembered() == moved, "BUG 52 (round 13): an app that quit keeps its remembered place")
        // Opens again at its default place: it goes back to where it was when it quit.
        calc.frame = home
        System.stubWindows = [finder, calc]
        tool.appLaunched("com.apple.calculator")
        tool.windowAppeared(calc)
        check(calc.frame == moved && tool.lastRestore?.summary == "Calculator opened: 1 window put back.",
              "BUG 52 (round 13): an app that opens again goes back to its last place (\(tool.lastRestore?.summary ?? "no report"))")
        let none = RestoreReport(date: Date(), reason: "Notes opened", placed: 0, adapted: 0, unplaced: [], notFound: [])
        check(none.summary == "Notes opened: no remembered place, nothing to put back.",
              "BUG 52 (round 13): nothing known isn't reported as \"0 windows put back\" (\(none.summary))")
    }

    // BUG 42: a drag that finds no window says why; "didn't answer in time" only when nothing answered.
    static func missReasonChecks(_ model: AppModel, _ tool: ZonesTool) {
        func lastLine() -> String {
            ((try? String(contentsOf: model.log.current, encoding: .utf8)) ?? "").split(separator: "\n").last.map(String.init) ?? ""
        }
        tool.drag.logMiss(.appOnly, at: .zero)
        check(lastLine().contains("macOS answered for the app as a whole, not for its windows"),
              "BUG 42 (round 13): windows that answer as their app are named as such (\(lastLine()))")
        tool.drag.logMiss(.noMatch(3), at: .zero)
        check(lastLine().contains("none of the 3 windows of the app is at the dragged window's place"),
              "BUG 42 (round 13): windows elsewhere are named as such (\(lastLine()))")
        tool.drag.logMiss(.noAnswer, at: .zero)
        check(lastLine().contains("didn't answer in time"), "BUG 42 (round 13): no answer is still named as no answer")
        check(!System.recorded.contains { $0.contains("probe-child") }, "BUG 42 (round 13): the self-test starts no second process")
    }
}
