import CoreGraphics
import XCTest
@testable import ToolboxCore

final class TextDecodingTests: XCTestCase {
    func text(_ o: TextDecoding.Outcome) -> TextDecoding.Decoded? { if case .text(let d) = o { return d }; return nil }

    func testUTF8AndBOMs() {
        XCTAssertEqual(text(TextDecoding.decode(Data("héllo".utf8)))?.text, "héllo")
        XCTAssertEqual(text(TextDecoding.decode(Data([0xEF, 0xBB, 0xBF] + Array("abc".utf8))))?.encoding, "UTF-8 with BOM")
        let le = Data([0xFF, 0xFE]) + "Grüße".data(using: .utf16LittleEndian)!
        XCTAssertEqual(text(TextDecoding.decode(le))?.text, "Grüße")
        let be = Data([0xFE, 0xFF]) + "ok".data(using: .utf16BigEndian)!
        XCTAssertEqual(text(TextDecoding.decode(be))?.encoding, "UTF-16 BE")
    }

    func testUTF16WithoutBOMIsRecognised() {
        let d = "let x = 1\nprint(x)\n".data(using: .utf16LittleEndian)!
        let r = text(TextDecoding.decode(d))
        XCTAssertEqual(r?.encoding, "UTF-16 LE")
        XCTAssertEqual(r?.text, "let x = 1\nprint(x)\n")
    }

    func testLatin1IsReadWithANote() {
        let d = Data("caf".utf8) + Data([0xE9]) + Data(" cr".utf8) + Data([0xE8, 0x6D, 0x65, 0x20, 0x93, 0x71, 0x94])
        let r = text(TextDecoding.decode(d))
        XCTAssertEqual(r?.text, "café crème “q”")
        XCTAssertNotNil(r?.note, "a non-UTF-8 file says how it was read")
    }

    func testBrokenUTF8IsRepairedWhenMostlyUTF8() {
        var bytes = Array(String(repeating: "naïve text ", count: 400).utf8)
        bytes[50] = 0xFF
        let r = text(TextDecoding.decode(Data(bytes), repair: true))
        XCTAssertTrue(r?.text.contains("\u{FFFD}") == true)
        XCTAssertTrue(r?.note?.contains("UTF-8") == true)
        let off = text(TextDecoding.decode(Data(bytes), repair: false))
        XCTAssertTrue(off?.encoding.contains("Latin") == true, "without repair it falls back to Latin 1")
    }

    func testBinaryAndEmpty() {
        XCTAssertEqual(TextDecoding.decode(Data([0, 1, 2, 3, 0, 0, 7, 0, 0x89, 0, 0, 0xFF, 0x10, 0, 0, 0])), .binary)
        XCTAssertEqual(text(TextDecoding.decode(Data()))?.text, "")
        XCTAssertEqual(TextDecoding.normalizeLineEndings("a\r\nb\rc").0, "a\nb\nc")
        XCTAssertEqual(TextDecoding.normalizeLineEndings("a\r\nb").1, "CRLF")
    }
}

final class SyntaxTests: XCTestCase {
    func kinds(_ code: String, _ lang: String) -> [(String, TokenKind)] {
        let s = Array(code.unicodeScalars)
        return SyntaxHighlighter.tokens(code, language: SyntaxLanguages.language(lang)!).map { (String(String.UnicodeScalarView(s[$0.start..<$0.end])), $0.kind) }
    }
    func has(_ k: [(String, TokenKind)], _ text: String, _ kind: TokenKind) -> Bool { k.contains { $0.0 == text && $0.1 == kind } }

    func testSwiftTokens() {
        let k = kinds("import Foundation\n// note\nlet s: String = \"hi \\(x)\" /* block\ncomment */ + 0x1F\nfoo(1.5e3)\n@MainActor", "swift")
        XCTAssertTrue(has(k, "import", .keyword))
        XCTAssertTrue(has(k, "// note", .comment))
        XCTAssertTrue(has(k, "String", .type))
        XCTAssertTrue(has(k, "\"hi \\(x)\"", .string))
        XCTAssertTrue(has(k, "/* block\ncomment */", .comment))
        XCTAssertTrue(has(k, "0x1F", .number))
        XCTAssertTrue(has(k, "foo", .function))
        XCTAssertTrue(has(k, "1.5e3", .number))
        XCTAssertTrue(has(k, "@MainActor", .meta))
    }

