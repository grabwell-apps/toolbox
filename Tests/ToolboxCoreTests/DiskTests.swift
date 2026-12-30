import CoreGraphics
import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import ToolboxCore

/// Disk Space. Everything runs on small trees generated in a temp folder (never the real disk, the home folder or
/// /), and nothing is deleted outside that folder.
class DiskTempCase: XCTestCase {
    var dir: URL!
    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("toolbox-unittests-disk-\(UUID().uuidString)").resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws {
        // Unreadable test folders must be readable again before removal.
        if let e = FileManager.default.enumerator(atPath: dir.path) { for case let p as String in e { chmod(dir.appendingPathComponent(p).path, 0o755) } }
        try? FileManager.default.removeItem(at: dir)
    }
    @discardableResult
    func file(_ rel: String, _ bytes: Int, byte: UInt8 = 65) -> String {
        let u = dir.appendingPathComponent(rel)
        try? FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: u.path, contents: Data(repeating: byte, count: bytes))
        return u.path
    }
    func folder(_ rel: String) -> String {
        let u = dir.appendingPathComponent(rel)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u.path
    }
    var root: String { dir.path }
    func scanner() -> SpaceScanner {
        let s = SpaceScanner()
        let base = root
        s.allowRoot = { $0 == base || $0.hasPrefix(base + "/") }
        s.busyCheck = { false }
        return s
    }
}

final class SpaceScanTests: DiskTempCase {
    func testScanCountsSizesLinksAndRefusals() throws {
        for i in 0..<20 { file("A/a\(i).txt", 5000) }
        for i in 0..<5 { file("B/Deep/b\(i).bin", 100_000) }
        file("C/.hidden", 10)
        let big = file("B/big.dat", 300_000)
        try FileManager.default.linkItem(atPath: big, toPath: dir.appendingPathComponent("A/big-link.dat").path)
        try FileManager.default.createSymbolicLink(atPath: dir.appendingPathComponent("A/loop").path, withDestinationPath: root)
        let s = scanner()
        let t = try s.scan([root])
        XCTAssertEqual(t.files[0], 28, "20 + 5 + hidden + big + its second link (symlink not counted as a file)")
        let linkText = Int64((root as NSString).lengthOfBytes(using: String.Encoding.utf8.rawValue))
        XCTAssertEqual(t.logical[0], 20 * 5000 + 5 * 100_000 + 10 + 300_000 + linkText, "the hard link counts once; a symbolic link counts its own few bytes")
        let link = try XCTUnwrap(t.find(root + "/A/big-link.dat"))
        let orig = try XCTUnwrap(t.find(big))
        XCTAssertTrue(t.flags(link).contains(.hardlinkSecondary) != t.flags(orig).contains(.hardlinkSecondary), "one link is primary, the other secondary")
        let loop = try XCTUnwrap(t.find(root + "/A/loop"))
        XCTAssertTrue(t.flags(loop).contains(.symlink))
        XCTAssertEqual(t.childCount[Int(loop)], 0, "symbolic links are never followed")
        XCTAssertTrue(t.flags(try XCTUnwrap(t.find(root + "/C/.hidden"))).contains(.hidden))
        XCTAssertEqual(t.path(try XCTUnwrap(t.find(root + "/B/Deep"))), root + "/B/Deep")
        XCTAssertGreaterThan(t.allocated[0], 0)
        // Refused places.
        XCTAssertThrowsError(try s.scan(["/"]))
        XCTAssertThrowsError(try s.scan([NSHomeDirectory()]))
        XCTAssertThrowsError(try s.scan([root, root + "/A"]), "a folder inside another chosen one is refused")
        XCTAssertThrowsError(try s.scan([root + "/missing"]))
    }

    func testUnreadableFoldersAreListedAndCancelKeepsPartial() throws {
        file("Open/x.txt", 100)
        file("Locked/secret.txt", 100)
        chmod(dir.appendingPathComponent("Locked").path, 0o000)
        let t = try scanner().scan([root])
        chmod(dir.appendingPathComponent("Locked").path, 0o755)
        XCTAssertEqual(t.unreadable.map(\.path), [root + "/Locked"])
        XCTAssertTrue(t.flags(try XCTUnwrap(t.find(root + "/Locked"))).contains(.unreadable))
        for i in 0..<30 { file("Many/f\(i)/x.txt", 10) }
        let s = scanner()
        s.reportInterval = 0
        var reports = 0
        s.onProgress = { p in reports += 1; if p.folders > 3 { s.cancel() } }
        let partial = try s.scan([root])
        XCTAssertTrue(partial.cancelled)
        XCTAssertGreaterThan(partial.count, 1, "cancelling keeps what was gathered")
    }

    func testClonesCountOnceAndFreeOnlyWhatTheyHold() throws {
        let a = file("Clones/original.bin", 400_000, byte: 7)
        let b = dir.appendingPathComponent("Clones/clone.bin").path
        guard clonefile(a, b, 0) == 0 else { throw XCTSkip("the temp folder isn't on APFS") }
        let t = try scanner().scan([root + "/Clones"])
        let x = try XCTUnwrap(t.find(a)), y = try XCTUnwrap(t.find(b))
        XCTAssertTrue(t.flags(x).contains(.clone) && t.flags(y).contains(.clone), "both copies may share blocks")
        XCTAssertTrue(t.flags(x).contains(.cloneSecondary) != t.flags(y).contains(.cloneSecondary), "the shared blocks count with one copy only")
        XCTAssertLessThan(t.allocated[0], 600_000, "two clones of 400 KB take about 400 KB")
        let freed = SpaceSafety.freed(t, [y])
        XCTAssertLessThan(freed.bytes, 100_000, "deleting a clone frees only what it holds alone")
        XCTAssertEqual(freed.clones, 1)
    }

