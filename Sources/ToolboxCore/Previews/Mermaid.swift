import Foundation

/// Mermaid diagrams drawn by our own code (previews run no scripts and fetch nothing). Every common kind is drawn:
/// flowcharts and sequence diagrams here; class, state, ER, requirement, C4, architecture and block diagrams in
/// `MermaidGraphs.swift`; Gantt, pie, journey, timeline, quadrant, XY, radar, Sankey, treemap and packet charts in
/// `MermaidCharts.swift`; git graphs, mind maps, kanban boards and ZenUML in `MermaidTrees.swift`. A kind we don't
/// know, or a text we can't read, returns nil and is shown as coloured source with a note. The result is an SVG that
/// takes its colours from the page (`currentColor` and CSS variables). Foundation only; compiled into the extensions.
public enum Mermaid {
    public enum Kind: String, Equatable, Sendable, CaseIterable {
        case flowchart, sequence, classDiagram, state, er, requirement, c4, architecture, block
        case gantt, pie, journey, timeline, quadrant, xyChart, radar, sankey, treemap, packet
        case gitGraph, mindmap, kanban, zenuml
    }

    static let keywords: [String: Kind] = [
        "graph": .flowchart, "flowchart": .flowchart, "flowchart-elk": .flowchart, "sequencediagram": .sequence,
        "classdiagram": .classDiagram, "classdiagram-v2": .classDiagram, "statediagram": .state, "statediagram-v2": .state,
        "erdiagram": .er, "requirementdiagram": .requirement, "c4context": .c4, "c4container": .c4, "c4component": .c4,
        "c4dynamic": .c4, "c4deployment": .c4, "architecture-beta": .architecture, "architecture": .architecture,
        "block-beta": .block, "block": .block, "gantt": .gantt, "pie": .pie, "journey": .journey, "timeline": .timeline,
        "quadrantchart": .quadrant, "xychart-beta": .xyChart, "xychart": .xyChart, "radar-beta": .radar, "radar": .radar,
        "sankey-beta": .sankey, "sankey": .sankey, "treemap-beta": .treemap, "treemap": .treemap, "packet-beta": .packet,
        "packet": .packet, "gitgraph": .gitGraph, "mindmap": .mindmap, "kanban": .kanban, "zenuml": .zenuml,
    ]

    /// The first word of a header line, lower-cased, without a trailing `:` or `;`.
    static func headWord(_ l: String) -> String {
        var w = l.split(separator: " ").first.map { String($0).lowercased() } ?? ""
        while w.hasSuffix(":") || w.hasSuffix(";") { w.removeLast() }
        return w
    }

    /// The kind of diagram a text holds (its first meaningful line), or nil when we don't know it.
    public static func kind(_ text: String) -> Kind? {
        for raw in text.split(whereSeparator: \.isNewline) {
            let l = raw.trimmingCharacters(in: .whitespaces)
            if l.isEmpty || l.hasPrefix("%%") || l == "---" { continue }
            if let k = keywords[headWord(l)] { return k }
            if l.hasPrefix("title:") || l.hasPrefix("config:") || raw.hasPrefix(" ") { continue }
            return nil
        }
        return nil
    }

    public static func svg(_ text: String) -> String? {
        let t = stripFrontMatter(text)
        switch kind(t) {
        case .flowchart?: return Flowchart.parse(t).flatMap { $0.svg() }
        case .sequence?: return Sequence.parse(t).flatMap { $0.svg() }
        case .zenuml?: return ZenUML.parse(t).flatMap { $0.svg() }
        case .classDiagram?: return ClassDiagram.parse(t)?.svg()
        case .state?: return StateDiagram.parse(t)?.svg()
        case .er?: return ERDiagram.parse(t)?.svg()
        case .requirement?: return RequirementDiagram.parse(t)?.svg()
        case .c4?: return C4.parse(t)?.svg()
        case .architecture?: return Architecture.parse(t)?.svg()
        case .block?: return BlockDiagram.parse(t)?.svg()
        case .gantt?: return Gantt.parse(t)?.svg()
        case .pie?: return Pie.parse(t)?.svg()
        case .journey?: return Journey.parse(t)?.svg()
        case .timeline?: return Timeline.parse(t)?.svg()
        case .quadrant?: return Quadrant.parse(t)?.svg()
        case .xyChart?: return XYChart.parse(t)?.svg()
        case .radar?: return Radar.parse(t)?.svg()
        case .sankey?: return Sankey.parse(t)?.svg()
        case .treemap?: return Treemap.parse(t)?.svg()
        case .packet?: return Packet.parse(t)?.svg()
        case .gitGraph?: return GitGraph.parse(t)?.svg()
        case .mindmap?: return Mindmap.parse(t)?.svg()
        case .kanban?: return Kanban.parse(t)?.svg()
        case nil: return nil
        }
    }

    /// What the preview says when a diagram is shown as source instead of drawn.
    public static func sourceNote(_ text: String) -> String {
        kind(stripFrontMatter(text)) == nil
            ? L("This kind of Mermaid diagram isn't drawn, so its source is shown.")
            : L("This Mermaid diagram couldn't be read, so its source is shown.")
    }

    /// CSS for drawn diagrams (colours follow the page's light or dark look).
    public static let css = """
    .mermaid{margin:12px 0;overflow-x:auto}.mermaid svg{max-width:100%;height:auto;color:inherit;font-family:-apple-system,system-ui,sans-serif}
    .mermaid .node{fill:color-mix(in srgb,currentColor 7%,transparent);stroke:currentColor;stroke-width:1.2}
    .mermaid .edge{fill:none;stroke:currentColor;stroke-width:1.2}.mermaid .edge.dot{stroke-dasharray:4 3}.mermaid .edge.thick{stroke-width:2.6}
    .mermaid .lbl{fill:var(--bg,Canvas);stroke:none}.mermaid text{fill:currentColor;font-size:13px}
    .mermaid .note{fill:color-mix(in srgb,#f5c518 25%,transparent);stroke:color-mix(in srgb,currentColor 50%,transparent)}
    .mermaid .frame{fill:none;stroke:color-mix(in srgb,currentColor 55%,transparent);stroke-dasharray:5 3}
    .mermaid .life{stroke:color-mix(in srgb,currentColor 45%,transparent);stroke-dasharray:3 3}
    .mermaid .hollow{fill:var(--bg,Canvas);stroke:currentColor;stroke-width:1.2}.mermaid .solid{fill:currentColor;stroke:none}
    .mermaid .grid{stroke:color-mix(in srgb,currentColor 18%,transparent);fill:none;stroke-width:1}
    .mermaid .axis{stroke:color-mix(in srgb,currentColor 60%,transparent);fill:none;stroke-width:1}
    .mermaid .head{fill:color-mix(in srgb,currentColor 14%,transparent);stroke:none}
    .mermaid .title{font-size:16px;font-weight:600}.mermaid .small{font-size:11px}.mermaid .bold{font-weight:600}.mermaid .muted{opacity:.7}
    """

