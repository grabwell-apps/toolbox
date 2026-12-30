import CoreGraphics
import XCTest
@testable import ToolboxCore

private let desk = DisplayInfo(key: "D", number: 1, name: "Desk", frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
                               visibleFrame: CGRect(x: 0, y: 25, width: 1512, height: 957), scale: 2)

final class FixRound13Tests: XCTestCase {
    private func win(_ b: String, _ name: String, x: CGFloat) -> SavedWindow {
        SavedWindow(bundleID: b, appName: name, title: name, displayKey: "D", frame: CGRect(x: x, y: 100, width: 230, height: 408))
    }

    /// BUG 52 (run 12): a remember while an app was closed dropped its place, so the app opened again with nothing
    /// to go back to ("Calculator opened: 0 windows put back.").
    func testRememberKeepsAppsThatClosed() {
        var lib = WorkspaceLibrary()
        let finder = win("com.apple.finder", "Finder", x: 16)
        var calc = win("com.apple.calculator", "Calculator", x: 342)
        XCTAssertTrue(lib.remember([finder, calc], displays: [desk]))
        // Calculator quits: the next look has only Finder.
        XCTAssertFalse(lib.remember([finder], displays: [desk]), "a closed app's place stays: nothing changed")
        XCTAssertEqual(lib.configuration(for: [desk])?.lastKnown.first { $0.bundleID == "com.apple.calculator" }?.frame.minX, 342)
        // Calculator is open again somewhere else: the new place replaces the old one, once.
        calc.frame.origin.x = 997
        XCTAssertTrue(lib.remember([finder, calc], displays: [desk]))
        let calcs = lib.configuration(for: [desk])?.lastKnown.filter { $0.bundleID == "com.apple.calculator" } ?? []
        XCTAssertEqual(calcs.map(\.frame.minX), [997])
        // A window an open app closed is forgotten (its app is in the look).
        let doc1 = win("com.apple.TextEdit", "One", x: 100), doc2 = win("com.apple.TextEdit", "Two", x: 200)
        XCTAssertTrue(lib.remember([finder, calc, doc1, doc2], displays: [desk]))
        XCTAssertTrue(lib.remember([finder, calc, doc1], displays: [desk]))
        XCTAssertEqual(lib.configuration(for: [desk])?.lastKnown.filter { $0.bundleID == "com.apple.TextEdit" }.map(\.title), ["One"])
    }

    func testClosedAppsAreCapped() {
        var lib = WorkspaceLibrary()
        let many = (0..<(WorkspaceLibrary.keptClosedWindows + 30)).map { win("app.\($0)", "App \($0)", x: CGFloat($0)) }
        lib.remember(many, displays: [desk])
        let finder = win("com.apple.finder", "Finder", x: 16)
        lib.remember([finder], displays: [desk])
        XCTAssertEqual(lib.configuration(for: [desk])?.lastKnown.count, WorkspaceLibrary.keptClosedWindows + 1)
    }
}