    func testOtherLanguages() {
        XCTAssertTrue(has(kinds("def f(x):\n    return None  # done", "python"), "None", .literal))
        XCTAssertTrue(has(kinds("echo $HOME # hi", "shell"), "$HOME", .variable))
        XCTAssertTrue(has(kinds("SELECT name FROM t WHERE id = 'a''b'", "sql"), "SELECT", .keyword))
        XCTAssertTrue(has(kinds("#include <stdio.h>\nint main() { return 0; }", "c"), "#include <stdio.h>", .meta))
        XCTAssertTrue(has(kinds("{\"name\": \"x\", \"n\": 2}", "json"), "\"name\"", .attribute))
        XCTAssertTrue(has(kinds("key: value\n- item", "yaml"), "key", .attribute))
        XCTAssertTrue(has(kinds("[section]\nname = 1", "ini"), "[section]", .heading))
        let html = kinds("<a href=\"x\">t</a><script>var y = 2;</script>", "html")
        XCTAssertTrue(has(html, "<a", .tag) && has(html, "href", .attribute) && has(html, "\"x\"", .string))
        XCTAssertTrue(has(html, "var", .keyword), "scripts inside HTML are coloured as JavaScript")
        XCTAssertTrue(has(kinds("fn f<'a>(x: &'a str) -> char { 'c' }", "rust"), "'c'", .string), "Rust lifetimes aren't strings")
        XCTAssertFalse(kinds("fn f<'a>(x: &'a str)", "rust").contains { $0.1 == .string })
        XCTAssertTrue(has(kinds("+added\n-removed\n@@ -1 +1 @@", "diff"), "+added", .inserted))
    }

    func testHTMLLinesCloseSpansAtLineEnds() {
        let lines = SyntaxHighlighter.htmlLines("/* a\nb */ x < 1", language: SyntaxLanguages.language("c"))
        XCTAssertEqual(lines.count, 2)
        XCTAssertEqual(lines[0], "<span class=\"m\">/* a</span>")
        XCTAssertTrue(lines[1].hasPrefix("<span class=\"m\">b */</span>"))
        XCTAssertTrue(lines[1].contains("&lt;"))
        let guides = SyntaxHighlighter.htmlLines("    x", language: nil, guides: true)
        XCTAssertEqual(guides[0], "<span class=\"ig\">    </span>x")
    }

    func testDetection() {
        XCTAssertEqual(SyntaxLanguages.detect(fileName: "main.swift", firstLine: nil)?.id, "swift")
        XCTAssertEqual(SyntaxLanguages.detect(fileName: "Makefile", firstLine: nil)?.id, "make")
        XCTAssertEqual(SyntaxLanguages.detect(fileName: "Dockerfile.dev", firstLine: nil)?.id, "dockerfile")
        XCTAssertEqual(SyntaxLanguages.detect(fileName: ".zshrc", firstLine: nil)?.id, "shell")
        XCTAssertEqual(SyntaxLanguages.detect(fileName: "run", firstLine: "#!/usr/bin/env python3")?.id, "python")
        XCTAssertEqual(SyntaxLanguages.detect(fileName: "tool", firstLine: "#!/bin/zsh -e")?.id, "shell")
        XCTAssertNil(SyntaxLanguages.detect(fileName: "notes.xyz", firstLine: "hello"), "unknown = plain text")
        XCTAssertGreaterThanOrEqual(SyntaxLanguages.all.count, 85)
        XCTAssertEqual(SyntaxLanguages.lookup("objective-c")?.id, "objc")
        XCTAssertEqual(SyntaxLanguages.lookup("py")?.id, "python")
        // Every extension belongs to one language only.
        var seen: [String: String] = [:]
        for l in SyntaxLanguages.all { for e in l.extensions { XCTAssertNil(seen[e], "\(e) in \(l.id) and \(seen[e] ?? "")"); seen[e] = l.id } }
    }
}

final class MarkdownTests: XCTestCase {
    func md(_ text: String, _ f: (inout MarkdownOptions) -> Void = { _ in }, picture: @escaping (String) -> PictureOutcome = { _ in .missing }) -> (String, MarkdownRenderer) {
        var o = MarkdownOptions()
        f(&o)
        var s = PreviewSettings()
        s.markdown = o
        var r = MarkdownRenderer(options: o, settings: s, showFrontMatter: true, base: URL(fileURLWithPath: "/tmp/doc", isDirectory: true), picture: picture)
        let h = r.render(text)
        return (h, r)
    }

    func testBlocks() {
        let (h, _) = md("# Title\n\nSome *em* and **strong** and `code`.\n\n> quote\n\n- a\n- b\n\n1. one\n2. two\n\n---\n\n```swift\nlet x = 1\n```\n\n    indented")
        XCTAssertTrue(h.contains("<h1 id=\"title\">Title</h1>"))
        XCTAssertTrue(h.contains("<em>em</em>") && h.contains("<strong>strong</strong>") && h.contains("<code>code</code>"))
        XCTAssertTrue(h.contains("<blockquote><p>quote</p></blockquote>"))
        XCTAssertTrue(h.contains("<ul><li>a</li>\n<li>b</li></ul>") || h.contains("<ul><li>a</li><li>b</li></ul>"))
        XCTAssertTrue(h.contains("<ol><li>one</li><li>two</li></ol>"), h)
        XCTAssertTrue(h.contains("<hr>"))
        XCTAssertTrue(h.contains("<span class=\"k\">let</span>"), "fenced code is coloured")
        XCTAssertTrue(h.contains("indented"))
    }

