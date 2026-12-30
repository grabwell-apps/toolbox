import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import ToolboxCore

final class RenameEngineTests: XCTestCase {
    func engine(_ f: (inout RenameOptions) -> Void) -> RenameEngine {
        var o = RenameOptions()
        f(&o)
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        return RenameEngine(options: o, locale: Locale(identifier: "en_US_POSIX"), calendar: cal, random: { 0x1234_5678_9abc_def0 })
    }
    func info(_ n: String, folder: Bool = false) -> RenameItemInfo {
        RenameItemInfo(name: n, isFolder: folder, created: Date(timeIntervalSince1970: 1_700_000_000), modified: Date(timeIntervalSince1970: 1_700_000_000))
    }

    func testPlainReplaceIsCaseInsensitiveByDefault() {
        let e = engine { $0.search = "holiday"; $0.replace = "Trip" }
        XCTAssertEqual(e.newName(info("Holiday HOLIDAY.jpg"), index: 0, matchIndex: 0), "Trip Trip.jpg")
        let first = engine { $0.search = "a"; $0.replace = "o"; $0.matchAll = false }
        XCTAssertEqual(first.newName(info("banana.txt"), index: 0, matchIndex: 0), "bonana.txt")
        let cs = engine { $0.search = "a"; $0.replace = "o"; $0.caseSensitive = true }
        XCTAssertEqual(cs.newName(info("AaA.txt"), index: 0, matchIndex: 0), "AoA.txt")
    }

    func testScopeLeavesTheExtensionAlone() {
        let e = engine { $0.search = "txt"; $0.replace = "md" }
        XCTAssertEqual(e.newName(info("txt notes.txt"), index: 0, matchIndex: 0), "md notes.txt")
        let ext = engine { $0.search = "txt"; $0.replace = "md"; $0.scope = .extensionOnly }
        XCTAssertEqual(ext.newName(info("txt notes.txt"), index: 0, matchIndex: 0), "txt notes.md")
        // Folders are renamed whole: a dot isn't an extension.
        XCTAssertEqual(e.newName(info("v1.txt", folder: true), index: 0, matchIndex: 0), "v1.md")
    }

    func testRegexWithGroupsAndCounters() {
        let e = engine { $0.useRegex = true; $0.search = "^IMG_(\\d+)"; $0.replace = "Photo $1 ${start=10,increment=5,padding=3}" }
        XCTAssertEqual(e.newName(info("IMG_0042.jpg"), index: 0, matchIndex: 0), "Photo 0042 010.jpg")
        XCTAssertEqual(e.newName(info("IMG_0043.jpg"), index: 1, matchIndex: 1), "Photo 0043 015.jpg")
        XCTAssertNil(e.searchError)
        XCTAssertNotNil(engine { $0.useRegex = true; $0.search = "(oops" }.searchError)
        XCTAssertEqual(engine { $0.search = "x"; $0.replace = "$$" }.newName(info("x.txt"), index: 0, matchIndex: 0), "$.txt")
    }

    func testDateTokensAndRandomOnlyWhenOn() {
        let e = engine { $0.search = "a"; $0.replace = "$YYYY-$MM-$DD"; $0.dateSource = .modified }
        XCTAssertEqual(e.newName(info("a.txt"), index: 0, matchIndex: 0), "2023-11-14.txt")
        let off = engine { $0.search = "a"; $0.replace = "${ruuidv4}" }
        XCTAssertEqual(off.newName(info("a.txt"), index: 0, matchIndex: 0), "${ruuidv4}.txt")
        let on = engine { $0.search = "a"; $0.replace = "${rstringdigit=4}"; $0.randomValues = true }
        let n = on.newName(info("a.txt"), index: 0, matchIndex: 0)
        XCTAssertEqual(n.count, 8)
        XCTAssertTrue(n.prefix(4).allSatisfy(\.isNumber))
    }

    func testCaseAndTrim() {
        XCTAssertEqual(engine { $0.search = "x"; $0.replace = "x"; $0.textCase = .upper }.newName(info("my file.txt"), index: 0, matchIndex: 0), "MY FILE.txt")
        XCTAssertEqual(engine { $0.textCase = .title; $0.search = "q"; $0.replace = "q" }.applyCase("the lord of the rings"), "The Lord of the Rings")
        XCTAssertEqual(engine { $0.search = "a"; $0.replace = " " }.newName(info("a b.txt"), index: 0, matchIndex: 0), "b.txt")
    }

