import AppKit
import Foundation
import XCTest
@testable import ToolboxCore

/// Quick Look previews round A: Mermaid diagrams drawn by our own code, the rich-text engine and RTF output, more
/// code languages.
final class PreviewsRoundATests: XCTestCase {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("PreviewsA-\(getpid())")
    override func setUp() { try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    func render(_ name: String, _ text: String, _ f: (inout PreviewSettings) -> Void = { _ in }) -> PreviewPage {
        var s = PreviewSettings()
        f(&s)
        let url = dir.appendingPathComponent(name)
        try? Data(text.utf8).write(to: url)
        return PreviewRenderer.render(PreviewRequest(url: url, settings: s))
    }

    func testFlowchartParse() throws {
        let fc = try XCTUnwrap(Mermaid.Flowchart.parse("""
        %% a comment
        flowchart LR
          A[Start] -->|yes| B{Ready?}
          B -- no --> C((Wait))
          B ==> D([Done]); C -.-> A
          D --- E[(Store)] & F>Flag]
          classDef hot fill:#f00
        """))
        XCTAssertEqual(fc.direction, "LR")
        XCTAssertEqual(fc.nodes.map(\.id), ["A", "B", "C", "D", "E", "F"])
        XCTAssertEqual(fc.nodes.map(\.shape), [.rect, .diamond, .circle, .stadium, .cylinder, .asymmetric])
        XCTAssertEqual(fc.nodes[1].text, "Ready?")
        XCTAssertEqual(fc.edges.count, 6)
        XCTAssertEqual(fc.edges[0].text, "yes")
        XCTAssertEqual(fc.edges[1].text, "no")
        XCTAssertTrue(fc.edges[2].thick && fc.edges[2].arrowEnd)
        XCTAssertTrue(fc.edges[3].dotted)
        XCTAssertFalse(fc.edges[4].arrowEnd, "--- has no arrow")
        let svg = fc.svg()
        XCTAssertTrue(svg.hasPrefix("<svg") && svg.contains("<polygon") && svg.contains("<circle") && svg.contains(">Ready?<"))
        XCTAssertFalse(svg.contains("<script"))
        XCTAssertNil(Mermaid.svg("sparkleDiagram\n a b"), "unknown kinds are shown as text")
        XCTAssertNotNil(Mermaid.svg("---\ntitle: x\n---\ngraph TD\nA-->B"))
    }

    func testLayersFollowTheFlow() throws {
        let fc = try XCTUnwrap(Mermaid.Flowchart.parse("graph TD\nA-->B\nB-->C\nC-->A"))
        let l = fc.layout()
        XCTAssertLessThan(l.pos["A"]!.y, l.pos["B"]!.y)
        XCTAssertLessThan(l.pos["B"]!.y, l.pos["C"]!.y, "a loop back to the start doesn't break the layers")
        let bt = try XCTUnwrap(Mermaid.Flowchart.parse("graph BT\nA-->B")).layout()
        XCTAssertGreaterThan(bt.pos["A"]!.y, bt.pos["B"]!.y)
    }

    func testSequence() throws {
        let sq = try XCTUnwrap(Mermaid.Sequence.parse("""
        sequenceDiagram
          actor U as User
          participant S as Server
          U->>S: Log in
          loop Every minute
            S-->>U: Ping
          end
          Note over U,S: Done
          S-xU: Closed
        """))
        XCTAssertEqual(sq.participants.map(\.name), ["User", "Server"])
        XCTAssertTrue(sq.participants[0].actor)
        XCTAssertEqual(sq.steps.count, 6)
        if case .message(_, _, let t, let dotted, _, _) = sq.steps[2] { XCTAssertEqual(t, "Ping"); XCTAssertTrue(dotted) } else { XCTFail() }
        let svg = sq.svg()
        XCTAssertTrue(svg.contains(">Log in<") && svg.contains(">loop<") && svg.contains("class=\"note\"") && svg.contains("url(#mx)"))
    }

    func testMermaidInPreviews() {
        let page = render("chart.mmd", "graph TD\nA[One]-->B[Two]")
        XCTAssertTrue(page.html.contains("<svg") && page.html.contains(">One<") && page.html.contains("Diagram source"))
        XCTAssertTrue(page.notes.isEmpty)
        let other = render("odd.mermaid", "sparkleDiagram\n\"a\": 1")
        XCTAssertFalse(other.html.contains("<svg"))
        XCTAssertTrue(other.notes.contains { $0.contains("isn't drawn") })
        let broken = render("pie.mermaid", "pie\n")
        XCTAssertTrue(broken.notes.contains { $0.contains("couldn't be read") }, "a known kind with nothing to draw says so")
        let md = render("doc.md", "# Title\n\n```mermaid\nsequenceDiagram\nA->>B: hi\n```\n")
        XCTAssertTrue(md.html.contains("<div class=\"mermaid\"><svg") && md.html.contains(".mermaid .node"))
    }

    func testRichTextEngine() throws {
        XCTAssertEqual(RichText.escape("a{b}\\c é 😀"), "a\\{b\\}\\\\c \\u233? \\u-10179?\\u-8704?")
        let code = render("main.swift", "let x = \"hi\" // note\n", { $0.engine = .richText })
        let rtf = try XCTUnwrap(code.rtf)
        XCTAssertTrue(rtf.hasPrefix("{\\rtf1") && rtf.contains("\\colortbl") && rtf.contains("let") && rtf.contains("\\par"))
        // The system can read what we write.
        let back = try NSAttributedString(data: Data(rtf.utf8), options: [.documentType: NSAttributedString.DocumentType.rtf], documentAttributes: nil)
        XCTAssertTrue(back.string.contains("let x = \"hi\" // note"))
        XCTAssertNil(render("main.swift", "let x = 1\n").rtf, "the web page engine makes no RTF")
        let md = render("readme.md", "# Hello\n\nSome **bold** and `code`.\n\n- one\n- two\n\n| a | b |\n|---|---|\n| 1 | 2 |\n", { $0.engine = .richText })
        let mdText = try NSAttributedString(data: Data(try XCTUnwrap(md.rtf).utf8), options: [.documentType: NSAttributedString.DocumentType.rtf], documentAttributes: nil).string
        XCTAssertTrue(mdText.contains("Hello") && mdText.contains("Some bold and code.") && mdText.contains("one") && mdText.contains("1\t2"), mdText)
        XCTAssertNil(render("data.csv", "a,b\n1,2\n", { $0.engine = .richText }).rtf, "tables stay web pages")
    }

    func testRenderCommandFormats() throws {
        let o = try PreviewCLI.parseRender(["x.swift", "--format", "rtf"], settings: PreviewSettings())
        XCTAssertTrue(o.rtf); XCTAssertEqual(o.settings.engine, .richText)
        XCTAssertTrue(try PreviewCLI.parseRender(["x.swift", "--out", "y.RTF"], settings: PreviewSettings()).rtf)
        var saved = PreviewSettings(); saved.engine = .richText
        XCTAssertEqual(try PreviewCLI.parseRender(["x.swift"], settings: saved).settings.engine, .web, "HTML output always uses the web page engine")
        XCTAssertThrowsError(try PreviewCLI.parseRender(["x.swift", "--format", "pdf"], settings: PreviewSettings()))
        XCTAssertEqual(PreviewCLI.outputURL(dir.path, for: "a.md", rtf: true)?.lastPathComponent, "a.md.rtf")
        // Settings saved before the engine existed still read.
        let old = try JSONSerialization.data(withJSONObject: ["appearance": "dark"])
        XCTAssertEqual(PreviewSettings.read(old).settings.engine, .web)
    }

    func testMoreLanguages() {
        XCTAssertGreaterThanOrEqual(SyntaxLanguages.all.count, 120)
        for (name, id) in [("top.vhd", "vhdl"), ("shader.wgsl", "wgsl"), ("lit.hlsl", "hlsl"), ("k.metal", "metal"), ("BUILD.bazel", "starlark"),
                           ("defs.bzl", "starlark"), ("player.gd", "gdscript"), ("notes.adoc", "asciidoc"), ("mod.wat", "wat"), ("a.ll", "llvm"),
                           ("app.coffee", "coffeescript"), ("q.kql", "kusto"), ("x.raku", "raku"), ("api.http", "http"), ("doc.typ", "typst")] {
            XCTAssertEqual(SyntaxLanguages.detect(fileName: name, firstLine: nil)?.id, id, name)
        }
        XCTAssertEqual(SyntaxLanguages.detect(fileName: "top.sv", firstLine: nil)?.id, "verilog")
        let lines = SyntaxHighlighter.htmlLines("entity counter is\nend counter;", language: SyntaxLanguages.language("vhdl"))
        XCTAssertTrue(lines[0].contains("<span class=\"k\">entity</span>"))
        // Every language's extensions are its own.
        var seen: [String: String] = [:]
        for l in SyntaxLanguages.all { for e in l.extensions { XCTAssertNil(seen[e], "\(e): \(seen[e] ?? "") and \(l.id)"); seen[e] = l.id } }
    }
}