    /// Colours for series, slices and branches (readable under text in light and dark pages at the given opacity).
    static let palette = ["#4e79a7", "#f28e2b", "#e15759", "#76b7b2", "#59a14f", "#edc948", "#b07aa1", "#ff9da7", "#9c755f", "#86bcb6"]
    static func colour(_ k: Int) -> String { palette[((k % palette.count) + palette.count) % palette.count] }

    static func stripFrontMatter(_ t: String) -> String {
        let lines = t.components(separatedBy: .newlines)
        guard lines.first?.trimmingCharacters(in: .whitespaces) == "---", let end = lines.dropFirst().firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" }) else { return t }
        return lines[(end + 1)...].joined(separator: "\n")
    }

    static func esc(_ s: String) -> String { HTML.escape(s) }
    /// Text width estimate for 13-pixel system text (no font measuring in the extension).
    static func width(_ s: String) -> Double {
        s.reduce(0.0) { w, c in w + (c.isUppercase ? 8.6 : c == " " ? 3.8 : c.isNumber ? 7.4 : (c.isASCII ? 7.0 : 13.0)) }
    }
    static func label(_ s: String) -> String {
        var t = s.trimmingCharacters(in: .whitespaces)
        if t.count >= 2, t.hasPrefix("\""), t.hasSuffix("\"") { t = String(t.dropFirst().dropLast()) }
        t = t.replacingOccurrences(of: "<br>", with: "\n").replacingOccurrences(of: "<br/>", with: "\n").replacingOccurrences(of: "<br />", with: "\n")
        for (k, v) in [("#quot;", "\""), ("#amp;", "&"), ("#lt;", "<"), ("#gt;", ">")] { t = t.replacingOccurrences(of: k, with: v) }
        return t
    }
    static func textBlock(_ s: String, x: Double, y: Double, anchor: String = "middle") -> String {
        let lines = s.components(separatedBy: "\n")
        let top = y - Double(lines.count - 1) * 8
        return lines.enumerated().map { k, l in
            "<text x=\"\(f(x))\" y=\"\(f(top + Double(k) * 16))\" text-anchor=\"\(anchor)\" dominant-baseline=\"middle\">\(esc(l))</text>"
        }.joined()
    }
    static func f(_ v: Double) -> String { String(format: "%.1f", v) }
    static let arrowDefs = """
    <defs><marker id="ma" viewBox="0 0 10 10" refX="9" refY="5" markerWidth="7" markerHeight="7" orient="auto-start-reverse"><path d="M0,0L10,5L0,10z" fill="currentColor"/></marker>\
    <marker id="mo" viewBox="0 0 10 10" refX="5" refY="5" markerWidth="7" markerHeight="7"><circle cx="5" cy="5" r="4" fill="none" stroke="currentColor"/></marker>\
    <marker id="mx" viewBox="0 0 10 10" refX="5" refY="5" markerWidth="7" markerHeight="7"><path d="M1,1L9,9M9,1L1,9" stroke="currentColor" stroke-width="1.5"/></marker>\
    <marker id="mt" viewBox="0 0 12 12" refX="11" refY="6" markerWidth="12" markerHeight="12" markerUnits="userSpaceOnUse" orient="auto-start-reverse"><path d="M1,1L11,6L1,11z" class="hollow"/></marker>\
    <marker id="md" viewBox="0 0 18 10" refX="17" refY="5" markerWidth="18" markerHeight="10" markerUnits="userSpaceOnUse" orient="auto-start-reverse"><path d="M1,5L9,1L17,5L9,9z" class="solid"/></marker>\
    <marker id="mh" viewBox="0 0 18 10" refX="17" refY="5" markerWidth="18" markerHeight="10" markerUnits="userSpaceOnUse" orient="auto-start-reverse"><path d="M1,5L9,1L17,5L9,9z" class="hollow"/></marker>\
    <marker id="mv" viewBox="0 0 12 12" refX="11" refY="6" markerWidth="11" markerHeight="11" markerUnits="userSpaceOnUse" orient="auto-start-reverse"><path d="M1,1L11,6L1,11" fill="none" stroke="currentColor" stroke-width="1.3"/></marker></defs>
    """

    public typealias Box = (x: Double, y: Double, w: Double, h: Double)