    func testOtherModes() {
        XCTAssertEqual(engine { $0.mode = .addText; $0.addText = "-final"; $0.addPosition = .after }.newName(info("draft.doc"), index: 0, matchIndex: 0), "draft-final.doc")
        XCTAssertEqual(engine { $0.mode = .format; $0.formatName = "Trip"; $0.formatStyle = .nameAndCounter; $0.formatStart = 1; $0.formatDigits = 3 }
            .newName(info("x.jpg"), index: 4, matchIndex: 4), "Trip 005.jpg")
        XCTAssertEqual(engine { $0.mode = .pattern; $0.patternFrom = "*-*"; $0.patternTo = "%2-%1" }.newName(info("a-b.txt"), index: 0, matchIndex: 0), "b-a.txt")
        XCTAssertEqual(RenameEngine.patternGroups("IMG_*", "IMG_123", caseSensitive: false), ["123"])
        XCTAssertEqual(RenameEngine.patternGroups("??", "ab", caseSensitive: false), ["a", "b"], "each ? is its own part")
    }
}

final class RenamePlanTests: XCTestCase {
    var dir: URL!
    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("toolbox-unittests-rename-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    func touch(_ n: String) { FileManager.default.createFile(atPath: dir.appendingPathComponent(n).path, contents: Data("x".utf8)) }
    func rows(_ names: [String]) -> [RenameRow] {
        RenameListing.list(names.map { dir.appendingPathComponent($0) }, includeSubfolders: false).rows
    }
    func preview(_ r: [RenameRow], _ f: (inout RenameOptions) -> Void) -> RenamePreview {
        var o = RenameOptions(); f(&o)
        return RenamePlanner.preview(rows: r, engine: RenameEngine(options: o), exists: { FileManager.default.fileExists(atPath: $0) })
    }

    func testProblemsAndClashes() {
        ["a.txt", "b.txt", "c.txt"].forEach(touch)
        let r = rows(["a.txt", "b.txt"])
        var p = preview(r) { $0.search = "a"; $0.replace = "c" }
        XCTAssertEqual(p.outcomes[0].newName, "c 2.txt")
        XCTAssertTrue(p.outcomes[0].numbered)
        p = preview(r) { $0.search = "a"; $0.replace = "c"; $0.clash = .skip }
        XCTAssertFalse(p.outcomes[0].willRename)
        p = preview(r) { $0.search = "a"; $0.replace = "x:y" }
        XCTAssertEqual(p.outcomes[0].problem, .forbidden(":"))
        p = preview(r) { $0.search = "a"; $0.replace = String(repeating: "z", count: 300) }
        XCTAssertEqual(p.outcomes[0].problem, .tooLong)
        XCTAssertFalse(p.canApply)
        XCTAssertTrue(RenamePlanner.isProtected(URL(fileURLWithPath: "/Users/someone"), home: "/Users/someone"))
        XCTAssertTrue(RenamePlanner.isProtected(URL(fileURLWithPath: "/Users/someone/Documents"), home: "/Users/someone"))
        XCTAssertFalse(RenamePlanner.isProtected(URL(fileURLWithPath: "/Users/someone/Documents/x"), home: "/Users/someone"))
    }

    func run(_ names: [String], to edited: [String]) -> RenameExecutor.Result {
        let r = rows(names)
        var o = RenameOptions(); o.mode = .text
        let p = RenamePlanner.preview(rows: r, engine: RenameEngine(options: o), editedNames: edited, exists: { FileManager.default.fileExists(atPath: $0) })
        XCTAssertTrue(p.canApply, "\(p.outcomes)")
        return RenameExecutor.apply(rows: r, preview: p, decide: { _ in .stop })
    }
    var listing: Set<String> { Set(try! FileManager.default.contentsOfDirectory(atPath: dir.path)) }

    func testApplySwapsCaseOnlyAndUndo() {
        ["one.txt", "two.txt", "Case.txt"].forEach(touch)
        // Rows are listed in name order: Case.txt, one.txt, two.txt. Swap one ↔ two and change Case's letter case.
        let res = run(["one.txt", "two.txt", "Case.txt"], to: ["case.txt", "two.txt", "one.txt"])
        XCTAssertTrue(res.failures.isEmpty, "\(res.failures)")
        XCTAssertEqual(listing, ["one.txt", "two.txt", "case.txt"])
        XCTAssertEqual(res.batch.entries.count, 3, "temporary hops are collapsed in the record")
        let u = RenameExecutor.undo(res.batch)
        XCTAssertEqual(u.restored, 3, "\(u.failures)")
        XCTAssertEqual(listing, ["one.txt", "two.txt", "Case.txt"])
    }

    func testCycleThroughALetterCaseTwin() {
        ["Case.txt", "two.txt"].forEach(touch)
        try? Data("C".utf8).write(to: dir.appendingPathComponent("Case.txt"))
        let res = run(["Case.txt", "two.txt"], to: ["two.txt", "case.txt"])
        XCTAssertTrue(res.failures.isEmpty, "\(res.failures)")
        XCTAssertEqual(listing, ["two.txt", "case.txt"])
        XCTAssertEqual(try? String(contentsOf: dir.appendingPathComponent("two.txt"), encoding: .utf8), "C")
        let u = RenameExecutor.undo(res.batch)
        XCTAssertTrue(u.failures.isEmpty, "\(u.failures)")
        XCTAssertEqual(listing, ["Case.txt", "two.txt"])
        XCTAssertEqual(try? String(contentsOf: dir.appendingPathComponent("Case.txt"), encoding: .utf8), "C")
    }

    func testUndoSkipsWhatMovedOn() {
        ["a.txt"].forEach(touch)
        let res = run(["a.txt"], to: ["b.txt"])
        try? FileManager.default.removeItem(at: dir.appendingPathComponent("b.txt"))
        let u = RenameExecutor.undo(res.batch)
        XCTAssertEqual(u.restored, 0)
        XCTAssertEqual(u.failures.count, 1)
        XCTAssertFalse(listing.contains { $0.hasSuffix(".renaming") })
    }

    func testHistoryKeepsTwentyAndRecentListMovesToTop() {
        var h = RenameHistory()
        for i in 0..<25 { h.add(RenameBatch(date: Date(), entries: [.init(from: "/a\(i)", to: "/b\(i)")])) }
        XCTAssertEqual(h.batches.count, 20)
        XCTAssertEqual(RenameHistory.read(h.encoded()).batches.count, 20)
        XCTAssertEqual(RecentList.add("b", to: ["a", "b", "c"], limit: 10), ["b", "a", "c"])
        XCTAssertEqual(RecentList.add("d", to: ["a", "b", "c"], limit: 2), ["d", "a"])
        XCTAssertEqual(UniqueName.next("Preset", taken: ["Preset", "Preset (2)"]), "Preset (3)")
    }

    func testPresetFileMerge() throws {
        let a = RenamePreset(name: "A", options: RenameOptions())
        let data = RenamePresetFile.encode([a])
        let back = try RenamePresetFile.decode(data)
        XCTAssertEqual(back.map(\.name), ["A"])
        XCTAssertEqual(RenamePresetFile.merge(back, into: [a]).count, 2)
        XCTAssertThrowsError(try RenamePresetFile.decode(Data("{}".utf8)))
    }
}

final class ImageToolsTests: XCTestCase {
    func testSizing() {
        let s = ImageSettings()
        var p = ImagePreset(name: "Box", fit: .fit, width: 200, height: 200)
        var plan = ImageSizing.plan(sourceW: 400, sourceH: 100, dpi: 72, preset: p, settings: s)
        XCTAssertEqual([plan.width, plan.height], [200, 50])
        p.fit = .fill
        plan = ImageSizing.plan(sourceW: 400, sourceH: 100, dpi: 72, preset: p, settings: s)
        XCTAssertEqual([plan.width, plan.height], [200, 200])
        p.fit = .fit; p.height = 0
        plan = ImageSizing.plan(sourceW: 400, sourceH: 100, dpi: 72, preset: p, settings: s)
        XCTAssertEqual([plan.width, plan.height], [200, 50])
        var shrink = s; shrink.shrinkOnly = true
        p = ImagePreset(name: "Big", fit: .fit, width: 1000, height: 1000)
        XCTAssertTrue(ImageSizing.plan(sourceW: 400, sourceH: 100, dpi: 72, preset: p, settings: shrink).alreadySmaller)
        p = ImagePreset(name: "Half", resize: false, scale: 50)
        plan = ImageSizing.plan(sourceW: 400, sourceH: 100, dpi: 72, preset: p, settings: s)
        XCTAssertEqual([plan.width, plan.height], [200, 50])
        XCTAssertEqual(ImageSizing.icnsSide(300), 256)
        XCTAssertEqual(ImageSizing.snap(74), 75)
    }

