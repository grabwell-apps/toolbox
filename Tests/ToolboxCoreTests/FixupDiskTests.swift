import CoreGraphics
import Foundation
import XCTest
@testable import ToolboxCore

/// Fix-up round for Disk Space: columns, the PDF report, bubbles, masks, sizes from the search index, the duplicate
/// finder's categories, ring, differences, preview details, zoom, flaws, the watcher and the overall check.
final class FixupDiskTests: DiskTempCase {
    func scanned() throws -> SpaceTree {
        file("A/one.txt", 1000); file("A/two.jpg", 3000); file("B/big.mov", 20_000); file("B/C/deep.txt", 500); file("loose.bin", 100)
        return try scanner().scan([root])
    }

    func testColumnsAndFileStat() throws {
        let t = try scanned()
        let a = try XCTUnwrap(t.find(root + "/A"))
        XCTAssertEqual(SpaceColumns.value(.files, tree: t, node: a, measure: .logical, style: .decimal), "2")
        XCTAssertEqual(SpaceColumns.value(.kind, tree: t, node: a, measure: .logical, style: .decimal), "Folder")
        let jpg = try XCTUnwrap(t.find(root + "/A/two.jpg"))
        XCTAssertEqual(SpaceColumns.value(.kind, tree: t, node: jpg, measure: .logical, style: .decimal), "Pictures")
        XCTAssertEqual(SpaceColumns.value(.percent, tree: t, node: jpg, measure: .logical, style: .decimal), "75.0 %")
        XCTAssertEqual(SpaceColumns.value(.path, tree: t, node: jpg, measure: .logical, style: .decimal), root + "/A")
        XCTAssertEqual(SpaceColumns.value(.average, tree: t, node: a, measure: .logical, style: .decimal), "2 KB")
        XCTAssertEqual(SpaceColumns.value(.files, tree: t, node: jpg, measure: .logical, style: .decimal), "", "files is a folder column")
        let st = try XCTUnwrap(FileStat.read(root + "/A/two.jpg"))
        XCTAssertTrue(st.permissions.hasPrefix("-rw"))
        XCTAssertFalse(st.owner.isEmpty)
        XCTAssertEqual(FileStat.permissionText(0o040755), "drwxr-xr-x")
        XCTAssertTrue(SpaceColumn.owner.needsStat && !SpaceColumn.files.needsStat)
        // Settings keep the choice and decode without it.
        var s = SpaceSettings(); s.columns = [.files, .newest]
        let back = try JSONDecoder().decode(SpaceSettings.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(back.columns, [.files, .newest])
    }

    func testPDFReportHasPagesAndTheVisibleRows() throws {
        let t = try scanned()
        let rows = SpaceOutline.rows(t, root: 0, expanded: SpaceOutline.expansion(t, root: 0, level: 6), measure: .logical)
        let lines = SpaceReport.lines(t, rows: rows, measure: .logical, style: .decimal, rootTitle: "Test")
        XCTAssertEqual(lines.first?.name, "B", "largest first, like the tree")
        XCTAssertEqual(lines.count, rows.count)
        XCTAssertTrue(lines.contains { $0.name == "deep.txt" && $0.depth == 2 })
        let data = SpaceReport.pdf(title: "Test", summary: "5 files", lines: lines) { ctx, size in
            MapRenderer.drawWhole(t, root: 0, in: ctx, size: size, options: MapOptions())
        }
        XCTAssertTrue(String(decoding: data.prefix(5), as: UTF8.self).hasPrefix("%PDF"))
        XCTAssertEqual(SpaceReport.pageCount(data), 1)
        let many = Array(repeating: lines[0], count: SpaceReport.rowsPerPage(.letter) * 3)
        XCTAssertGreaterThanOrEqual(SpaceReport.pageCount(SpaceReport.pdf(title: "Long", summary: "", lines: many, paper: .letter)), 3, "long reports flow onto more pages")
    }

    func testBubblesNeverOverlapAndNest() throws {
        let radii: [Double] = [30, 20, 20, 12, 9, 9, 5, 3, 3, 2]
        let placed = MapLayout.pack(radii)
        XCTAssertEqual(placed.count, radii.count)
        for i in placed.indices { for j in placed.indices where j > i {
            XCTAssertGreaterThanOrEqual(hypot(placed[i].x - placed[j].x, placed[i].y - placed[j].y) + 1e-6, placed[i].r + placed[j].r, "circles \(i) and \(j) overlap")
        } }
        let t = try scanned()
        var o = MapOptions(); o.style = .bubbles; o.measure = .logical
        let b = MapLayout.bubbles(t, root: 0, bounds: CGRect(x: 0, y: 0, width: 600, height: 400), options: o)
        XCTAssertEqual(b.first?.node, 0)
        XCTAssertEqual(b.first?.radius ?? 0, 198, accuracy: 0.5)
        let bigMov = try XCTUnwrap(t.find(root + "/B/big.mov"))
        let movBubble = try XCTUnwrap(b.first { $0.node == bigMov })
        let folderB = try XCTUnwrap(b.first { $0.node == t.find(root + "/B") })
        XCTAssertLessThanOrEqual(hypot(movBubble.centre.x - folderB.centre.x, movBubble.centre.y - folderB.centre.y) + movBubble.radius, folderB.radius + 0.5, "inside its folder")
        XCTAssertEqual(MapLayout.bubble(at: movBubble.centre, in: b)?.node, bigMov, "the innermost bubble is hit")
        // Masked files keep no bubble; the picture renders.
        let maskFilter = SpaceFilter(name: "no movies", rules: [SpaceRule(what: .ext, test: .equals, value: "mov")])
        let mask = SpaceMask.test(maskFilter, tree: t)
        XCTAssertTrue(mask(bigMov))
        XCTAssertFalse(MapLayout.bubbles(t, root: 0, bounds: CGRect(x: 0, y: 0, width: 600, height: 400), options: o, masked: mask).contains { $0.node == bigMov })
        let tiles = MapLayout.treemap(t, root: 0, bounds: CGRect(x: 0, y: 0, width: 600, height: 400), options: MapOptions(), masked: mask).tiles
        XCTAssertFalse(tiles.contains { $0.node == bigMov }, "a masked file keeps its space but gets no tile")
        XCTAssertNotNil(MapRenderer.image(t, root: 0, width: 320, height: 200, options: o))
        XCTAssertEqual(MapOptions.Style.allCases.count, 3)
    }

    func testTreeFromTheSearchIndex() throws {
        let idx = SearchQueryTests.sample()
        let t = try XCTUnwrap(SpaceTree.fromIndex(idx, folder: "/T"))
        XCTAssertEqual(t.name(0), "/T")
        XCTAssertEqual(t.logical[0], 2_000_000 + 40_000 + 1_000 + 500 + 3_000_000 + 4_000_000 + 1_500_000 + 10 + 700_000_000)
        let photos = try XCTUnwrap(t.find("/T/Photos"))
        XCTAssertEqual(t.files[Int(photos)], 4)
        XCTAssertEqual(t.comment, "index")
        XCTAssertNil(SpaceTree.fromIndex(idx, folder: "/Nowhere"))
    }

    func sampleDupes() -> DupResults {
        let d = Date(timeIntervalSinceReferenceDate: 800_000_000)
        var files = [
            DupFile(path: "/r/a/photo.jpg", size: 100, allocated: 100, modified: d),
            DupFile(path: "/r/b/photo.jpg", size: 100, allocated: 100, modified: d.addingTimeInterval(86400 * 3)),
            DupFile(path: "/r/x/song.mp3", size: 50, allocated: 50, modified: d),
            DupFile(path: "/r/y/song.mp3", size: 50, allocated: 50, modified: d),
            DupFile(path: "/r/y/song2.mp3", size: 50, allocated: 50, modified: d),
        ]
        files[4].links = 2
        files[1].width = 640; files[1].height = 480; files[0].width = 1280; files[0].height = 960
        let raw = [DupMatcher.Raw(members: [0, 1], percent: [:]), DupMatcher.Raw(members: [2, 3, 4], percent: [:])]
        return DupResults.make(files: files, raw: raw, scanType: .contents, mode: .standard, ignore: DupIgnoreList())
    }

    func testCategoriesRingSafeCleanAndDetails() throws {
        var r = sampleDupes()
        let photos = r.rows(filter: "", regex: false, dupesOnly: false, category: .photos)
        XCTAssertEqual(Set(photos.rows.map(\.file)), [0, 1])
        XCTAssertEqual(r.rows(filter: "", regex: false, dupesOnly: false, category: .audio).rows.count, 3)
        XCTAssertTrue(r.rows(filter: "", regex: false, dupesOnly: false, category: .movies).rows.isEmpty)
        let ring = r.ring()
        XCTAssertEqual(ring.reduce(0) { $0 + $1.fraction }, 1, accuracy: 0.0001)
        XCTAssertEqual(ring.first { $0.0 == .photos }?.bytes, 100)
        let done = r.markSafeOnes()
        XCTAssertEqual(done.count, 2, "the hard-linked copy is left")
        XCTAssertEqual(done.bytes, 150)
        XCTAssertFalse(r.marked.contains(r.groups[0].keep))
        let keptOfPhotos = r.groups[0].keep
        let other = r.groups[0].dupes.first!
        let det = r.details(other, extra: ["camera": "X100"], keptExtra: ["camera": "X100"])
        XCTAssertTrue(det.first { $0.label == "Modified" }?.differs == true)
        XCTAssertTrue(det.first { $0.label == "Dimensions" }?.differs == true)
        XCTAssertTrue(det.first { $0.label == "Name" }?.differs == false)
        XCTAssertTrue(det.first { $0.label == "Camera" }?.differs == false)
        XCTAssertTrue(r.details(keptOfPhotos).allSatisfy { !$0.differs && $0.kept.isEmpty }, "the kept copy's side is empty")
        XCTAssertEqual(DupResults.differenceTitle("location").symbol, "folder")
        // Flawed shots.
        var s = sampleDupes()
        s.files[1].flaw = "noisy"
        XCTAssertTrue(s.categories(of: s.groups[0]).contains(.lessPreferable))
        let lp = s.rows(filter: "", regex: false, dupesOnly: false, category: .lessPreferable)
        XCTAssertTrue(lp.rows.allSatisfy { $0.isKept || s.files[$0.file].flaw != "" })
        XCTAssertEqual(s.markFlawed(), s.groups[0].keep == 1 ? 0 : 1)
    }

    func testZoomStepsAndFlaws() {
        XCTAssertEqual(PreviewZoom.steps.first, 0.1)
        XCTAssertEqual(PreviewZoom.steps.last, 12)
        XCTAssertEqual(PreviewZoom.zoomIn(1), 1.19, accuracy: 0.1)
        XCTAssertEqual(PreviewZoom.zoomOut(0.1), 0.1)
        XCTAssertEqual(PreviewZoom.zoomIn(12), 12)
        XCTAssertEqual(PreviewZoom.fit(CGSize(width: 2000, height: 1000), in: CGSize(width: 500, height: 500)), 0.25, accuracy: 0.001)
        XCTAssertEqual(PreviewZoom.fit(CGSize(width: 100, height: 100), in: CGSize(width: 500, height: 500)), 1)
        // A flat grey picture is neither noisy nor detailed (blurry); random dots are noisy but sharp.
        let flat = [UInt8](repeating: 128, count: 64 * 64)
        XCTAssertEqual(Fingerprint.noise(flat, width: 64, height: 64), 0)
        XCTAssertEqual(Fingerprint.flaw(flat, width: 64, height: 64), "blurry")
        var rng = SystemRandomNumberGenerator()
        let dots = (0..<(64 * 64)).map { _ in UInt8.random(in: 0...255, using: &rng) }
        XCTAssertGreaterThan(Fingerprint.noise(dots, width: 64, height: 64), Fingerprint.noisyAbove)
        let stripes = (0..<(64 * 64)).map { i in UInt8((i / 8) % 2 == 0 ? 20 : 230) }
        XCTAssertEqual(Fingerprint.flaw(stripes, width: 64, height: 64) == "blurry", false, "hard edges are sharp")
    }

    func testDuplicateWatcherIndex() throws {
        var w = DupWatchIndex()
        let a = file("W/a.dat", 5000, byte: 1), b = file("W/b.dat", 5000, byte: 1), c = file("W/c.dat", 5000, byte: 2)
        w.seed(a, size: 5000)
        w.seed(file("W/tiny", 10), size: 10)
        XCTAssertEqual(w.fileCount, 1, "tiny files are ignored")
        let hash: (String) -> String? = { Fingerprint.hash($0, partial: false) }
        XCTAssertNil(w.consider(c, size: 5000, exists: { _ in true }, hash: hash), "same size, other contents")
        let f = try XCTUnwrap(w.consider(b, size: 5000, exists: { _ in true }, hash: hash))
        XCTAssertEqual(f.copyOf, a)
        XCTAssertEqual(w.findings.count, 1)
        XCTAssertEqual(DupWatchIndex.notice(3), "3 new duplicates found")
        w.forget(a)
        XCTAssertTrue(w.findings.isEmpty)
        w.findings = [f]; w.startSession()
        XCTAssertEqual(w.lastSession.count, 1); XCTAssertTrue(w.findings.isEmpty)
        let (back, damaged) = DupWatchIndex.decode(w.encoded())
        XCTAssertFalse(damaged); XCTAssertEqual(back.bySize, w.bySize); XCTAssertEqual(back.lastSession.map(\.path), w.lastSession.map(\.path))
        let (fresh, broke) = DupWatchIndex.decode(Data("{not json".utf8))
        XCTAssertTrue(broke); XCTAssertEqual(fresh, DupWatchIndex())
    }

    func testOverallCheckModelAndPrivacyReset() {
        XCTAssertEqual(OverallCheck.modules(["leftovers", "junk", "nonsense"]), [.junk, .leftovers])
        var t = OverallCheck.Tile(module: .junk)
        XCTAssertEqual(t.summary(), "Waiting")
        t.state = .done; t.items = 3; t.bytes = 2_000_000
        XCTAssertEqual(t.summary(), "3 items · 2 MB")
        var apps = OverallCheck.Tile(module: .apps); apps.state = .done
        XCTAssertEqual(apps.summary(), "Nothing found")
        let log = OverallCheck.log([t, apps], started: Date())
        XCTAssertTrue(log.contains("Junk to clean: 3 items"))
        XCTAssertTrue(OverallCheck.Module.junk.cleanedByRunAll && !OverallCheck.Module.large.cleanedByRunAll)
        XCTAssertEqual(PrivacyReset.arguments(bundleID: "app.x"), ["reset", "All", "app.x"])
        XCTAssertEqual(PrivacyReset.terminalLine(bundleID: "app.x"), "tccutil reset All app.x")
    }
}
