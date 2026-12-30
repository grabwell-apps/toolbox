import Compression
import CoreGraphics
import CoreText
import Foundation
import XCTest
@testable import ToolboxCore

/// File Search round A: ungreedy, several strings, each line, conversions, rows keeping their places, PDF and Office
/// text, the journal's statistics and Put Back, bookmark folders, remembered properties. Temp folders only.
final class SearchRoundATests: XCTestCase {
    var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("gw-search-a-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    func testUngreedyRewrite() {
        XCTAssertEqual(RegexText.ungreedy("a.*b"), "a.*?b")
        XCTAssertEqual(RegexText.ungreedy("a.*?b"), "a.*b")
        XCTAssertEqual(RegexText.ungreedy("a.++"), "a.++")
        XCTAssertEqual(RegexText.ungreedy("x{2,4}y?"), "x{2,4}?y??")
        XCTAssertEqual(RegexText.ungreedy("(?i)[*+?]\\*"), "(?i)[*+?]\\*")
        XCTAssertEqual(RegexText.ungreedy("{x}"), "{x}")
        XCTAssertEqual(RegexText.ungreedy("\\Qa*b\\E+"), "\\Qa*b\\E+?")
        var o = TermOptions(MatchOptions()); o.ungreedy = true
        let r = RegexText.compile("<.+>", o)!
        let s = "<a><b>"
        let m = r.firstMatch(in: s, range: NSRange(s.startIndex..., in: s))!
        XCTAssertEqual((s as NSString).substring(with: m.range), "<a>")
    }

    func testModifiersParse() {
        let p = QueryParser.parse("ungreedy:eachline:allstrings:content:\"a b\" noreorder:", options: MatchOptions(), syntax: SyntaxOptions())
        XCTAssertTrue(p.noReorder)
        guard case .function(let name, _, let value, let o) = p.root else { return XCTFail("\(p.root)") }
        XCTAssertEqual(name, "content"); XCTAssertEqual(value, "a b")
        XCTAssertTrue(o.ungreedy); XCTAssertTrue(o.eachLine); XCTAssertEqual(o.strings, .all)
        let q = QueryParser.parse("hextonumber:stem:>0x10", options: MatchOptions(), syntax: SyntaxOptions())
        guard case .function(_, let op, _, let o2) = q.root else { return XCTFail() }
        XCTAssertEqual(op, .gt); XCTAssertEqual(o2.convert, .hexNumber)
        // `lines:` is still the line-count function.
        guard case .function(let n3, _, _, _) = QueryParser.parse("lines:>3", options: MatchOptions(), syntax: SyntaxOptions()).root else { return XCTFail() }
        XCTAssertEqual(n3, "linecount")
    }

    func testTextTestStringsAndLines() {
        var o = TermOptions(MatchOptions())
        o.strings = .all
        XCTAssertTrue(TextTest("red blue", op: .present, options: o).matches("Blue sky, red barn"))
        XCTAssertFalse(TextTest("red green", op: .present, options: o).matches("Blue sky, red barn"))
        o.strings = .any
        XCTAssertTrue(TextTest("red green", op: .present, options: o).matches("Blue sky, red barn"))
        var l = TermOptions(MatchOptions()); l.eachLine = true
        // `=` with wildcards over each line: one line must be exactly TODO followed by anything.
        XCTAssertTrue(TextTest("todo*", op: .eq, options: l, wholeByDefault: true).matches("first\nTODO: fix\nlast"))
        XCTAssertFalse(TextTest("todo*", op: .eq, options: TermOptions(MatchOptions()), wholeByDefault: true).matches("first\nTODO: fix\nlast"))
        l.regex = true
        XCTAssertTrue(TextTest("^fix$", op: .present, options: l).matches("a\nfix\nb"))
    }

    func testConversions() {
        XCTAssertEqual(ValueConvert.number("2.5.1", .number), 2.5)
        XCTAssertEqual(ValueConvert.number("12px", .integer), 12)
        XCTAssertEqual(ValueConvert.number("3.9", .integer), 3)
        XCTAssertEqual(ValueConvert.number("0x1F", .hexNumber), 31)
        XCTAssertEqual(ValueConvert.number("ff", .hexNumber), 255)
        XCTAssertNil(ValueConvert.number("abc", .number))
        XCTAssertEqual(ValueConvert.wanted("0x10..0x20", .hexNumber), "16..32")
        let idx = FileIndex()
        idx.write {
            let r = idx.addRoot(path: "/H", kind: .folder)
            for (n, s) in [("ff.bin", 500), ("0x20.dat", 1000), ("10.txt", 2_000), ("v2.5.txt", 1), ("3.9.log", 1)] {
                idx.add(.init(name: n, isFolder: false, size: Int64(s), modified: 0, created: 0), to: r)
            }
        }
        XCTAssertEqual(quickFind("hextonumber:stem:>0x10", idx), ["0x20.dat", "ff.bin"])
        XCTAssertEqual(quickFind("tonumber:stem:>9.5", idx), ["10.txt"])
        XCTAssertEqual(quickFind("tointeger:stem:=3", idx), ["3.9.log"])
        XCTAssertEqual(quickFind("tostring:size:5*", idx), ["ff.bin"])
        XCTAssertEqual(quickFind("tostring:size:*000", idx), ["0x20.dat", "10.txt"])
    }