    func testNamesAndTemplates() {
        XCTAssertEqual(NameFormat.make("%1 (%2)", original: "cat", sizeName: "Small", chosenW: "854", chosenH: "480", actualW: 854, actualH: 400), "cat (Small)")
        XCTAssertEqual(NameFormat.make("%1_%5x%6", original: "cat", sizeName: "", chosenW: "", chosenH: "", actualW: 10, actualH: 20), "cat_10x20")
        XCTAssertEqual(NameFormat.make("a:b", original: "x", sizeName: "", chosenW: "", chosenH: "", actualW: 0, actualH: 0), "a_b")
        let v = OutputTemplate.Values(input: URL(fileURLWithPath: "/Pics/2024/cat.HEIC"), outExt: "jpg", preset: "Small", home: "/Users/u")
        XCTAssertEqual(OutputTemplate.resolve("{folder}/{name}-{preset}.{outext}", v), "/Pics/2024/cat-Small.jpg")
        XCTAssertEqual(OutputTemplate.resolve("{parent1}", v), "/Pics/2024/2024", "a relative template lands next to the original")
        XCTAssertNotNil(OutputTemplate.problem("{nope}"))
        XCTAssertNil(OutputTemplate.problem("{folder}/{name}.{outext}"))
    }

    func testPresetsAndValidation() {
        let d = ImagePreset.defaults()
        XCTAssertEqual(Array(d.prefix(4).map(\.id)), ["small", "medium", "large", "phone"])
        XCTAssertTrue(d.contains { $0.folder == [L("Rotate left")] && $0.rotation == .left })
        XCTAssertFalse(ImagePreset.defaults(canWrite: { $0 != .webp }).contains { $0.format == .webp })
        var p = ImagePreset(name: " ", width: 10)
        XCTAssertFalse(ImagePreset.problems(p, among: []).isEmpty)
        p.name = "Small"
        XCTAssertFalse(ImagePreset.problems(p, among: d).isEmpty, "a name taken in the same folder")
        let (list, added) = ImagePresetFile.addNew(to: d, after: "medium")
        XCTAssertEqual(list.firstIndex { $0.id == added.id }, 2)
        var t = DropTile(name: "A", presets: [])
        XCTAssertFalse(DropTile.problems(t, among: [t]).isEmpty)
        t.presets = ["small"]
        XCTAssertTrue(DropTile.problems(t, among: [t]).isEmpty)
    }

