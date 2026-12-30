import CoreGraphics
import XCTest
@testable import ToolboxCore

final class DiskRoundATests: XCTestCase {
    func testTypedPaths() {
        XCTAssertEqual(SpaceTyped.path("~/Downloads", home: "/Users/a"), "/Users/a/Downloads")
        XCTAssertEqual(SpaceTyped.path("  \"/Volumes/My Disk\" ", home: "/h"), "/Volumes/My Disk")
        XCTAssertEqual(SpaceTyped.path("/Volumes/My\\ Disk/", home: "/h"), "/Volumes/My Disk")
        XCTAssertEqual(SpaceTyped.path("file:///tmp/x", home: "/h"), "/tmp/x")
        XCTAssertEqual(SpaceTyped.path("~", home: "/h"), "/h")
        XCTAssertNil(SpaceTyped.path("Downloads", home: "/h"))
        XCTAssertNil(SpaceTyped.path("   ", home: "/h"))
    }

    func testHistoryAndTrail() {
        var h = SpaceHistory()
        h.visit(from: 0); h.visit(from: 5)
        XCTAssertEqual(h.goBack(current: 9), 5)
        XCTAssertEqual(h.goBack(current: 5), 0)
        XCTAssertNil(h.goBack(current: 0))
        XCTAssertEqual(h.goForward(current: 0), 5)
        XCTAssertTrue(h.canGoForward)
        h.visit(from: 5)
        XCTAssertFalse(h.canGoForward, "a new visit drops the forward list")
        var t = SpaceParentTrail()
        let parent: [Int32: Int32] = [3: 2, 2: 1]
        t.wentUp(from: 3); t.wentUp(from: 2)
        XCTAssertEqual(t.back(current: 1) { parent[$0] ?? -1 }, 2)
        XCTAssertEqual(t.back(current: 2) { parent[$0] ?? -1 }, 3)
        t.wentUp(from: 3)
        XCTAssertNil(t.back(current: 7) { parent[$0] ?? -1 }, "a selection elsewhere drops the trail")
    }

    func testNeighbours() {
        // 2 × 2 grid of leaves.
        let tiles = [(1, 0, 0), (2, 100, 0), (3, 0, 100), (4, 100, 100)].map { MapTile(node: Int32($0.0), rect: CGRect(x: $0.1, y: $0.2, width: 100, height: 100), depth: 1, isFolder: false, isFrame: false) }
        XCTAssertEqual(MapNeighbour.next(from: 1, in: tiles, direction: .right), 2)
        XCTAssertEqual(MapNeighbour.next(from: 1, in: tiles, direction: .down), 3)
        XCTAssertEqual(MapNeighbour.next(from: 4, in: tiles, direction: .up), 2)
        XCTAssertEqual(MapNeighbour.next(from: 4, in: tiles, direction: .left), 3)
        XCTAssertNil(MapNeighbour.next(from: 1, in: tiles, direction: .left))
    }

    func testFreeSplitAndTimes() {
        let p = FreeTiles.split(CGRect(x: 0, y: 0, width: 100, height: 400), free: 300, purgeable: 100)
        XCTAssertEqual(p.free.height, 300, accuracy: 0.01)
        XCTAssertEqual(p.purgeable?.height ?? 0, 100, accuracy: 0.01)
        XCTAssertEqual(p.purgeable?.minY ?? 0, 300, accuracy: 0.01)
        XCTAssertNil(FreeTiles.split(.init(x: 0, y: 0, width: 10, height: 10), free: 5, purgeable: 0).purgeable)
        XCTAssertNil(ScanTimeText.left(nil))
        XCTAssertEqual(ScanTimeText.left(30), "Less than a minute left")
        XCTAssertEqual(ScanTimeText.left(300), "About 5 minutes left")
        XCTAssertEqual(ScanTimeText.finished(12.4, cancelled: false), "Scan complete in 12 s.")
        XCTAssertEqual(ScanTimeText.finished(75, cancelled: true), "Scan cancelled after 1 min 15 s.")
        var p2 = SpaceScanner.Progress()
        p2.started = Date().addingTimeInterval(-10); p2.files = 50; p2.estimatedTotal = 100
        XCTAssertEqual(p2.secondsLeft() ?? 0, 10, accuracy: 0.5)
    }

    func testScope() {
        XCTAssertNil(SpaceScope.problem(roots: ["/a"], shown: "/a/b") { _ in true })
        XCTAssertTrue(SpaceScope.problem(roots: ["/Volumes/USB"], shown: nil) { _ in false }?.contains("USB") == true)
        XCTAssertTrue(SpaceScope.problem(roots: ["/a"], shown: "/a/gone") { $0 == "/a" }?.contains("Rescan") == true)
    }