    func testNestedEmphasisAndStrike() {
        XCTAssertTrue(md("***both***").0.contains("<em><strong>both</strong></em>"))
        XCTAssertTrue(md("~~gone~~ and ~one~").0.contains("<del>gone</del> and ~one~"))
        XCTAssertTrue(md("~one~", { $0.strikethrough = .single }).0.contains("<del>one</del>"))
        XCTAssertTrue(md("H~2~O and x^2^", { $0.subSuperscript = true }).0.contains("H<sub>2</sub>O and x<sup>2</sup>"))
        let (_, r) = md("x", { $0.subSuperscript = true; $0.strikethrough = .single })
        XCTAssertTrue(r.notes.contains { $0.contains("subscript") }, "the tilde clash is explained")
        XCTAssertTrue(md("==marked==").0.contains("<mark>marked</mark>"))
        XCTAssertTrue(md("snake_case_name").0.contains("snake_case_name"), "underscores inside words stay")
    }

    func testTablesTasksFootnotesAlerts() {
        let (h, _) = md("| a | b |\n|:--|--:|\n| 1 | 2 |\n\n- [ ] todo\n- [x] done\n\nText[^n].\n\n[^n]: The note.\n\n> [!WARNING]\n> Careful.")
        XCTAssertTrue(h.contains("<th style=\"text-align:left\">a</th>") && h.contains("<td style=\"text-align:right\">2</td>"))
        XCTAssertTrue(h.contains("<input type=\"checkbox\" disabled> todo") && h.contains("checked> done"))
        XCTAssertTrue(h.contains("href=\"#fn-n\"") && h.contains("<li id=\"fn-n\"><p>The note.</p>"))
        XCTAssertTrue(h.contains("class=\"alert warning\"") && h.contains("Careful."))
    }

    func testExtras() {
        let (h, _) = md("Term\n: Definition\n\n!!! tip \"Hint\"\n    Inside.\n\n[[Other Page|other]] @user #area/topic :smile: \"quoted\" -- and --- ...", { $0.mentions = true; $0.hashtags = true })
        XCTAssertTrue(h.contains("<dl><dt>Term</dt><dd>Definition</dd></dl>"))
        XCTAssertTrue(h.contains("class=\"admonition tip\"") && h.contains("Hint") && h.contains("Inside."))
        XCTAssertTrue(h.contains(">other</a>"), "wiki link with its own text")
        XCTAssertTrue(h.contains("https://github.com/user"))
        XCTAssertTrue(h.contains("<span class=\"hashtag\">#area/topic</span>"))
        XCTAssertTrue(h.contains("😄"))
        XCTAssertTrue(h.contains("“quoted”") && h.contains("–") && h.contains("—") && h.contains("…"))
        XCTAssertFalse(md("#123 stays").0.contains("hashtag"))
    }

    func testBreaks() {
        XCTAssertTrue(md("a  \nb").0.contains("a<br>"))
        XCTAssertTrue(md("a\nb", { $0.hardBreaks = true }).0.contains("a<br>"))
        XCTAssertTrue(md("a\nb", { $0.noSoftBreaks = true }).0.contains("a b"))
    }

    func testLinksOpenOrAsk() {
        let (h, r) = md("[web](https://example.com) [mail](mailto:a@b.c) [app](x-app://open) [file](other.md) [js](javascript:alert(1)) <https://auto.link> www.example.org a@b.org")
        XCTAssertTrue(h.contains("href=\"https://example.com\""))
        XCTAssertTrue(h.contains("href=\"mailto:a@b.c\""))
        XCTAssertTrue(h.contains("href=\"#gl-ask-1\"") && h.contains("href=\"#gl-ask-2\""), "other schemes and files ask first")
        XCTAssertEqual(r.links.asks.first, "x-app://open")
        XCTAssertTrue(r.links.asks[1].hasPrefix("file:///tmp/doc/other.md"), h)
        XCTAssertFalse(h.contains("javascript:"))
        XCTAssertTrue(h.contains("href=\"https://auto.link\"") && h.contains("href=\"http://www.example.org\"") && h.contains("href=\"mailto:a@b.org\""))
        XCTAssertTrue(r.links.html.contains("Open this link in another app?") && r.links.html.contains("x-app://open"))
    }