    func testTargetsTreeChangesFilterAndArchive() throws {
        var list = [root + "/A/B", root + "/C"]
        XCTAssertNil(SpaceTargets.add(root + "/A", to: &list))
        XCTAssertEqual(list, [root + "/C", root + "/A"], "a parent replaces its listed sub-folders")
        XCTAssertNotNil(SpaceTargets.add(root + "/A/B/C", to: &list))
        for i in 0..<10 { file("P/f\(i).txt", 1000 * (i + 1)) }
        file("Q/r.jpg", 70_000)
        file("Q/s.png", 30_000)
        let t = try scanner().scan([root])
        let p = try XCTUnwrap(t.find(root + "/P"))
        let before = t.logical[0]
        let f9 = try XCTUnwrap(t.find(root + "/P/f9.txt"))
        t.markDeleted(f9)
        XCTAssertEqual(t.logical[0], before - 10_000, "deleting takes the size out of every folder above")
        XCTAssertNil(t.find(root + "/P/f9.txt"))
        // Rescan one folder: new files appear in place.
        file("P/new.txt", 5000)
        let sub = try scanner().scan([root + "/P"])
        t.graft(sub, at: p)
        XCTAssertNotNil(t.find(root + "/P/new.txt"))
        XCTAssertEqual(t.files[Int(p)], 11)
        let compact = t.compacted()
        XCTAssertEqual(compact.logical[0], t.logical[0])
        XCTAssertLessThan(compact.count, t.count)
        // Filter: only pictures, sizes recalculated.
        let pics = try XCTUnwrap(SpaceFilterLibrary().filter("builtin.pictures"))
        let ft = t.filtered(pics.keeper(t))
        XCTAssertEqual(ft.logical[0], 100_000)
        XCTAssertNil(ft.find(root + "/P"), "empty folders are dropped")
        // Archive round trip and errors with line numbers.
        t.comment = "before clean-up"
        let back = try SpaceArchive.decode(SpaceArchive.encode(t))
        XCTAssertEqual(back.logical[0], t.logical[0])
        XCTAssertEqual(back.files[0], t.files[0])
        XCTAssertEqual(back.comment, "before clean-up")
        XCTAssertTrue(back.loadedFromFile)
        XCTAssertNotNil(back.find(root + "/Q/r.jpg"))
        var broken = String(decoding: SpaceArchive.encode(t), as: UTF8.self).split(separator: "\n").map(String.init)
        broken[broken.count - 2] = "x\ty"
        XCTAssertThrowsError(try SpaceArchive.decode(Data(broken.joined(separator: "\n").utf8))) { e in
            XCTAssertEqual((e as? SpaceArchive.LoadError)?.line, broken.count - 1)
        }
        // CSV export, then import of the export.
        var o = SpaceExportOptions(); o.modified = false
        let csv = SpaceExport.text(t, root: 0, options: o)
        XCTAssertTrue(csv.hasPrefix("Path,Size"))
        XCTAssertTrue(csv.contains(root + "/Q/r.jpg,70000"))
        let imported = try SpaceArchive.importCSV(csv)
        XCTAssertEqual(imported.logical[0], t.logical[0])
        var depth1 = SpaceExportOptions(); depth1.maxDepth = 1; depth1.includeFiles = false
        XCTAssertEqual(SpaceExport.text(t, root: 0, options: depth1).split(separator: "\n").count, 1 + 3, "header, the root and its two folders")
        XCTAssertEqual(SpaceExport.sizeLines(t, [try XCTUnwrap(t.find(root + "/Q"))], measure: .logical, style: .decimal), "100 KB " + root + "/Q")
    }

    func testOutlineStatsAndQuickDuplicates() throws {
        for i in 0..<8 { file("Lots/f\(i).txt", 100 * (i + 1)) }
        file("Lots/Sub/a.txt", 50)
        file("X/same.txt", 777)
        file("Y/same.txt", 777)
        let t = try scanner().scan([root])
        let lots = try XCTUnwrap(t.find(root + "/Lots"))
        let rows = SpaceOutline.rows(t, root: 0, expanded: [0, lots], measure: .logical, looseFilesMinimum: 5)
        XCTAssertTrue(rows.contains { $0.kind == .looseFiles && $0.members.count == 8 }, "8 loose files become one row")
        let plain = SpaceOutline.rows(t, root: 0, expanded: [0, lots], measure: .logical)
        XCTAssertEqual(plain.filter { $0.depth == 1 }.count, 9)
        XCTAssertEqual(SpaceOutline.rows(t, root: 0, expanded: [0], measure: .logical).first.map { t.name($0.node) }, "Lots", "largest first")
        XCTAssertEqual(SpaceOutline.expansion(t, root: 0, level: 2).count, 1 + 3 + 1)
        XCTAssertEqual(SpaceOutline.findFolders(t, root: 0, named: "sub").count, 1)
        let types = SpaceStats.types(t, root: 0)
        XCTAssertEqual(types.first?.ext, "txt")
        XCTAssertEqual(types.first?.files, 11)
        XCTAssertTrue(SpaceStats.typesCSV(types, total: t.allocated[0]).contains("txt,Documents"))
        let largest = SpaceStats.largest(t, root: 0, measure: .logical, limit: 3)
        XCTAssertEqual(largest.map { t.name($0) }, ["f7.txt", "same.txt", "same.txt"])
        XCTAssertEqual(SpaceStats.largest(t, root: 0, measure: .logical, limit: 0).count, 11)
        XCTAssertEqual(SpaceStats.quickDuplicates(t, root: 0, mode: .nameSize).count, 1)
        XCTAssertEqual(SpaceStats.quickDuplicates(t, root: 0, mode: .off).count, 0)
        XCTAssertEqual(SpaceOutline.matchingFiles(t, root: 0, text: "SAME").count, 2, "map search ignores case")
    }