    func testScanSkips() {
        var f = SpaceFilter(name: "x", rules: [SpaceRule(what: .folderName, test: .equals, value: "node_modules"),
                                                SpaceRule(what: .path, test: .startsWith, value: "/a/b/"),
                                                SpaceRule(what: .size, test: .largerThan, value: "1 MB", include: true),
                                                SpaceRule(what: .folderName, test: .wildcard, value: "*.cache")])
        f.rules.append(SpaceRule(what: .folderName, test: .equals, value: "off", enabled: false))
        let s = f.scanSkips()
        XCTAssertEqual(s.names, ["node_modules", "*.cache"])
        XCTAssertEqual(s.paths, ["/a/b"])
    }

    func testRefineAndSort() {
        let d = Date(timeIntervalSince1970: 1_000_000)
        var files = [DupFile(path: "/A/a.txt", size: 10, allocated: 10, modified: d), DupFile(path: "/B/a.txt", size: 10, allocated: 10, modified: d),
                     DupFile(path: "/C/z.txt", size: 10, allocated: 10, modified: d), DupFile(path: "/A/q.txt", size: 20, allocated: 20, modified: d),
                     DupFile(path: "/R/q.txt", size: 20, allocated: 20, modified: d)]
        files[4].role = .reference
        let raw = [DupMatcher.Raw(members: [0, 1, 2], percent: [0: 100, 1: 100, 2: 100]), DupMatcher.Raw(members: [3, 4], percent: [:])]
        XCTAssertEqual(DupRefine.apply(raw, files: files, keys: [], minCopies: 3, maxCopies: 0, requireReference: false).map(\.members), [[0, 1, 2]])
        XCTAssertEqual(DupRefine.apply(raw, files: files, keys: [.name], minCopies: 2, maxCopies: 0, requireReference: false).map(\.members), [[0, 1], [3, 4]])
        XCTAssertEqual(DupRefine.apply(raw, files: files, keys: [], minCopies: 2, maxCopies: 2, requireReference: false).map(\.members), [[3, 4]])
        XCTAssertEqual(DupRefine.apply(raw, files: files, keys: [], minCopies: 2, maxCopies: 0, requireReference: true).map(\.members), [[3, 4]])
        XCTAssertEqual(DupRefine.apply(raw, files: files, keys: [.name], minCopies: 2, maxCopies: 0, requireReference: false)[0].percent.count, 2)
        var r = DupResults.make(files: files, raw: raw, scanType: .contents, mode: .standard, ignore: DupIgnoreList())
        r.sortGroups(.count)
        XCTAssertEqual(r.groups[0].members.count, 3)
        r.sortGroups(.size)
        XCTAssertEqual(r.groups[0].members.count, 2, "two 20-byte copies take more than three 10-byte ones")
    }

    func testRemovalLogBinsWidgets() {
        var log = DupRemovalLog()
        log.add(.init(original: "/a/x", now: "/u/.Trash/x", size: 100, how: "trash"))
        log.add(.init(original: "/a/y", now: "", size: 50, how: "delete"))
        log.add(.init(original: "/n/z", now: "/n/.Trashes/z", size: 5, how: "trash", network: true))
        XCTAssertEqual(log.entries.map(\.canPutBack), [true, false, false])
        XCTAssertTrue(log.summary.contains("3 files"))
        log.remove([log.entries[0].id])
        XCTAssertEqual(log.entries.count, 2)
        XCTAssertEqual(TrashBins.paths(volumes: ["/", "/Volumes/USB"], uid: 501, home: "/Users/a"), ["/Users/a/.Trash", "/Volumes/USB/.Trashes/501"])
        XCTAssertTrue(WidgetFinder.isWidget(extensionInfo: ["NSExtension": ["NSExtensionPointIdentifier": "com.apple.widgetkit-extension"]]))
        XCTAssertFalse(WidgetFinder.isWidget(extensionInfo: ["NSExtension": ["NSExtensionPointIdentifier": "com.apple.share-services"]]))
        let found = WidgetFinder.widgets(inApp: "/A.app", read: { $0.contains("W.appex") ? ["CFBundleName": "W", "NSExtension": ["NSExtensionPointIdentifier": WidgetFinder.widgetPoint]] : [:] },
                                         list: { _ in ["W.appex", "S.appex", "readme"] })
        XCTAssertEqual(found.map(\.name), ["W"])
        var i = RemovableItem(path: "/A.app", name: "A", kind: .app, bundleID: "com.a", version: "1")
        XCTAssertFalse(AppListFilter.suspicious.accepts(i))
        i.suspicious = true
        XCTAssertTrue(AppListFilter.suspicious.accepts(i))
    }
}
