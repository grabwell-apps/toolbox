import Foundation
import XCTest
@testable import ToolboxCore

/// Every Mermaid diagram kind is read and drawn by our own code (T-P5.10).
final class MermaidKindsTests: XCTestCase {
    func testEverySampleKindIsDetectedAndDrawn() throws {
        XCTAssertEqual(Set(PreviewSamples.mermaid.map(\.kind)), Set(Mermaid.Kind.allCases), "a sample for every kind")
        for m in PreviewSamples.mermaid {
            XCTAssertEqual(Mermaid.kind(m.text), m.kind, m.name)
            let svg = try XCTUnwrap(Mermaid.svg(m.text), m.name)
            XCTAssertTrue(svg.hasPrefix("<svg") && svg.hasSuffix("</svg>"), m.name)
            XCTAssertFalse(svg.contains("<script") || svg.contains("href") || svg.contains("NaN") || svg.contains("inf"), m.name)
            XCTAssertNotNil(try? XMLDocument(xmlString: svg), "\(m.name) is well-formed")
        }
        XCTAssertEqual(Mermaid.kind("%%{init: {}}%%\ngitGraph:\n commit"), .gitGraph)
        XCTAssertEqual(Mermaid.kind("xychart-beta horizontal\n bar [1]"), .xyChart)
        XCTAssertNil(Mermaid.svg("pie\n"), "a known kind with nothing in it isn't drawn")
    }

    func testClassDiagram() throws {
        let d = try XCTUnwrap(Mermaid.ClassDiagram.parse(PreviewSamples.mermaid(.classDiagram)))
        XCTAssertEqual(d.classes.map(\.id), ["Animal", "Dog", "Kennel", "Cat", "Bone"])
        XCTAssertEqual(d.classes[0].annotation, "abstract")
        XCTAssertEqual(d.classes[0].fields, ["+String name", "+int age"])
        XCTAssertEqual(d.classes[0].methods, ["+makeSound() void"])
        XCTAssertEqual(d.classes[3].methods, ["+purr()"])
        XCTAssertEqual(d.relations.count, 4)
        XCTAssertEqual(d.relations[0].startMark, "mt")
        XCTAssertEqual(d.relations[2].startMark, "mh")
        XCTAssertEqual(d.relations[2].fromCard, "1")
        XCTAssertEqual(d.relations[2].toCard, "*")
        XCTAssertEqual(d.relations[2].label, "houses")
        XCTAssertTrue(d.relations[3].dotted && d.relations[3].endMark == "mv")
        let svg = d.svg()
        XCTAssertTrue(svg.contains(">«abstract»<") && svg.contains("url(#mt)") && svg.contains(">houses<"))
        XCTAssertEqual(Mermaid.ClassDiagram.parse("classDiagram\nclass List~T~")?.classes.first?.label, "List<T>")
    }

    func testStateDiagram() throws {
        let d = try XCTUnwrap(Mermaid.StateDiagram.parse(PreviewSamples.mermaid(.state)))
        XCTAssertEqual(d.states.first { $0.id == "Checking" }?.kind, .composite)
        XCTAssertEqual(d.states.first { $0.id == "Reading" }?.parent, "Checking")
        XCTAssertEqual(d.states.first { $0.id == "decide" }?.kind, .choice)
        XCTAssertEqual(d.states.filter { $0.kind == .start }.count, 2, "the composite has its own start")
        XCTAssertEqual(d.transitions.first { $0.from == "Idle" }?.label, "file chosen")
        let svg = d.svg()
        XCTAssertTrue(svg.contains(">Checking<") && svg.contains(">file chosen<") && svg.contains("<polygon"))
        let named = try XCTUnwrap(Mermaid.StateDiagram.parse("stateDiagram\nstate \"Waiting for input\" as W\nW : nothing typed\nW --> [*]"))
        XCTAssertEqual(named.states[0].label, "Waiting for input")
        XCTAssertEqual(named.states[0].descriptions, ["nothing typed"])
    }

    func testERDiagram() throws {
        let d = try XCTUnwrap(Mermaid.ERDiagram.parse(PreviewSamples.mermaid(.er)))
        XCTAssertEqual(d.entities.map(\.id), ["CUSTOMER", "ORDER", "LINE-ITEM", "DELIVERY-ADDRESS"])
        XCTAssertEqual(d.relations[0].fromEnd, .exactlyOne)
        XCTAssertEqual(d.relations[0].toEnd, .zeroOrMore)
        XCTAssertEqual(d.relations[1].toEnd, .oneOrMore)
        XCTAssertFalse(d.relations[2].identifying)
        XCTAssertEqual(d.entities[0].attributes.map(\.name), ["name", "email"])
        XCTAssertEqual(d.entities[0].attributes[1].keys, "PK")
        XCTAssertTrue(d.svg().contains(">places<") && d.svg().contains(">PK<"))
    }