    func testRawHTMLStrippedOrFiltered() {
        let src = "<div onclick=\"x()\"><b>bold</b><script>evil()</script><iframe src=\"https://x\"></iframe></div>"
        let off = md(src).0
        XCTAssertFalse(off.contains("<b>") || off.contains("evil") || off.contains("<script"))
        XCTAssertTrue(off.contains("bold"))
        let on = md(src, { $0.rawHTML = true }).0
        XCTAssertTrue(on.contains("<b>bold</b>") && on.contains("<div>"))
        XCTAssertFalse(on.contains("evil") || on.contains("onclick") || on.contains("iframe"))
    }

    func testPicturesAndNotes() {
        var asked: [String] = []
        let (h, r) = md("![a](pic.png) ![b](https://x/y.png) ![c](../up.png)") { src in
            asked.append(src)
            if src.hasPrefix("https") { return .remote }
            if src.hasPrefix("..") { return .outside }
            return .embed("cid:picture1.png")
        }
        XCTAssertEqual(asked.count, 3)
        XCTAssertTrue(h.contains("<img src=\"cid:picture1.png\" alt=\"a\">"))
        XCTAssertTrue(r.notes.contains { $0.contains("internet") } && r.notes.contains { $0.contains("folder") })
    }

    func testMathFrontMatterTOC() {
        let (h, r) = md("---\ntitle: Hello\ntags: [a, b]\n---\n# One\n## Two\n## Three\n\nInline $x^2$ and\n\n$$\n\\frac{a}{b}\n$$")
        XCTAssertTrue(r.hasMath)
        XCTAssertTrue(h.contains("<msup><mi>x</mi><mn>2</mn></msup>"))
        XCTAssertTrue(h.contains("<mfrac>"))
        XCTAssertTrue(h.contains("<th>title</th><td>Hello</td>"))
        XCTAssertTrue(h.contains("<nav class=\"toc\">") && h.contains("href=\"#three\""))
        XCTAssertTrue(md("Costs $5 and $10").0.contains("$5 and $10"), "prices aren't math")
    }

    func testMathML() {
        let m = TeXMath.mathML("\\sum_{i=1}^{n} \\alpha_i \\leq \\sqrt{x} \\unknowncmd", display: true)
        XCTAssertTrue(m.contains("<munderover><mo largeop=\"true\">∑</mo>"))
        XCTAssertTrue(m.contains("<mi>α</mi>") && m.contains("<mo>≤</mo>") && m.contains("<msqrt>"))
        XCTAssertTrue(m.contains("\\unknowncmd"), "an unknown command is shown, not dropped")
        XCTAssertTrue(TeXMath.mathML("\\begin{pmatrix} a & b \\\\ c & d \\end{pmatrix}", display: true).contains("<mtr><mtd><mi>a</mi></mtd><mtd><mi>b</mi></mtd></mtr>"))
    }

    func testYAML() {
        let n = SimpleYAML.parse("a: 1\nb:\n  c: two\nlist:\n  - x\n  - y")
        XCTAssertEqual(n, .map([("a", .scalar("1")), ("b", .map([("c", .scalar("two"))])), ("list", .list([.scalar("x"), .scalar("y")]))]))
        XCTAssertNil(SimpleYAML.parse("just text without colon"))
    }
}

final class DataPreviewTests: XCTestCase {
    func testOrderedJSON() throws {
        let v = try OrderedJSON.parse("{\"z\": 1, \"a\": [true, null, \"s\"], // note\n \"m\": {},}")
        guard case .object(let m) = v else { return XCTFail() }
        XCTAssertEqual(m.map(\.key), ["z", "a", "m"], "keys keep their order")
        XCTAssertEqual(OrderedJSON.pretty(v), "{\n  \"z\": 1,\n  \"a\": [\n    true,\n    null,\n    \"s\"\n  ],\n  \"m\": {}\n}")
        XCTAssertThrowsError(try OrderedJSON.parse("{\"a\": }")) { e in XCTAssertEqual((e as? OrderedJSON.Failure)?.line, 1) }
        let t = OrderedJSON.tree(v)
        XCTAssertTrue(t.html.contains("<details class=\"jnode\" open>") && t.html.contains("3 keys"))
        XCTAssertEqual(t.total, 7)
    }

    func testCSV() {
        XCTAssertEqual(CSVTable.delimiter(for: "a;b;c\n1;2;3", fileExtension: "csv"), ";")
        let p = CSVTable.parse("name,note\n\"Smith, J\",\"say \"\"hi\"\"\"\nx,\"multi\nline\"\n", delimiter: ",", limit: 2)
        XCTAssertEqual(p.total, 3)
        XCTAssertEqual(p.rows.count, 2)
        XCTAssertEqual(p.rows[1], ["Smith, J", "say \"hi\""])
        let h = CSVTable.html([["n", "v"], ["a", "1"], ["b", "2.5"]], header: true)
        XCTAssertTrue(h.contains("<th class=\"num\">v</th>") && h.contains("<td class=\"num\">2.5</td>"))
    }