    /// Layers by longest path from the starts (links closing a loop are left out of the layering), order in a layer
    /// by first appearance, then one pass towards the average place of each node's parents. Boxes are centred.
    static func layered(ids: [String], links: [(String, String)], sizes: [String: (Double, Double)], direction: String,
                        gapAcross: Double = 28, gapAlong: Double? = nil) -> (pos: [String: Box], size: (Double, Double)) {
        var index: [String: Int] = [:]
        for (k, id) in ids.enumerated() { index[id] = k }
        var out: [String: [String]] = [:]
        for (a, b) in links where a != b && index[a] != nil && index[b] != nil { out[a, default: []].append(b) }
        // Drop back links found by a depth-first walk.
        var state: [String: Int] = [:], forward: [String: [String]] = [:]
        func visit(_ n: String) {
            state[n] = 1
            for m in out[n] ?? [] {
                if state[m] == 1 { continue }
                forward[n, default: []].append(m)
                if state[m] == nil { visit(m) }
            }
            state[n] = 2
        }
        for id in ids where state[id] == nil { visit(id) }
        var layer: [String: Int] = [:]
        var changed = true, rounds = 0
        for id in ids { layer[id] = 0 }
        while changed && rounds < ids.count + 1 {
            changed = false; rounds += 1
            for (a, list) in forward { for b in list where layer[b]! < layer[a]! + 1 { layer[b] = layer[a]! + 1; changed = true } }
        }
        let depth = (layer.values.max() ?? 0) + 1
        var rows: [[String]] = Array(repeating: [], count: depth)
        for id in ids { rows[layer[id]!].append(id) }
        var parents: [String: [String]] = [:]
        for (a, list) in forward { for b in list { parents[b, default: []].append(a) } }
        for k in rows.indices.dropFirst() {
            let prev = rows[k - 1]
            rows[k].sort { a, b in
                func place(_ n: String) -> Double {
                    let ps = (parents[n] ?? []).compactMap { prev.firstIndex(of: $0) }
                    return ps.isEmpty ? Double(index[n]!) + 1000 : Double(ps.reduce(0, +)) / Double(ps.count)
                }
                let pa = place(a), pb = place(b)
                return pa != pb ? pa < pb : index[a]! < index[b]!
            }
        }
        let horizontal = direction == "LR" || direction == "RL"
        let gapAlong = gapAlong ?? (horizontal ? 70.0 : 56.0)
        func sz(_ id: String) -> (Double, Double) { sizes[id] ?? (60, 36) }
        // Thickness of each layer along the flow, and length across it.
        let along = rows.map { r in r.map { horizontal ? sz($0).0 : sz($0).1 }.max() ?? 0 }
        let across = rows.map { r in r.map { horizontal ? sz($0).1 : sz($0).0 }.reduce(0, +) + gapAcross * Double(max(0, r.count - 1)) }
        let widest = across.max() ?? 0
        var pos: [String: Box] = [:]
        var a = 20.0
        for (k, r) in rows.enumerated() {
            var b = 20 + (widest - across[k]) / 2
            for id in r {
                let (w, h) = sz(id)
                let centreAlong = a + along[k] / 2, len = horizontal ? h : w
                let centreAcross = b + len / 2
                pos[id] = horizontal ? (centreAlong, centreAcross, w, h) : (centreAcross, centreAlong, w, h)
                b += len + gapAcross
            }
            a += along[k] + gapAlong
        }
        let total = a - gapAlong + 20
        var W = horizontal ? total : widest + 40, H = horizontal ? widest + 40 : total
        // Bottom-to-top and right-to-left flip the flow.
        if direction == "BT" { for (k, p) in pos { pos[k] = (p.x, H - p.y, p.w, p.h) } }
        if direction == "RL" { for (k, p) in pos { pos[k] = (W - p.x, p.y, p.w, p.h) } }
        W = max(W, 60); H = max(H, 40)
        return (pos, (W, H))
    }

    /// Where a line from a box's centre towards a point leaves the box.
    static func edgePoint(_ p: Box, towards q: (Double, Double)) -> (Double, Double) {
        let dx = q.0 - p.x, dy = q.1 - p.y
        if dx == 0 && dy == 0 { return (p.x, p.y) }
        let t = min(abs(dx) > 0 ? (p.w / 2) / abs(dx) : .infinity, abs(dy) > 0 ? (p.h / 2) / abs(dy) : .infinity)
        return (p.x + dx * t, p.y + dy * t)
    }

    /// A drawn link: its path, its label (drawn after the boxes), where it meets each box and the direction it
    /// leaves each box in (for marks drawn by hand, such as crow's feet and multiplicities).
    struct Link {
        var path: String, label: String, from: (Double, Double), to: (Double, Double), fromDir: (Double, Double), toDir: (Double, Double)
        /// The furthest right and down the link and its label reach.
        var reach = (0.0, 0.0)
    }