    func testTreemapAndSunburstGeometry() throws {
        let rects = MapLayout.squarify([6, 6, 4, 3, 2, 2, 1], in: CGRect(x: 0, y: 0, width: 6, height: 4))
        XCTAssertEqual(rects.count, 7)
        XCTAssertEqual(rects.reduce(0) { $0 + Double($1.width * $1.height) }, 24, accuracy: 0.001)
        for r in rects { XCTAssertTrue(CGRect(x: 0, y: 0, width: 6, height: 4).insetBy(dx: -0.001, dy: -0.001).contains(r)) }
        let worst = rects.map { max($0.width / $0.height, $0.height / $0.width) }.max()!
        XCTAssertLessThan(worst, 3.1, "rectangles stay close to square")
        for i in 0..<12 { file("M/a\(i).bin", 10_000 * (i + 1)) }
        for i in 0..<5 { file("N/b\(i).png", 20_000) }
        let t = try scanner().scan([root])
        var o = MapOptions(); o.measure = .logical; o.minTileArea = 0
        let (tiles, free) = MapLayout.treemap(t, root: 0, bounds: CGRect(x: 0, y: 0, width: 400, height: 300), options: o, freeSpace: t.logical[0])
        XCTAssertNil(free, "free space is off by default")
        XCTAssertEqual(tiles.filter { !$0.isFrame }.count, 17)
        let leafArea = tiles.filter { !$0.isFrame }.reduce(0.0) { $0 + Double($1.rect.width * $1.rect.height) }
        XCTAssertGreaterThan(leafArea, 400 * 300 * 0.8, "files fill the map (frames take a little)")
        o.showFreeSpace = true
        let (_, free2) = MapLayout.treemap(t, root: 0, bounds: CGRect(x: 0, y: 0, width: 400, height: 300), options: o, freeSpace: t.logical[0])
        XCTAssertEqual(Double(free2?.width ?? 0), 200, accuracy: 0.5, "free space as large as the files takes half the map")
        let leaf = try XCTUnwrap(tiles.first { !$0.isFrame })
        let hit = MapLayout.tile(at: CGPoint(x: leaf.rect.midX, y: leaf.rect.midY), in: tiles)
        XCTAssertNotNil(hit)
        XCTAssertFalse(hit!.isFolder)
        o.maxDepth = 1
        XCTAssertEqual(MapLayout.treemap(t, root: 0, bounds: CGRect(x: 0, y: 0, width: 400, height: 300), options: o).tiles.count, 2, "display focus stops at level 1")
        let arcs = MapLayout.sunburst(t, root: 0, rings: 4, measure: .logical)
        XCTAssertEqual(arcs.filter { $0.ring == 1 }.reduce(0) { $0 + $1.end - $1.start }, 2 * .pi, accuracy: 0.0001)
        let thin = MapLayout.sunburst(t, root: 0, rings: 4, measure: .logical, minAngle: 0.4)
        XCTAssertTrue(thin.contains { $0.node == -1 && $0.groupedCount > 0 }, "thin slivers are grouped as smaller objects")
        let centre = CGPoint(x: 100, y: 100)
        XCTAssertEqual(MapLayout.arc(at: centre, centre: centre, ringWidth: 20, arcs: arcs).ring, 0)
        XCTAssertEqual(MapLayout.arc(at: CGPoint(x: 101, y: 70), centre: centre, ringWidth: 20, arcs: arcs).arc?.ring, 1)
        let colours = MapColours(tree: t, root: 0, options: o)
        XCTAssertNotEqual(colours.colour(try XCTUnwrap(t.find(root + "/N/b0.png"))), colours.colour(try XCTUnwrap(t.find(root + "/M/a0.bin"))))
        XCTAssertEqual(MapPalette.allCases.count, 15)
        let png = try XCTUnwrap(MapRenderer.image(t, root: 0, width: 320, height: 200, options: o))
        let src = try XCTUnwrap(CGImageSourceCreateWithData(png as CFData, nil))
        let props = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any])
        XCTAssertEqual(props[kCGImagePropertyPixelWidth] as? Int, 320)
    }

    func testFiltersAndLibrary() {
        let r = SpaceRule(what: .size, test: .largerThan, value: "10 MB", include: true)
        XCTAssertNil(r.problem)
        XCTAssertEqual(SpaceRule.bytes("1.5 GB"), 1_500_000_000)
        XCTAssertNotNil(SpaceRule(what: .name, test: .regex, value: "([").problem)
        XCTAssertNotNil(SpaceRule(what: .size, test: .contains, value: "x").problem)
        var f = SpaceFilter(name: "Big videos", rules: [r, SpaceRule(what: .kind, test: .isKind, value: "videos", include: true)], combine: .all)
        XCTAssertTrue(f.keeps(name: "a.mov", path: "/x/a.mov", isFolder: false, size: 20_000_000))
        XCTAssertFalse(f.keeps(name: "a.mov", path: "/x/a.mov", isFolder: false, size: 2_000_000))
        f.combine = .any
        XCTAssertTrue(f.keeps(name: "a.mov", path: "/x/a.mov", isFolder: false, size: 2_000_000))
        f.rules.append(SpaceRule(what: .folderName, test: .equals, value: "node_modules", include: true))
        XCTAssertFalse(f.keeps(name: "node_modules", path: "/p/node_modules", isFolder: true), "folder tests always exclude")
        XCTAssertFalse(f.scanKeeps(path: "/p/node_modules", name: "node_modules", isFolder: true))
        XCTAssertTrue(f.scanKeeps(path: "/p/a.txt", name: "a.txt", isFolder: false) == false, "kind test applies while scanning")
        var lib = SpaceFilterLibrary()
        var nc = lib.filter(SpaceFilter.noCloudID)!
        nc.name = "Mine"
        lib.save(nc)
        XCTAssertEqual(lib.filter(SpaceFilter.noCloudID)?.name, "Mine")
        XCTAssertTrue(lib.isEdited(SpaceFilter.noCloudID))
        XCTAssertTrue(lib.remove(SpaceFilter.noCloudID), "removing an edited shipped filter restores it")
        XCTAssertNotEqual(lib.filter(SpaceFilter.noCloudID)?.name, "Mine")
        let data = SpaceFilterLibrary.export([f])
        let back = try? SpaceFilterLibrary.importing(data)
        XCTAssertEqual(back?.first?.rules.count, 3)
        XCTAssertNotEqual(back?.first?.id, f.id, "imports get new ids")
    }

    func testHiddenSpaceSnapshotsAndContainer() {
        let v = VolumeFigures(total: 1000, free: 100, availableImportant: 250)
        XCTAssertEqual(v.purgeable, 150)
        XCTAssertEqual(v.used, 900)
        XCTAssertFalse(VolumeFigures(total: 1_000_000_000_000, free: 400_000_000_000, availableImportant: 400_000_000_000).isNearlyFull())
        XCTAssertTrue(VolumeFigures(total: 1_000_000_000_000, free: 1_000_000_000, availableImportant: 2_000_000_000).isNearlyFull())
        let snaps = LocalSnapshot.parse("Snapshots for disk /:\ncom.apple.TimeMachine.2026-12-24-101010.local\ncom.carbonite.backup.2026-12-20-000000\n")
        XCTAssertEqual(snaps.count, 2)
        XCTAssertTrue(snaps[0].isTimeMachine)
        XCTAssertFalse(snaps[1].isTimeMachine, "another app's snapshot is flagged")
        XCTAssertEqual(snaps[0].dateStamp, "2026-12-24-101010")
        XCTAssertNotNil(snaps[0].date)
        let plist: [String: Any] = ["Containers": [["Volumes": [
            ["DeviceIdentifier": "disk3s5", "Name": "Data", "Roles": ["Data"], "CapacityInUse": 500],
            ["DeviceIdentifier": "disk3s6", "Name": "VM", "Roles": ["VM"], "CapacityInUse": 60],
            ["DeviceIdentifier": "disk3s2", "Name": "Preboot", "Roles": ["Preboot"], "CapacityInUse": 40],
        ]]]]
        let data = try! PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        let others = ContainerVolume.parse(plist: data, sameContainerAs: "disk3s5")
        XCTAssertEqual(others.map(\.name), ["VM", "Preboot"])
        let h = HiddenSpace.compute(volume: v, scanned: 500, otherVolumes: others, snapshots: snaps, restrictedFolders: 2, otherUserHomes: 0, hasFullDiskAccess: false, runningAsAdmin: false)
        XCTAssertEqual(h.parts.first?.kind, .purgeable)
        XCTAssertEqual(h.total, 400, "the parts add up to the unexplained space")
        XCTAssertTrue(h.parts.contains { $0.kind == .restricted && $0.fix == .fullDiskAccess })
        XCTAssertEqual(h.parts.last?.kind, .stillHidden)
        XCTAssertEqual(SpaceVolume.kinds(isRoot: false, isInternal: false, isLocal: true, isReadOnly: true, isEncrypted: true, format: "Windows NT File System (NTFS)",
                                         name: "Backup", path: "/Volumes/Backup", hasBackupsFolder: true, isDiskImage: false),
                       [.usb, .timeMachine, .ntfs, .readOnly, .encrypted])
    }

    func testSafetyRefusals() {
        let home = "/Users/me"
        XCTAssertEqual(SpaceSafety.refusal(path: "/System/Library", home: home), .requiredByMacOS)
        XCTAssertEqual(SpaceSafety.refusal(path: "/Library", home: home), .requiredByMacOS)
        XCTAssertEqual(SpaceSafety.refusal(path: home, home: home), .homeFolder)
        XCTAssertEqual(SpaceSafety.refusal(path: "/", home: home), .volumeRoot)
        XCTAssertEqual(SpaceSafety.refusal(path: "/Volumes/USB", home: home), .volumeRoot)
        XCTAssertEqual(SpaceSafety.refusal(path: "/Users/other/file", home: home), .otherUser)
        XCTAssertEqual(SpaceSafety.refusal(path: home + "/Library/Mobile Documents", home: home), .cloudApp)
        XCTAssertEqual(SpaceSafety.refusal(path: "/Volumes/TM/x", home: home, isTimeMachine: true), .timeMachine)
        XCTAssertNil(SpaceSafety.refusal(path: home + "/Downloads/big.dmg", home: home))
        XCTAssertNil(SpaceSafety.refusal(path: "/usr/local/bin/tool", home: home))
    }

    func testCLIParsing() throws {
        let r = try DiskCLI.parseScan(["~/Downloads", "--csv", "out.csv", "--depth", "2", "--folders-only", "--png", "map.png", "--grey", "--stamp"])
        XCTAssertEqual(r.folder, "~/Downloads"); XCTAssertEqual(r.csv, "out.csv"); XCTAssertEqual(r.depth, 2); XCTAssertTrue(r.foldersOnly && r.grey && r.stamp)
        XCTAssertThrowsError(try DiskCLI.parseScan([]))
        XCTAssertThrowsError(try DiskCLI.parseScan(["a", "--folders-only", "--files-only"]))
        XCTAssertThrowsError(try DiskCLI.parseScan(["a", "--bogus"]))
        let d = Calendar(identifier: .gregorian).date(from: DateComponents(year: 2026, month: 12, day: 25, hour: 10, minute: 30))!
        XCTAssertEqual(DiskCLI.stamped("/x/report.csv", date: d), "/x/report 2026-12-25 1030.csv")
        var st = DiskState()
        for i in 0..<15 { st.remember(scan: "/p\(i)") }
        XCTAssertEqual(st.recentScans.count, 12); XCTAssertEqual(st.recentScans.first, "/p14")
        XCTAssertEqual(DiskState.decode(Data("{\"freedTotal\": 5, \"bogus\": 1}".utf8)).freedTotal, 5)
        XCTAssertEqual(DiskState.decode(Data("not json".utf8)), DiskState())
    }
}