    func testHexDumpAndPlist() throws {
        XCTAssertTrue(BinaryText.hexDump(Data("ABC".utf8)).hasPrefix("00000000  41 42 43"))
        let bin = try PropertyListSerialization.data(fromPropertyList: ["k": 1], format: .binary, options: 0)
        XCTAssertTrue(BinaryText.plistAsXML(bin)?.contains("<key>k</key>") == true)
        XCTAssertNotNil(BinaryText.prettyXML("<a><b>x</b></a>"))
        XCTAssertNil(BinaryText.prettyXML("<a><b></a>"))
    }
}

final class PictureFormatTests: XCTestCase {
    func testSVGInspection() {
        let i = SVGInfo.inspect("<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"20mm\" height=\"10mm\"><script>x()</script><image href=\"http://x/y.png\"/><rect onclick=\"z()\" width=\"5\" height=\"5\"/></svg>")
        XCTAssertNil(i.error)
        XCTAssertEqual(i.width!, 75.59, accuracy: 0.01)
        XCTAssertTrue(i.hasScript && i.hasExternal)
        XCTAssertNotNil(i.notice)
        XCTAssertFalse(i.safe.contains("script") || i.safe.contains("onclick") || i.safe.contains("http://x"))
        XCTAssertTrue(i.safe.contains("viewBox=\"0 0 75.591 37.795\""), "a viewBox is made from width and height")
        let plain = SVGInfo.inspect("<svg viewBox=\"0 0 40 20\"><image href=\"data:image/png;base64,AAAA\"/></svg>")
        XCTAssertNil(plain.notice, "embedded pictures are fine")
        XCTAssertEqual(plain.displaySize?.0, 40)
        XCTAssertNotNil(SVGInfo.inspect("<svg><g></svg>").error)
        XCTAssertNotNil(SVGInfo.inspect("hello").error)
    }

    func testQOIDecoding() throws {
        // 2×1: one red pixel (QOI_OP_RGB), then a run of 1.
        let bytes: [UInt8] = Array("qoif".utf8) + [0, 0, 0, 2, 0, 0, 0, 1, 4, 0] + [0xFE, 255, 0, 0] + [0xC0] + [0, 0, 0, 0, 0, 0, 0, 1]
        let img = try QOI.decode(Data(bytes))
        XCTAssertEqual(img.width, 2)
        XCTAssertTrue(img.pixel(0, 0) == (255, 0, 0, 255))
        XCTAssertTrue(img.pixel(1, 0) == (255, 0, 0, 255))
        XCTAssertNotNil(img.pngData())
        XCTAssertThrowsError(try QOI.decode(Data("nope".utf8)))
    }

    func testGCodePictures() {
        let png = Data([0x89, 0x50, 0x4E, 0x47, 1, 2, 3])
        let b64 = png.base64EncodedString()
        let g = "; generated by TestSlicer 1.0\n; thumbnail begin 16x16 \(b64.count)\n; \(b64)\n; thumbnail end\n; thumbnail begin 32x32 \(b64.count)\n; \(b64)\n; thumbnail end\nG1 X10\n"
        let pics = GCode.pictures(Data(g.utf8))
        XCTAssertEqual(pics.count, 2)
        XCTAssertEqual(GCode.best(pics)?.width, 32)
        XCTAssertEqual(pics[0].data, png)
        XCTAssertEqual(GCode.facts(Data(g.utf8)).first, "generated by TestSlicer 1.0")
        // Binary G-code: header, one thumbnail block (PNG 8×4), one G-code block.
        var bg: [UInt8] = Array("GCDE".utf8) + [1, 0, 0, 0] + [0, 0]
        func u16(_ v: Int) -> [UInt8] { [UInt8(v & 0xFF), UInt8(v >> 8)] }
        func u32(_ v: Int) -> [UInt8] { [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8(v >> 24)] }
        bg += u16(5) + u16(0) + u32(png.count) + u16(0) + u16(8) + u16(4) + Array(png)
        bg += u16(1) + u16(0) + u32(3) + u16(0) + Array("G28".utf8)
        let res = GCode.binaryPictures(Data(bg))
        XCTAssertTrue(res.valid)
        XCTAssertEqual(res.pictures.first?.width, 8)
        XCTAssertEqual(res.pictures.first?.data, png)
        XCTAssertFalse(GCode.binaryPictures(Data("text".utf8)).valid)
    }