    func testRealConversionInATemporaryFolder() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("toolbox-unittests-img-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let src = dir.appendingPathComponent("pic.png")
        let ctx = CGContext(data: nil, width: 64, height: 32, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: 64, height: 32))
        let d = CGImageDestinationCreateWithURL(src as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(d, ctx.makeImage()!, nil); CGImageDestinationFinalize(d)

        final class Box: @unchecked Sendable { var urls: [URL] = []; let lock = NSLock() }
        let box = Box()
        let ops = ImageFileOps(trash: { u in box.lock.lock(); box.urls.append(u); box.lock.unlock(); try FileManager.default.removeItem(at: u) })
        let job = ImageJob(preset: ImagePreset(name: "Half", fit: .fit, width: 32, height: 32, format: .jpeg), settings: ImageSettings(), folder: nil, ops: ops)
        let r = ImageProcessor.process(src, job: job)
        XCTAssertEqual(r.status, .done, r.message)
        XCTAssertEqual(r.outputs.first?.lastPathComponent, "pic (Half).jpg")
        let s = CGImageSourceCreateWithURL(r.outputs[0] as CFURL, nil)!
        let props = CGImageSourceCopyPropertiesAtIndex(s, 0, nil) as! [CFString: Any]
        XCTAssertEqual(props[kCGImagePropertyPixelWidth] as? Int, 32)
        XCTAssertEqual(props[kCGImagePropertyPixelHeight] as? Int, 16)
        // Replacing the original: the original goes to the Trash, the result takes its name with the real extension.
        var rs = ImageSettings(); rs.replaceOriginals = true
        let r2 = ImageProcessor.process(src, job: ImageJob(preset: ImagePreset(name: "Same", resize: false, scale: 50), settings: rs, folder: nil, ops: ops))
        XCTAssertEqual(r2.status, .done, r2.message)
        XCTAssertEqual(box.urls.count, 1)
        XCTAssertEqual(r2.outputs.first?.lastPathComponent, "pic.png")
        // Unreadable input is a plain message, not a crash.
        let bad = dir.appendingPathComponent("bad.png")
        try Data("nope".utf8).write(to: bad)
        let r3 = ImageProcessor.process(bad, job: job)
        XCTAssertTrue([.failed, .skipped].contains(r3.status))
        XCTAssertFalse(r3.message.isEmpty)
        XCTAssertEqual(ImageProcessor.pages("1-3,5", count: 10), [1, 2, 3, 5])
    }
}

final class ChecksumTests: XCTestCase {
    func hash(_ s: String, _ a: HashAlgorithm) -> String {
        var h = MultiHasher([a]); h.update(Data(s.utf8)); return Hex.string(h.finish()[a]!)
    }