final class DuplicateTests: DiskTempCase {
    func testFolderListRolesAndExclusions() {
        var l = DupFolderList()
        XCTAssertNil(l.add("/a/b", exists: true))
        XCTAssertNil(l.add("/a/c", exists: true))
        XCTAssertNil(l.add("/a", exists: true))
        XCTAssertEqual(l.roots, ["/a"], "adding a parent folder replaces its listed sub-folders")
        XCTAssertEqual(l.add("/a/b/x", exists: true), "“/a/b/x” is already in the list.")
        XCTAssertNotNil(l.add("/nope", exists: false))
        let ex = ExclusionList()
        XCTAssertEqual(l.role(of: "/a/b", exclusions: ex), .normal)
        XCTAssertEqual(l.role(of: "/a/.git/objects", exclusions: ex), .excluded, "hidden folders start excluded")
        l.setRole(.reference, for: "/a/b")
        XCTAssertEqual(l.role(of: "/a/b/deep/er", exclusions: ex), .reference, "roles are inherited")
        l.setRole(.excluded, for: "/a/b/deep")
        l.setRole(.normal, for: "/a/b")
        XCTAssertEqual(l.role(of: "/a/b/deep", exclusions: ex), .normal, "setting a role clears roles set further down")
        l.toggleExcluded("/a/c", exclusions: ex)
        XCTAssertEqual(l.role(of: "/a/c", exclusions: ex), .excluded)
        l.toggleExcluded("/a/c", exclusions: ex)
        XCTAssertEqual(l.role(of: "/a/c", exclusions: ex), .normal)
        let (loaded, skipped) = try! DupFolderList.load(l.encoded(), exists: { _ in false })
        XCTAssertEqual(skipped, ["/a"]); XCTAssertTrue(loaded.roots.isEmpty)

        var e = ExclusionList()
        XCTAssertEqual(e.add(#"^\.DS_Store$"#), "Expression already in the list.")
        XCTAssertNotNil(e.add("(["))
        XCTAssertNotNil(e.add(".*"), "match-everything is refused")
        XCTAssertNil(e.add("cache"))
        XCTAssertEqual(e.rules.first?.pattern, "cache", "new rules go on top")
        XCTAssertTrue(e.excludes(name: "mycache", path: "/x/mycache"))
        XCTAssertFalse(e.excludes(name: "Cache", path: "/x/Cache"), "case-sensitive")
        XCTAssertNil(e.add("/build/"))
        XCTAssertTrue(e.excludes(name: "x.o", path: "/p/build/x.o"), "a rule with / tests the path")
        _ = e.edit(0, to: "([")
        XCTAssertFalse(e.rules[0].enabled)
        XCTAssertNotNil(e.setEnabled(0, true), "a broken rule can't be ticked")
        e.restoreDefaults()
        XCTAssertTrue(e.rules.filter { ExclusionList.defaults.contains($0.pattern) }.allSatisfy(\.enabled))
        XCTAssertFalse(e.rules.first { $0.pattern == "cache" }!.enabled, "the user's own stay, unticked")
        XCTAssertEqual(e.test(".DS_Store").rules.filter { $0 }.count, 2)
        var o = DupOptions()
        XCTAssertFalse(o.applies(.similarity), "similarity is greyed for a contents scan")
        o.scanType = .filename
        XCTAssertTrue(o.applies(.wordWeighting))
        o.mode = .pictures
        XCTAssertEqual(o.scanType, .similarPictures, "the scan type is remembered per mode")
        XCTAssertTrue(o.applies(.rotations))
    }

    func testCollectMatchAndFolders() throws {
        let a = file("Main/report.pdf", 20_000, byte: 1)
        file("Main/Copies/report copy.pdf", 20_000, byte: 1)
        file("Main/Copies/other.pdf", 20_000, byte: 2)
        file("Main/small.txt", 100, byte: 3)
        file("Main/small2.txt", 100, byte: 3)
        file("Main/.git/obj", 20_000, byte: 1)
        try FileManager.default.createSymbolicLink(atPath: dir.appendingPathComponent("Main/link.pdf").path, withDestinationPath: a)
        try FileManager.default.linkItem(atPath: a, toPath: dir.appendingPathComponent("Main/hard.pdf").path)
        file("Main/Locked/x.pdf", 20_000, byte: 1)
        chmod(dir.appendingPathComponent("Main/Locked").path, 0o000)
        var list = DupFolderList()
        _ = list.add(root + "/Main", exists: true)
        let c = DupCollector()
        c.allowRoot = { [root] in $0.hasPrefix(root) }
        c.busyCheck = { false }
        var opts = DupOptions()
        let got = c.collect(list, exclusions: ExclusionList(), options: opts)
        chmod(dir.appendingPathComponent("Main/Locked").path, 0o755)
        XCTAssertEqual(got.symlinksSkipped, 1, "symbolic links are skipped")
        XCTAssertEqual(got.unreadable.map(\.path), [root + "/Main/Locked"], "unreadable folders are listed, not skipped silently")
        XCTAssertFalse(got.files.contains { $0.path.contains(".git") }, "hidden folders start excluded")
        XCTAssertFalse(got.files.contains { $0.name == "small.txt" }, "files under 10 KB are ignored by default")
        XCTAssertEqual(got.files.filter { $0.name == "hard.pdf" || $0.name == "report.pdf" }.count, 1, "a file reached twice counts once")
        let none = DupCollector()
        none.allowRoot = { _ in false }
        XCTAssertTrue(none.collect(list, exclusions: ExclusionList(), options: opts).files.isEmpty)
        var files = got.files
        let m = DupMatcher(options: opts)
        let raw = m.match(&files)
        XCTAssertEqual(raw.count, 1)
        XCTAssertEqual(raw[0].members.count, 2)
        XCTAssertEqual(m.cache.entries.count >= 2, true, "fingerprints are cached")
        // Names.
        opts.scanType = .filename
        opts.similarity = 60
        let nm = DupMatcher(options: opts)
        var named = ["report.pdf", "report copy.pdf", "other.pdf"].map { DupFile(path: "/n/" + $0, size: 1, allocated: 1, modified: Date()) }
        XCTAssertEqual(nm.match(&named).first?.members.count, 2, "“report” and “report copy” are similar names")
        XCTAssertEqual(NameMatch.score(["holiday", "photos"], ["holiday", "photo"], weighted: true, similarWords: true), 100)
        XCTAssertLessThan(NameMatch.score(["holiday", "photos"], ["holiday", "photo"], weighted: true, similarWords: false), 100)
        XCTAssertTrue(NameMatch.looksLikeCopy("report copy.pdf") && NameMatch.looksLikeCopy("IMG (1).jpg") && !NameMatch.looksLikeCopy("report.pdf"))
        // Whole folders.
        for n in ["x.bin", "y.bin"] { file("Twins/One/\(n)", 30_000, byte: 9); file("Twins/Two/\(n)", 30_000, byte: 9) }
        file("Twins/One/Inner/z.bin", 30_000, byte: 8); file("Twins/Two/Inner/z.bin", 30_000, byte: 8)
        var tl = DupFolderList(); _ = tl.add(root + "/Twins", exists: true)
        let tf = c.collect(tl, exclusions: ExclusionList(), options: DupOptions()).files
        let (folders, groups) = DupMatcher(options: DupOptions()).folders(tf, roots: tl.roots)
        XCTAssertEqual(groups.count, 1, "nested matches inside matching folders aren't listed again")
        XCTAssertEqual(Set(groups[0].members.map { (folders[$0].path as NSString).lastPathComponent }), ["One", "Two"])
        // Empty folders after removal (only .DS_Store counts as empty), up through the parents.
        let left = EmptyFolders.toRemove(after: ["/r/a/b/f"], roots: ["/r"], contents: { p in ["/r/a/b": [".DS_Store"], "/r/a": ["b"]][p] })
        XCTAssertEqual(left, ["/r/a/b", "/r/a"])
    }

    func testSimilarPictures() throws {
        func picture(_ name: String, _ draw: (CGContext) -> Void) {
            let ctx = CGContext(data: nil, width: 120, height: 90, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            draw(ctx)
            let url = dir.appendingPathComponent(name)
            let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
            CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
            CGImageDestinationFinalize(dest)
        }
        func scene(_ c: CGContext, shift: CGFloat) {
            c.setFillColor(CGColor(gray: 0.1, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: 120, height: 90))
            c.setFillColor(CGColor(gray: 0.9, alpha: 1)); c.fill(CGRect(x: 10 + shift, y: 10, width: 50, height: 40))
            c.setFillColor(CGColor(gray: 0.5, alpha: 1)); c.fill(CGRect(x: 70, y: 50, width: 40, height: 30))
        }
        picture("a.png") { scene($0, shift: 0) }
        picture("b.png") { scene($0, shift: 1) }
        picture("c.png") { c in c.setFillColor(CGColor(gray: 0.5, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: 120, height: 90)); c.setFillColor(CGColor(gray: 1, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: 30, height: 90)) }
        var opts = DupOptions(); opts.mode = .pictures; opts.ignoreSmallerOn = false; opts.similarity = 80
        var list = DupFolderList(); _ = list.add(root, exists: true)
        let c = DupCollector(); c.busyCheck = { false }
        var files = c.collect(list, exclusions: ExclusionList(), options: opts).files
        XCTAssertEqual(files.count, 3)
        let raw = DupMatcher(options: opts).match(&files)
        XCTAssertEqual(raw.count, 1)
        XCTAssertEqual(Set(raw[0].members.map { files[$0].name }), ["a.png", "b.png"])
        XCTAssertEqual(files.first { $0.name == "a.png" }?.width, 120)
        XCTAssertEqual(Fingerprint.maxDistance(similarity: 100), 0)
        XCTAssertGreaterThan(Fingerprint.maxDistance(similarity: 50), Fingerprint.maxDistance(similarity: 90))
        XCTAssertLessThan(Fingerprint.sharpness([UInt8](repeating: 100, count: 100), width: 10, height: 10), 1, "a flat picture has no detail")
    }

    func sample() -> DupResults {
        let d = Date(timeIntervalSinceReferenceDate: 800_000_000)
        var files = [
            DupFile(path: "/r/a/photo.jpg", size: 100, allocated: 100, modified: d),
            DupFile(path: "/r/a/b/photo copy.jpg", size: 100, allocated: 100, modified: d.addingTimeInterval(100)),
            DupFile(path: "/r/ref/photo.jpg", size: 100, allocated: 100, modified: d, role: .reference),
            DupFile(path: "/r/x/doc.pdf", size: 50, allocated: 50, modified: d),
            DupFile(path: "/r/x/doc (1).pdf", size: 50, allocated: 50, modified: d.addingTimeInterval(500)),
            DupFile(path: "/r/y/deep/doc.pdf", size: 50, allocated: 50, modified: d),
        ]
        files[5].links = 2
        let raw = [DupMatcher.Raw(members: [0, 1, 2], percent: [0: 100, 1: 100, 2: 100]), DupMatcher.Raw(members: [3, 4, 5], percent: [3: 100, 4: 100, 5: 100])]
        return DupResults.make(files: files, raw: raw, scanType: .contents, mode: .standard, ignore: DupIgnoreList())
    }

    func testKeptCopyMarkingAndActions() throws {
        var r = sample()
        XCTAssertEqual(r.groups[0].keep, 2, "a Reference folder's file is always kept")
        XCTAssertEqual(r.groups[1].keep, 3, "then no “copy”/number and nearest the top")
        XCTAssertEqual(r.statusLine, "4 duplicates in 2 groups")
        XCTAssertEqual(r.canMark(2), .reference)
        // Filter limits Mark All.
        let (rows, visible) = r.rows(filter: "doc", regex: false, dupesOnly: false)
        XCTAssertEqual(rows.count, 3)
        r.markAll(visible: visible)
        XCTAssertEqual(r.marked, [4, 5], "Mark All acts only on visible duplicates")
        r.invert(visible: visible)
        XCTAssertEqual(r.marked, [])
        r.markSelected([4, 5]); XCTAssertEqual(r.marked, [4, 5])
        r.markSelected([4, 5]); XCTAssertEqual(r.marked, [])
        r.setMarked(4, true)
        r.markSelected([4, 5]); XCTAssertEqual(r.marked, [4, 5], "a mixed selection becomes all marked")
        XCTAssertEqual(r.setMarked(3, true), .lastCopy, "marking the last copy asks first")
        XCTAssertEqual(r.setMarked(3, true, confirmLastCopy: true), .done)
        r.setMarked(3, false)
        XCTAssertEqual(r.rows(filter: "", regex: false, dupesOnly: true).rows.count, 4, "duplicates only hides kept copies")
        XCTAssertEqual(r.rows(filter: "([", regex: true, dupesOnly: false).rows.count, 6, "an invalid expression is ignored")
        // Kept copies.
        XCTAssertEqual(r.makeKept([5]), [5])
        XCTAssertEqual(r.groups[1].keep, 5)
        XCTAssertFalse(r.marked.contains(5), "the new kept copy loses its mark")
        XCTAssertEqual(r.makeKept([1]), [2], "a Reference kept copy stays")
        XCTAssertEqual(r.reprioritize([.newest]), 1)
        XCTAssertEqual(r.groups[1].keep, 4)
        XCTAssertEqual(r.reprioritize([.newest]), 0, "“0 groups changed” is reported too")
        // Outcome: done leave, failed stay marked.
        r.marked = [1, 3]
        r.applyOutcome(done: [1], failed: [3: "No permission"])
        XCTAssertEqual(r.groups.count, 2)
        XCTAssertTrue(r.marked.contains(3))
        XCTAssertEqual(r.problems[3], "No permission")
        var ig = DupIgnoreList()
        r.ignore([3], into: &ig)
        XCTAssertTrue(ig.contains("/r/x/doc.pdf", "/r/x/doc (1).pdf") && ig.contains("/r/x/doc.pdf", "/r/y/deep/doc.pdf"), "paired with every other member")
        let again = DupResults.make(files: sample().files, raw: [DupMatcher.Raw(members: [3, 4], percent: [:])], scanType: .contents, mode: .standard, ignore: ig)
        XCTAssertEqual(again.groups.count, 0); XCTAssertEqual(again.discarded, 1)
    }

    func testSmartSelectionSafeOnesExportSaveAndLearning() throws {
        var r = sample()
        var rules = DupResults.SmartRules()
        rules.neverSelectIn = ["/r/a/b"]
        XCTAssertEqual(r.smartSelect(rules), 2, "photo copy is protected by the rule; the hard link is skipped")
        XCTAssertEqual(r.marked, [0, 4])
        XCTAssertEqual(Set(r.safeOnes()), [0, 1, 4], "byte-identical, not reference, not hard-linked")
        let csv = r.csv(columns: [.name, .folder])
        XCTAssertTrue(csv.hasPrefix("Group ID,Kept,Name,Folder"))
        XCTAssertEqual(csv.split(separator: "\n").count, 7)
        XCTAssertTrue(r.html(columns: [.name], title: "Dupes").contains("class=\"kept\""))
        let sum = r.summary()
        XCTAssertEqual(sum.first { $0.0 == .photos }?.groups, 1)
        XCTAssertEqual(r.differences(1), ["modified", "location"])
        let (back, vanished) = try DupResults.load(r.encoded(), exists: { $0 != "/r/a/photo.jpg" })
        XCTAssertEqual(vanished, 1)
        XCTAssertEqual(back.groups.count, 2)
        XCTAssertTrue(back.marked.contains(4), "marks come back")
        var learn = DupLearning()
        let old = DupFile(path: "/a/x", size: 1, allocated: 1, modified: Date(timeIntervalSince1970: 0))
        let new = DupFile(path: "/b/x", size: 1, allocated: 1, modified: Date(timeIntervalSince1970: 1000))
        for _ in 0..<3 { learn.noteChoice(kept: new, over: old) }
        XCTAssertEqual(learn.suggestion, .newest)
        learn.accept(.newest)
        XCTAssertEqual(learn.keepRule.first, .newest)
        XCTAssertNil(learn.suggestion)
        r.pick(.newest)
        XCTAssertFalse(r.marked.contains(4), "All but the newest keeps the newest copy")
    }
}

final class CleanerTests: DiskTempCase {
    func testJunkScanner() throws {
        let home = folder("home")
        file("home/Library/Caches/com.example.app/blob", 50_000)
        file("home/Library/Caches/old/x", 1000)
        file("home/Library/Logs/old.log", 2000)
        let fresh = file("home/Library/Logs/fresh.log", 2000)
        let oldDate = Date().addingTimeInterval(-30 * 86400)
        try FileManager.default.setAttributes([.modificationDate: oldDate], ofItemAtPath: dir.appendingPathComponent("home/Library/Logs/old.log").path)
        _ = fresh
        file("home/Library/Preferences/broken.plist", 0)
        let good = dir.appendingPathComponent("home/Library/Preferences/good.plist")
        try PropertyListSerialization.data(fromPropertyList: ["a": 1], format: .binary, options: 0).write(to: good)
        let agent = dir.appendingPathComponent("home/Library/LaunchAgents/com.gone.agent.plist")
        try FileManager.default.createDirectory(at: agent.deletingLastPathComponent(), withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: ["Label": "com.gone.agent", "ProgramArguments": [home + "/missing/tool"]], format: .xml, options: 0).write(to: agent)
        file("home/.Trash/thing.zip", 3000)
        let s = JunkScanner(roots: CleanerRoots(home: home, system: dir.appendingPathComponent("sys").path, tmp: dir.appendingPathComponent("tmp").path))
        s.allowPath = { [root] in $0.hasPrefix(root) }
        let caches = s.scan(JunkCategory.category(.userCaches))
        XCTAssertEqual(caches.items.count, 2)
        XCTAssertEqual(caches.items.first?.owner, "com.example.app", "a reverse-DNS cache folder names its app")
        let logs = s.scan(JunkCategory.category(.userLogs))
        XCTAssertEqual(logs.items.map { ($0.path as NSString).lastPathComponent }, ["old.log"], "only logs older than a week")
        XCTAssertEqual(s.scan(JunkCategory.category(.brokenPreferences)).items.map { ($0.path as NSString).lastPathComponent }, ["broken.plist"])
        XCTAssertEqual(s.scan(JunkCategory.category(.brokenLoginItems)).items.count, 1)
        XCTAssertEqual(s.scan(JunkCategory.category(.trash)).items.count, 1)
        XCTAssertTrue(s.scan(JunkCategory.category(.languages)).items.isEmpty, "report-only categories offer nothing")
        s.ignore = [JunkCategory.ID.userCaches.rawValue: [home + "/Library/Caches/old"]]
        XCTAssertEqual(s.scan(JunkCategory.category(.userCaches)).items.count, 1, "ignored items stay out")
        let blocked = JunkScanner(roots: CleanerRoots(home: home))
        blocked.allowPath = { _ in false }
        XCTAssertTrue(blocked.scan(JunkCategory.category(.userCaches)).items.isEmpty)
        XCTAssertEqual(CleanerRoots(home: "/h", system: "/s").expand("/Library/Caches"), "/s/Library/Caches")
    }

    func testFiltersOriginsTasksAndReminders() {
        var f = LargeOldFilter()
        f.kind = .videos; f.size = .over100MB; f.age = .month
        let now = Date()
        XCTAssertTrue(f.accepts(name: "a.mov", size: 200_000_000, lastOpened: now.addingTimeInterval(-40 * 86400), now: now))
        XCTAssertFalse(f.accepts(name: "a.mov", size: 200_000_000, lastOpened: now.addingTimeInterval(-4 * 86400), now: now))
        XCTAssertFalse(f.accepts(name: "a.zip", size: 200_000_000, lastOpened: nil, now: now))
        XCTAssertEqual(DownloadOrigin.app(quarantine: "0083;6763f0a2;Safari;9C1F"), "Safari")
        let wf = try! PropertyListSerialization.data(fromPropertyList: ["https://www.example.com/file.zip", "https://example.com/"], format: .binary, options: 0)
        XCTAssertEqual(DownloadOrigin.group(quarantine: nil, whereFroms: DownloadOrigin.urls(whereFroms: wf)), "example.com")
        XCTAssertEqual(DownloadOrigin.group(quarantine: "0081;1;;x", whereFroms: []), "Unknown source")
        let script = MaintenanceTask.script([.flushDNS, .periodic, .permissions], hasPeriodic: false)
        XCTAssertEqual(script, "/usr/bin/dscacheutil -flushcache; /usr/bin/killall -HUP mDNSResponder")
        XCTAssertNil(MaintenanceTask.script([.permissions], hasPeriodic: true))
        XCTAssertTrue(CleanupReminder.weekly.isDue(last: now.addingTimeInterval(-8 * 86400), now: now))
        XCTAssertFalse(CleanupReminder.never.isDue(last: .distantPast, now: now))
        XCTAssertFalse(CleanupReminder.weekly.isDue(last: nil, now: now))
        XCTAssertEqual(CleanerSuggestion.make(trashBytes: 2_000_000_000, cachesBytes: 0, unusedApps: 2, oldDownloads: 0, snapshots: 0).map(\.action), [.emptyTrash, .reviewApps])
    }

    func makeApp(_ rel: String, id: String, name: String, exe: Data? = nil) throws -> String {
        let app = dir.appendingPathComponent(rel)
        try FileManager.default.createDirectory(at: app.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
        let info: [String: Any] = ["CFBundleIdentifier": id, "CFBundleName": name, "CFBundleShortVersionString": "2.1", "CFBundleExecutable": name]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: app.appendingPathComponent("Contents/Info.plist"))
        try (exe ?? Data([0xcf, 0xfa, 0xed, 0xfe, 0, 0, 0, 0])).write(to: app.appendingPathComponent("Contents/MacOS/\(name)"))
        return app.path
    }

    func testUninstallerFindsLeftoversAndProtects() throws {
        let home = folder("home")
        let app = try makeApp("Applications/Sketchy.app", id: "com.example.sketchy", name: "Sketchy")
        file("home/Library/Application Support/com.example.sketchy/data.db", 4000)
        file("home/Library/Application Support/Sketchy/cache.bin", 2000)
        file("home/Library/Caches/com.example.sketchy.helper/c", 1000)
        file("home/Library/Preferences/com.example.sketchy.plist", 100)
        file("home/Library/Group Containers/ABCDE12345.com.example.sketchy/g", 100)
        file("home/Library/Saved Application State/com.example.sketchy.savedState/w", 100)
        file("home/Library/Caches/com.other.app/c", 1000)
        let agent = dir.appendingPathComponent("home/Library/LaunchAgents/com.example.sketchy.updater.plist")
        try FileManager.default.createDirectory(at: agent.deletingLastPathComponent(), withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: ["Label": "com.example.sketchy.updater", "Program": "/x"], format: .xml, options: 0).write(to: agent)
        let item = try RemovableItem.read(app).get()
        XCTAssertEqual(item.bundleID, "com.example.sketchy"); XCTAssertEqual(item.version, "2.1"); XCTAssertEqual(item.kind, .app)
        XCTAssertFalse(item.is32BitOnly)
        var finder = LeftoverFinder(roots: CleanerRoots(home: home, system: dir.appendingPathComponent("sys").path))
        finder.allowPath = { [root] in $0.hasPrefix(root) }
        let found = finder.find(item)
        let names = Set(found.map { ($0.path as NSString).lastPathComponent })
        XCTAssertEqual(names, ["Sketchy.app", "com.example.sketchy", "Sketchy", "com.example.sketchy.helper", "com.example.sketchy.plist",
                               "ABCDE12345.com.example.sketchy", "com.example.sketchy.savedState", "com.example.sketchy.updater.plist"])
        XCTAssertTrue(found.first { $0.path.hasSuffix("/Sketchy") }!.byNameOnly)
        XCTAssertEqual(found.first { $0.group == .launchItems }?.launchLabel, "com.example.sketchy.updater")
        let plan = UninstallPlan.make(item, leftovers: found, running: true)
        XCTAssertEqual(plan.quitApp, "com.example.sketchy")
        XCTAssertEqual(plan.stopAgents.map(\.label), ["com.example.sketchy.updater"], "background items are stopped before they go")
        XCTAssertEqual(plan.userItems.count, found.count)
        let s = UninstallPlan.adminScript(daemons: [("com.x.d", "/Library/LaunchDaemons/com.x.d.plist")], moves: [("/Applications/It's.app", "/Users/me/.Trash/It's.app")])
        XCTAssertEqual(s, "/bin/launchctl bootout system '/Library/LaunchDaemons/com.x.d.plist' 2>/dev/null; /bin/mv '/Applications/It'\\''s.app' '/Users/me/.Trash/It'\\''s.app'")
        // User data warning.
        let vault = try makeApp("Applications/1Password.app", id: "com.1password.1password", name: "1Password")
        file("home/Library/Group Containers/2BUA8C4S2C.com.1password.1password/vault.db", 100)
        let vf = finder.find(try RemovableItem.read(vault).get())
        XCTAssertTrue(vf.contains { $0.userData && !$0.selected }, "the user's own data starts unticked and asks first")
        // Generic names aren't searched by name.
        let util = try makeApp("Applications/Utilities.app", id: "", name: "Utilities")
        file("home/Library/Application Support/Utilities/x", 10)
        XCTAssertEqual(finder.find(try RemovableItem.read(util).get()).count, 1)
        // Refusals with reasons.
        if case .failure(let r) = RemovableItem.kind(ofPath: "/x/notes.txt") { XCTAssertTrue(r.message.contains(".txt")) } else { XCTFail() }
        if case .failure(let r) = RemovableItem.kind(ofPath: "/x/Setup.dmg") { XCTAssertTrue(r.reason.contains("installer")) } else { XCTFail() }
        XCTAssertEqual(try RemovableItem.kind(ofPath: "/Library/PreferencePanes/X.prefPane").get(), .preferencePane)
        // Protection.
        var safari = item; safari.path = "/Applications/Safari.app"; safari.bundleID = "com.apple.Safari"
        XCTAssertEqual(Protection.check(safari, protectedIDs: [], protectRunning: true, running: [], ownID: "app.grabwell.toolbox"), .system)
        XCTAssertEqual(Protection.check(item, protectedIDs: ["com.example.sketchy"], protectRunning: false, running: [], ownID: ""), .userProtected)
        XCTAssertEqual(Protection.check(item, protectedIDs: [], protectRunning: true, running: ["com.example.sketchy"], ownID: ""), .running)
        XCTAssertNil(Protection.check(item, protectedIDs: [], protectRunning: false, running: ["com.example.sketchy"], ownID: ""))
        // Orphans: Library items no installed app claims.
        let orphans = OrphanFinder.find(roots: CleanerRoots(home: home), installed: ["com.example.sketchy", "com.1password.1password"])
        XCTAssertEqual(orphans.map { ($0.path as NSString).lastPathComponent }, ["com.other.app"])
        // Trash watch decisions.
        XCTAssertEqual(TrashWatch.decide(path: "/u/.Trash/Sketchy.app", bundleID: "com.example.sketchy", uninstallerOpen: false, ownTrashing: [], installedElsewhere: false, watcherOn: true), .offer)
        XCTAssertNotEqual(TrashWatch.decide(path: "/u/.Trash/Sketchy.app", bundleID: "com.example.sketchy", uninstallerOpen: true, ownTrashing: [], installedElsewhere: false, watcherOn: true), .offer)
        XCTAssertNotEqual(TrashWatch.decide(path: "/u/.Trash/Sketchy.app", bundleID: "com.example.sketchy", uninstallerOpen: false, ownTrashing: [], installedElsewhere: true, watcherOn: true), .offer, "an update is not an uninstall")
        XCTAssertNotEqual(TrashWatch.decide(path: "/u/.Trash/Sketchy.app", bundleID: "x", uninstallerOpen: false, ownTrashing: ["Sketchy.app"], installedElsewhere: false, watcherOn: true), .offer, "our own trashing is ignored")
        XCTAssertNotEqual(TrashWatch.decide(path: "/u/.Trash/a.zip", bundleID: "x", uninstallerOpen: false, ownTrashing: [], installedElsewhere: false, watcherOn: true), .offer)
        // 32-bit only program files.
        var fat = Data([0xca, 0xfe, 0xba, 0xbe, 0, 0, 0, 1])
        fat += Data([0, 0, 0, 7]) + Data(repeating: 0, count: 16)
        let old = try makeApp("Applications/Old.app", id: "com.old", name: "Old", exe: fat)
        XCTAssertTrue(try RemovableItem.read(old).get().is32BitOnly)
        XCTAssertEqual(AppListFilter.vendor("com.example.sketchy"), "com.example")
    }
}
