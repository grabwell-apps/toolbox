import AppKit
import ToolboxCore

/// Fix round 12 (Sidedesk run 11: BUG 52, 53, 54, BUG 42 slips): the app-side checks. Fake windows and stand-in
/// displays only; nothing on the Mac moves.
extension SelfTest {
    static func fixRound12Checks(_ model: AppModel, _ c: AppController, _ tools: Tools.Registered, _ sc: Scratch) {
        let tool = tools.workspaces
        let keep = System.stubWindows
        defer { System.stubWindows = keep }
        tool.refreshDisplays()
        guard let d = tool.displays.first else { return check(false, "BUG 52: displays") }
        let home = CGRect(x: d.visibleFrame.minX + 300, y: d.visibleFrame.minY + 120, width: 230, height: 400)
        let calc = FakeWindow(key: "calc52", app: "Calculator", bundleID: "com.apple.calculator", title: "Calculator", frame: home)
        System.stubWindows = [calc]
        let set = WindowSet(displays: tool.displays, windows: [SavedWindow(bundleID: "com.apple.calculator", appName: "Calculator",
                                                                           displayKey: d.key, frame: home)])
        var report: RestoreReport?
        tool.restore(set, reason: "Calculator opened", onlyApp: "com.apple.calculator", quiet: true) { report = $0 }
        check(report?.placed == 0 && report?.inPlace == 1 && report?.summary == "Calculator opened: nothing to move (1 window already in place).",
              "BUG 52: a window already in place isn't reported as put back (\(report?.summary ?? "no report"))")
        calc.frame = home.offsetBy(dx: 400, dy: 200)
        report = nil
        tool.restore(set, reason: "Calculator opened", onlyApp: "com.apple.calculator", quiet: true) { report = $0 }
        check(report?.placed == 1 && report?.inPlace == 0 && calc.frame == home && report?.summary == "Calculator opened: 1 window put back.",
              "BUG 52: a moved window is put back and reported as such (\(report?.summary ?? "no report"))")
        check(NewWindowWatch.catchUpDelays.count >= 3 && (NewWindowWatch.catchUpDelays.last ?? 0) >= 3,
              "BUG 52: a launched app's first window is looked for again for a few seconds, in case it came before the watch")
        System.resetRecorded()
    }
}
