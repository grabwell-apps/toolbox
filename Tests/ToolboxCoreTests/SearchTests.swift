import Foundation
import XCTest
@testable import ToolboxCore

/// File Search. Everything here runs on hand-built indexes or small generated folders in a temp folder: never the
/// real disk, the home folder or `/`.
/// Names matching a search, sorted.
func quickFind(_ q: String, _ idx: FileIndex = SearchQueryTests.sample(), match: MatchOptions = MatchOptions(), syntax: SyntaxOptions = SyntaxOptions(),
               env: SearchEnvironment? = nil) -> [String] {
    var e = env ?? { var x = SearchEnvironment(); x.now = SearchQueryTests.now; x.calendar = SearchQueryTests.calendar; return x }()
    e.syntax = syntax
    let p = QueryParser.parse(q, options: match, syntax: syntax, macros: e.macros)
    let run = QueryRun(p, index: idx, env: e)
    return idx.read { (run.run() ?? []).map { idx.name($0) } }.sorted()
}

final class SearchQueryTests: XCTestCase {
    static let utc = TimeZone(identifier: "UTC")!
    static var calendar: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = utc; c.firstWeekday = 2; return c }
    static func day(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 12) -> Date {
        calendar.date(from: DateComponents(year: y, month: m, day: d, hour: h))!
    }
    static let now = day(2024, 6, 15)

    /// /T
    ///   Docs/ Report 2024.pdf (2 MB, Mar 2024), report-draft.docx (40 kB, today), Café menu.txt (1 kB), README (500 B)
    ///   Photos/ IMG_0001.JPG (3 MB), IMG_0002.jpg (4 MB), Holiday/ beach.png (1.5 MB), .hidden.png (10 B, hidden)
    ///   Empty/
    ///   Spider-Man.mkv (700 MB)
    static func sample() -> FileIndex {
        let idx = FileIndex()
        idx.write {
            let r = idx.addRoot(path: "/T", kind: .folder)
            func item(_ n: String, _ size: Int64, _ d: Date, in f: UInt32, flags: FileIndex.Flags = []) {
                idx.add(.init(name: n, isFolder: false, size: size, modified: FileIndex.stamp(d), created: FileIndex.stamp(d), flags: flags), to: f)
            }
            let docs = idx.add(.init(name: "Docs", isFolder: true, modified: FileIndex.stamp(day(2024, 1, 1))), to: r)
            item("Report 2024.pdf", 2_000_000, day(2024, 3, 1), in: docs)
            item("report-draft.docx", 40_000, now.addingTimeInterval(-3600), in: docs)
            item("Café menu.txt", 1_000, day(2023, 12, 24), in: docs)
            item("README", 500, day(2022, 5, 5), in: docs)
            let photos = idx.add(.init(name: "Photos", isFolder: true), to: r)
            item("IMG_0001.JPG", 3_000_000, day(2024, 6, 10), in: photos)
            item("IMG_0002.jpg", 4_000_000, day(2024, 6, 14), in: photos)
            let holiday = idx.add(.init(name: "Holiday", isFolder: true), to: photos)
            item("beach.png", 1_500_000, day(2023, 8, 1), in: holiday)
            item(".hidden.png", 10, day(2023, 8, 1), in: holiday, flags: [.hidden])
            idx.add(.init(name: "Empty", isFolder: true), to: r)
            item("Spider-Man.mkv", 700_000_000, day(2021, 1, 1), in: r)
        }
        return idx
    }

    func env() -> SearchEnvironment {
        var e = SearchEnvironment()
        e.now = Self.now
        e.calendar = Self.calendar
        return e
    }

    func find(_ q: String, _ idx: FileIndex = sample(), match: MatchOptions = MatchOptions(), syntax: SyntaxOptions = SyntaxOptions(),
              env custom: SearchEnvironment? = nil) -> [String] {
        quickFind(q, idx, match: match, syntax: syntax, env: custom ?? env())
    }

    // MARK: Operators

    func testPartialMatchAndAnd() {
        XCTAssertEqual(find("report"), ["Report 2024.pdf", "report-draft.docx"])
        XCTAssertEqual(find("rep 2024"), ["Report 2024.pdf"])
        XCTAssertEqual(find("  "), find(""))
    }

    func testEmptySearchShowsEverythingButRoots() {
        // Roots show in an empty search (like volumes do), never in other searches.
        XCTAssertEqual(find("").count, 14)
        XCTAssertFalse(find("t").contains("/T"))
    }

    func testOrNotAndGroups() {
        XCTAssertEqual(find("pdf | docx"), ["Report 2024.pdf", "report-draft.docx"])
        XCTAssertEqual(find("pdf|docx"), find("pdf | docx"))
        XCTAssertEqual(find("report !draft"), ["Report 2024.pdf"])
        XCTAssertEqual(find("img <0001 | 0002>"), ["IMG_0001.JPG", "IMG_0002.jpg"])
        XCTAssertEqual(find("!\"report\" docx"), [])
    }

    func testPrecedenceOrBeforeAndByDefault() {
        // a b|c = a AND (b OR c)
        XCTAssertEqual(find("report pdf|txt"), ["Report 2024.pdf"])
        var s = SyntaxOptions(); s.andBeforeOr = true
        // (report AND pdf) OR txt
        XCTAssertEqual(find("report pdf|txt", syntax: s), ["Café menu.txt", "Report 2024.pdf"])
    }

    func testRoundBracketsAndWordOperatorsAreOptions() {
        XCTAssertEqual(find("(img)"), [])
        var s = SyntaxOptions(); s.roundBrackets = true; s.wordOperators = true
        XCTAssertEqual(find("(0001 OR 0002) AND img", syntax: s), ["IMG_0001.JPG", "IMG_0002.jpg"])
        XCTAssertEqual(find("report NOT draft", syntax: s), ["Report 2024.pdf"])
    }

    func testQuotesAndCharacterCodes() {
        XCTAssertEqual(find("\"report 2024\""), ["Report 2024.pdf"])
        XCTAssertEqual(find("report&sp:2024"), ["Report 2024.pdf"])
        XCTAssertEqual(find("spider&#45:man"), ["Spider-Man.mkv"])
        // A quoted word with a colon is a name, never a function.
        XCTAssertEqual(find("\"size:\""), [])
    }

    // MARK: Match options

    func testCaseDiacriticsAndWholeWords() {
        var m = MatchOptions(); m.matchCase = true
        XCTAssertEqual(find("Report", match: m), ["Report 2024.pdf"])
        XCTAssertEqual(find("case:jpg"), ["IMG_0002.jpg"])
        XCTAssertEqual(find("cafe"), ["Café menu.txt"])
        XCTAssertEqual(find("diacritics:cafe"), [])
        XCTAssertEqual(find("ww:menu"), ["Café menu.txt"])
        XCTAssertEqual(find("ww:men"), [])
        XCTAssertEqual(find("case:<jpg|JPG>"), ["IMG_0001.JPG", "IMG_0002.jpg"])
    }

    func testIgnorePunctuationAndPrefix() {
        XCTAssertEqual(find("spiderman"), [])
        XCTAssertEqual(find("ignorepunc:spiderman"), ["Spider-Man.mkv"])
        XCTAssertEqual(find("startwith:img"), ["IMG_0001.JPG", "IMG_0002.jpg"])
        XCTAssertEqual(find("endwith:.jpg"), ["IMG_0001.JPG", "IMG_0002.jpg"])
    }

    func testWildcards() {
        XCTAssertEqual(find("*.png"), [".hidden.png", "beach.png"])
        XCTAssertEqual(find("IMG_000?.*"), ["IMG_0001.JPG", "IMG_0002.jpg"])
        XCTAssertEqual(find("*."), ["Docs", "Empty", "Holiday", "Photos", "README"])
        var s = SyntaxOptions(); s.wildcardsWholeName = false
        XCTAssertEqual(find("draft*", syntax: s), ["report-draft.docx"])
        XCTAssertEqual(find("draft*"), [])
    }

    func testPathSearchAndFolderLimit() {
        XCTAssertEqual(find("photos/ png"), [".hidden.png", "beach.png"])
        XCTAssertEqual(find("/T/Photos/Holiday/"), [".hidden.png", "beach.png"])
        XCTAssertEqual(find("holiday/ beach"), ["beach.png"])
        XCTAssertEqual(find("path:holiday"), [".hidden.png", "Holiday", "beach.png"])
        XCTAssertEqual(find("nopath:holiday"), ["Holiday"])
    }

    func testRegex() {
        var m = MatchOptions(); m.regex = true
        XCTAssertEqual(find("^IMG_\\d{4}\\.jpg$", match: m), ["IMG_0001.JPG", "IMG_0002.jpg"])
        XCTAssertEqual(find("regex:^r"), ["README", "Report 2024.pdf", "report-draft.docx"])
        let bad = QueryParser.parse("regex:[a", options: MatchOptions(), syntax: SyntaxOptions())
        XCTAssertFalse(bad.warnings.isEmpty)
    }

    // MARK: Functions

    func testSizes() {
        XCTAssertEqual(find("size:>3mb"), ["IMG_0002.jpg", "Photos", "Spider-Man.mkv"])
        XCTAssertEqual(find("size:1kb..50kb"), ["Café menu.txt", "report-draft.docx"])
        XCTAssertEqual(find("file: size:<=1kb"), [".hidden.png", "Café menu.txt", "README"])
        XCTAssertEqual(find("size:gigantic"), ["Spider-Man.mkv"])
        XCTAssertEqual(find("file: size:large"), ["IMG_0001.JPG", "IMG_0002.jpg", "Report 2024.pdf", "beach.png"])
        XCTAssertEqual(ValueParser.size("1.5mb", metric: true), 1_500_000)
        XCTAssertEqual(ValueParser.size("2KiB", metric: true), 2048)
        XCTAssertEqual(ValueParser.size("1kb", metric: false), 1024)
    }

    func testFolderSizesAddUp() {
        let idx = Self.sample()
        idx.read {
            let photos = idx.find("/T/Photos")!
            XCTAssertEqual(idx.sizeOf(photos), 3_000_000 + 4_000_000 + 1_500_000 + 10)
            XCTAssertEqual(idx.sizeOf(idx.find("/T")!), 2_041_500 + 8_500_010 + 700_000_000)
        }
        idx.write { _ = idx.remove(idx.find("/T/Photos/Holiday")!) }
        idx.read { XCTAssertEqual(idx.sizeOf(idx.find("/T/Photos")!), 7_000_000) }
        XCTAssertEqual(find("folder: size:>5mb", idx), ["Photos"])
    }

    func testDates() {
        XCTAssertEqual(find("dm:today"), ["report-draft.docx"])
        XCTAssertEqual(find("file: dm:2024"), ["IMG_0001.JPG", "IMG_0002.jpg", "Report 2024.pdf", "report-draft.docx"])
        XCTAssertEqual(find("dm:<2022"), ["Spider-Man.mkv"])
        XCTAssertEqual(find("dm:pastweek"), ["IMG_0001.JPG", "IMG_0002.jpg", "report-draft.docx"])
        XCTAssertEqual(find("dm:2023-12-24"), ["Café menu.txt"])
        XCTAssertEqual(find("dm:2023-08..2023-12"), [".hidden.png", "Café menu.txt", "beach.png"])
        XCTAssertEqual(find("dmmonth:6"), ["IMG_0001.JPG", "IMG_0002.jpg", "report-draft.docx"])
    }

    func testNameFunctionsAndTree() {
        XCTAssertEqual(find("ext:jpg;png"), [".hidden.png", "IMG_0001.JPG", "IMG_0002.jpg", "beach.png"])
        XCTAssertEqual(find("parent:/T/Docs ext:pdf"), ["Report 2024.pdf"])
        XCTAssertEqual(find("ancestor:/T/Photos ext:png"), [".hidden.png", "beach.png"])
        XCTAssertEqual(find("len:15"), ["Report 2024.pdf"])
        XCTAssertEqual(find("empty:"), ["Empty"])
        XCTAssertEqual(find("childcount:4"), ["Docs"])
        XCTAssertEqual(find("depth:3"), [".hidden.png", "beach.png"])
        XCTAssertEqual(find("name:=readme"), ["README"])
        XCTAssertEqual(find("name:read"), ["README"])
        XCTAssertEqual(find("stem:readme"), ["README"])
        XCTAssertEqual(find("hidden:"), [".hidden.png"])
        XCTAssertEqual(find("folder: !empty:"), ["Docs", "Holiday", "Photos"])
    }

    func testMacrosAndFilters() {
        XCTAssertEqual(find("pic:"), [".hidden.png", "IMG_0001.JPG", "IMG_0002.jpg", "beach.png"])
        XCTAssertEqual(find("video:"), ["Spider-Man.mkv"])
        XCTAssertEqual(find("doc: report"), ["Report 2024.pdf", "report-draft.docx"])
        var e = env(); e.macros = ["mine": "ext:docx|ext:txt"]
        XCTAssertEqual(find("mine:", env: e), ["Café menu.txt", "report-draft.docx"])
        let lib = SearchLibrary()
        XCTAssertEqual(lib.combined("img", filter: "pic"), "<img> <pic:>")
        XCTAssertEqual(lib.combined("", filter: "pic"), "pic:")
        XCTAssertEqual(lib.combined("x", filter: "everything"), "x")
        XCTAssertEqual(find(lib.combined("1", filter: "pic")), ["IMG_0001.JPG"])
    }

    func testViewDirectivesAndResultModifiers() {
        let p = QueryParser.parse("sort:size-descending columns:name;size view:thumbnails nohighlight: report", options: MatchOptions(), syntax: SyntaxOptions())
        XCTAssertEqual(p.view.sort, "size")
        XCTAssertEqual(p.view.descending, true)
        XCTAssertEqual(p.view.columns, ["name", "size"])
        XCTAssertTrue(p.noHighlight)
        XCTAssertEqual(p.highlights, ["report"])
        XCTAssertEqual(find("sort:size report"), ["Report 2024.pdf", "report-draft.docx"])
    }

    func testVolumesAndOmissions() {
        var e = env()
        e.omittedPaths = ["/T/Spider-Man.mkv"]
        XCTAssertEqual(find("size:>100mb", env: e), [])
        XCTAssertEqual(find("noomissions: size:>100mb", env: e), ["Spider-Man.mkv"])
        e.omittedPaths = []; e.omittedPatterns = ["*.png"]
        XCTAssertEqual(find("ext:png", env: e), [])
        e.omissionsOn = false
        XCTAssertEqual(find("ext:png", env: e), [".hidden.png", "beach.png"])
    }

    func testFolderScopeAndWithin() {
        var e = env(); e.folder = ("/T/Photos", false)
        XCTAssertEqual(find("", env: e), ["Holiday", "IMG_0001.JPG", "IMG_0002.jpg"])
        e.folder = ("/T/Photos", true)
        XCTAssertEqual(find("png", env: e), [".hidden.png", "beach.png"])
    }

    func testSoundsLikeAndChecks() {
        XCTAssertEqual(SoundsLike.soundex("Robert"), "R163")
        XCTAssertEqual(SoundsLike.soundex("Rupert"), "R163")
        XCTAssertEqual(find("soundex:Ripport"), ["Report 2024.pdf", "report-draft.docx"])
        XCTAssertEqual(SoundsLike.pinyin("北京").initials, "bj")
    }

    // MARK: Sorting

    func testSortingFoldersFirstAndKeys() {
        let idx = Self.sample()
        var items: [UInt32] = idx.read { (0..<idx.count).map(UInt32.init).filter { !idx.flagSet($0).contains(.root) } }
        _ = ResultSorter.sort(&items, index: idx, spec: SortSpec(column: "size", ascending: false), foldersFirst: false)
        XCTAssertEqual(idx.read { idx.name(items[0]) }, "Spider-Man.mkv")
        _ = ResultSorter.sort(&items, index: idx, spec: SortSpec(column: "name", ascending: true), foldersFirst: true)
        let names = idx.read { items.map { idx.name($0) } }
        XCTAssertEqual(Array(names.prefix(4)), ["Docs", "Empty", "Holiday", "Photos"])
        XCTAssertEqual(names[4], ".hidden.png")
        _ = ResultSorter.sort(&items, index: idx, spec: SortSpec(column: "dm", ascending: false), foldersFirst: false)
        XCTAssertEqual(idx.read { idx.name(items[0]) }, "report-draft.docx")
    }

    func testSizeText() {
        XCTAssertEqual(SizeText.format(1_500_000), "1.5 MB")
        XCTAssertEqual(SizeText.format(2048, style: .binary), "2 KiB")
        XCTAssertEqual(SizeText.format(2048, style: .jedec), "2 KB")
        XCTAssertEqual(SizeText.format(1234, unit: .bytes), "1,234 bytes")
    }

    // MARK: Index structure

    func testSaveLoadAndDamage() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gw-search-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("index.gwsindex")
        let idx = Self.sample()
        try idx.save(to: url)
        try idx.save(to: url)
        XCTAssertTrue(FileManager.default.fileExists(atPath: FileIndex.backupURL(for: url).path))
        let (back, _) = try FileIndex.load(from: url)
        XCTAssertEqual(back.liveCount, idx.liveCount)
        XCTAssertEqual(find("report", back), find("report", idx))
        XCTAssertEqual(back.read { back.sizeOf(back.find("/T/Photos")!) }, 8_500_010)
        // Damage one byte in the middle: load says damaged, never crashes.
        var data = try Data(contentsOf: url)
        data[data.count / 2] ^= 0xFF
        try data.write(to: url)
        XCTAssertThrowsError(try FileIndex.load(from: url)) { e in
            guard case FileIndex.LoadError.damaged = e else { return XCTFail("\(e)") }
        }
        try Data("nonsense".utf8).write(to: url)
        XCTAssertThrowsError(try FileIndex.load(from: url))
        XCTAssertThrowsError(try FileIndex.load(from: dir.appendingPathComponent("none"))) { e in XCTAssertEqual(e as? FileIndex.LoadError, .missing) }
    }

    func testCompactionKeepsTheTree() {
        let idx = Self.sample()
        idx.write { _ = idx.remove(idx.find("/T/Docs")!); idx.compact() }
        XCTAssertEqual(idx.liveCount, idx.count)
        XCTAssertEqual(find("png", idx), [".hidden.png", "beach.png"])
        XCTAssertEqual(find("report", idx), [])
        idx.read { XCTAssertEqual(idx.path(idx.find("/T/Photos/Holiday/beach.png")!), "/T/Photos/Holiday/beach.png") }
    }

    func testFoldIsCaseAndAccentInsensitive() {
        XCTAssertEqual(FileIndex.fold("Café"), FileIndex.fold("CAFE"))
        XCTAssertEqual(FileIndex.fold("ﬁle"), FileIndex.fold("ﬁle"))
        XCTAssertTrue(FileIndex.bytesPerItem["base"]! < 64)
        XCTAssertLessThan(IndexPlan.bytesPerMillion(IndexSettings()), 100_000_000)
    }

    func testIndexPlanSources() {
        let root = VolumeInfo(path: "/", name: "Mac", uuid: "A", isInternal: true, isRemovable: false, isLocal: true, isRoot: true, format: "apfs")
        let usb = VolumeInfo(path: "/Volumes/USB", name: "USB", uuid: "B", isInternal: false, isRemovable: true, isLocal: true, isRoot: false, format: "exfat")
        let nas = VolumeInfo(path: "/Volumes/NAS", name: "NAS", uuid: "", isInternal: false, isRemovable: false, isLocal: false, isRoot: false, format: "smbfs")
        var s = IndexSettings()
        var srcs = IndexPlan.sources(s, volumes: [root, usb, nas])
        XCTAssertEqual(srcs.map(\.path), ["/", "/Volumes/USB"])
        s.autoIncludeNetwork = true
        s.volumes["B"] = VolumeChoice(include: false)
        s.folders = [FolderSource(path: "/Users/someone/Documents"), FolderSource(path: "/Volumes/Other", display: "Backup")]
        srcs = IndexPlan.sources(s, volumes: [root, usb, nas])
        XCTAssertEqual(srcs.map(\.path), ["/", "/Volumes/NAS", "/Volumes/Other"])
        XCTAssertFalse(srcs[1].watch)
        XCTAssertEqual(srcs[1].schedule.kind, .daily)
        XCTAssertEqual(s.indexFileName(host: "Mac mini", user: "x"), "index.gwsindex")
        s.perComputerName = true
        XCTAssertEqual(s.indexFileName(host: "Mac mini", user: "x"), "index-Mac-mini-x.gwsindex")
    }

    func testRescanSchedule() {
        let cal = Self.calendar
        let daily = RescanSchedule(kind: .daily, minutes: 60, at: 180)
        let last = Self.day(2024, 6, 14, 2)
        XCTAssertTrue(daily.isDue(lastScan: last, now: Self.day(2024, 6, 15, 4), calendar: cal))
        XCTAssertFalse(daily.isDue(lastScan: Self.day(2024, 6, 15, 3), now: Self.day(2024, 6, 15, 4), calendar: cal))
        let hourly = RescanSchedule(kind: .interval, minutes: 60)
        XCTAssertTrue(hourly.isDue(lastScan: Self.now.addingTimeInterval(-3700), now: Self.now, calendar: cal))
        XCTAssertFalse(RescanSchedule(kind: .never).isDue(lastScan: nil, now: Self.now, calendar: cal))
    }
}

