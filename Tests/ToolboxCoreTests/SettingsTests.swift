import XCTest
@testable import ToolboxCore

final class SettingsTests: XCTestCase {
    var suite = ""
    var defaults: UserDefaults!

    override func setUp() {
        suite = "app.grabwell.toolbox.unittests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)!
    }
    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        CFPreferencesAppSynchronize(suite as CFString)
        try? FileManager.default.removeItem(at: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Preferences/\(suite).plist"))
    }

    struct Nested: Codable, Equatable { var a = 1; var b = "x" }
    struct Sample: Codable, Equatable { var n = 5; var flag = true; var inner = Nested(); var list = [1, 2] }

    func testMissingKeysTakeDefaults() {
        let store = SettingsStore(defaults: defaults)
        defaults.set(#"{"n": 9, "inner": {"b": "y"}}"#, forKey: "settings.sample")
        let v = store.load("settings.sample", default: Sample())
        XCTAssertEqual(v, Sample(n: 9, flag: true, inner: Nested(a: 1, b: "y"), list: [1, 2]))
        XCTAssertTrue(store.problems.isEmpty)
    }

    func testUnknownKeysAreKeptWhenSaving() {
        let store = SettingsStore(defaults: defaults)
        defaults.set(#"{"n": 9, "futureOption": "keep me", "inner": {"later": 3}}"#, forKey: "settings.sample")
        var v = store.load("settings.sample", default: Sample())
        v.flag = false
        store.save(v, key: "settings.sample")
        let obj = JSONObject.parse(defaults.string(forKey: "settings.sample")!)!
        XCTAssertEqual(obj["futureOption"] as? String, "keep me")
        XCTAssertEqual((obj["inner"] as? [String: Any])?["later"] as? Int, 3)
        XCTAssertEqual(obj["flag"] as? Bool, false)
    }

    func testDamagedValueIsReportedAndDefaultsUsed() {
        let store = SettingsStore(defaults: defaults)
        defaults.set("{not json", forKey: "settings.sample")
        XCTAssertEqual(store.load("settings.sample", default: Sample()), Sample())
        XCTAssertEqual(store.problems.first?.kind, .unreadable)
        XCTAssertEqual(store.problems.first?.raw, "{not json")
        defaults.set(#"{"n": "five"}"#, forKey: "settings.other")
        _ = store.load("settings.other", default: Sample())
        XCTAssertEqual(store.problems.last?.kind, .wrongShape)
        // Saving after choosing defaults replaces the damaged value.
        store.save(Sample(), key: "settings.other")
        XCTAssertEqual(store.load("settings.other", default: Sample(n: 1)), Sample())
        XCTAssertFalse(store.problems.contains { $0.key == "settings.other" })
    }

    func testSnapshotAndReplaceAllCoverOnlySettings() {
        let store = SettingsStore(defaults: defaults)
        store.save(AppSettings(), key: AppSettings.key)
        store.save(AppState(), key: AppState.key)
        let snap = store.snapshot()
        XCTAssertEqual(Array(snap.keys), [AppSettings.key])
        store.save(Sample(), key: "settings.tool.zones")
        store.replaceAll(with: snap)
        XCTAssertNil(store.rawText("settings.tool.zones"))
        XCTAssertNotNil(store.rawText(AppState.key), "state survives a restore")
    }

    func testSetFieldFromText() throws {
        let store = SettingsStore(defaults: defaults)
        store.save(AppSettings(), key: AppSettings.key)
        try store.setField(key: AppSettings.key, path: "updateSchedule", valueText: "weekly")
        try store.setField(key: AppSettings.key, path: "textScale", valueText: "1.5")
        try store.setField(key: AppSettings.key, path: "enabled.awake", valueText: "true")
        let s = store.load(AppSettings.key, default: AppSettings())
        XCTAssertEqual(s.updateSchedule, .weekly)
        XCTAssertEqual(s.textScale, 1.5)
        XCTAssertEqual(s.enabled["awake"], true)
        XCTAssertThrowsError(try store.setField(key: AppSettings.key, path: "theme.inner", valueText: "1"))
        XCTAssertEqual(store.field(key: AppSettings.key, path: "updateSchedule") as? String, "weekly")
    }

    func testFlatten() {
        let flat = JSONObject.flatten(["a": 1, "b": ["c": true, "d": [1]], "e": [String: Any]()])
        XCTAssertEqual(flat.map(\.0), ["a", "b.c", "b.d", "e"])
    }
}

final class RegistryTests: XCTestCase {
    func testEveryPlannedGroupHasAnEntry() {
        let ids = Set(ToolCatalog.all.map(\.id))
        XCTAssertEqual(ids, ["zones", "workspaces", "awake", "pointer", "filetools", "previews", "search", "disk", "system", "network", "presenter"])
        XCTAssertEqual(ToolCatalog.all.count, ids.count, "ids are unique")
        for g in ToolGroup.allCases { XCTAssertFalse(ToolCatalog.tools(in: g).isEmpty, "\(g) has tools") }
        XCTAssertEqual(Set(ToolCatalog.all.map(\.milestone)), Set(2...11))
    }

    func testFindByIdOrName() {
        XCTAssertEqual(ToolCatalog.find("keep awake")?.id, "awake")
        XCTAssertEqual(ToolCatalog.find("Keep-Awake")?.id, "awake")
        XCTAssertEqual(ToolCatalog.find("ZONES")?.id, "zones")
        XCTAssertNil(ToolCatalog.find("nope"))
    }

    func testStatesWithManagedAndPause() throws {
        var s = AppSettings()
        var zones = ToolCatalog.tool("zones")!
        zones.isBuilt = true
        XCTAssertTrue(ToolStates.isEnabled(zones, in: s))
        s.enabled["zones"] = false
        XCTAssertFalse(ToolStates.isEnabled(zones, in: s))
        let managed = ManagedPolicy(forcedTools: ["zones": true])
        XCTAssertTrue(ToolStates.isEnabled(zones, in: s, managed: managed))
        XCTAssertTrue(ToolStates.isActive(zones, in: s, managed: managed))
        s.paused = true
        XCTAssertFalse(ToolStates.isActive(zones, in: s, managed: managed))
        XCTAssertThrowsError(try ToolStates.set("zones", on: false, in: &s, managed: managed)) { e in
            XCTAssertEqual(e as? ToolStates.ChangeError, .managed(zones.name))
        }
        XCTAssertThrowsError(try ToolStates.set("bogus", on: true, in: &s))
        // Tools not built yet can be switched off but not on (every planned tool is built now: a stand-in).
        ToolCatalog.all.append(ToolDescriptor(id: "standin", group: .everyday, name: "Stand-in", symbol: "star", summary: "", intro: "", milestone: 11))
        defer { ToolCatalog.all.removeAll { $0.id == "standin" } }
        XCTAssertThrowsError(try ToolStates.set("standin", on: true, in: &s))
        XCTAssertNoThrow(try ToolStates.set("standin", on: false, in: &s))
        XCTAssertEqual(s.enabled["standin"], false)
        XCTAssertTrue(ToolCatalog.all.filter { $0.id != "standin" }.allSatisfy(\.isBuilt), "every planned tool is built")
    }

    func testSortAndQuickAccess() {
        var s = AppSettings()
        let sorted = ToolStates.sorted(ToolCatalog.all, by: .alphabetical, in: s)
        XCTAssertEqual(sorted.first?.name, "Disk Space")
        s.quickAccessOrder = ["search"]
        // Only built tools that are on appear (Window Zones, Workspaces, File Tools, Previews, Disk Space, System Diagnostics, Network
        // Tools and Keep Awake are on by default; Pointer Tools is off until chosen, as it needs permissions).
        XCTAssertEqual(ToolStates.quickAccessItems(s).map(\.id), ["zones", "workspaces", "filetools", "previews", "disk", "system", "network", "awake"])
        s.quickAccessHidden = ["zones", "workspaces", "filetools", "previews", "disk", "system", "network", "awake"]
        XCTAssertTrue(ToolStates.quickAccessItems(s).isEmpty)
        let byStatus = ToolStates.sorted(ToolCatalog.all, by: .byStatus, in: s)
        XCTAssertEqual(byStatus.count, ToolCatalog.all.count)
    }

    func testPresets() {
        var s = AppSettings()
        SetupPreset.basic.apply(to: &s)
        XCTAssertEqual(s.enabled["awake"], true)
        XCTAssertEqual(s.enabled["zones"], false)
        XCTAssertEqual(SetupPreset.basic.permissions(), [.fullDiskAccess])
        XCTAssertTrue(SetupPreset.everything.permissions().contains(.accessibility))
        var fresh = AppSettings()
        SetupPreset.everything.apply(to: &fresh, managed: ManagedPolicy(forcedTools: ["disk": false]))
        XCTAssertNil(fresh.enabled["disk"], "managed tools are left alone")
        XCTAssertEqual(fresh.enabled["zones"], true)
    }
}
