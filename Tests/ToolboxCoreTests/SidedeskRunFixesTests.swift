import XCTest
@testable import ToolboxCore

/// Fixes after the first real-Mac run (testing/SIDEDESK-RUN-1.md).
final class SidedeskRunFixesTests: XCTestCase {
    // BUG 5: retries back off.
    func testRetryBackoffGrowsToAMinute() {
        var b = RetryBackoff()
        XCTAssertEqual((0..<7).map { _ in b.next() }, [3, 6, 12, 24, 48, 60, 60])
        b.reset()
        XCTAssertEqual(b.next(), 3)
    }

    // BUG 5: the index starts with the app only once it exists (and, since BUG 12, only when kept in memory).
    func testIndexStartsAtLaunchOnlyWhenItExists() {
        var s = SearchSettings()
        s.keepIndexLoaded = true
        XCTAssertFalse(s.startsIndexAtLaunch(indexExists: false), "a Mac that never searched doesn't index at launch")
        XCTAssertTrue(s.startsIndexAtLaunch(indexExists: true))
        s.keepIndexLoaded = false
        XCTAssertFalse(s.startsIndexAtLaunch(indexExists: true))
    }

    // BUG 1: the closed-lid offer depends on our own record.
    func testLidRecordDecision() {
        XCTAssertEqual(LidModeRecord.atStart(recordSaysOn: false, sleepDisabled: true), .nothing)
        XCTAssertEqual(LidModeRecord.atStart(recordSaysOn: false, sleepDisabled: false), .nothing)
        XCTAssertEqual(LidModeRecord.atStart(recordSaysOn: true, sleepDisabled: true), .offerRestore)
        XCTAssertEqual(LidModeRecord.atStart(recordSaysOn: true, sleepDisabled: false), .forgetRecord)
    }

    func testAwakeStateKeepsTheLidRecordAndReadsOldData() throws {
        // State saved before the record existed has no "lidModeOn" key.
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(AwakeState())) as? [String: Any])
        XCTAssertNotNil(json.removeValue(forKey: "lidModeOn"))
        let old = try JSONDecoder().decode(AwakeState.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertFalse(old.lidModeOn)
        var s = AwakeState()
        s.lidModeOn = true
        let back = try JSONDecoder().decode(AwakeState.self, from: JSONEncoder().encode(s))
        XCTAssertTrue(back.lidModeOn)
    }

    // BUG 2: other apps' data.
    func testOtherAppsDataFolders() {
        let h = "/Users/someone"
        XCTAssertTrue(FullDiskAccessProbe.isOtherAppsData(h + "/Library/Containers"))
        XCTAssertTrue(FullDiskAccessProbe.isOtherAppsData(h + "/Library/Containers/com.apple.stocks/Data"))
        XCTAssertTrue(FullDiskAccessProbe.isOtherAppsData(h + "/Library/Group Containers/group.x"))
        XCTAssertFalse(FullDiskAccessProbe.isOtherAppsData(h + "/Library/Application Support/PowerToys for Mac"))
        XCTAssertFalse(FullDiskAccessProbe.isOtherAppsData(h + "/Documents/Containers"))
        for p in FullDiskAccessProbe.paths(home: h) {
            XCTAssertFalse(FullDiskAccessProbe.isOtherAppsData(p), p)
            XCTAssertTrue(p.contains("com.apple.TCC"), p)
        }
    }

    func testIndexLeavesOtherAppsDataOutUnlessAsked() {
        let h = "/Users/someone"
        XCTAssertTrue(IndexSettings().rules.skipFolder(path: h + "/Library/Containers", name: "Containers", hidden: false))
        XCTAssertTrue(IndexSettings().rules.skipFolder(path: h + "/Library/Group Containers", name: "Group Containers", hidden: false))
        XCTAssertFalse(IndexSettings().rules.skipFolder(path: h + "/Library/Caches", name: "Caches", hidden: false))
        var s = IndexSettings()
        s.otherAppsData = true
        XCTAssertFalse(s.rules.skipFolder(path: h + "/Library/Containers", name: "Containers", hidden: false))
    }

    /// Only code that runs on an explicit user action (cleaner, uninstaller) or names the folders (rules, UI text,
    /// checks) may mention other apps' container folders.
    func testNoOtherCodeNamesOtherAppsContainers() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources")
        // PreviewRenderer.swift names them only to stay out of them (fix round 4, BUG 2 / BUG 27).
        let allowed: Set<String> = ["Idle.swift", "Cleaner.swift", "Uninstaller.swift", "FixesSelfTest.swift", "SearchSettingsPage.swift", "PreviewRenderer.swift"]
        let files = FileManager.default.enumerator(atPath: sources.path)?.compactMap { $0 as? String }.filter { $0.hasSuffix(".swift") } ?? []
        XCTAssertGreaterThan(files.count, 50)
        for f in files {
            let text = try String(contentsOf: sources.appendingPathComponent(f), encoding: .utf8)
            if text.contains("Library/Containers") || text.contains("Group Containers") {
                XCTAssertTrue(allowed.contains((f as NSString).lastPathComponent), "\(f) names other apps' containers")
            }
        }
    }

    // BUG 9: one note per icon place.
    func testIconPlacementNotes() {
        let notes = IconPlacement.allCases.map { $0.note(appName: "App") }
        XCTAssertEqual(Set(notes).count, IconPlacement.allCases.count)
        XCTAssertFalse(IconPlacement.dock.note(appName: "App").contains("Spotlight"))
        XCTAssertTrue(IconPlacement.none.note(appName: "App").contains("Spotlight"))
    }

    // BUG 11: other users' processes.
    func testProcessAccessNote() {
        var mine = ProcEntry(pid: 10, ppid: 1, name: "mine")
        mine.uid = 501; mine.cpuSeconds = 1; mine.resident = 1
        var root = ProcEntry(pid: 20, ppid: 1, name: "daemon")
        root.uid = 0
        var other = ProcEntry(pid: 30, ppid: 1, name: "theirs")
        other.uid = 502
        let all = [mine, root, other]
        XCTAssertEqual(ProcessAccess.restrictedCount(all, myUID: 501), 2)
        XCTAssertNotNil(ProcessAccess.note(filter: .all, restricted: 2, runningAsAdmin: false, haveSnapshot: false))
        XCTAssertNotNil(ProcessAccess.note(filter: .system, restricted: 2, runningAsAdmin: false, haveSnapshot: false))
        XCTAssertNil(ProcessAccess.note(filter: .mine, restricted: 2, runningAsAdmin: false, haveSnapshot: false))
        XCTAssertNil(ProcessAccess.note(filter: .all, restricted: 2, runningAsAdmin: false, haveSnapshot: true))
        XCTAssertNil(ProcessAccess.note(filter: .all, restricted: 2, runningAsAdmin: true, haveSnapshot: false))
        XCTAssertNil(ProcessAccess.note(filter: .all, restricted: 0, runningAsAdmin: false, haveSnapshot: false))
    }
}