final class SearchModelTests: XCTestCase {
    func testHistoryAndCompletion() {
        var h = SearchHistory()
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        h.add("report", now: t0)
        h.add("receipts 2024", now: t0.addingTimeInterval(10))
        h.add("report", now: t0.addingTimeInterval(20))
        XCTAssertEqual(h.entries.first { $0.text == "report" }?.count, 2)
        XCTAssertEqual(h.suggestions("re"), ["report", "receipts 2024"])
        XCTAssertEqual(h.completion("rec"), "receipts 2024")
        XCTAssertNil(h.completion("report"))
        h.prune(days: 1, now: t0.addingTimeInterval(86400 + 15))
        XCTAssertEqual(h.entries.map(\.text), ["report"])
    }

    func testRunHistory() {
        var r = RunHistory()
        r.opened("/a/x.txt"); r.opened("/a/x.txt"); r.opened("/a/y.txt")
        XCTAssertEqual(r.records["/a/x.txt"]?.count, 2)
        XCTAssertEqual(r.mostRun(["/a/y.txt", "/a/x.txt"]), 1)
        r.set("/a/y.txt", count: 9)
        XCTAssertEqual(r.mostRun(["/a/y.txt", "/a/x.txt"]), 0)
        r.renamed("/a", to: "/b")
        XCTAssertEqual(r.records["/b/y.txt"]?.count, 9)
        r.set("/b/y.txt", count: 0)
        XCTAssertNil(r.records["/b/y.txt"])
    }