    func testKnownVectors() {
        XCTAssertEqual(hash("123456789", .crc32), "cbf43926")
        XCTAssertEqual(hash("Wikipedia", .adler32), "11e60398")
        XCTAssertEqual(hash("abc", .md5), "900150983cd24fb0d6963f7d28e17f72")
        XCTAssertEqual(hash("abc", .sha1), "a9993e364706816aba3e25717850c26c9cd0d89d")
        XCTAssertEqual(hash("abc", .sha224), "23097d223405d8228642a477bda255b32aadbce4bda0b3f7e36c9da7")
        XCTAssertEqual(hash("abc", .sha256), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        XCTAssertTrue(hash("abc", .sha512).hasPrefix("ddaf35a193617aba"))
        XCTAssertTrue(HashAlgorithm.md5.isInsecure && !HashAlgorithm.sha256.isInsecure)
        XCTAssertEqual(HashAlgorithm.named("SHA-256"), .sha256)
    }

    func testParsingChecksumFiles() {
        let sha = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        let gnu = ChecksumFile.parse("\(sha) *abc.txt\n\(sha)  dir/other.txt\n", fileName: "x.sha256")
        XCTAssertEqual(gnu.map(\.name), ["abc.txt", "dir/other.txt"])
        XCTAssertEqual(gnu.first?.algorithm, .sha256)
        let bsd = ChecksumFile.parse("SHA256 (abc.txt) = \(sha)")
        XCTAssertEqual(bsd.first?.name, "abc.txt")
        let sfv = ChecksumFile.parse("; comment\nabc.txt 352441C2", fileName: "a.sfv")
        XCTAssertEqual(sfv.first?.algorithm, .crc32)
        XCTAssertEqual(ChecksumFile.parse(sha).first?.name, nil)
        XCTAssertTrue(ChecksumFile.isChecksumFile(URL(fileURLWithPath: "/a/b.SHA256")))
        XCTAssertEqual(ChecksumFile.hashes(in: "see \(sha.uppercased()) here").count, 1)
    }

    func testMatchingAndExport() {
        let d = Hex.data("ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")!
        let m = Hex.data("900150983cd24fb0d6963f7d28e17f72")!
        let rows: [(index: Int, algorithm: HashAlgorithm, digest: Data)] = [(0, .md5, m), (0, .sha256, d)]
        XCTAssertEqual(ChecksumMatching.find(Hex.string(d, upper: true), in: rows)?.algorithm, .sha256)
        XCTAssertNil(ChecksumMatching.find("00", in: rows))
        let exp = [ExpectedHash(name: "abc.txt", algorithm: nil, digest: d)]
        XCTAssertEqual(ChecksumMatching.verdict(algorithm: .sha256, digest: d, relative: "abc.txt", expected: exp), .match)
        XCTAssertEqual(ChecksumMatching.verdict(algorithm: .md5, digest: m, relative: "abc.txt", expected: [ExpectedHash(name: "abc.txt", algorithm: .md5, digest: m)]), .insecureMatch)
        XCTAssertEqual(ChecksumMatching.verdict(algorithm: .sha256, digest: d, relative: "abc.txt", expected: [ExpectedHash(name: "abc.txt", algorithm: nil, digest: Data(repeating: 0, count: 32))]), .mismatch)
        XCTAssertEqual(ChecksumSummary([.match, .insecureMatch, .mismatch]).match, 2)
        var o = ChecksumFile.ExportOptions(); o.banner = false
        let text = ChecksumFile.export([("abc.txt", [.sha256: d])], format: .plain(.sha256), options: o, appName: "App", version: "1")
        XCTAssertTrue(text.lowercased().contains("ba7816bf") && text.contains("abc.txt"))
        XCTAssertFalse(ChecksumFile.canExport([("abc.txt", [.md5: m])], format: .plain(.sha256)))
        XCTAssertEqual(ChecksumMatching.algorithmsFor(clipboard: Hex.string(m)), [.md5])
    }
}

final class TemplatesAndFinderTests: XCTestCase {
    func testTemplates() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("toolbox-unittests-tpl-\(UUID().uuidString)")
        let out = dir.appendingPathComponent("out")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let tpl = dir.appendingPathComponent("tpl")
        try Templates.installExamples(in: tpl)
        try Data().write(to: tpl.appendingPathComponent("2. Report $YYYY.txt"))
        try Data().write(to: tpl.appendingPathComponent(".hidden"))
        var s = TemplateSettings()
        var list = Templates.list(tpl, settings: s)
        XCTAssertTrue(list.first?.isFolder == true, "folders first")
        XCTAssertFalse(list.contains { $0.url.lastPathComponent == ".hidden" })
        XCTAssertTrue(list.contains { $0.title == "Text document" }, "extensions hidden")
        s.hideLeadingDigits = true; s.replaceVariables = true
        var cal = Calendar(identifier: .gregorian); cal.timeZone = .current
        let now = cal.date(from: DateComponents(year: 2027, month: 3, day: 4))!
        list = Templates.list(tpl, settings: s, now: now)
        XCTAssertTrue(list.contains { $0.title == "Report 2027" })
        XCTAssertEqual(Templates.stripNumber("10 - Notes"), "Notes")
        XCTAssertEqual(Templates.stripNumber("2024"), "2024")
        XCTAssertEqual(Templates.stripNumber("3D model"), "3D model")
        XCTAssertEqual(Templates.resolve("$PARENT-$DD", now: now, parent: "Work", user: "u", calendar: cal), "Work-04")
        let txt = list.first { $0.title == "Text document" }!
        let a = try Templates.create(txt, in: out)
        let b = try Templates.create(txt, in: out)
        XCTAssertNotEqual(a, b)
        XCTAssertEqual(b.lastPathComponent, "Text document (1).txt")
        let folder = list.first { $0.isFolder }!
        let f = try Templates.create(folder, in: out, name: "Project")
        XCTAssertTrue(FileManager.default.fileExists(atPath: f.appendingPathComponent("Notes.txt").path))
    }

