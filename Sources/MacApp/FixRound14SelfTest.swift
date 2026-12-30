import AppKit
import ToolboxCore

/// Fix round 14 (Sidedesk run 13: BUG 56, 57, 58, all minor): the app-side checks. Nothing on the Mac changes.
extension SelfTest {
    static func fixRound14Checks(_ model: AppModel, _ c: AppController, _ tools: Tools.Registered, _ sc: Scratch) {
        let zones = tools.zones
        let keep = zones.settings
        defer { zones.update { $0 = keep } }
        zones.update { $0.holdKeyToShow = true; $0.activationKey = .shift }
        check(zones.partSummary("drag") == "Hold ⇧ while dragging a window to drop it into a zone.",
              "BUG 57: with Hold a key on, Drag to zones says to hold the key (\(zones.partSummary("drag") ?? "nil"))")
        zones.update { $0.holdKeyToShow = false }
        check(zones.partSummary("drag") == "Zones show while dragging a window; hold ⇧ to hide them.",
              "BUG 57: with Hold a key off, Drag to zones says zones show on every drag (\(zones.partSummary("drag") ?? "nil"))")
        check(zones.partSummary("pin") == nil && model.module("zones")?.partSummary("drag") != nil,
              "BUG 57: only parts whose text depends on settings change it, through the tool module")
        // BUG 58: a miss with windows that matched nothing logs it; the second process isn't started in the self-test.
        zones.drag.logMiss(.noMatch(6), at: .zero)
        check(!System.recorded.contains { $0.contains("probe-child") }, "BUG 58: the self-test starts no second process")
        System.resetRecorded()
    }
}