    func testOmissionsCSVRoundTrip() {
        var o = Omissions()
        o.add("/T/a, b.txt"); o.patterns = ["*.tmp"]
        let back = Omissions.importCSV(o.exportCSV())
        XCTAssertEqual(back, o)
    }

    func testJournalPairsMovesAndRenames() {
        var j = ChangeJournal(max: 3)
        j.addPaired(created: [("/b/x.txt", false, 5), ("/a/y.txt", false, 7), ("/a/new", true, 0)],
                    deleted: [("/a/x.txt", false, 5), ("/a/z.txt", false, 7)])
        XCTAssertEqual(j.entries.map(\.action), [.moved, .renamed, .created])
        XCTAssertEqual(j.entries[0].newPath, "/b/x.txt")
        j.add(.deleted, path: "/q")
        XCTAssertEqual(j.entries.count, 3)
        XCTAssertEqual(j.filtered("y.txt").count, 1)
    }

    func testUndoLog() {
        var log = UndoLog()
        let a = FileOperation(kind: .rename, pairs: [.init(from: "/x/a", to: "/x/b")])
        let b = FileOperation(kind: .copy, pairs: [.init(from: "/x/b", to: "/y/b")])
        log.record(a); log.record(b)
        XCTAssertEqual(log.stepsToUndo(through: a.id).map(\.id), [b.id, a.id])
        XCTAssertEqual(a.undoMoves, [.init(from: "/x/b", to: "/x/a")])
        XCTAssertEqual(b.undoTrash, ["/y/b"])
        XCTAssertTrue(b.undoMoves.isEmpty)
        log.markUndone(b)
        XCTAssertTrue(log.canRedo)
        log.record(FileOperation(kind: .newFolder))
        XCTAssertFalse(log.canRedo)
    }