    func spec() -> FinderMenuSpec {
        var s = FinderMenuSpec()
        s.commands = [
            FinderCommandSpec(id: "rename", title: "Rename…", symbol: "pencil", placement: .submenu),
            FinderCommandSpec(id: "images", title: "Resize and Convert", symbol: "photo", placement: .submenu),
            FinderCommandSpec(id: "checksums", title: "Checksums…", symbol: "number", placement: .submenu),
            FinderCommandSpec(id: "newfile", title: "New File Here", symbol: "doc", placement: .topLevel),
            FinderCommandSpec(id: "copypath", title: "Copy Path", symbol: "doc.on.clipboard", placement: .optionKey),
        ]
        s.presets = [FinderPresetSpec(id: "small", title: "Small", folder: []), FinderPresetSpec(id: "p", title: "To PNG", folder: ["Scale 75 %"])]
        s.templates = [FinderTemplateSpec(index: 0, title: "Text", isFolder: false, path: "/t/Text.txt")]
        s.imageExtensions = ["png", "jpg"]
        return s
    }

    func titles(_ e: [FinderMenuEntry]) -> [String] {
        e.flatMap { x -> [String] in
            switch x {
            case .item(let t, _, _, _): return [t]
            case .submenu(let t, _, let c): return [t] + titles(c)
            case .separator: return []
            }
        }
    }