    /// The picture made bigger (right and down) so that everything up to `reach` shows, plus a margin.
    static func grow(_ svg: String, toReach reach: (Double, Double)) -> String {
        let rx = try! NSRegularExpression(pattern: #"^<svg xmlns="http://www.w3.org/2000/svg" viewBox="(\S+) (\S+) (\S+) (\S+)" width="\S+" height="\S+""#)
        guard let m = rx.firstMatch(in: svg, range: NSRange(svg.startIndex..., in: svg)) else { return svg }
        let v = (1...4).map { Double(svg[Range(m.range(at: $0), in: svg)!]) ?? 0 }
        let w = max(v[2], reach.0 + 12 - v[0]), h = max(v[3], reach.1 + 12 - v[1])
        if w == v[2] && h == v[3] { return svg }
        let head = "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"\(f(v[0])) \(f(v[1])) \(f(w)) \(f(h))\" width=\"\(f(w))\" height=\"\(f(h))\""
        return head + svg[Range(m.range, in: svg)!.upperBound...]
    }

    /// Whether the segment p–q passes through a box (shrunk a little, so touching corners don't count).
    static func crosses(_ p: (Double, Double), _ q: (Double, Double), _ b: Box) -> Bool {
        let x0 = b.x - b.w / 2 + 2, x1 = b.x + b.w / 2 - 2, y0 = b.y - b.h / 2 + 2, y1 = b.y + b.h / 2 - 2
        var t0 = 0.0, t1 = 1.0
        let dx = q.0 - p.0, dy = q.1 - p.1
        for (pp, qq) in [(-dx, p.0 - x0), (dx, x1 - p.0), (-dy, p.1 - y0), (dy, y1 - p.1)] {
            if pp == 0 { if qq < 0 { return false }; continue }
            let r = qq / pp
            if pp < 0 { t0 = max(t0, r) } else { t1 = min(t1, r) }
            if t0 > t1 { return false }
        }
        return true
    }

    /// A link between two boxes with optional end marks and a label on a background patch (drawn separately, after
    /// the boxes). A straight line when nothing is in the way; when it would cross one of `avoid`, a curve around
    /// the side (the right for up-and-down links, below for sideways ones). A link to itself is a loop on the right.
    static func link(_ a: Box, _ b: Box, cls: String = "edge", start: String? = nil, end: String? = nil, label: String = "", same: Bool = false,
                     avoid: [Box] = [], clear: [Box] = []) -> Link {
        let marks = (end.map { " marker-end=\"url(#\($0))\"" } ?? "") + (start.map { " marker-start=\"url(#\($0))\"" } ?? "")
        var p1: (Double, Double), p2: (Double, Double), path: String, mid: (Double, Double), u1 = (0.0, 0.0), u2 = (0.0, 0.0)
        if same {
            let x = a.x + a.w / 2, y = a.y
            path = "<path class=\"\(cls)\" d=\"M\(f(x)),\(f(y - 6)) C\(f(x + 34)),\(f(y - 30)) \(f(x + 34)),\(f(y + 30)) \(f(x)),\(f(y + 6))\"\(marks)/>"
            mid = (x + 26, y)
            let lw = label.isEmpty ? 0 : (label.components(separatedBy: "\n").map(width).max() ?? 0) / 2 + 4
            return Link(path: path, label: label.isEmpty ? "" : labelPatch(label, x: mid.0, y: mid.1), from: (x, y), to: (x, y), fromDir: (1, 0), toDir: (1, 0),
                        reach: (max(x + 34, mid.0 + lw), y + 30))
        }
        p1 = edgePoint(a, towards: (b.x, b.y)); p2 = edgePoint(b, towards: (a.x, a.y))
        let blockers = avoid.filter { o in !(o.x == a.x && o.y == a.y) && !(o.x == b.x && o.y == b.y) && crosses(p1, p2, o) }
        if blockers.isEmpty {
            path = "<path class=\"\(cls)\" d=\"M\(f(p1.0)),\(f(p1.1)) L\(f(p2.0)),\(f(p2.1))\"\(marks)/>"
            mid = ((p1.0 + p2.0) / 2, (p1.1 + p2.1) / 2)
            let d = max(1e-9, ((p2.0 - p1.0) * (p2.0 - p1.0) + (p2.1 - p1.1) * (p2.1 - p1.1)).squareRoot())
            u1 = ((p2.0 - p1.0) / d, (p2.1 - p1.1) / d); u2 = (-u1.0, -u1.1)
        } else if abs(b.y - a.y) >= abs(b.x - a.x) {
            let lo = min(a.y, b.y), hi = max(a.y, b.y)
            let x = (blockers + [a, b] + clear.filter { $0.y + $0.h / 2 > lo && $0.y - $0.h / 2 < hi }).map { $0.x + $0.w / 2 }.max()! + 30
            p1 = (a.x + a.w / 2, a.y); p2 = (b.x + b.w / 2, b.y)
            path = "<path class=\"\(cls)\" d=\"M\(f(p1.0)),\(f(p1.1)) C\(f(x)),\(f(p1.1)) \(f(x)),\(f(p2.1)) \(f(p2.0)),\(f(p2.1))\"\(marks)/>"
            mid = ((p1.0 + 6 * x + p2.0) / 8, (p1.1 + p2.1) / 2)
            u1 = (1, 0); u2 = (1, 0)
        } else {
            let lo = min(a.x, b.x), hi = max(a.x, b.x)
            let y = (blockers + [a, b] + clear.filter { $0.x + $0.w / 2 > lo && $0.x - $0.w / 2 < hi }).map { $0.y + $0.h / 2 }.max()! + 30
            p1 = (a.x, a.y + a.h / 2); p2 = (b.x, b.y + b.h / 2)
            path = "<path class=\"\(cls)\" d=\"M\(f(p1.0)),\(f(p1.1)) C\(f(p1.0)),\(f(y)) \(f(p2.0)),\(f(y)) \(f(p2.0)),\(f(p2.1))\"\(marks)/>"
            mid = ((p1.0 + p2.0) / 2, (p1.1 + 6 * y + p2.1) / 8)
            u1 = (0, 1); u2 = (0, 1)
        }
        let lines = label.components(separatedBy: "\n")
        let lw = label.isEmpty ? 0 : (lines.map(width).max() ?? 0) / 2 + 4, lh = label.isEmpty ? 0 : Double(lines.count) * 8 + 1
        let far = (max(p1.0, p2.0, mid.0 + lw), max(p1.1, p2.1, mid.1 + lh))
        return Link(path: path, label: label.isEmpty ? "" : labelPatch(label, x: mid.0, y: mid.1), from: p1, to: p2, fromDir: u1, toDir: u2, reach: far)
    }

    static func labelPatch(_ text: String, x: Double, y: Double, cls: String = "") -> String {
        let lines = text.components(separatedBy: "\n")
        let w = (lines.map(width).max() ?? 0) + 8, h = Double(lines.count) * 16 + 2
        return "<rect class=\"lbl\" x=\"\(f(x - w / 2))\" y=\"\(f(y - h / 2))\" width=\"\(f(w))\" height=\"\(f(h))\" rx=\"3\"/>" + textBlock(text, x: x, y: y)
    }

    static func svgOpen(_ w: Double, _ h: Double, defs: Bool = false) -> String {
        "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 \(f(w)) \(f(h))\" width=\"\(f(w))\" height=\"\(f(h))\" role=\"img\">" + (defs ? arrowDefs : "")
    }

    static func rect(_ x: Double, _ y: Double, _ w: Double, _ h: Double, cls: String = "node", rx: Double = 0, extra: String = "") -> String {
        "<rect class=\"\(cls)\" x=\"\(f(x))\" y=\"\(f(y))\" width=\"\(f(max(0, w)))\" height=\"\(f(max(0, h)))\"" + (rx > 0 ? " rx=\"\(f(rx))\"" : "") + extra + "/>"
    }

    static func text(_ s: String, _ x: Double, _ y: Double, anchor: String = "start", cls: String = "") -> String {
        "<text x=\"\(f(x))\" y=\"\(f(y))\" text-anchor=\"\(anchor)\" dominant-baseline=\"middle\"" + (cls.isEmpty ? "" : " class=\"\(cls)\"") + ">\(esc(s))</text>"
    }

    /// Words wrapped to lines no wider than `maxWidth` (a single long word stays whole).
    static func wrap(_ s: String, _ maxWidth: Double) -> [String] {
        var out: [String] = []
        for para in s.components(separatedBy: "\n") {
            var line = ""
            for w in para.split(separator: " ") {
                let next = line.isEmpty ? String(w) : line + " " + w
                if width(next) > maxWidth && !line.isEmpty { out.append(line); line = String(w) } else { line = next }
            }
            out.append(line)
        }
        return out
    }

    /// The lines after the header: comments, accessibility titles and descriptions left out, with their indent.
    static func body(_ text: String) -> (header: String, lines: [(indent: Int, text: String)]) {
        var header = "", out: [(Int, String)] = [], inAcc = false
        for raw in stripFrontMatter(text).components(separatedBy: .newlines) {
            var line = raw.replacingOccurrences(of: "\t", with: "    ")
            if let c = line.range(of: "%%") { line = String(line[..<c.lowerBound]) }
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.isEmpty { continue }
            if inAcc { if t.hasSuffix("}") { inAcc = false }; continue }
            if header.isEmpty { if keywords[headWord(t)] != nil { header = t }; continue }
            let lower = t.lowercased()
            if lower.hasPrefix("acctitle") || lower.hasPrefix("accdescr") {
                if t.contains("{") && !t.contains("}") { inAcc = true }
                continue
            }
            out.append((line.prefix { $0 == " " }.count, t))
        }
        return (header, out)
    }

    /// `"text"` without its quotes.
    static func unquote(_ s: String) -> String {
        let t = s.trimmingCharacters(in: .whitespaces)
        if t.count >= 2, (t.hasPrefix("\"") && t.hasSuffix("\"")) || (t.hasPrefix("'") && t.hasSuffix("'")) { return String(t.dropFirst().dropLast()) }
        return t
    }

    /// The rest of a line after a keyword (`title My chart` → `My chart`), or nil when the line starts otherwise.
    static func after(_ keyword: String, _ line: String) -> String? {
        let l = line.lowercased()
        guard l == keyword || l.hasPrefix(keyword + " ") || l.hasPrefix(keyword + ":") else { return nil }
        var r = String(line.dropFirst(keyword.count)).trimmingCharacters(in: .whitespaces)
        if r.hasPrefix(":") { r = String(r.dropFirst()).trimmingCharacters(in: .whitespaces) }
        return r
    }

    // MARK: Flowcharts

    public struct Flowchart: Equatable, Sendable {
        public enum Shape: String, Sendable { case rect, round, stadium, circle, diamond, hexagon, subroutine, cylinder, parallelogram, asymmetric }
        public struct Node: Equatable, Sendable { public var id: String; public var text: String; public var shape: Shape }
        public struct Edge: Equatable, Sendable {
            public var from: String, to: String, text: String
            public var dotted = false, thick = false, arrowEnd = true, arrowStart = false
            public var endMark = "ma"
        }
        public var direction = "TD"
        public var nodes: [Node] = []
        public var edges: [Edge] = []

        public static func parse(_ text: String) -> Flowchart? {
            var fc = Flowchart()
            var started = false
            for raw in text.components(separatedBy: .newlines) {
                var line = raw.trimmingCharacters(in: .whitespaces)
                if let c = line.range(of: "%%") { line = String(line[..<c.lowerBound]).trimmingCharacters(in: .whitespaces) }
                if line.isEmpty { continue }
                if !started {
                    let parts = line.split(separator: " ")
                    guard let w = parts.first?.lowercased(), w.hasPrefix("graph") || w.hasPrefix("flowchart") else { continue }
                    if parts.count > 1 { fc.direction = String(parts[1]).uppercased().replacingOccurrences(of: ";", with: "") }
                    if fc.direction == "TB" { fc.direction = "TD" }
                    started = true
                    continue
                }
                let first = line.split(separator: " ").first.map { $0.lowercased() } ?? ""
                if ["classdef", "class", "style", "linkstyle", "click", "direction", "end", "subgraph"].contains(first) { continue }
                for stmt in line.split(separator: ";") { fc.statement(String(stmt)) }
            }
            return started && !fc.nodes.isEmpty ? fc : nil
        }

        mutating func node(_ id: String, _ text: String?, _ shape: Shape?) {
            if let k = nodes.firstIndex(where: { $0.id == id }) {
                if let text { nodes[k].text = text }
                if let shape { nodes[k].shape = shape }
            } else { nodes.append(Node(id: id, text: text ?? id, shape: shape ?? .rect)) }
        }

        /// `A[Text] -->|label| B((Other)) -.-> C` and `A & B --> C`.
        mutating func statement(_ s: String) {
            let c = Array(s)
            var i = 0
            func skip() { while i < c.count, c[i] == " " || c[i] == "\t" { i += 1 } }
            func readNodes() -> [String] {
                var ids: [String] = []
                while true {
                    skip()
                    var id = ""
                    while i < c.count, c[i].isLetter || c[i].isNumber || c[i] == "_" || c[i] == "." || (c[i] == "-" && i + 1 < c.count && c[i + 1] != "-" && c[i + 1] != ">" && c[i + 1] != ".") { id.append(c[i]); i += 1 }
                    guard !id.isEmpty else { return ids }
                    var text: String?, shape: Shape?
                    let opens: [(String, String, Shape)] = [("(((", ")))", .circle), ("((", "))", .circle), ("([", "])", .stadium), ("[[", "]]", .subroutine), ("[(", ")]", .cylinder),
                                                             ("{{", "}}", .hexagon), ("[/", "/]", .parallelogram), ("[\\", "\\]", .parallelogram), ("[/", "\\]", .parallelogram),
                                                             ("[", "]", .rect), ("(", ")", .round), ("{", "}", .diamond), (">", "]", .asymmetric)]
                    for (o, e, sh) in opens where i + o.count <= c.count && String(c[i..<(i + o.count)]) == o {
                        let rest = String(c[(i + o.count)...])
                        if let r = rest.range(of: e) {
                            text = label(String(rest[..<r.lowerBound])); shape = sh
                            i += o.count + rest.distance(from: rest.startIndex, to: r.upperBound)
                        }
                        break
                    }
                    // `:::class` after a node.
                    if i + 2 < c.count, c[i] == ":", c[i + 1] == ":", c[i + 2] == ":" { i += 3; while i < c.count, c[i].isLetter || c[i].isNumber || c[i] == "_" || c[i] == "-" { i += 1 } }
                    node(id, text, shape)
                    ids.append(id)
                    skip()
                    if i < c.count, c[i] == "&" { i += 1; continue }
                    return ids
                }
            }
            var left = readNodes()
            while !left.isEmpty {
                skip()
                guard i < c.count else { return }
                // The link: <-->, -->, ---, -.->, -.-, ==>, ===, --o, --x, and `-- text -->` forms.
                let rest = String(c[i...])
                guard let m = rest.range(of: #"^(<|o|x)?(-{2,}|={2,}|-\.+-|~{3})(>|o|x)?"#, options: .regularExpression) else { return }
                var token = String(rest[m])
                i += token.count
                var text = ""
                // `-- text -->`: text, then the rest of the link.
                if (token == "--" || token == "==" || token == "-.") , let m2 = String(c[i...]).range(of: #"^\s*([^-=.>|]+?)\s*(-{2,}>|={2,}>|-{3,}|={3,}|\.-+>|\.-+)"#, options: .regularExpression) {
                    let part = String(String(c[i...])[m2])
                    let rx = try? NSRegularExpression(pattern: #"^\s*([^-=.>|]+?)\s*(-{2,}>|={2,}>|-{3,}|={3,}|\.-+>|\.-+)"#)
                    if let r = rx?.firstMatch(in: part, range: NSRange(part.startIndex..., in: part)), let tr = Range(r.range(at: 1), in: part), let lr = Range(r.range(at: 2), in: part) {
                        text = label(String(part[tr])); token += String(part[lr])
                    }
                    i += part.count
                }
                skip()
                if i < c.count, c[i] == "|", let close = c[(i + 1)...].firstIndex(of: "|") { text = label(String(c[(i + 1)..<close])); i = close + 1 }
                let right = readNodes()
                guard !right.isEmpty else { return }
                for a in left { for b in right {
                    var e = Edge(from: a, to: b, text: text)
                    e.dotted = token.contains("."); e.thick = token.contains("=")
                    e.arrowStart = token.hasPrefix("<")
                    let last = token.last
                    e.arrowEnd = last == ">" || last == "o" || last == "x"
                    e.endMark = last == "o" ? "mo" : last == "x" ? "mx" : "ma"
                    if token.hasPrefix("~") { e.arrowEnd = false; e.dotted = false }
                    edges.append(e)
                } }
                left = right
            }
        }

        func layout() -> (pos: [String: Box], size: (Double, Double)) {
            func size(_ n: Node) -> (Double, Double) {
                let lines = n.text.components(separatedBy: "\n")
                let w = max(40, (lines.map(Mermaid.width).max() ?? 0) + 28), h = Double(lines.count) * 16 + 18
                switch n.shape {
                case .circle: let d = max(w, h) ; return (d, d)
                case .diamond: return (w + 30, h + 26)
                case .hexagon, .parallelogram, .asymmetric: return (w + 24, h)
                default: return (w, h)
                }
            }
            return Mermaid.layered(ids: nodes.map(\.id), links: edges.map { ($0.from, $0.to) },
                                   sizes: Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, size($0)) }), direction: direction)
        }

        public func svg() -> String {
            let (pos, size) = layout()
            var s = "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 \(f(size.0)) \(f(size.1))\" width=\"\(f(size.0))\" height=\"\(f(size.1))\" role=\"img\">"
            s += arrowDefs
            // Where a line from a node's centre towards a point leaves the node.
            func border(_ p: (x: Double, y: Double, w: Double, h: Double), towards q: (x: Double, y: Double), shape: Shape) -> (Double, Double) {
                let dx = q.x - p.x, dy = q.y - p.y
                if dx == 0 && dy == 0 { return (p.x, p.y) }
                if shape == .circle { let r = p.w / 2, d = (dx * dx + dy * dy).squareRoot(); return (p.x + dx / d * r, p.y + dy / d * r) }
                if shape == .diamond { let t = 1 / (abs(dx) / (p.w / 2) + abs(dy) / (p.h / 2)); return (p.x + dx * t, p.y + dy * t) }
                let t = min(abs(dx) > 0 ? (p.w / 2) / abs(dx) : .infinity, abs(dy) > 0 ? (p.h / 2) / abs(dy) : .infinity)
                return (p.x + dx * t, p.y + dy * t)
            }
            let shapes = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, $0.shape) })
            var labels = ""
            for e in edges {
                guard let a = pos[e.from], let b = pos[e.to] else { continue }
                var cls = "edge"
                if e.dotted { cls += " dot" }
                if e.thick { cls += " thick" }
                let marks = (e.arrowEnd ? " marker-end=\"url(#\(e.endMark))\"" : "") + (e.arrowStart ? " marker-start=\"url(#ma)\"" : "")
                if e.from == e.to {
                    let x = a.x + a.w / 2, y = a.y
                    s += "<path class=\"\(cls)\" d=\"M\(f(x)),\(f(y - 6)) C\(f(x + 34)),\(f(y - 30)) \(f(x + 34)),\(f(y + 30)) \(f(x)),\(f(y + 6))\"\(marks)/>"
                    continue
                }
                let p1 = border(a, towards: (b.x, b.y), shape: shapes[e.from] ?? .rect), p2 = border(b, towards: (a.x, a.y), shape: shapes[e.to] ?? .rect)
                s += "<path class=\"\(cls)\" d=\"M\(f(p1.0)),\(f(p1.1)) L\(f(p2.0)),\(f(p2.1))\"\(marks)/>"
                if !e.text.isEmpty {
                    let mx = (p1.0 + p2.0) / 2, my = (p1.1 + p2.1) / 2
                    let lines = e.text.components(separatedBy: "\n")
                    let w = (lines.map(Mermaid.width).max() ?? 0) + 8, h = Double(lines.count) * 16 + 2
                    labels += "<rect class=\"lbl\" x=\"\(f(mx - w / 2))\" y=\"\(f(my - h / 2))\" width=\"\(f(w))\" height=\"\(f(h))\" rx=\"3\"/>" + textBlock(e.text, x: mx, y: my)
                }
            }
            for n in nodes {
                guard let p = pos[n.id] else { continue }
                let x0 = p.x - p.w / 2, y0 = p.y - p.h / 2
                switch n.shape {
                case .rect: s += "<rect class=\"node\" x=\"\(f(x0))\" y=\"\(f(y0))\" width=\"\(f(p.w))\" height=\"\(f(p.h))\"/>"
                case .round: s += "<rect class=\"node\" x=\"\(f(x0))\" y=\"\(f(y0))\" width=\"\(f(p.w))\" height=\"\(f(p.h))\" rx=\"8\"/>"
                case .stadium: s += "<rect class=\"node\" x=\"\(f(x0))\" y=\"\(f(y0))\" width=\"\(f(p.w))\" height=\"\(f(p.h))\" rx=\"\(f(p.h / 2))\"/>"
                case .circle: s += "<circle class=\"node\" cx=\"\(f(p.x))\" cy=\"\(f(p.y))\" r=\"\(f(p.w / 2))\"/>"
                case .diamond: s += "<polygon class=\"node\" points=\"\(f(p.x)),\(f(y0)) \(f(x0 + p.w)),\(f(p.y)) \(f(p.x)),\(f(y0 + p.h)) \(f(x0)),\(f(p.y))\"/>"
                case .hexagon:
                    let k = 12.0
                    s += "<polygon class=\"node\" points=\"\(f(x0 + k)),\(f(y0)) \(f(x0 + p.w - k)),\(f(y0)) \(f(x0 + p.w)),\(f(p.y)) \(f(x0 + p.w - k)),\(f(y0 + p.h)) \(f(x0 + k)),\(f(y0 + p.h)) \(f(x0)),\(f(p.y))\"/>"
                case .parallelogram:
                    let k = 12.0
                    s += "<polygon class=\"node\" points=\"\(f(x0 + k)),\(f(y0)) \(f(x0 + p.w)),\(f(y0)) \(f(x0 + p.w - k)),\(f(y0 + p.h)) \(f(x0)),\(f(y0 + p.h))\"/>"
                case .asymmetric:
                    s += "<polygon class=\"node\" points=\"\(f(x0)),\(f(y0)) \(f(x0 + p.w)),\(f(y0)) \(f(x0 + p.w)),\(f(y0 + p.h)) \(f(x0)),\(f(y0 + p.h)) \(f(x0 + 12)),\(f(p.y))\"/>"
                case .subroutine:
                    s += "<rect class=\"node\" x=\"\(f(x0))\" y=\"\(f(y0))\" width=\"\(f(p.w))\" height=\"\(f(p.h))\"/><path class=\"edge\" d=\"M\(f(x0 + 6)),\(f(y0)) V\(f(y0 + p.h)) M\(f(x0 + p.w - 6)),\(f(y0)) V\(f(y0 + p.h))\"/>"
                case .cylinder:
                    s += "<rect class=\"node\" x=\"\(f(x0))\" y=\"\(f(y0))\" width=\"\(f(p.w))\" height=\"\(f(p.h))\" rx=\"\(f(p.w / 2))\" ry=\"7\"/><path class=\"edge\" d=\"M\(f(x0)),\(f(y0 + 7)) Q\(f(p.x)),\(f(y0 + 16)) \(f(x0 + p.w)),\(f(y0 + 7))\"/>"
                }
                s += textBlock(n.text, x: p.x, y: n.shape == .cylinder ? p.y + 5 : p.y)
            }
            return s + labels + "</svg>"
        }
    }

    // MARK: Sequence diagrams

    public struct Sequence: Equatable, Sendable {
        public struct Participant: Equatable, Sendable { public var id: String; public var name: String; public var actor: Bool }
        public enum Step: Equatable, Sendable {
            case message(from: String, to: String, text: String, dotted: Bool, arrow: Bool, cross: Bool)
            case note(over: [String], side: String, text: String)
            case frameStart(kind: String, text: String)
            case frameElse(text: String)
            case frameEnd
        }
        public var participants: [Participant] = []
        public var steps: [Step] = []

        mutating func ensure(_ id: String) { if !participants.contains(where: { $0.id == id }) { participants.append(Participant(id: id, name: id, actor: false)) } }

        public static func parse(_ text: String) -> Sequence? {
            var sq = Sequence()
            var started = false
            let msg = try! NSRegularExpression(pattern: #"^([^\s\-<>+]+?)\s*(<<-->>|<<->>|-->>|->>|-->|->|--x|-x|--\)|-\))\s*([+-]?)\s*([^\s:]+?)\s*:\s*(.*)$"#)
            for raw in text.components(separatedBy: .newlines) {
                var line = raw.trimmingCharacters(in: .whitespaces)
                if let c = line.range(of: "%%") { line = String(line[..<c.lowerBound]).trimmingCharacters(in: .whitespaces) }
                if line.isEmpty { continue }
                if !started { if line.lowercased().hasPrefix("sequencediagram") { started = true }; continue }
                let lower = line.lowercased()
                if lower.hasPrefix("participant ") || lower.hasPrefix("actor ") {
                    let isActor = lower.hasPrefix("actor ")
                    let rest = String(line.dropFirst(isActor ? 6 : 12)).trimmingCharacters(in: .whitespaces)
                    let parts = rest.components(separatedBy: " as ")
                    let id = parts[0].trimmingCharacters(in: .whitespaces)
                    let name = parts.count > 1 ? label(parts[1]) : id
                    if let k = sq.participants.firstIndex(where: { $0.id == id }) { sq.participants[k].name = name; sq.participants[k].actor = isActor }
                    else { sq.participants.append(Participant(id: id, name: name, actor: isActor)) }
                    continue
                }
                if lower.hasPrefix("note ") {
                    // Note left of A: text / Note right of A: text / Note over A,B: text
                    guard let colon = line.firstIndex(of: ":") else { continue }
                    let head = line[line.index(line.startIndex, offsetBy: 5)..<colon].trimmingCharacters(in: .whitespaces)
                    let txt = label(String(line[line.index(after: colon)...]))
                    var side = "over", who = head
                    for sd in ["left of ", "right of ", "over "] where head.lowercased().hasPrefix(sd) {
                        side = String(sd.split(separator: " ").first!); who = String(head.dropFirst(sd.count))
                    }
                    let ids = who.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                    ids.forEach { sq.ensure($0) }
                    sq.steps.append(.note(over: ids, side: side, text: txt))
                    continue
                }
                let first = lower.split(separator: " ").first.map(String.init) ?? lower
                if ["loop", "alt", "opt", "par", "critical", "break", "rect"].contains(first) {
                    sq.steps.append(.frameStart(kind: first, text: label(String(line.dropFirst(first.count)))))
                    continue
                }
                if ["else", "and", "option"].contains(first) { sq.steps.append(.frameElse(text: label(String(line.dropFirst(first.count))))); continue }
                if first == "end" { sq.steps.append(.frameEnd); continue }
                if ["activate", "deactivate", "autonumber", "title", "box", "create", "destroy", "links", "link"].contains(first) { continue }
                if let m = msg.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
                   let a = Range(m.range(at: 1), in: line), let op = Range(m.range(at: 2), in: line), let b = Range(m.range(at: 4), in: line), let t = Range(m.range(at: 5), in: line) {
                    let from = String(line[a]), to = String(line[b]), arrow = String(line[op])
                    sq.ensure(from); sq.ensure(to)
                    sq.steps.append(.message(from: from, to: to, text: label(String(line[t])), dotted: arrow.hasPrefix("--") || arrow.hasPrefix("<<--"),
                                             arrow: arrow.contains(">>") || arrow.contains(")"), cross: arrow.hasSuffix("x")))
                }
            }
            return started && !sq.participants.isEmpty ? sq : nil
        }

        public func svg() -> String {
            let colW = participants.map { max(120, Mermaid.width($0.name) + 40) }
            var xs: [String: Double] = [:]
            var x = 20.0
            for (k, p) in participants.enumerated() {
                // Wide messages between neighbours make room.
                if k > 0 {
                    let prev = participants[k - 1].id
                    let need = steps.compactMap { s -> Double? in
                        if case .message(let a, let b, let t, _, _, _) = s, Set([a, b]) == Set([prev, p.id]) { return Mermaid.width(t) + 30 }
                        return nil
                    }.max() ?? 0
                    x += max((colW[k - 1] + colW[k]) / 2 + 20, need)
                } else { x += colW[0] / 2 }
                xs[p.id] = x
            }
            let width = x + (colW.last ?? 120) / 2 + 20
            var y = 66.0
            var body = ""
            var frames: [(kind: String, text: String, top: Double, elses: [(Double, String)])] = []
            for st in steps {
                switch st {
                case .message(let a, let b, let t, let dotted, let arrow, let cross):
                    guard let xa = xs[a], let xb = xs[b] else { continue }
                    let mark = cross ? " marker-end=\"url(#mx)\"" : arrow ? " marker-end=\"url(#ma)\"" : " marker-end=\"url(#ma)\""
                    if a == b {
                        body += "<path class=\"edge\(dotted ? " dot" : "")\" d=\"M\(f(xa)),\(f(y + 8)) h40 v18 h-40\"\(mark)/>" + textBlock(t, x: xa + 46, y: y + 2, anchor: "start")
                        y += 46
                    } else {
                        body += textBlock(t, x: (xa + xb) / 2, y: y)
                        body += "<path class=\"edge\(dotted ? " dot" : "")\" d=\"M\(f(xa)),\(f(y + 14)) L\(f(xb + (xb > xa ? -1 : 1))),\(f(y + 14))\"\(mark)/>"
                        y += 40
                    }
                case .note(let over, let side, let t):
                    let ps = over.compactMap { xs[$0] }
                    guard let lo = ps.min(), let hi = ps.max() else { continue }
                    let lines = t.components(separatedBy: "\n")
                    let w = max(side == "over" ? hi - lo + 60 : 0, (lines.map(Mermaid.width).max() ?? 0) + 20), h = Double(lines.count) * 16 + 12
                    let x0 = side == "left" ? lo - w - 12 : side == "right" ? hi + 12 : (lo + hi) / 2 - w / 2
                    body += "<rect class=\"note\" x=\"\(f(x0))\" y=\"\(f(y - 6))\" width=\"\(f(w))\" height=\"\(f(h))\"/>" + textBlock(t, x: x0 + w / 2, y: y - 6 + h / 2)
                    y += h + 14
                case .frameStart(let kind, let t):
                    frames.append((kind, t, y - 10, []))
                    y += 24
                case .frameElse(let t):
                    if !frames.isEmpty { frames[frames.count - 1].elses.append((y - 4, t)) }
                    y += 24
                case .frameEnd:
                    guard let fr = frames.popLast() else { continue }
                    let left = (xs.values.min() ?? 20) - 60 + Double(frames.count) * 8, right = (xs.values.max() ?? width) + 60 - Double(frames.count) * 8
                    body += "<rect class=\"frame\" x=\"\(f(left))\" y=\"\(f(fr.top))\" width=\"\(f(right - left))\" height=\"\(f(y - fr.top))\"/>"
                    body += "<text x=\"\(f(left + 6))\" y=\"\(f(fr.top + 13))\" font-weight=\"600\">\(esc(fr.kind))</text>"
                    if !fr.text.isEmpty { body += "<text x=\"\(f(left + 16 + Mermaid.width(fr.kind)))\" y=\"\(f(fr.top + 13))\">[\(esc(fr.text))]</text>" }
                    for (ey, et) in fr.elses {
                        body += "<path class=\"frame\" d=\"M\(f(left)),\(f(ey)) H\(f(right))\"/>"
                        if !et.isEmpty { body += "<text x=\"\(f(left + 6))\" y=\"\(f(ey + 13))\">[\(esc(et))]</text>" }
                    }
                    y += 10
                }
            }
            let bottom = y + 10
            let W = max(width, (xs.values.max() ?? 0) + 80), H = bottom + 50
            var s = "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"\(f(min(0, (xs.values.min() ?? 0) - 80))) 0 \(f(W - min(0, (xs.values.min() ?? 0) - 80))) \(f(H))\" width=\"\(f(W))\" height=\"\(f(H))\" role=\"img\">" + arrowDefs
            for (k, p) in participants.enumerated() {
                let cx = xs[p.id]!, w = colW[k] - 10
                s += "<path class=\"life\" d=\"M\(f(cx)),\(p.actor ? 52 : 40) V\(f(bottom))\"/>"
                for top in [8.0, bottom] {
                    if p.actor {
                        s += "<circle class=\"node\" cx=\"\(f(cx))\" cy=\"\(f(top + 4))\" r=\"4\"/><path class=\"edge\" d=\"M\(f(cx)),\(f(top + 8)) v8 m-7,-5 h14 m-7,5 l-6,7 m6,-7 l6,7\"/>"
                        s += "<text x=\"\(f(cx))\" y=\"\(f(top + 38))\" text-anchor=\"middle\" class=\"actor\">\(esc(p.name))</text>"
                    } else {
                        s += "<rect class=\"node\" x=\"\(f(cx - w / 2))\" y=\"\(f(top))\" width=\"\(f(w))\" height=\"32\" rx=\"3\"/>" + textBlock(p.name, x: cx, y: top + 16)
                    }
                }
            }
            return s + body + "</svg>"
        }
    }
}