    func testQuestionsBeforeActing() {
        XCTAssertFalse(ResultAction.needsOpenConfirmation(count: 10, threshold: 10))
        XCTAssertTrue(ResultAction.needsOpenConfirmation(count: 11, threshold: 10))
        XCTAssertFalse(ResultAction.needsOpenConfirmation(count: 500, threshold: 0))
        XCTAssertEqual(ResultAction.deleteQuestion([("a.txt", false)]), .oneFile("a.txt"))
        XCTAssertEqual(ResultAction.deleteQuestion([("Stuff", true)]), .oneFolder("Stuff"))
        XCTAssertEqual(ResultAction.deleteQuestion([("a", false), ("b", true)]), .many(2))
        XCTAssertNotEqual(ResultAction.DeleteQuestion.oneFile("a").id, ResultAction.DeleteQuestion.many(2).id)
        XCTAssertTrue(ResultAction.pasteNeedsConfirmation(folders: 2))
        XCTAssertFalse(ResultAction.pasteNeedsConfirmation(folders: 1))
        XCTAssertEqual(ResultAction.keepBothName("a.txt") { ["a 2.txt"].contains($0) }, "a 3.txt")
        XCTAssertEqual(ResultAction.renameSelection("photo.final.jpg", isFolder: false, stemOnly: true), NSRange(location: 0, length: 11))
        XCTAssertEqual(ResultAction.renameSelection("Folder.app", isFolder: true, stemOnly: true).length, 10)
        XCTAssertEqual(ResultAction.renameSelection(".zshrc", isFolder: false, stemOnly: true).length, 6)
        XCTAssertEqual(ResultAction.pathText(["/a b", "/c"], quoted: true), "\"/a b\"\n\"/c\"")
        XCTAssertNotNil(ResultAction.renameProblem("a/b"))
        XCTAssertNil(ResultAction.renameProblem(".hidden"))
    }