    func testRowsKeepTheirPlaces() {
        XCTAssertEqual(ResultOrder.keep([5, 2, 9], matching: [2, 9, 7, 1]), [2, 9, 1, 7])
        XCTAssertEqual(ResultOrder.keep([], matching: [3, 1]), [1, 3])
    }

    // MARK: Documents

    func makeZip(_ url: URL, _ entries: [(String, String)], deflate: Bool) throws {
        var out = Data(), cd = Data()
        func u16(_ v: Int) -> Data { Data([UInt8(v & 0xFF), UInt8(v >> 8 & 0xFF)]) }
        func u32(_ v: Int) -> Data { var d = u16(v & 0xFFFF); d.append(u16(v >> 16 & 0xFFFF)); return d }
        for (name, text) in entries {
            let plain = Data(text.utf8)
            var packed = plain
            if deflate {
                var buf = [UInt8](repeating: 0, count: plain.count + 1024)
                let n = plain.withUnsafeBytes { compression_encode_buffer(&buf, buf.count, $0.bindMemory(to: UInt8.self).baseAddress!, plain.count, nil, COMPRESSION_ZLIB) }
                packed = Data(buf.prefix(n))
            }
            let method = deflate ? 8 : 0
            let offset = out.count
            let nameData = Data(name.utf8)
            for part in [u32(0x04034B50), u16(20), u16(0), u16(method), u16(0), u16(0), u32(0), u32(packed.count), u32(plain.count),
                         u16(nameData.count), u16(0), nameData, packed] { out.append(part) }
            for part in [u32(0x02014B50), u16(20), u16(20), u16(0), u16(method), u16(0), u16(0), u32(0), u32(packed.count), u32(plain.count),
                         u16(nameData.count), u16(0), u16(0), u16(0), u16(0), u32(0), u32(offset), nameData] { cd.append(part) }
        }
        let cdOffset = out.count
        out.append(cd)
        for part in [u32(0x06054B50), u16(0), u16(0), u16(entries.count), u16(entries.count), u32(cd.count), u32(cdOffset), u16(0)] { out.append(part) }
        try out.write(to: url)
    }

