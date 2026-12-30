import Foundation

/// Mermaid git graphs, mind maps and kanban boards drawn by our own code, and ZenUML read into a sequence diagram.
/// Foundation only; compiled into the extensions.
extension Mermaid {
    /// `key: "value"` and `key: VALUE` options after a command (`commit id: "a" tag: "v1" type: HIGHLIGHT`).
    static func options(_ s: String) -> [String: String] {
        var out: [String: String] = [:]
        let rx = try! NSRegularExpression(pattern: #"([A-Za-z]+)\s*:\s*(?:"([^"]*)"|'([^']*)'|([^\s,}]+))"#)
        for m in rx.matches(in: s, range: NSRange(s.startIndex..., in: s)) {
            guard let k = Range(m.range(at: 1), in: s) else { continue }
            let v = [2, 3, 4].compactMap { Range(m.range(at: $0), in: s) }.first.map { String(s[$0]) } ?? ""
            out[String(s[k]).lowercased()] = v
        }
        return out
    }

    // MARK: Git graphs

    public struct GitGraph: Equatable, Sendable {
        public struct Commit: Equatable, Sendable {
            public var id: String, shownID: Bool, branch: String, parents: [String], tag: String, type: String, merge: Bool
        }
        public var branches: [String] = ["main"]
        public var commits: [Commit] = []

        public static func parse(_ text: String) -> GitGraph? {
            let (header, lines) = Mermaid.body(text)
            guard !header.isEmpty else { return nil }
            var g = GitGraph(), current = "main", heads: [String: String] = [:], counter = 0
            func add(_ opts: [String: String], parents: [String], merge: Bool, fallbackLabel: String = "") {
                counter += 1
                let id = opts["id"] ?? (fallbackLabel.isEmpty ? "\(counter)" : fallbackLabel)
                g.commits.append(Commit(id: id, shownID: opts["id"] != nil || !fallbackLabel.isEmpty, branch: current, parents: parents, tag: opts["tag"] ?? "",
                                        type: (opts["type"] ?? "NORMAL").uppercased(), merge: merge))
                heads[current] = id
            }
            for (_, l) in lines {
                let word = l.split(separator: " ").first.map { $0.lowercased() } ?? ""
                let rest = String(l.dropFirst(word.count)).trimmingCharacters(in: .whitespaces)
                switch word {
                case "commit": add(Mermaid.options(rest), parents: heads[current].map { [$0] } ?? [], merge: false)
                case "branch":
                    let name = Mermaid.unquote(String(rest.split(separator: " ").first ?? ""))
                    guard !name.isEmpty else { continue }
                    if !g.branches.contains(name) { g.branches.append(name) }
                    if let h = heads[current] { heads[name] = h }
                    current = name
                case "checkout", "switch":
                    let name = Mermaid.unquote(rest)
                    if !g.branches.contains(name) { g.branches.append(name) }
                    current = name
                case "merge":
                    let name = Mermaid.unquote(String(rest.split(separator: " ").first ?? ""))
                    add(Mermaid.options(String(rest.dropFirst(name.count))), parents: (heads[current].map { [$0] } ?? []) + (heads[name].map { [$0] } ?? []), merge: true)
                case "cherry-pick":
                    let o = Mermaid.options(rest)
                    var opts = o; opts["id"] = nil
                    add(opts, parents: heads[current].map { [$0] } ?? [], merge: false, fallbackLabel: L("cherry-pick") + ": " + (o["id"] ?? ""))
                default: continue
                }
            }
            return g.commits.isEmpty ? nil : g
        }

        public func svg() -> String {
            let used = branches.filter { b in commits.contains { $0.branch == b } }
            let lanes = used.isEmpty ? branches : used
            let labelW = (lanes.map(Mermaid.width).max() ?? 40) + 30, step = 56.0, laneH = 54.0, top = 44.0
            let W = labelW + Double(commits.count) * step + 40, H = top + Double(lanes.count) * laneH + 20
            var place: [String: (Double, Double, Int)] = [:]
            for (k, c) in commits.enumerated() {
                let lane = lanes.firstIndex(of: c.branch) ?? 0
                place[c.id] = (labelW + 20 + Double(k) * step, top + Double(lane) * laneH + laneH / 2, lane)
            }
            var s = Mermaid.svgOpen(W, H), dots = ""
            for (k, b) in lanes.enumerated() {
                let y = top + Double(k) * laneH + laneH / 2
                s += Mermaid.rect(8, y - 11, labelW - 16, 22, cls: "", rx: 11, extra: " style=\"fill:\(Mermaid.colour(k));fill-opacity:.35\"")
                s += Mermaid.text(b, labelW / 2, y, anchor: "middle", cls: "small bold")
                s += "<path class=\"grid\" d=\"M\(f(labelW)),\(f(y)) H\(f(W - 20))\" style=\"stroke-dasharray:2 4\"/>"
            }
            for c in commits {
                guard let p = place[c.id] else { continue }
                for parent in c.parents {
                    guard let q = place[parent] else { continue }
                    let colour = Mermaid.colour(q.2 == p.2 || parent != c.parents.first ? (parent == c.parents.first ? p.2 : q.2) : p.2)
                    let d = q.1 == p.1 ? "M\(f(q.0)),\(f(q.1)) L\(f(p.0)),\(f(p.1))"
                        : "M\(f(q.0)),\(f(q.1)) C\(f(q.0 + step * 0.6)),\(f(q.1)) \(f(p.0 - step * 0.6)),\(f(p.1)) \(f(p.0)),\(f(p.1))"
                    s += "<path d=\"\(d)\" style=\"fill:none;stroke:\(colour);stroke-width:3\"/>"
                }
                let colour = Mermaid.colour(p.2)
                switch c.type {
                case "HIGHLIGHT": dots += Mermaid.rect(p.0 - 8, p.1 - 8, 16, 16, cls: "", extra: " style=\"fill:\(colour);stroke:currentColor\"")
                case "REVERSE":
                    dots += "<circle cx=\"\(f(p.0))\" cy=\"\(f(p.1))\" r=\"9\" style=\"fill:\(colour);stroke:currentColor\"/><path class=\"edge\" d=\"M\(f(p.0 - 5)),\(f(p.1 - 5)) L\(f(p.0 + 5)),\(f(p.1 + 5)) M\(f(p.0 + 5)),\(f(p.1 - 5)) L\(f(p.0 - 5)),\(f(p.1 + 5))\"/>"
                default:
                    dots += "<circle cx=\"\(f(p.0))\" cy=\"\(f(p.1))\" r=\"9\" style=\"fill:\(colour);stroke:currentColor\"/>"
                    if c.merge { dots += "<circle class=\"hollow\" cx=\"\(f(p.0))\" cy=\"\(f(p.1))\" r=\"4\"/>" }
                }
                if c.shownID { dots += Mermaid.text(c.id, p.0, p.1 + 20, anchor: "middle", cls: "small") }
                if !c.tag.isEmpty {
                    let w = Mermaid.width(c.tag) * 0.85 + 12
                    dots += Mermaid.rect(p.0 - w / 2, p.1 - 34, w, 18, cls: "note", rx: 4) + Mermaid.text(c.tag, p.0, p.1 - 25, anchor: "middle", cls: "small")
                }
            }
            return s + dots + "</svg>"
        }
    }

    // MARK: Mind maps

    public struct Mindmap: Equatable, Sendable {
        public enum Shape: String, Sendable { case plain, rect, rounded, circle, bang, cloud, hexagon }
        public final class Node: Equatable, @unchecked Sendable {
            public var text: String, shape: Shape, children: [Node] = []
            init(_ text: String, _ shape: Shape) { self.text = text; self.shape = shape }
            public static func == (a: Node, b: Node) -> Bool { a.text == b.text && a.shape == b.shape && a.children == b.children }
        }
        public var root: Node

        static func node(_ raw: String) -> Node {
            var t = raw
            if let c = t.range(of: ":::") { t = String(t[..<c.lowerBound]).trimmingCharacters(in: .whitespaces) }
            for (o, c, shape) in [("((", "))", Shape.circle), ("))", "((", .bang), (")", "(", .cloud), ("{{", "}}", .hexagon), ("[", "]", .rect), ("(", ")", .rounded)] {
                guard let r = t.range(of: o), t.hasSuffix(c), t.distance(from: r.upperBound, to: t.endIndex) >= c.count else { continue }
                let inner = String(t[r.upperBound..<t.index(t.endIndex, offsetBy: -c.count)])
                return Node(Mermaid.label(Mermaid.unquote(inner)), shape)
            }
            return Node(Mermaid.label(Mermaid.unquote(t)), .plain)
        }

        public static func parse(_ text: String) -> Mindmap? {
            let (header, lines) = Mermaid.body(text)
            guard !header.isEmpty else { return nil }
            var root: Node?, stack: [(Int, Node)] = []
            for (indent, l) in lines {
                if l.hasPrefix("::icon") { continue }
                let n = node(l)
                guard let r = root else { root = n; stack = [(indent, n)]; continue }
                while stack.count > 1, let last = stack.last, last.0 >= indent { stack.removeLast() }
                (stack.last?.1 ?? r).children.append(n)
                stack.append((indent, n))
            }
            return root.map { Mindmap(root: $0) }
        }

        static func size(_ n: Node, root: Bool) -> (Double, Double) {
            let lines = Mermaid.wrap(n.text, 180)
            let w = (lines.map(Mermaid.width).max() ?? 0) + (n.shape == .plain ? 12 : 28), h = Double(lines.count) * 16 + (n.shape == .plain ? 10 : 18)
            if root || n.shape == .circle { let d = max(w, h) + 8; return (d, d) }
            return (w, h + (n.shape == .cloud || n.shape == .bang ? 10 : 0))
        }

        public func svg() -> String {
            let half = (root.children.count + 1) / 2
            let right = Array(root.children.prefix(half)), left = Array(root.children.dropFirst(half))
            var boxes: [ObjectIdentifier: (Box, Int)] = [:], links: [(Node, Node, Int)] = []
            let rootSize = Mindmap.size(root, root: true)
            // One side: leaves stacked downwards, a parent centred on its children; x grows away from the root.
            func side(_ kids: [Node], dir: Double) -> Double {
                var cursor = 0.0
                func walk(_ n: Node, depth: Int, x: Double, branch: Int) -> Double {
                    let sz = Mindmap.size(n, root: false)
                    let cx = x + dir * sz.0 / 2
                    var y: Double
                    if n.children.isEmpty { y = cursor + sz.1 / 2; cursor += sz.1 + 14 }
                    else {
                        let ys = n.children.map { walk($0, depth: depth + 1, x: x + dir * (sz.0 + 44), branch: branch) }
                        y = (ys.first! + ys.last!) / 2
                        if cursor < y + sz.1 / 2 + 14 { cursor = y + sz.1 / 2 + 14 }
                    }
                    boxes[ObjectIdentifier(n)] = ((cx, y, sz.0, sz.1), branch)
                    for c in n.children { links.append((n, c, branch)) }
                    return y
                }
                for (k, n) in kids.enumerated() {
                    let branch = dir > 0 ? k : half + k
                    _ = walk(n, depth: 1, x: dir * (rootSize.0 / 2 + 50), branch: branch)
                    links.append((root, n, branch))
                }
                return max(0, cursor - 14)
            }
            func shift(_ nodes: [Node], by dy: Double) {
                for n in nodes { if let b = boxes[ObjectIdentifier(n)] { boxes[ObjectIdentifier(n)] = ((b.0.x, b.0.y + dy, b.0.w, b.0.h), b.1) }; shift(n.children, by: dy) }
            }
            let hr = side(right, dir: 1), hl = side(left, dir: -1)
            let height = max(hr, hl, rootSize.1)
            shift(right, by: (height - hr) / 2); shift(left, by: (height - hl) / 2)
            boxes[ObjectIdentifier(root)] = ((0, height / 2, rootSize.0, rootSize.1), -1)
            let all = boxes.values.map(\.0)
            let minX = all.map { $0.x - $0.w / 2 }.min()! - 20, maxX = all.map { $0.x + $0.w / 2 }.max()! + 20
            let minY = all.map { $0.y - $0.h / 2 }.min()! - 20, maxY = all.map { $0.y + $0.h / 2 }.max()! + 20
            var s = "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"\(f(minX)) \(f(minY)) \(f(maxX - minX)) \(f(maxY - minY))\" width=\"\(f(maxX - minX))\" height=\"\(f(maxY - minY))\" role=\"img\">"
            for (a, b, branch) in links {
                guard let p = boxes[ObjectIdentifier(a)]?.0, let q = boxes[ObjectIdentifier(b)]?.0 else { continue }
                let dir: Double = q.x >= p.x ? 1 : -1
                let x1 = p.x + dir * p.w / 2, x2 = q.x - dir * q.w / 2, mx = (x1 + x2) / 2
                // Plain nodes are underlined: links meet the line.
                let y1 = a !== root && a.shape == .plain ? p.y + p.h / 2 : p.y, y2 = b.shape == .plain ? q.y + q.h / 2 : q.y
                s += "<path d=\"M\(f(x1)),\(f(y1)) C\(f(mx)),\(f(y1)) \(f(mx)),\(f(y2)) \(f(x2)),\(f(y2))\" style=\"fill:none;stroke:\(Mermaid.colour(branch));stroke-width:2.5\"/>"
            }
            func draw(_ n: Node) {
                guard let (b, branch) = boxes[ObjectIdentifier(n)] else { return }
                let isRoot = n === root
                let style = " style=\"fill:\(isRoot ? "currentColor" : Mermaid.colour(branch));fill-opacity:\(isRoot ? ".1" : ".35")\""
                let x0 = b.x - b.w / 2, y0 = b.y - b.h / 2
                switch isRoot ? .circle : n.shape {
                case .plain: s += "<path d=\"M\(f(x0)),\(f(y0 + b.h)) H\(f(x0 + b.w))\" style=\"stroke:\(Mermaid.colour(branch));stroke-width:2.5\"/>"
                case .rect: s += Mermaid.rect(x0, y0, b.w, b.h, extra: style)
                case .rounded: s += Mermaid.rect(x0, y0, b.w, b.h, rx: 10, extra: style)
                case .circle: s += "<ellipse class=\"node\" cx=\"\(f(b.x))\" cy=\"\(f(b.y))\" rx=\"\(f(b.w / 2))\" ry=\"\(f(b.h / 2))\"\(style)/>"
                case .hexagon: s += "<polygon class=\"node\"\(style) points=\"\(f(x0 + 10)),\(f(y0)) \(f(x0 + b.w - 10)),\(f(y0)) \(f(x0 + b.w)),\(f(b.y)) \(f(x0 + b.w - 10)),\(f(y0 + b.h)) \(f(x0 + 10)),\(f(y0 + b.h)) \(f(x0)),\(f(b.y))\"/>"
                case .cloud: s += Mermaid.rect(x0, y0, b.w, b.h, rx: b.h / 2, extra: style)
                case .bang:
                    let k = 6.0
                    s += "<polygon class=\"node\"\(style) points=\"\(f(x0)),\(f(y0)) \(f(b.x)),\(f(y0 + k)) \(f(x0 + b.w)),\(f(y0)) \(f(x0 + b.w - k)),\(f(b.y)) \(f(x0 + b.w)),\(f(y0 + b.h)) \(f(b.x)),\(f(y0 + b.h - k)) \(f(x0)),\(f(y0 + b.h)) \(f(x0 + k)),\(f(b.y))\"/>"
                }
                s += Mermaid.textBlock(Mermaid.wrap(n.text, 180).joined(separator: "\n"), x: b.x, y: n.shape == .plain && !isRoot ? b.y - 2 : b.y)
                n.children.forEach(draw)
            }
            draw(root)
            return s + "</svg>"
        }
    }

    // MARK: Kanban boards

    public struct Kanban: Equatable, Sendable {
        public struct Card: Equatable, Sendable { public var text: String, meta: [String: String] }
        public struct Column: Equatable, Sendable { public var title: String, cards: [Card] }
        public var columns: [Column] = []

        static func item(_ raw: String) -> (String, [String: String]) {
            var t = raw, meta: [String: String] = [:]
            if let m = t.range(of: "@{") { meta = Mermaid.options(String(t[m.upperBound...])); t = String(t[..<m.lowerBound]).trimmingCharacters(in: .whitespaces) }
            if let o = t.firstIndex(of: "["), t.hasSuffix("]") { t = String(t[t.index(after: o)..<t.index(before: t.endIndex)]) }
            return (Mermaid.label(Mermaid.unquote(t)), meta)
        }

        public static func parse(_ text: String) -> Kanban? {
            let (header, lines) = Mermaid.body(text)
            guard !header.isEmpty, let base = lines.map(\.indent).min() else { return nil }
            var k = Kanban()
            for (indent, l) in lines {
                let (t, meta) = item(l)
                if indent == base || k.columns.isEmpty { k.columns.append(Column(title: t, cards: [])) }
                else { k.columns[k.columns.count - 1].cards.append(Card(text: t, meta: meta)) }
            }
            return k.columns.isEmpty ? nil : k
        }

        public func svg() -> String {
            let colW = 210.0, gap = 14.0
            func lines(_ c: Card) -> [String] { Mermaid.wrap(c.text, colW - 34) }
            func meta(_ c: Card) -> String { [c.meta["ticket"], c.meta["assigned"]].compactMap { $0 }.joined(separator: " · ") }
            func cardH(_ c: Card) -> Double { Double(lines(c).count) * 16 + 18 + (meta(c).isEmpty ? 0 : 16) }
            let H = 20 + 36 + (columns.map { $0.cards.map { cardH($0) + 10 }.reduce(0, +) }.max() ?? 0) + 24
            let W = 20 + Double(columns.count) * (colW + gap) - gap + 20
            var s = Mermaid.svgOpen(W, H)
            for (i, col) in columns.enumerated() {
                let x = 20 + Double(i) * (colW + gap)
                s += Mermaid.rect(x, 20, colW, H - 40, cls: "head", rx: 8)
                s += Mermaid.text(col.title + "  \(col.cards.count)", x + 12, 38, cls: "bold")
                var y = 56.0
                for c in col.cards {
                    let h = cardH(c)
                    s += Mermaid.rect(x + 8, y, colW - 16, h, cls: "node", rx: 6, extra: " style=\"fill:var(--bg,Canvas);stroke-opacity:.35\"")
                    let priority = (c.meta["priority"] ?? "").lowercased()
                    let bar = priority.contains("very high") ? "#e15759" : priority.contains("high") ? "#f28e2b" : priority.contains("low") ? "#59a14f" : ""
                    if !bar.isEmpty { s += Mermaid.rect(x + 8, y, 4, h, cls: "", extra: " style=\"fill:\(bar)\"") }
                    for (k, l) in lines(c).enumerated() { s += Mermaid.text(l, x + 18, y + 17 + Double(k) * 16) }
                    if !meta(c).isEmpty { s += Mermaid.text(meta(c), x + 18, y + h - 12, cls: "small muted") }
                    y += h + 10
                }
            }
            return s + "</svg>"
        }
    }

    // MARK: ZenUML (read into a sequence diagram)

    public enum ZenUML {
        public static func parse(_ text: String) -> Sequence? {
            let (header, lines) = Mermaid.body(text)
            guard !header.isEmpty else { return nil }
            var sq = Sequence()
            enum Block { case call(receiver: String, caller: String), frame }
            var blocks: [Block] = []
            func context() -> String? { for b in blocks.reversed() { if case .call(let r, _) = b { return r } }; return nil }
            func caller() -> String? { for b in blocks.reversed() { if case .call(_, let c) = b { return c } }; return nil }
            let arrow = try! NSRegularExpression(pattern: #"^(?:[\w<>\[\]]+\s+)?(?:\w+\s*=\s*)?(?:([\w]+)\s*->\s*)?(new\s+)?([A-Za-z_]\w*)(?:\.(\w+\s*\(.*?\)))?\s*(\(.*?\))?\s*(?::\s*(.*?))?\s*(\{)?\s*$"#)
            for (_, raw) in lines {
                var l = raw
                if let c = l.range(of: "//") { l = String(l[..<c.lowerBound]).trimmingCharacters(in: .whitespaces) }
                if l.isEmpty || Mermaid.after("title", l) != nil { continue }
                if l.hasPrefix("@") {
                    let parts = l.dropFirst().split(separator: " ").map(String.init)
                    if parts.count >= 2, parts[0].lowercased() != "return" {
                        sq.participants.append(Sequence.Participant(id: parts[1], name: parts[1], actor: parts[0].lowercased() == "actor"))
                        continue
                    }
                }
                let lower = l.lowercased()
                if l.hasPrefix("}") {
                    let rest = l.dropFirst().trimmingCharacters(in: .whitespaces)
                    if rest.lowercased().hasPrefix("else") || rest.lowercased().hasPrefix("catch") || rest.lowercased().hasPrefix("finally") {
                        var cond = rest.drop { $0 != "(" }.dropFirst().prefix { $0 != ")" }
                        if cond.isEmpty { cond = Substring(rest.prefix { $0.isLetter }) }
                        sq.steps.append(.frameElse(text: String(cond)))
                        continue
                    }
                    if case .frame? = blocks.popLast() { sq.steps.append(.frameEnd) }
                    continue
                }
                if lower.hasPrefix("return ") || lower.hasPrefix("@return") {
                    if let from = context(), let to = caller() {
                        sq.steps.append(.message(from: from, to: to, text: String(l.drop { $0 != " " }).trimmingCharacters(in: .whitespaces), dotted: true, arrow: true, cross: false))
                    }
                    continue
                }
                let frameWords = ["if": "alt", "while": "loop", "for": "loop", "foreach": "loop", "loop": "loop", "opt": "opt", "par": "par", "try": "critical", "critical": "critical"]
                let word = String(lower.prefix { $0.isLetter })
                if let kind = frameWords[word], l.hasSuffix("{"), !l.contains(".") || word != "par" {
                    let cond = l.drop { $0 != "(" }.dropFirst().prefix { $0 != ")" }
                    sq.steps.append(.frameStart(kind: kind, text: String(cond)))
                    blocks.append(.frame)
                    continue
                }
                let ns = NSRange(l.startIndex..., in: l)
                guard let m = arrow.firstMatch(in: l, range: ns) else { continue }
                func g(_ i: Int) -> String? { Range(m.range(at: i), in: l).map { String(l[$0]) } }
                guard let target = g(3) else { continue }
                let from = g(1) ?? context() ?? sq.participants.first(where: { $0.id != target })?.id ?? "Client"
                let label = g(6).map { Mermaid.label($0) } ?? (g(2) != nil ? "«new»" + (g(5) ?? "") : g(4) ?? "")
                if g(4) == nil && g(6) == nil && g(2) == nil && g(1) == nil {
                    // A bare word declares a participant.
                    if !sq.participants.contains(where: { $0.id == target }) { sq.participants.append(Sequence.Participant(id: target, name: target, actor: false)) }
                    continue
                }
                sq.ensure(from); sq.ensure(target)
                sq.steps.append(.message(from: from, to: target, text: label, dotted: false, arrow: true, cross: false))
                if g(7) != nil { blocks.append(.call(receiver: target, caller: from)) }
            }
            return sq.participants.isEmpty ? nil : sq
        }
    }
}