    func testAdvancedSearchBuildsAWorkingQuery() {
        var a = AdvancedSearch()
        a.allWords = "report 2024"; a.noneWords = "draft"; a.extensions = ".pdf, docx"; a.sizeMin = "1mb"
        XCTAssertEqual(a.query, "report 2024 !draft ext:pdf;docx size:>=1mb")
                XCTAssertEqual(quickFind(a.query), ["Report 2024.pdf"])
        var b = AdvancedSearch()
        b.nameList = "README; beach.png"; b.folder = "/T/Docs"
        XCTAssertEqual(quickFind(b.query), ["README"])
        b.folder = ""; b.matchCase = true
        XCTAssertEqual(quickFind(b.query), ["README", "beach.png"])
    }

    func testNavigationAndSession() {
        var n = SearchNavigation()
        n.moved(from: "", to: "a"); n.moved(from: "a", to: "ab")
        XCTAssertEqual(n.goBack(current: "ab"), "a")
        XCTAssertEqual(n.goBack(current: "a"), "")
        XCTAssertEqual(n.goForward(current: ""), "a")
        var s = SearchSession()
        s.closedTab(SearchTabState(text: "x"))
        XCTAssertEqual(s.reopen()?.text, "x")
        XCTAssertNil(s.reopen())
        var h = HomeSearch(); h.text = nil; h.view = .large
        let t = SearchTabState.home(h, last: SearchTabState(text: "last"))
        XCTAssertEqual(t.text, "last"); XCTAssertEqual(t.view, .large); XCTAssertEqual(t.filter, "everything")
    }

    func testTitleFormatHighlightAndJump() {
        XCTAssertEqual(TextFormat.render("%search% – %app%", ["search": "report", "app": "Toolbox"]), "report – Toolbox")
        XCTAssertEqual(TextFormat.render("%search% – %app%", ["search": "", "app": "Toolbox"]), "Toolbox")
        XCTAssertEqual(Highlighter.ranges(in: "Report report", terms: ["rep"]), [NSRange(location: 0, length: 3), NSRange(location: 7, length: 3)])
        XCTAssertEqual(Highlighter.ranges(in: "Café", terms: ["cafe"]), [NSRange(location: 0, length: 4)])
        var j = TypeToJump()
        let t0 = Date()
        XCTAssertEqual(j.type("r", now: t0), "r")
        XCTAssertEqual(j.type("e", now: t0.addingTimeInterval(0.5)), "re")
        XCTAssertEqual(j.type("x", now: t0.addingTimeInterval(2)), "x")
        XCTAssertEqual(TypeToJump.find("re", in: ["a", "Report", "readme"], start: 2), 2)
        XCTAssertEqual(TypeToJump.find("re", in: ["a", "Report", "readme"], start: 0), 1)
    }

    func testLibraryFileRoundTripAndMacros() throws {
        var lib = SearchLibrary()
        lib.bookmarks = [SearchBookmark(name: "Big", search: "size:>1gb")]
        lib.bookmarks[0].macro = "big"
        lib.filters.append(SearchFilter(name: "Swift", search: "ext:swift", macro: "sw"))
        let back = try SearchLibrary.decode(lib.encoded())
        XCTAssertEqual(back, lib)
        XCTAssertEqual(back.allMacros["big"], "size:>1gb")
        XCTAssertEqual(back.allMacros["sw"], "ext:swift")
        XCTAssertNil(back.allMacros["pic"])
        XCTAssertThrowsError(try SearchLibrary.decode(Data("{}".utf8)))
    }

    func testSettingsDecodeFromOlderShape() throws {
        // Missing keys come from defaults through the store's merge; a full value round-trips.
        let s = SearchSettings()
        let data = try JSONEncoder().encode(s)
        XCTAssertEqual(try JSONDecoder().decode(SearchSettings.self, from: data), s)
        XCTAssertFalse(s.historyOn)
        XCTAssertEqual(s.openManyThreshold, 10)
        XCTAssertTrue(s.confirmPermanentDelete)
    }

    func testMemoryTips() {
        var s = IndexSettings(); s.dateAccessed = true
        XCTAssertTrue(MemoryGuidance.tips(s, items: 1).contains { $0.contains("accessed") })
    }
}

final class FileListTests: XCTestCase {
    func testEFURoundTripAndWindowsPaths() {
        let d = Date(timeIntervalSince1970: 1_700_000_000)
        let entries = [FileListEntry(path: "/Disc/Music", isFolder: true),
                       FileListEntry(path: "/Disc/Music/a, \"b\".mp3", size: 1234, modified: d, created: d),
                       FileListEntry(path: "/Disc/.secret", size: 1, hidden: true)]
        let data = FileList.write(entries, format: .efu)
        let back = FileList.parse(String(decoding: data, as: UTF8.self), format: .efu)
        XCTAssertEqual(back.map(\.path), entries.map(\.path))
        XCTAssertEqual(back[1].size, 1234)
        XCTAssertEqual(back[1].modified!.timeIntervalSince1970, d.timeIntervalSince1970, accuracy: 0.001)
        XCTAssertTrue(back[0].isFolder); XCTAssertTrue(back[2].hidden)
        let win = "Filename,Size,Date Modified,Date Created,Attributes\r\n\"D:\\Backup\\x.txt\",5,133000000000000000,,32\r\n"
        let w = FileList.parse(win)
        XCTAssertEqual(w.first?.path, "/D:/Backup/x.txt")
        XCTAssertEqual(w.first?.size, 5)
        XCTAssertNotNil(w.first?.modified)
    }