    func testOfficeAndPDFText() throws {
        let docx = dir.appendingPathComponent("Plan.docx")
        try makeZip(docx, [("[Content_Types].xml", "<Types/>"),
                           ("word/document.xml", "<w:document><w:body><w:p><w:r><w:t>Quarterly</w:t></w:r><w:r><w:t xml:space=\"preserve\"> budget &amp; plan</w:t></w:r></w:p><w:p><w:r><w:t>Second line</w:t></w:r></w:p></w:body></w:document>")],
                    deflate: true)
        let t = DocumentText.text(docx.path)
        XCTAssertEqual(t, "Quarterly budget & plan\nSecond line")
        let xlsx = dir.appendingPathComponent("Sheet.xlsx")
        try makeZip(xlsx, [("xl/sharedStrings.xml", "<sst><si><t>Invoice</t></si><si><t>Total</t></si></sst>"), ("xl/worksheets/sheet1.xml", "<worksheet><sheetData><row><c><v>42</v></c><c><v>7</v></c></row></sheetData></worksheet>")],
                    deflate: false)
        let x = DocumentText.text(xlsx.path) ?? ""
        XCTAssertTrue(x.contains("Invoice") && x.contains("Total") && x.contains("42\t7"), x)
        let odt = dir.appendingPathComponent("Note.odt")
        try makeZip(odt, [("content.xml", "<office:document-content><office:body><text:p>Hello<text:s/>there</text:p></office:body></office:document-content>")], deflate: true)
        XCTAssertEqual(DocumentText.text(odt.path), "Hello there")

        let pdf = dir.appendingPathComponent("Report.pdf")
        var box = CGRect(x: 0, y: 0, width: 300, height: 200)
        let ctx = CGContext(pdf as CFURL, mediaBox: &box, nil)!
        ctx.beginPDFPage(nil)
        let font = CTFontCreateWithName("Helvetica" as CFString, 14, nil)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: "Annual turnover", attributes: [.init(kCTFontAttributeName as String): font]))
        ctx.textPosition = CGPoint(x: 20, y: 100)
        CTLineDraw(line, ctx)
        ctx.endPDFPage(); ctx.closePDF()
        XCTAssertTrue((DocumentText.text(pdf.path) ?? "").contains("Annual turnover"))

        // content: reads them through the property reader.
        let reader = PropertyReader()
        XCTAssertTrue(reader.value("content", path: docx.path, isFolder: false)?.text?.contains("budget") == true)
        XCTAssertEqual(reader.value("linecount", path: docx.path, isFolder: false)?.number, 2)
        XCTAssertTrue(PropertyReader().value("content", path: pdf.path, isFolder: false)?.text?.contains("turnover") == true)
    }

    // MARK: Deleted dates

    func testTrashedItems() {
        XCTAssertEqual(TrashDates.trashedItem("/Users/u/.Trash/Old.txt"), "/Users/u/.Trash/Old.txt")
        XCTAssertEqual(TrashDates.trashedItem("/Users/u/.Trash/Folder/inner.txt"), "/Users/u/.Trash/Folder")
        XCTAssertEqual(TrashDates.trashedItem("/Volumes/X/.Trashes/501/Gone/a"), "/Volumes/X/.Trashes/501/Gone")
        XCTAssertNil(TrashDates.trashedItem("/Users/u/.Trash"))
        XCTAssertNil(TrashDates.trashedItem("/Users/u/Documents/a.txt"))
        XCTAssertNil(TrashDates.deleted(dir.appendingPathComponent("x").path))
        XCTAssertEqual(SearchFunctions.canonical("deleted"), "datedeleted")
    }

    // MARK: Journal

    func testJournalStatisticsReversalAndDelete() {
        var j = ChangeJournal(max: 100)
        let d = SearchQueryTests.day(2024, 6, 1)
        j.add(.created, path: "/A/new.txt", size: 100, date: d)
        j.add(.created, path: "/A/two.txt", size: 50, date: d)
        j.add(.renamed, path: "/A/old name.txt", newPath: "/A/new name.txt", date: d.addingTimeInterval(86_400))
        j.add(.deleted, path: "/B/gone.txt", date: d.addingTimeInterval(86_400))
        let s = j.statistics(calendar: SearchQueryTests.calendar)
        XCTAssertEqual(s.total, 4)
        XCTAssertEqual(s.byAction[.created], 2)
        XCTAssertEqual(s.bytesCreated, 150)
        XCTAssertEqual(s.folders.first?.path, "/A")
        XCTAssertEqual(s.days.map(\.count), [2, 2])
        let rename = j.entries[2]
        XCTAssertEqual(ChangeJournal.reversal(rename, exists: { $0 == "/A/new name.txt" }), .ready(from: "/A/new name.txt", to: "/A/old name.txt"))
        XCTAssertEqual(ChangeJournal.reversal(rename, exists: { _ in false }), .gone)
        XCTAssertEqual(ChangeJournal.reversal(rename, exists: { _ in true }), .occupied)
        XCTAssertEqual(ChangeJournal.reversal(j.entries[3], exists: { _ in true }), .notAMove)
        j.remove([j.entries[0].id, j.entries[3].id])
        XCTAssertEqual(j.entries.map(\.name), ["two.txt", "old name.txt"])
    }

    // MARK: Bookmark folders

    func testBookmarkFolders() throws {
        var lib = SearchLibrary()
        var a = SearchBookmark(name: "A", search: "a"); a.group = "Work"
        var b = SearchBookmark(name: "B", search: "b"); b.group = "Home"
        let c = SearchBookmark(name: "C", search: "c")
        var d = SearchBookmark(name: "D", search: "d"); d.group = "Work"
        lib.bookmarks = [a, b, c, d]
        XCTAssertEqual(lib.bookmarkFolders, ["Work", "Home"])
        XCTAssertEqual(lib.bookmarkTree.top.map(\.name), ["C"])
        XCTAssertEqual(lib.bookmarkTree.folders.map { $0.items.map(\.name) }, [["A", "D"], ["B"]])
        XCTAssertEqual(lib.folderNameProblem("work"), .taken)
        XCTAssertEqual(lib.folderNameProblem("  "), .empty)
        XCTAssertNil(lib.folderNameProblem("Work", renaming: "Work"))
        XCTAssertNil(lib.folderNameProblem("Travel"))
        lib.renameBookmarkFolder("Home", to: "House")
        XCTAssertEqual(lib.bookmarkFolders, ["Work", "House"])
        XCTAssertEqual(lib.deleteBookmarkFolder("Work"), 2)
        XCTAssertEqual(lib.bookmarks.map(\.name), ["B", "C"])
        // A file from before folders existed still reads.
        let old = #"{"kind":"grabwell-search-library","filters":[],"macros":{},"bookmarks":[{"id":"x","name":"Old","search":"s","folder":"","macro":"","separator":false,"isCommand":false}]}"#
        let back = try SearchLibrary.decode(Data(old.utf8))
        XCTAssertEqual(back.bookmarks.first?.name, "Old")
        XCTAssertEqual(back.bookmarks.first?.groupName, "")
    }

    // MARK: Remembered properties

    func testPropertyStore() throws {
        let st = PropertyStore()
        st.remember("/a", size: 10, modified: 5, values: ["width": .number(800), "artist": nil])
        XCTAssertEqual(st.value("width", path: "/a", size: 10, modified: 5), .some(.number(800)))
        XCTAssertEqual(st.value("artist", path: "/a", size: 10, modified: 5), .some(nil))
        XCTAssertTrue(st.value("height", path: "/a", size: 10, modified: 5) == nil)
        XCTAssertTrue(st.value("width", path: "/a", size: 11, modified: 5) == nil, "a changed file is read again")
        XCTAssertTrue(st.isCurrent("/a", size: 10, modified: 5, properties: ["width", "artist"], content: false))
        XCTAssertFalse(st.isCurrent("/a", size: 10, modified: 5, properties: ["width", "height"], content: false))
        st.contentLimit = 10
        XCTAssertTrue(st.rememberText("/a", size: 10, modified: 5, text: "hello"))
        XCTAssertFalse(st.rememberText("/b", size: 1, modified: 1, text: "far too long"))
        XCTAssertEqual(st.text(path: "/a", size: 10, modified: 5), "hello")
        let v = dir.appendingPathComponent("p.json"), t = dir.appendingPathComponent("c.json")
        try st.save(values: v, text: t)
        let back = PropertyStore()
        back.load(values: v, text: t)
        XCTAssertEqual(back.count, 1); XCTAssertEqual(back.contentCount, 1)
        back.prune(keep: { _ in true }, properties: ["artist"], content: false)
        XCTAssertTrue(back.value("width", path: "/a", size: 10, modified: 5) == nil)
        XCTAssertEqual(back.contentCount, 0)
        back.prune(keep: { _ in false }, properties: ["artist"], content: true)
        XCTAssertEqual(back.count, 0)
    }

    func testReaderUsesRememberedValues() throws {
        let f = dir.appendingPathComponent("notes.txt")
        try Data("alpha beta".utf8).write(to: f)
        let e = DirectoryReader.entry(f.path)!
        let st = PropertyStore()
        let reader = PropertyReader()
        reader.store = st
        // Gathering reads the real file and remembers it.
        let g = reader.gather(f.path, isFolder: false, properties: ["wordcount"], content: true)
        XCTAssertEqual(g.values["wordcount"]??.number, 2)
        XCTAssertEqual(g.text, "alpha beta")
        st.remember(f.path, size: e.size, modified: Double(e.modified), values: ["wordcount": .number(99)])
        st.rememberText(f.path, size: e.size, modified: Double(e.modified), text: "remembered words")
        let r2 = PropertyReader(); r2.store = st
        XCTAssertEqual(r2.value("wordcount", path: f.path, isFolder: false)?.number, 99, "the remembered value answers")
        XCTAssertEqual(r2.value("content", path: f.path, isFolder: false)?.text, "remembered words")
        // Settings decide which items belong.
        var s = PropertyIndexSettings()
        s.includeFolders = [dir.path]; s.excludeFolders = [dir.appendingPathComponent("skip").path]
        XCTAssertTrue(s.wants(f.path, isFolder: false, size: 10))
        XCTAssertFalse(s.wants(dir.appendingPathComponent("skip/x").path, isFolder: false, size: 10))
        XCTAssertFalse(s.wants("/elsewhere/x", isFolder: false, size: 10))
        XCTAssertFalse(s.wants(dir.appendingPathComponent("Folder").path, isFolder: true, size: 0))
        XCTAssertTrue(s.wants(dir.appendingPathComponent("Thing.app").path, isFolder: true, size: 0))
        XCTAssertFalse(s.wantsContent(f.path, isFolder: false, size: 10), "text is off by default")
        s.content = true
        XCTAssertTrue(s.wantsContent(f.path, isFolder: false, size: 10))
        XCTAssertFalse(s.wantsContent(f.path, isFolder: false, size: s.contentMaxFileSize + 1))
        XCTAssertFalse(CloudPlaceholder.isDataless(f.path))
        XCTAssertFalse(PropertyIndexSettings.candidates.contains { $0.canonical == "content" })
    }
}