    func cube() -> String {
        // Two triangles of a square, enough to render.
        "solid t\nfacet normal 0 0 1\nouter loop\nvertex 0 0 0\nvertex 10 0 0\nvertex 10 10 5\nendloop\nendfacet\nfacet normal 0 0 1\nouter loop\nvertex 0 0 0\nvertex 10 10 5\nvertex 0 10 5\nendloop\nendfacet\nendsolid t\n"
    }

    func testMeshFilesAndRendering() throws {
        let m = try MeshFile.stl(Data(cube().utf8))
        XCTAssertEqual(m.triangleCount, 2)
        // Binary STL with a size that doesn't match its count is damaged.
        var bin = [UInt8](repeating: 0, count: 80) + [3, 0, 0, 0] + [UInt8](repeating: 0, count: 50)
        XCTAssertThrowsError(try MeshFile.stl(Data(bin))) { XCTAssertEqual($0 as? MeshFile.Failure, .damaged) }
        bin = [UInt8](repeating: 0, count: 80) + [0, 0, 0, 0]
        XCTAssertThrowsError(try MeshFile.stl(Data(bin))) { XCTAssertEqual($0 as? MeshFile.Failure, .empty) }
        let o = try MeshFile.obj(Data("v 0 0 0\nv 1 0 0\nv 1 1 0\nv 0 1 0\nf 1 2 3 4\n".utf8))
        XCTAssertEqual(o.triangleCount, 2, "a quad becomes two triangles")
        let img = MeshRenderer.render(m, width: 64, height: 64, color: (1, 0.79, 0.14))
        XCTAssertEqual(img.pixel(32, 32).3, 255, "the model fills the middle")
        XCTAssertEqual(img.pixel(0, 0).3, 0, "the background is transparent")
    }

    func testPictureSniffing() {
        XCTAssertEqual(PictureSniffer.mime(Data([0x89, 0x50, 0x4E, 0x47, 0, 0])), "image/png")
        XCTAssertEqual(PictureSniffer.mime(Data("<?xml?><svg>".utf8)), "image/svg+xml")
        XCTAssertNil(PictureSniffer.mime(Data("plain".utf8)))
    }
}

final class PreviewRendererTests: XCTestCase {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("PreviewTests-\(getpid())")
    override func setUp() { try? FileManager.default.createDirectory(at: dir.appendingPathComponent("sub"), withIntermediateDirectories: true) }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    func render(_ name: String, _ text: String, _ f: (inout PreviewSettings) -> Void = { _ in }) -> PreviewPage {
        var s = PreviewSettings()
        f(&s)
        let url = dir.appendingPathComponent(name)
        try? Data(text.utf8).write(to: url)
        return PreviewRenderer.render(PreviewRequest(url: url, settings: s))
    }

    func testCodePreview() {
        let p = render("a.swift", "let x = 1\n")
        XCTAssertFalse(p.fallBackToSystem)
        XCTAssertEqual(p.kind, "Swift")
        XCTAssertTrue(p.html.contains("<div class=\"l\" data-n=\"1\"><span class=\"k\">let</span>"))
        XCTAssertFalse(p.html.contains("data-n=\"2\""), "no empty last line after the final newline")
        XCTAssertTrue(p.html.contains("prefers-color-scheme: dark"), "both appearances, so an open preview redraws when it changes")
        XCTAssertFalse(p.html.contains("<script"))
        let unknown = render("notes.xyz", "hello")
        XCTAssertEqual(unknown.kind, "Plain text")
        XCTAssertTrue(render("z.py", "x", { $0.lineNumbers = .zeroFilled }).html.contains("data-n=\"1\""))
    }

    func testSizeLimitShowsTheStart() {
        let big = String(repeating: "line of text\n", count: 200)
        let p = render("big.txt", big) { $0.sizeLimitKB = 1 }
        XCTAssertTrue(p.notes.contains { $0.contains("first") }, "says only the start is shown")
        XCTAssertTrue(p.html.contains("line of text"))
    }

    func testEmptyBinaryAndOff() {
        XCTAssertTrue(render("e.txt", "").notes.contains(L("This file is empty.")))
        let url = dir.appendingPathComponent("blob.bin")
        try? Data([0, 1, 2, 0, 0, 5, 0, 0, 9, 9, 0, 0, 0, 0, 1, 1]).write(to: url)
        XCTAssertTrue(PreviewRenderer.render(PreviewRequest(url: url, settings: PreviewSettings())).fallBackToSystem, "binary files go back to macOS by default")
        var s = PreviewSettings(); s.binaries = .hexDump
        XCTAssertTrue(PreviewRenderer.render(PreviewRequest(url: url, settings: s)).html.contains("00000000"))
        XCTAssertTrue(render("a.swift", "x") { $0.enabled = false }.fallBackToSystem)
        XCTAssertTrue(render("a.md", "x") { $0.previewsOff = ["markdown"] }.fallBackToSystem)
        XCTAssertTrue(render("a.swift", "x") { $0.previewsOff = ["swift"] }.fallBackToSystem, "per-language switches")
    }