    func testRequirementC4ArchitectureBlock() throws {
        let r = try XCTUnwrap(Mermaid.RequirementDiagram.parse(PreviewSamples.mermaid(.requirement)))
        XCTAssertEqual(r.items.map(\.id), ["fast_preview", "preview_core"])
        XCTAssertEqual(r.relations, [.init(from: "preview_core", to: "fast_preview", type: "satisfies")])
        XCTAssertTrue(r.svg().contains("Risk: medium") && r.svg().contains("«satisfies»"))

        let c = try XCTUnwrap(Mermaid.C4.parse(PreviewSamples.mermaid(.c4)))
        XCTAssertEqual(c.elements.map(\.alias), ["user", "ql", "toolbox", "files"])
        XCTAssertEqual(c.elements[3].boundary, "b0")
        XCTAssertTrue(c.elements[3].external)
        XCTAssertEqual(c.rels.count, 3)
        XCTAssertEqual(c.rels[2].technology, "read only")
        XCTAssertTrue(c.svg().contains(">This Mac<") && c.svg().contains(">Previews in context<"))
        XCTAssertEqual(Mermaid.arguments(#"a, "Uses, often", $tags="x""#), ["a", "Uses, often"])

        let a = try XCTUnwrap(Mermaid.Architecture.parse(PreviewSamples.mermaid(.architecture)))
        XCTAssertEqual(a.items.count, 4)
        XCTAssertEqual(a.groups.map(\.id), ["mac"])
        let g = a.grid()
        XCTAssertEqual(g["preview"]!.0, g["finder"]!.0 + 1, "R --> L puts the target to the right")
        XCTAssertEqual(g["disk"]!.1, g["preview"]!.1 + 1, "B --> T puts the target below")
        XCTAssertTrue(a.svg().contains(">Preview core<"))

        let b = try XCTUnwrap(Mermaid.BlockDiagram.parse(PreviewSamples.mermaid(.block)))
        XCTAssertEqual(b.columns, 3)
        XCTAssertEqual(b.items.count, 4)
        XCTAssertEqual(b.items[3], .block(id: "d", label: "Settings", shape: .rect, span: 3))
        XCTAssertEqual(b.edges.count, 2)
        let nested = try XCTUnwrap(Mermaid.BlockDiagram.parse("block-beta\ncolumns 2\nblock:g:2\n  x y\nend\nspace z"))
        XCTAssertEqual(nested.items.count, 3)
        if case .group(let id, let span, _, let inner) = nested.items[0] { XCTAssertEqual(id, "g"); XCTAssertEqual(span, 2); XCTAssertEqual(inner.count, 2) } else { XCTFail() }
    }

    func testGantt() throws {
        let g = try XCTUnwrap(Mermaid.Gantt.parse(PreviewSamples.mermaid(.gantt)))
        XCTAssertEqual(g.title, "Release plan")
        XCTAssertEqual(g.tasks.map(\.name), ["Previews", "Diagrams", "Tests", "Release"])
        XCTAssertTrue(g.tasks[0].done && g.tasks[1].active && g.tasks[2].critical && g.tasks[3].milestone)
        XCTAssertEqual(g.tasks[1].start, g.tasks[0].end, "after p1 starts when p1 ends")
        XCTAssertEqual(g.tasks[0].end.timeIntervalSince(g.tasks[0].start), 10 * 86400)
        XCTAssertEqual(g.tasks[3].start, g.tasks[2].end)
        XCTAssertEqual(Mermaid.Gantt.duration("1w"), 604800)
        XCTAssertEqual(Mermaid.Gantt.duration("12h"), 43200)
        XCTAssertNil(Mermaid.Gantt.duration("soon"))
        XCTAssertEqual(Mermaid.Gantt.axisPattern("%d %b"), "dd MMM")
        let other = try XCTUnwrap(Mermaid.Gantt.parse("gantt\ndateFormat DD/MM/YYYY\nA :a, 01/02/2026, 03/02/2026\nB :2d"))
        XCTAssertEqual(other.tasks[0].end.timeIntervalSince(other.tasks[0].start), 2 * 86400)
        XCTAssertEqual(other.tasks[1].start, other.tasks[0].end, "a task with only a length follows the one before")
        XCTAssertTrue(g.svg().contains(">Release plan<") && g.svg().contains(">Build<"))
    }

    func testCharts() throws {
        let p = try XCTUnwrap(Mermaid.Pie.parse(PreviewSamples.mermaid(.pie)))
        XCTAssertEqual(p.title, "Files previewed")
        XCTAssertTrue(p.showData)
        XCTAssertEqual(p.slices.map(\.value), [42, 31, 17, 10])
        XCTAssertTrue(p.svg().contains(">42%<") && p.svg().contains(">Markdown [42]<"))
        XCTAssertEqual(Mermaid.Pie.parse("pie title Pets\n\"Dogs\" : 3")?.title, "Pets")
        XCTAssertTrue(Mermaid.Pie.parse("pie\n\"All\" : 1")!.svg().contains("<circle"), "one slice is a full circle")

        let j = try XCTUnwrap(Mermaid.Journey.parse(PreviewSamples.mermaid(.journey)))
        XCTAssertEqual(j.tasks.map(\.score), [5, 3, 5, 2])
        XCTAssertEqual(j.tasks[2].actors, ["Me", "Cat"])
        XCTAssertEqual(j.tasks[3].section, "Read it")

        let t = try XCTUnwrap(Mermaid.Timeline.parse(PreviewSamples.mermaid(.timeline)))
        XCTAssertEqual(t.periods.map(\.name), ["November", "December", "January"])
        XCTAssertEqual(t.periods[1].events, ["Previews", "Diagrams"])
        XCTAssertEqual(t.periods[2].section, "2027")

        let q = try XCTUnwrap(Mermaid.Quadrant.parse(PreviewSamples.mermaid(.quadrant)))
        XCTAssertEqual(q.quadrants, ["Plan", "Do now", "Later", "Skip"])
        XCTAssertEqual(q.points.map(\.label), ["Previews", "Zones", "Colour picker"])
        XCTAssertEqual(q.xLow, "Low effort")

        let x = try XCTUnwrap(Mermaid.XYChart.parse(PreviewSamples.mermaid(.xyChart)))
        XCTAssertEqual(x.categories, ["Sep", "Oct", "Nov", "Dec"])
        XCTAssertEqual(x.yTitle, "Previews")
        XCTAssertEqual(x.series.map(\.bar), [true, false])
        XCTAssertEqual(x.series[0].values, [40, 65, 80, 110])
        XCTAssertTrue(x.svg().contains("<polyline"))
        XCTAssertEqual(Mermaid.XYChart.parse("xychart-beta\nx-axis 1 --> 5\nline [1,2,3,4,5]")?.categories, ["1", "2", "3", "4", "5"])
        XCTAssertEqual(Mermaid.ticks(0, 120), [0, 25, 50, 75, 100, 125].filter { $0 <= 120 })

        let r = try XCTUnwrap(Mermaid.Radar.parse(PreviewSamples.mermaid(.radar)))
        XCTAssertEqual(r.axes.map(\.label), ["Speed", "Ease", "Looks", "Power", "Privacy"])
        XCTAssertEqual(r.curves[1].values, [5, 4, 3, 4, 5])
        XCTAssertEqual(r.maximum, 5)
        XCTAssertEqual(Mermaid.Radar.parse("radar-beta\naxis a, b, c\ncurve x{b: 2, a: 1}")?.curves[0].values, [1, 2, 0])
        XCTAssertNil(Mermaid.Radar.parse("radar-beta\naxis a, b"), "a radar needs three axes")

        let s = try XCTUnwrap(Mermaid.Sankey.parse(PreviewSamples.mermaid(.sankey)))
        XCTAssertEqual(s.flows.count, 7)
        XCTAssertEqual(Mermaid.Sankey.csv(#""A, Inc",B,3"#), ["A, Inc", "B", "3"])
        XCTAssertTrue(s.svg().contains(">Files 100<"))

        let tm = try XCTUnwrap(Mermaid.Treemap.parse(PreviewSamples.mermaid(.treemap)))
        XCTAssertEqual(tm.roots.count, 1)
        XCTAssertEqual(tm.roots[0].total, 115)
        XCTAssertEqual(tm.roots[0].children.map(\.name), ["Documents", "Pictures", "Apps"])
        let pieces = Mermaid.Treemap.split(tm.roots[0].children.map { ($0, $0.total) }, (0, 0, 100, 100))
        XCTAssertEqual(pieces.map { $0.1.w * $0.1.h }.reduce(0, +), 10000, accuracy: 0.01, "the pieces fill the space")

        let pk = try XCTUnwrap(Mermaid.Packet.parse(PreviewSamples.mermaid(.packet)))
        XCTAssertEqual(pk.fields.map(\.start), [0, 16, 32, 48, 64])
        XCTAssertEqual(Mermaid.Packet.parse("packet-beta\n+8: \"A\"\n+24: \"B\"")?.fields.map(\.end), [7, 31])
    }

    func testTrees() throws {
        let g = try XCTUnwrap(Mermaid.GitGraph.parse(PreviewSamples.mermaid(.gitGraph)))
        XCTAssertEqual(g.branches, ["main", "previews"])
        XCTAssertEqual(g.commits.count, 7)
        XCTAssertEqual(g.commits[2].branch, "previews")
        XCTAssertEqual(g.commits[2].parents, ["2"], "a branch starts from the commit it was made at")
        XCTAssertEqual(g.commits[3].tag, "v0.1")
        let merge = g.commits[5]
        XCTAssertTrue(merge.merge)
        XCTAssertEqual(merge.parents, ["5", "diagrams"])
        XCTAssertEqual(g.commits[6].type, "HIGHLIGHT")
        XCTAssertTrue(g.svg().contains(">v0.1<") && g.svg().contains(">previews<"))

        let m = try XCTUnwrap(Mermaid.Mindmap.parse(PreviewSamples.mermaid(.mindmap)))
        XCTAssertEqual(m.root.text, "Toolbox")
        XCTAssertEqual(m.root.shape, .circle)
        XCTAssertEqual(m.root.children.map(\.text), ["Previews", "Windows", "Files", "Network"])
        XCTAssertEqual(m.root.children[0].children.count, 3)
        XCTAssertEqual(Mermaid.Mindmap.node("b))Bang((").shape, .bang)
        XCTAssertEqual(Mermaid.Mindmap.node("c)Cloud(").shape, .cloud)
        XCTAssertEqual(Mermaid.Mindmap.node("h{{Hex}}").text, "Hex")
        XCTAssertTrue(m.svg().contains(">Toolbox<"))

        let k = try XCTUnwrap(Mermaid.Kanban.parse(PreviewSamples.mermaid(.kanban)))
        XCTAssertEqual(k.columns.map(\.title), ["To do", "Doing", "Done"])
        XCTAssertEqual(k.columns[0].cards.count, 2)
        XCTAssertEqual(k.columns[1].cards[0].meta["ticket"], "T-10")
        XCTAssertEqual(k.columns[0].cards[0].meta["priority"], "High")

        let z = try XCTUnwrap(Mermaid.ZenUML.parse(PreviewSamples.mermaid(.zenuml)))
        XCTAssertEqual(z.participants.first?.actor, true)
        XCTAssertTrue(z.participants.map(\.id).contains("Preview"))
        XCTAssertTrue(z.steps.contains(.message(from: "User", to: "Finder", text: "select(file)", dotted: false, arrow: true, cross: false)))
        XCTAssertTrue(z.steps.contains(.message(from: "Finder", to: "Preview", text: "render(file)", dotted: false, arrow: true, cross: false)))
        XCTAssertTrue(z.steps.contains(.frameStart(kind: "alt", text: "text")))
        XCTAssertTrue(z.steps.contains(.frameElse(text: "else")))
        XCTAssertTrue(z.steps.contains { if case .message(_, _, "system", true, _, _) = $0 { return true }; return false }, "return is a dotted reply")
    }

    func testPreviewNotesAndMarkdown() {
        XCTAssertTrue(Mermaid.sourceNote("sparkleDiagram").contains("isn't drawn"))
        XCTAssertTrue(Mermaid.sourceNote("gantt\n").contains("couldn't be read"))
        var md = MarkdownRenderer(options: MarkdownOptions(), settings: PreviewSettings(), showFrontMatter: false, base: nil, picture: { _ in .missing })
        let html = md.render("```mermaid\n" + PreviewSamples.mermaid(.er) + "\n```\n")
        XCTAssertTrue(html.contains("<div class=\"mermaid\"><svg") && md.usesMermaid)
    }
}