    func testOtherFormats() {
        let e = [FileListEntry(path: "/m/a.mp3"), FileListEntry(path: "/m/sub", isFolder: true)]
        XCTAssertEqual(String(decoding: FileList.write(e, format: .txt), as: UTF8.self), "/m/a.mp3\n/m/sub\n")
        XCTAssertEqual(String(decoding: FileList.write(e, format: .m3u8), as: UTF8.self), "#EXTM3U\n/m/a.mp3\n")
        XCTAssertEqual(FileList.parse("#EXTM3U\n#EXTINF:1,x\n/m/a.mp3\n").map(\.path), ["/m/a.mp3"])
        XCTAssertEqual(FileList.parse("/a\n/b/\n").map(\.path), ["/a", "/b"])
        let csv = FileList.write([FileListEntry(path: "/a,b", size: 3)], format: .csv)
        XCTAssertEqual(FileList.parse(String(decoding: csv, as: UTF8.self)).first?.path, "/a,b")
    }

    func testListIntoIndexWithRootChange() {
        let entries = [FileListEntry(path: "/Volumes/Old/Photos/a.jpg", size: 10), FileListEntry(path: "/Volumes/Old/Photos/2020/b.jpg", size: 20),
                       FileListEntry(path: "/Volumes/Old/Docs/c.txt", size: 5)]
        let idx = FileIndex()
        idx.write { _ = FileList.add(entries, to: idx, label: "Old disk", listPath: "/lists/old.efu", rootFrom: "/Volumes/Old", rootTo: "/Volumes/New") }
        idx.read {
            XCTAssertEqual(idx.roots.first?.path, "/Volumes/New")
            XCTAssertEqual(idx.roots.first?.kind, .fileList)
            XCTAssertNotNil(idx.find("/Volumes/New/Photos/2020/b.jpg"))
            XCTAssertEqual(idx.sizeOf(idx.find("/Volumes/New/Photos")!), 30)
            XCTAssertEqual(idx.sizeOf(idx.find("/Volumes/New")!), 35)
        }
        XCTAssertEqual(quickFind("jpg", idx), ["a.jpg", "b.jpg"])
        XCTAssertEqual(quickFind("filelist:old", idx).count, 6)
    }

    func testOldIndexOpensAsAList() {
        let idx = SearchQueryTests.sample()
        let list = FileList.fromIndex(idx)
        XCTAssertEqual(list.count, 13)
        XCTAssertTrue(list.contains { $0.path == "/T/Photos/Holiday/beach.png" && $0.size == 1_500_000 })
    }

    func testResultsExportCSV() {
        let idx = SearchQueryTests.sample()
        let items: [UInt32] = idx.read { [idx.find("/T/Docs/README")!] }
        let csv = String(decoding: ResultsExport.export(items, index: idx, columns: ["name", "size"], format: .csv) { c, i in
            c == "name" ? idx.name(i) : String(idx.sizeOf(i))
        }, as: UTF8.self)
        XCTAssertEqual(csv, "Name,Size\nREADME,500\n")
    }
}

final class SearchCLITests: XCTestCase {
    func testFindParsing() throws {
        let r = try SearchCLI.parseFind(["report", "ext:pdf", "--sort", "size-desc", "--limit", "5", "--csv", "--case"], saved: SearchSettings())
        XCTAssertEqual(r.query, "report ext:pdf")
        XCTAssertEqual(r.sort, SortSpec(column: "size", ascending: false))
        XCTAssertEqual(r.limit, 5)
        XCTAssertEqual(r.output, .csv)
        XCTAssertEqual(r.columns, ["name", "path", "size", "dm"])
        XCTAssertTrue(r.match.matchCase)
        XCTAssertThrowsError(try SearchCLI.parseFind(["--limit", "x"], saved: SearchSettings()))
        XCTAssertThrowsError(try SearchCLI.parseFind(["--bogus"], saved: SearchSettings()))
        XCTAssertThrowsError(try SearchCLI.parseFind(["--sort", "nonsense"], saved: SearchSettings()))
        let e = try SearchCLI.parseFind(["x", "--export", "out.efu"], saved: SearchSettings())
        XCTAssertEqual(e.output, .efu)
    }

    func testFindRunsOnAnIndex() throws {
        let idx = SearchQueryTests.sample()
        var s = SearchSettings(); s.foldersFirst = false
        let r = try SearchCLI.parseFind(["pic:", "--sort", "size", "--descending"], saved: s)
        XCTAssertEqual(try SearchCLI.find(r, index: idx, settings: s), "/T/Photos/IMG_0002.jpg\n/T/Photos/IMG_0001.JPG\n/T/Photos/Holiday/beach.png\n/T/Photos/Holiday/.hidden.png")
        let c = try SearchCLI.parseFind(["pic:", "--count"], saved: s)
        XCTAssertEqual(try SearchCLI.find(c, index: idx, settings: s), "4")
        let j = try SearchCLI.parseFind(["readme", "--json", "--columns", "name,size"], saved: s)
        XCTAssertTrue(try SearchCLI.find(j, index: idx, settings: s).contains("\"size\" : \"500 bytes\""))
        let bad = try SearchCLI.parseFind(["regex:[x"], saved: s)
        XCTAssertThrowsError(try SearchCLI.find(bad, index: idx, settings: s))
    }

    func testFileListAndOpenParsing() throws {
        let f = try SearchCLI.parseFileList(["/tmp/x", "--out", "a.csv", "--include", "*.jpg;*.png", "--no-subfolders"])
        XCTAssertEqual(f.folder, "/tmp/x"); XCTAssertEqual(f.format, .csv); XCTAssertEqual(f.include, ["*.jpg", "*.png"]); XCTAssertFalse(f.subfolders)
        XCTAssertThrowsError(try SearchCLI.parseFileList([]))
        XCTAssertThrowsError(try SearchCLI.parseFileList(["/a", "--format", "doc"]))
        let o = SearchCLI.parseOpen(["big", "files", "--filter", "video", "--case", "--new-window"])
        XCTAssertEqual(o.query, "big files"); XCTAssertEqual(o.filter, "video"); XCTAssertEqual(o.match?.matchCase, true); XCTAssertTrue(o.newWindow)
    }
}

