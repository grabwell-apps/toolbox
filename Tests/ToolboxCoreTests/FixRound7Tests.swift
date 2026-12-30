import XCTest
@testable import ToolboxCore

/// Fix round 7: the core rules behind the fixes for Sidedesk run 5 (the Full Disk Access reads, Pointer Tools'
/// watcher line). Nothing here reads the real privacy database: the probe is a counting stand-in.
final class FixRound7Tests: XCTestCase {
    // MARK: Full Disk Access: once per launch, on Check Again, once after Grant…

    func testFullDiskAccessIsReadOnceAndKept() {
        var check = FullDiskAccessCheck()
        var reads = 0
        let probe = { () -> Bool in reads += 1; return false }
        for _ in 0..<14 { XCTAssertFalse(check.granted(probe: probe)) }   // run 5 logged 14 refusals
        XCTAssertEqual(reads, 1)
        XCTAssertEqual(check.reads, 1)
        XCTAssertEqual(check.known, false)
    }

    func testCheckAgainReadsAgain() {
        var check = FullDiskAccessCheck()
        var answer = false
        _ = check.granted { answer }
        answer = true
        XCTAssertFalse(check.granted { answer }, "kept until the user asks")
        check.forget()
        XCTAssertTrue(check.granted { answer })
        XCTAssertEqual(check.reads, 2)
    }

    func testGrantReadsAgainOnceWhenTheUserComesBack() {
        var check = FullDiskAccessCheck()
        _ = check.granted { false }
        XCTAssertFalse(check.appBecameActive(), "a return without Grant… keeps the answer")
        check.expectChange()
        XCTAssertNotNil(check.known, "nothing is read before the user comes back")
        XCTAssertTrue(check.appBecameActive())
        XCTAssertNil(check.known)
        XCTAssertTrue(check.granted { true })
        XCTAssertFalse(check.appBecameActive(), "only the first return reads again")
        XCTAssertTrue(check.granted { false })
        XCTAssertEqual(check.reads, 2)
    }

    func testProbeStillReadsOnlyThePrivacyDatabase() {
        // The check reads only macOS's privacy database files (never another app's data, BUG 2).
        let home = "/Users/someone"
        XCTAssertEqual(FullDiskAccessProbe.paths(home: home).map { ($0 as NSString).lastPathComponent }, ["TCC.db", "TCC.db"])
    }

    // MARK: Pointer Tools: the watcher's line follows the permission

    func testWatcherPhaseFollowsInputMonitoring() {
        // Run 5: the event tap was made without Input Monitoring and the line said "watching".
        XCTAssertEqual(EventWatchState.watcherPhase(running: true, keysAllowed: false, needsKeys: true), .waiting)
        XCTAssertEqual(EventWatchState.watcherPhase(running: true, keysAllowed: true, needsKeys: true), .running)
        XCTAssertEqual(EventWatchState.watcherPhase(running: true, keysAllowed: false, needsKeys: false), .limited)
        XCTAssertEqual(EventWatchState.watcherPhase(running: false, keysAllowed: false, needsKeys: true), .waiting)
        XCTAssertEqual(EventWatchState.watcherPhase(running: false, keysAllowed: false, needsKeys: false), .off)
    }

    func testWaitingLineSaysWhatToDo() {
        let s = EventWatchState(tool: "Pointer Tools", phase: .waiting, permission: .inputMonitoring, reenabled: 1)
        XCTAssertTrue(s.text.hasPrefix("waiting for " + Permission.inputMonitoring.title), s.text)
        XCTAssertTrue(s.text.contains("Grant…") && s.text.contains("Privacy & Security"), s.text)
        XCTAssertFalse(s.text.contains("paused"), "macOS pausing a tap that gets no keys isn't news")
        XCTAssertTrue(s.needsGrant)
        XCTAssertFalse(EventWatchState(tool: "x", phase: .running, permission: .inputMonitoring).needsGrant)
        // Window Zones' wording is unchanged.
        XCTAssertEqual(EventWatchState(tool: "Window Zones", phase: .refused, permission: .accessibility).text,
                       "macOS refused: \(Permission.accessibility.title) is missing")
    }
}