    func testFinderMenuFitsTheSelection() {
        let s = spec()
        let pics = FinderSelection(kind: .items, items: [.init(path: "/a/x.png", isFolder: false)], target: "/a", targetWritable: true)
        let t = titles(s.entries(for: pics, optionHeld: false))
        XCTAssertTrue(t.contains("Rename…") && t.contains("Small") && t.contains("To PNG") && t.contains("Scale 75 %"))
        XCTAssertFalse(t.contains("New File Here"), "new file needs a folder background or one folder")
        XCTAssertFalse(t.contains("Copy Path"), "Copy Path waits for ⌥")
        XCTAssertTrue(titles(s.entries(for: pics, optionHeld: true)).contains("Copy Path"))
        let docs = FinderSelection(kind: .items, items: [.init(path: "/a/x.txt", isFolder: false)], target: "/a", targetWritable: true)
        XCTAssertFalse(titles(s.entries(for: docs, optionHeld: false)).contains("Small"), "picture presets only for pictures")
        let bg = FinderSelection(kind: .background, items: [], target: "/a", targetWritable: true)
        let b = s.entries(for: bg, optionHeld: false)
        XCTAssertTrue(titles(b).contains("Text"))
        if case .submenu(let title, _, _) = b.first { XCTAssertEqual(title, "New File Here", "top-level items come first") } else { XCTFail("\(b)") }
        var off = s; off.enabled = false
        XCTAssertTrue(off.entries(for: pics, optionHeld: false).isEmpty)
        XCTAssertEqual(FinderMenuSpec.read(s.encoded()), s)
    }

    func testHandoff() {
        let h = FinderHandoff(action: "rename", target: "/a", paths: ["/a/one\ntwo.txt", "/a/b.txt"])
        XCTAssertEqual(FinderHandoff.decode(h.encoded()), h)
        XCTAssertTrue(FinderHandoff.isValidName(UUID().uuidString))
        XCTAssertFalse(FinderHandoff.isValidName("../x"))
    }
}

final class FileToolsCLITests: XCTestCase {
    func testResizeOptions() throws {
        let s = ImageSettings()
        let r = try FileToolsCLI.parseResize(["a.png", "--width", "100", "--fit", "bars", "--quality", "70", "--to", "/out"], saved: s)
        XCTAssertEqual(r.preset.width, 100)
        XCTAssertEqual(r.preset.fit, .letterbox)
        XCTAssertEqual(r.settings.qualities[ImageFormat.jpeg.rawValue], 70)
        XCTAssertEqual(r.folder, "/out")
        XCTAssertEqual(r.inputs, ["a.png"])
        XCTAssertEqual(try FileToolsCLI.parseResize(["--preset", "Large"], saved: s).preset.id, "large")
        XCTAssertEqual(try FileToolsCLI.parseResize(["--preset", "0"], saved: s).preset.id, "small")
        XCTAssertThrowsError(try FileToolsCLI.parseResize(["--preset", "99"], saved: s))
        XCTAssertThrowsError(try FileToolsCLI.parseResize(["--width", "huge"], saved: s))
        XCTAssertThrowsError(try FileToolsCLI.parseResize(["--bogus"], saved: s))
        XCTAssertEqual(s, ImageSettings(), "the saved settings are never changed")
    }

    func testExpand() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("toolbox-unittests-cli-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        for n in ["b10.png", "b2.png", "c.txt"] { FileManager.default.createFile(atPath: dir.appendingPathComponent(n).path, contents: nil) }
        let (paths, unmatched) = FileToolsCLI.expand(["*.png", "b2.png", "*.gif"], cwd: dir.path)
        XCTAssertEqual(paths.map(\.lastPathComponent), ["b2.png", "b10.png"])
        XCTAssertEqual(unmatched, ["*.gif"])
        XCTAssertEqual(FileToolsCLI.listFile("# list\n/a.png\n\n /b.png \n"), ["/a.png", "/b.png"])
    }
}