/// Walking, watching and the engine on a small generated tree in a temp folder (a few hundred files).
final class SearchDiskTests: XCTestCase {
    var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("gw-search-tree-\(UUID().uuidString)")
        try makeTree(dir, folders: 6, filesPerFolder: 20)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    /// root/f0…f5/ each with sub/ and files n0.txt…; plus a hidden file and a package.
    func makeTree(_ root: URL, folders: Int, filesPerFolder: Int) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        for f in 0..<folders {
            let folder = root.appendingPathComponent("f\(f)")
            try fm.createDirectory(at: folder.appendingPathComponent("sub"), withIntermediateDirectories: true)
            for n in 0..<filesPerFolder {
                try Data(repeating: 65, count: n + 1).write(to: folder.appendingPathComponent("n\(n).txt"))
            }
            try Data("x".utf8).write(to: folder.appendingPathComponent("sub/deep.md"))
        }
        try Data("h".utf8).write(to: root.appendingPathComponent(".hidden"))
        try fm.createDirectory(at: root.appendingPathComponent("Thing.app/Contents"), withIntermediateDirectories: true)
        try Data("p".utf8).write(to: root.appendingPathComponent("Thing.app/Contents/Info.plist"))
    }

    func walkedIndex(_ rules: IndexRules = IndexRules()) -> FileIndex {
        let idx = FileIndex()
        let r = idx.write { idx.addRoot(path: dir.path, kind: .folder) }
        IndexWalker(index: idx, rules: rules).walk(r)
        return idx
    }

    func testWalkerCountsAndSizes() {
        let idx = walkedIndex()
        // 6 × (20 files + sub + deep.md) + .hidden + Thing.app + Contents + Info.plist + 6 folders
        XCTAssertEqual(idx.liveCount - 1, 6 * 22 + 6 + 4)
        let perFolder = Int64((1...20).reduce(0, +) + 1)
        idx.read {
            XCTAssertEqual(idx.sizeOf(idx.find(dir.path + "/f0")!), perFolder)
            XCTAssertEqual(idx.sizeOf(idx.find(dir.path)!), perFolder * 6 + 2)
            XCTAssertTrue(idx.flagSet(idx.find(dir.path + "/Thing.app")!).contains(.package))
            XCTAssertTrue(idx.flagSet(idx.find(dir.path + "/.hidden")!).contains(.hidden))
        }
        var rules = IndexRules(); rules.skipHidden = true; rules.excludedPatterns = ["sub"]
        XCTAssertEqual(walkedIndex(rules).liveCount - 1, 6 * 20 + 6 + 3)
        var only = IndexRules(); only.includeOnlyFiles = ["*.md"]
        let mdOnly = walkedIndex(only)
        XCTAssertEqual(quickFind("ext:md", mdOnly).count, 6)
        XCTAssertEqual(quickFind("ext:txt", mdOnly).count, 0)
    }

    func testRescanFindsChanges() throws {
        let idx = walkedIndex()
        let f0 = dir.appendingPathComponent("f0")
        try FileManager.default.removeItem(at: f0.appendingPathComponent("n0.txt"))
        try Data(repeating: 1, count: 99).write(to: f0.appendingPathComponent("n1.txt"))
        try Data("new".utf8).write(to: f0.appendingPathComponent("added.txt"))
        let w = IndexWalker(index: idx, rules: IndexRules())
        let r = w.rescan(idx.read { idx.find(f0.path)! })
        XCTAssertTrue(r.changes.contains(.created(f0.path + "/added.txt", isFolder: false, size: 3)))
        XCTAssertTrue(r.changes.contains(.deleted(f0.path + "/n0.txt", isFolder: false, size: 1)))
        XCTAssertTrue(r.changes.contains { if case .modified(let p, _) = $0 { return p.hasSuffix("n1.txt") }; return false })
        idx.read {
            XCTAssertNil(idx.find(f0.path + "/n0.txt"))
            XCTAssertEqual(idx.sizeOf(idx.find(f0.path + "/n1.txt")!), 99)
            XCTAssertEqual(idx.sizeOf(idx.find(f0.path)!), Int64((1...20).reduce(0, +) + 1) - 1 - 2 + 99 + 3)
        }
    }

    func testFileListOfAFolder() {
        let list = FileList.make(folder: dir.path, include: ["*.md"])
        XCTAssertEqual(list.filter { !$0.isFolder }.count, 6)
        var doc = FileListDocument()
        doc.add([dir.appendingPathComponent("f1/n3.txt").path])
        XCTAssertEqual(doc.entries.first?.size, 4)
        XCTAssertTrue(doc.dirty)
        doc.merge(list)
        doc.remove([dir.appendingPathComponent("f1/n3.txt").path])
        XCTAssertFalse(doc.entries.contains { $0.path.hasSuffix("f1/n3.txt") })
        try? FileManager.default.removeItem(at: dir.appendingPathComponent("f2/sub/deep.md"))
        XCTAssertEqual(doc.updateFromDisk(), 1)
    }

    func waitFor(_ what: String, timeout: Double = 10, _ cond: () -> Bool) {
        let end = Date().addingTimeInterval(timeout)
        while !cond() && Date() < end { RunLoop.current.run(until: Date().addingTimeInterval(0.05)) }
        XCTAssertTrue(cond(), what)
    }

    func testFileListInTheIndexIsReadAgainWhenItChanges() throws {
        let store = dir.appendingPathComponent("store-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: store) }
        try FileManager.default.createDirectory(at: store, withIntermediateDirectories: true)
        let list = store.appendingPathComponent("disc.efu")
        try FileList.write(FileList.make(folder: dir.appendingPathComponent("f1").path), format: .efu).write(to: list)
        let e = IndexEngine(fileURL: store.appendingPathComponent("index.gwsindex"))
        e.busyCheck = { false }
        var built = false
        e.onBuilt = { built = true }
        e.start(sources: [IndexSource(path: list.path, kind: .fileList, label: "Disc")])
        waitFor("list indexed") { built && e.isIdle }
        let before = e.index.liveCount
        XCTAssertGreaterThan(before, 20)
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        try FileList.write(FileList.make(folder: dir.path), format: .efu).write(to: list)
        e.checkNow()
        waitFor("changed list read again") { e.isIdle && e.index.liveCount > before + 50 }
        e.stop(save: false)
    }

    func testEngineBuildsWatchesSavesAndCatchesUp() throws {
        let store = dir.appendingPathComponent("store-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: store) }
        try FileManager.default.createDirectory(at: store, withIntermediateDirectories: true)
        let tree = dir.appendingPathComponent("f3")
        let url = store.appendingPathComponent("index.gwsindex")
        var e: IndexEngine? = IndexEngine(fileURL: url)
        e!.busyCheck = { false }
        e!.latency = 0.1
        var built = false
        e!.onBuilt = { built = true }
        e!.start(sources: [IndexSource(path: tree.path, kind: .folder, label: "f3")])
        waitFor("first index") { built && e!.isIdle }
        XCTAssertEqual(e!.index.liveCount, 23)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        XCTAssertEqual(e!.watchedPaths, [tree.path])

        // Live: a new file appears, a deleted one leaves.
        try Data("live".utf8).write(to: tree.appendingPathComponent("live.txt"))
        try FileManager.default.removeItem(at: tree.appendingPathComponent("n5.txt"))
        waitFor("FSEvents update") {
            e!.flushEvents()
            return e!.isIdle && e!.index.read { e!.index.find(tree.path + "/live.txt") != nil && e!.index.find(tree.path + "/n5.txt") == nil }
        }

        // Paused updates wait until resumed.
        e!.setUpdatesPaused(true)
        try Data("later".utf8).write(to: tree.appendingPathComponent("later.txt"))
        RunLoop.current.run(until: Date().addingTimeInterval(0.6)); e!.flushEvents(); RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        XCTAssertNil(e!.index.read { e!.index.find(tree.path + "/later.txt") })
        e!.setUpdatesPaused(false)
        waitFor("held update applied") { e!.isIdle && e!.index.read { e!.index.find(tree.path + "/later.txt") != nil } }

        // Closed: changes made meanwhile are caught up on the next start.
        e!.stop(save: true)
        e = nil
        try Data("offline".utf8).write(to: tree.appendingPathComponent("while-closed.txt"))
        try FileManager.default.removeItem(at: tree.appendingPathComponent("n6.txt"))
        let e2 = IndexEngine(fileURL: url)
        e2.busyCheck = { false }
        e2.latency = 0.1
        e2.start(sources: [IndexSource(path: tree.path, kind: .folder, label: "f3")])
        waitFor("catch-up after restart", timeout: 15) {
            e2.flushEvents()
            return e2.isIdle && e2.index.read { e2.index.find(tree.path + "/while-closed.txt") != nil && e2.index.find(tree.path + "/n6.txt") == nil }
        }
        XCTAssertTrue(e2.status.rebuildReason.isEmpty)

        // A second place joins without rebuilding the first.
        let firstRoot = e2.index.read { e2.index.find(tree.path)! }
        e2.setSources([IndexSource(path: tree.path, kind: .folder, label: "f3"), IndexSource(path: dir.appendingPathComponent("f4").path, kind: .folder, label: "f4")])
        waitFor("second root") { e2.isIdle && e2.index.read { e2.index.roots.count == 2 } }
        XCTAssertEqual(e2.index.read { e2.index.find(tree.path) }, firstRoot)
        XCTAssertTrue(e2.status.message.contains("f4"))
        e2.stop(save: true)
    }

    func testDamagedIndexIsRebuiltNotFatal() throws {
        let store = dir.appendingPathComponent("store-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: store) }
        try FileManager.default.createDirectory(at: store, withIntermediateDirectories: true)
        let url = store.appendingPathComponent("index.gwsindex")
        try Data("GWSIDX01 broken".utf8).write(to: url)
        let e = IndexEngine(fileURL: url)
        e.busyCheck = { false }
        var built = false
        e.onBuilt = { built = true }
        e.start(sources: [IndexSource(path: dir.appendingPathComponent("f1").path, kind: .folder, label: "f1", watch: false)])
        waitFor("rebuild") { built && e.isIdle }
        XCTAssertEqual(e.index.liveCount, 23)
        XCTAssertFalse(e.status.rebuildReason.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.appendingPathExtension("damaged").path))
        e.stop(save: false)
    }

    func testPropertiesFromDisk() throws {
        let f = dir.appendingPathComponent("f0/n4.txt")
        let reader = PropertyReader()
        XCTAssertEqual(reader.value("linecount", path: f.path, isFolder: false)?.number, 1)
        XCTAssertEqual(reader.value("md5", path: f.path, isFolder: false)?.text, "f6a6263167c92de8644ac998b3c4e4d1")
        XCTAssertEqual(reader.value("exists", path: f.path + "x", isFolder: false)?.flag, false)
        let idx = walkedIndex()
        XCTAssertEqual(quickFind("content:AAAAA ext:txt", idx).count, 6 * 16)
        XCTAssertEqual(quickFind("sha256:" + "2b24", idx), [])
    }

    func testZipNamesFromAHandBuiltZip() throws {
        // A stored (uncompressed) zip with one entry "hello.txt", built byte by byte.
        var z = Data()
        func u16(_ v: Int) { z.append(UInt8(v & 0xFF)); z.append(UInt8((v >> 8) & 0xFF)) }
        func u32(_ v: Int) { u16(v & 0xFFFF); u16((v >> 16) & 0xFFFF) }
        let name = Array("hello.txt".utf8), body = Array("hi".utf8)
        var c: UInt32 = 0xFFFF_FFFF
        for b in body { c ^= UInt32(b); for _ in 0..<8 { c = c & 1 == 1 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 } }
        let crc = Int(~c)
        u32(0x04034b50); u16(10); u16(0); u16(0); u16(0); u16(0); u32(crc); u32(body.count); u32(body.count); u16(name.count); u16(0)
        z.append(contentsOf: name); z.append(contentsOf: body)
        let central = z.count
        u32(0x02014b50); u16(20); u16(10); u16(0); u16(0); u16(0); u16(0); u32(crc); u32(body.count); u32(body.count); u16(name.count)
        u16(0); u16(0); u16(0); u16(0); u32(0); u32(0)
        z.append(contentsOf: name)
        let size = z.count - central
        u32(0x06054b50); u16(0); u16(0); u16(1); u16(1); u32(size); u32(central); u16(0)
        let url = dir.appendingPathComponent("t.zip")
        try z.write(to: url)
        XCTAssertEqual(ZipDirectory.names(url.path), ["hello.txt"])
        let r = PropertyReader()
        XCTAssertEqual(r.value("zipcount", path: url.path, isFolder: false)?.number, 1)
    }

    func testCRC64() {
        var c = CRC64()
        c.update(Data("123456789".utf8))
        XCTAssertEqual(String(c.value, radix: 16), "995dc9bbdf1939fa")
    }
}