    func testJSONTreeAndInvalid() {
        XCTAssertTrue(render("d.json", "{\"a\": 1}").html.contains("class=\"json hl\""))
        let bad = render("d.json", "{\"a\": }")
        XCTAssertTrue(bad.notes.contains { $0.contains("isn't valid JSON") && $0.contains("unformatted") })
        XCTAssertTrue(render("d.xml", "<a><b></a>", { $0.prettyPrint = true }).notes.contains { $0.contains("couldn't be formatted") })
    }

    func testMarkdownLocalPicturesStayInTheFolder() throws {
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 0])
        try png.write(to: dir.appendingPathComponent("sub/pic.png"))
        try png.write(to: dir.deletingLastPathComponent().appendingPathComponent("outside-\(getpid()).png"))
        try Data("not a picture".utf8).write(to: dir.appendingPathComponent("fake.png"))
        defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent().appendingPathComponent("outside-\(getpid()).png")) }
        let p = render("doc.md", "![in](sub/pic.png) ![out](../outside-\(getpid()).png) ![fake](fake.png) ![gone](none.png)")
        XCTAssertEqual(p.attachments.count, 1, "only the picture inside the folder is embedded")
        XCTAssertTrue(p.html.contains("src=\"cid:picture1.png\""))
        XCTAssertTrue(p.notes.contains { $0.contains("document's folder") })
        XCTAssertTrue(p.notes.contains { $0.contains("aren't pictures") })
        XCTAssertTrue(p.html.contains("Not found: none.png"))
        let off = render("doc2.md", "![in](sub/pic.png)") { $0.markdown.localImages = false }
        XCTAssertTrue(off.attachments.isEmpty && off.notes.contains { $0.contains("Local pictures") })
        let inline = { () -> PreviewPage in
            var r = PreviewRequest(url: self.dir.appendingPathComponent("doc.md"), settings: PreviewSettings())
            r.inlinePictures = true
            return PreviewRenderer.render(r)
        }()
        XCTAssertTrue(inline.html.contains("data:image/png;base64,"))
    }

    func testCSVAndSVGPages() {
        let csv = render("t.csv", "a,b\n1,2\n3,4\n") { $0.csvRowLimit = 1 }
        XCTAssertTrue(csv.notes.contains { $0.contains("first 1 of 2") })
        let svg = render("d.svg", "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"100\" height=\"50\"><script/></svg>")
        XCTAssertEqual(svg.attachments.count, 1)
        XCTAssertTrue(svg.html.contains("width:100px;"), "drawn at its declared size")
        XCTAssertTrue(svg.html.contains("max-width:100%"), "shrinks to fit, never grows")
        XCTAssertTrue(svg.notes.contains { $0.contains("left out") })
        XCTAssertTrue(render("bad.svg", "<svg><g></svg>").notes.contains { $0.contains("error on line") })
    }

    func testDamagedSTLSaysSo() {
        let url = dir.appendingPathComponent("broken.stl")
        try? Data([UInt8](repeating: 0, count: 80) + [9, 0, 0, 0] + [UInt8](repeating: 1, count: 10)).write(to: url)
        let p = PreviewRenderer.render(PreviewRequest(url: url, settings: PreviewSettings()))
        XCTAssertTrue(p.notes.contains { $0.contains("damaged") })
    }

    func testSettingsFileKeepsDefaultsAndReportsDamage() {
        let r = PreviewSettings.read(Data("{\"fontSize\": 18, \"markdown\": {\"footnotes\": false}, \"overrides\": {\"swift\": {\"language\": \"c\"}}}".utf8))
        XCTAssertFalse(r.damaged)
        XCTAssertEqual(r.settings.fontSize, 18)
        XCTAssertFalse(r.settings.markdown.footnotes)
        XCTAssertTrue(r.settings.markdown.tables, "missing keys take their defaults")
        XCTAssertEqual(r.settings.override("swift").language, "c")
        XCTAssertTrue(PreviewSettings.read(Data("{oops".utf8)).damaged)
    }

    func testThemesAndRules() {
        var s = PreviewSettings()
        var t = CodeTheme.builtIns[0]
        t.id = s.newThemeID(from: "paper"); t.name = "Mine"; t.builtIn = false
        s.userThemes.append(t)
        s.themeLight = t.id
        var o = FormatOverride(); o.themeDark = t.id
        s.overrides["python"] = o
        XCTAssertEqual(s.usesOfTheme(t.id).count, 2)
        s.deleteTheme(t.id)
        XCTAssertEqual(s.themeLight, "paper", "a deleted theme falls back to the built-in one")
        XCTAssertEqual(s.override("python").themeDark, "")
        XCTAssertNotNil(CodeTheme.imported(t.exported()))
        XCTAssertNil(CodeTheme.imported(Data("{\"x\":1}".utf8)))
        XCTAssertTrue(NameRule(pattern: "*.conf", language: "ini").matches("nginx.CONF"))
        XCTAssertFalse(NameRule(pattern: "*.conf", caseSensitive: true, language: "ini").matches("nginx.CONF"))
        XCTAssertTrue(NameRule(pattern: "^Jenkins", regex: true, language: "groovy").matches("Jenkinsfile.prod"))
    }

    func testFormatsTableAndVerdicts() {
        XCTAssertEqual(PreviewFormats.all.count, 21)
        XCTAssertEqual(PreviewFormats.format(forFileName: "x.MD").id, "markdown")
        XCTAssertEqual(PreviewFormats.format(forFileName: "Makefile").id, "code")
        XCTAssertEqual(PreviewFormats.format(forFileName: "blob").id, "other")
        let s = PreviewSettings()
        XCTAssertEqual(PreviewCheck.verdict(fileName: "a.ts", typeID: "public.mpeg-2-transport-stream", conforms: ["public.movie"], settings: s, bundleID: "b").kind, .systemOnly)
        XCTAssertEqual(PreviewCheck.verdict(fileName: "a.md", typeID: "net.daringfireball.markdown", conforms: ["public.plain-text"], settings: s, bundleID: "b").kind, .ours)
        XCTAssertEqual(PreviewCheck.verdict(fileName: "a.json", typeID: "public.json", conforms: ["public.text"], settings: s, bundleID: "b").kind, .oursUnlessReserved)
        XCTAssertEqual(PreviewCheck.verdict(fileName: "a.rs", typeID: "dyn.abc", conforms: ["public.data"], settings: s, bundleID: "b").language, "Rust")
        XCTAssertEqual(PreviewCheck.verdict(fileName: "a.rs", typeID: "com.other.rust", conforms: ["public.content"], settings: s, bundleID: "b").kind, .unclaimed)
        XCTAssertEqual(PreviewCheck.verdict(fileName: "a.qoi", typeID: "b.qoi", conforms: ["public.image"], settings: s, bundleID: "b").kind, .ours)
        let out = "+    org.example.QLMarkdown.Ext(1.0)\tA-B\t2024-01-01\t/Applications/QLMarkdown.app/Contents/PlugIns/Ext.appex\n-    com.apple.qlpreview(1)\tC\t2024\t/System/x.appex\n     b.preview.code(0.1)\tD\t2024\t/Applications/T.app/x.appex\n"
        let others = PreviewCheck.otherExtensions(pluginkitOutput: out, ourPrefix: "b.")
        XCTAssertEqual(others.map(\.bundleID), ["org.example.QLMarkdown.Ext"])
        XCTAssertTrue(others[0].competes && others[0].enabled)
    }

    func testCLIOptions() throws {
        let o = try PreviewCLI.parseRender(["f.swift", "--appearance", "dark", "--wrap", "none", "--line-numbers", "off", "--as", "python"], settings: PreviewSettings())
        XCTAssertEqual(o.file, "f.swift")
        XCTAssertEqual(o.settings.appearance, .dark)
        XCTAssertEqual(o.settings.wrap, WrapMode.none)
        XCTAssertEqual(o.settings.lineNumbers, .hidden)
        XCTAssertEqual(o.forceFormat, "python")
        XCTAssertThrowsError(try PreviewCLI.parseRender(["--wrap", "zig"], settings: PreviewSettings()))
        XCTAssertThrowsError(try PreviewCLI.parseRender([], settings: PreviewSettings()))
        XCTAssertTrue(PreviewCLI.formatsText(json: false, bundleID: "b").contains("Markdown"))
    }

    func testThumbnails() {
        let url = dir.appendingPathComponent("t.stl")
        try? Data(PictureFormatTests().cube().utf8).write(to: url)
        if case .image(let cg) = PreviewThumbnails.make(url: url, data: nil, settings: PreviewSettings(), maxPixels: 128) { XCTAssertEqual(cg.width, 128) } else { XCTFail("STL thumbnail") }
        let md = dir.appendingPathComponent("t.md")
        try? Data("# Hi".utf8).write(to: md)
        if case .image = PreviewThumbnails.make(url: md, data: nil, settings: PreviewSettings(), maxPixels: 128) { XCTFail("text thumbnails are off by default") }
        var s = PreviewSettings(); s.thumbnails.append("markdown")
        if case .none = PreviewThumbnails.make(url: md, data: nil, settings: s, maxPixels: 128) { XCTFail("text thumbnail when switched on") }
    }
}
