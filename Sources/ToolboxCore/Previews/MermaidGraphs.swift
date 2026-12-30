import Foundation

/// Mermaid diagrams made of boxes and links, drawn by our own code: class, state, entity-relationship, requirement,
/// C4, architecture and block diagrams. Foundation only; compiled into the extensions.
extension Mermaid {
    /// An SVG start tag whose picture starts at (x0, y0).
    static func svgOpen(x0: Double, y0: Double, _ w: Double, _ h: Double) -> String {
        "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"\(f(x0)) \(f(y0)) \(f(w)) \(f(h))\" width=\"\(f(w))\" height=\"\(f(h))\" role=\"img\">" + arrowDefs
    }

    static func direction(_ line: String) -> String? {
        guard let d = after("direction", line)?.uppercased(), ["TB", "TD", "BT", "LR", "RL"].contains(d) else { return nil }
        return d == "TB" ? "TD" : d
    }

    /// `A~T~` → `A<T>` (Mermaid's way of writing generic types).
    static func generic(_ s: String) -> String {
        var out = "", open = false
        for c in s { if c == "~" { out.append(open ? ">" : "<"); open.toggle() } else { out.append(c) } }
        return out
    }

    // MARK: Class diagrams

    public struct ClassDiagram: Equatable, Sendable {
        public struct Class: Equatable, Sendable {
            public var id: String, label: String, annotation = "", fields: [String] = [], methods: [String] = []
        }
        public struct Relation: Equatable, Sendable {
            public var from: String, to: String, startMark: String?, endMark: String?, dotted: Bool, label: String, fromCard: String, toCard: String
        }
        public var direction = "TD"
        public var classes: [Class] = []
        public var relations: [Relation] = []

        mutating func ensure(_ raw: String) -> Int {
            var id = raw, label: String?
            if let b = id.firstIndex(of: "["), id.hasSuffix("]") { label = Mermaid.unquote(String(id[id.index(after: b)..<id.index(before: id.endIndex)])); id = String(id[..<b]) }
            if let c = id.range(of: ":::") { id = String(id[..<c.lowerBound]) }
            let shown = Mermaid.generic(id)
            id = String(id.split(separator: "~").first ?? Substring(id))
            if let k = classes.firstIndex(where: { $0.id == id }) { if let label { classes[k].label = label }; return k }
            classes.append(Class(id: id, label: label ?? shown))
            return classes.count - 1
        }

        mutating func member(_ k: Int, _ m: String) {
            let t = Mermaid.generic(m.trimmingCharacters(in: .whitespaces))
            if t.isEmpty { return }
            if t.hasPrefix("<<") && t.hasSuffix(">>") { classes[k].annotation = String(t.dropFirst(2).dropLast(2)); return }
            if t.contains("(") { classes[k].methods.append(t) } else { classes[k].fields.append(t) }
        }

        static let relation = try! NSRegularExpression(pattern: #"^([\w.`~\[\]"]+)\s*(?:"([^"]*)")?\s*(<\||\*|o|<)?(--|\.\.)(\|>|\*|o|>)?\s*(?:"([^"]*)")?\s*([\w.`~\[\]"]+)\s*(?::\s*(.*))?$"#)

        public static func parse(_ text: String) -> ClassDiagram? {
            let (header, lines) = Mermaid.body(text)
            guard !header.isEmpty else { return nil }
            var d = ClassDiagram()
            var open: Int?
            for (_, l) in lines {
                if let k = open {
                    if l.hasPrefix("}") { open = nil } else { d.member(k, l) }
                    continue
                }
                if let dir = Mermaid.direction(l) { d.direction = dir; continue }
                let lower = l.lowercased()
                if lower.hasPrefix("note") || lower.hasPrefix("classdef ") || lower.hasPrefix("style ") || lower.hasPrefix("cssclass ") || lower.hasPrefix("click ")
                    || lower.hasPrefix("link ") || lower.hasPrefix("callback ") || lower.hasPrefix("namespace ") || l == "}" { continue }
                if lower.hasPrefix("class ") {
                    var rest = String(l.dropFirst(6)).trimmingCharacters(in: .whitespaces)
                    let opens = rest.hasSuffix("{")
                    if opens { rest = String(rest.dropLast()).trimmingCharacters(in: .whitespaces) }
                    let k = d.ensure(rest)
                    if opens { open = k }
                    continue
                }
                if l.hasPrefix("<<"), let close = l.range(of: ">>") {
                    let k = d.ensure(String(l[close.upperBound...]).trimmingCharacters(in: .whitespaces))
                    d.classes[k].annotation = String(l[l.index(l.startIndex, offsetBy: 2)..<close.lowerBound])
                    continue
                }
                let ns = NSRange(l.startIndex..., in: l)
                if let m = relation.firstMatch(in: l, range: ns) {
                    func g(_ i: Int) -> String? { Range(m.range(at: i), in: l).map { String(l[$0]) } }
                    func mark(_ s: String?) -> String? {
                        switch s { case "<|"?, "|>"?: return "mt"; case "*"?: return "md"; case "o"?: return "mh"; case "<"?, ">"?: return "mv"; default: return nil }
                    }
                    let a = d.ensure(g(1)!), b = d.ensure(g(7)!)
                    d.relations.append(Relation(from: d.classes[a].id, to: d.classes[b].id, startMark: mark(g(3)), endMark: mark(g(5)), dotted: g(4) == "..",
                                                label: Mermaid.label(g(8) ?? ""), fromCard: g(2) ?? "", toCard: g(6) ?? ""))
                    continue
                }
                // `Name : +member`
                if let c = l.firstIndex(of: ":"), !l[..<c].contains(" ") || l[..<c].hasSuffix(" ") {
                    let name = l[..<c].trimmingCharacters(in: .whitespaces)
                    if !name.isEmpty, !name.contains(" ") { d.member(d.ensure(name), String(l[l.index(after: c)...])); continue }
                }
                if !l.contains(" "), !l.contains("-") { _ = d.ensure(l) }
            }
            return d.classes.isEmpty ? nil : d
        }

        func size(_ c: Class) -> (Double, Double) {
            let all = [c.label, c.annotation.isEmpty ? "" : "«\(c.annotation)»"] + c.fields + c.methods
            let w = max(90, (all.map(Mermaid.width).max() ?? 0) + 26)
            let h = 32 + (c.annotation.isEmpty ? 0 : 16) + Double(max(1, c.fields.count)) * 18 + 6 + Double(max(1, c.methods.count)) * 18 + 6
            return (w, h)
        }

        public func svg() -> String {
            let sizes = Dictionary(uniqueKeysWithValues: classes.map { ($0.id, size($0)) })
            let (pos, sz) = Mermaid.layered(ids: classes.map(\.id), links: relations.map { ($0.from, $0.to) }, sizes: sizes, direction: direction, gapAcross: 40, gapAlong: 70)
            var s = Mermaid.svgOpen(sz.0, sz.1, defs: true), labels = "", reach = (0.0, 0.0)
            for r in relations {
                guard let a = pos[r.from], let b = pos[r.to] else { continue }
                let l = Mermaid.link(a, b, cls: r.dotted ? "edge dot" : "edge", start: r.startMark, end: r.endMark, label: r.label, same: r.from == r.to, avoid: Array(pos.values))
                s += l.path; labels += l.label; reach = (max(reach.0, l.reach.0), max(reach.1, l.reach.1))
                if r.from != r.to {
                    for (card, p, u) in [(r.fromCard, l.from, l.fromDir), (r.toCard, l.to, l.toDir)] where !card.isEmpty {
                        labels += Mermaid.text(card, p.0 + u.0 * 22 - u.1 * 12, p.1 + u.1 * 22 + u.0 * 12, anchor: "middle", cls: "small")
                    }
                }
            }
            for c in classes {
                guard let p = pos[c.id] else { continue }
                let x0 = p.x - p.w / 2, y0 = p.y - p.h / 2
                s += Mermaid.rect(x0, y0, p.w, p.h)
                var y = y0 + 16
                if !c.annotation.isEmpty { s += Mermaid.text("«\(c.annotation)»", p.x, y, anchor: "middle", cls: "small"); y += 16 }
                s += Mermaid.text(c.label, p.x, y, anchor: "middle", cls: "bold")
                y += 16
                s += "<path class=\"edge\" d=\"M\(f(x0)),\(f(y)) H\(f(x0 + p.w))\"/>"
                y += 12
                for m in c.fields { s += Mermaid.text(m, x0 + 10, y); y += 18 }
                if c.fields.isEmpty { y += 18 }
                y -= 6
                s += "<path class=\"edge\" d=\"M\(f(x0)),\(f(y)) H\(f(x0 + p.w))\"/>"
                y += 12
                for m in c.methods { s += Mermaid.text(m, x0 + 10, y); y += 18 }
            }
            return Mermaid.grow(s + labels + "</svg>", toReach: reach)
        }
    }

    // MARK: State diagrams

    public struct StateDiagram: Equatable, Sendable {
        public enum Kind: String, Sendable { case normal, start, end, choice, fork, join, composite }
        public struct State: Equatable, Sendable {
            public var id: String, label: String, kind: Kind, parent: String?, descriptions: [String] = []
        }
        public struct Transition: Equatable, Sendable { public var from: String, to: String, label: String }
        public var direction = "TD"
        public var states: [State] = []
        public var transitions: [Transition] = []

        mutating func ensure(_ raw: String, parent: String?, kind: Kind = .normal) -> String {
            var id = raw.trimmingCharacters(in: .whitespaces)
            if let c = id.range(of: ":::") { id = String(id[..<c.lowerBound]) }
            if let k = states.firstIndex(where: { $0.id == id }) {
                if kind != .normal { states[k].kind = kind }
                return id
            }
            states.append(State(id: id, label: id, kind: kind, parent: parent))
            return id
        }

        public static func parse(_ text: String) -> StateDiagram? {
            let (header, lines) = Mermaid.body(text)
            guard !header.isEmpty else { return nil }
            var d = StateDiagram()
            var stack: [String] = []
            var inNote = false
            for (_, l) in lines {
                let lower = l.lowercased()
                if inNote { if lower.hasPrefix("end note") { inNote = false }; continue }
                if lower.hasPrefix("note ") { if !l.contains(":") { inNote = true }; continue }
                if let dir = Mermaid.direction(l) { if stack.isEmpty { d.direction = dir }; continue }
                if l == "}" { _ = stack.popLast(); continue }
                if l == "--" || l == "||" || lower.hasPrefix("classdef ") || lower.hasPrefix("class ") || lower.hasPrefix("style ") || lower.hasPrefix("hide ") || lower.hasPrefix("scale ") { continue }
                let scope = stack.last
                func node(_ raw: String, left: Bool) -> String {
                    let t = raw.trimmingCharacters(in: .whitespaces)
                    if t == "[*]" { return d.ensure((left ? "[*]start" : "[*]end") + ":" + (scope ?? ""), parent: scope, kind: left ? .start : .end) }
                    return d.ensure(t, parent: scope)
                }
                if lower.hasPrefix("state ") {
                    var rest = String(l.dropFirst(6)).trimmingCharacters(in: .whitespaces)
                    let opens = rest.hasSuffix("{")
                    if opens { rest = String(rest.dropLast()).trimmingCharacters(in: .whitespaces) }
                    var kind = StateDiagram.Kind.normal
                    for (tag, k) in [("<<choice>>", Kind.choice), ("<<fork>>", .fork), ("<<join>>", .join), ("[[choice]]", .choice), ("[[fork]]", .fork), ("[[join]]", .join)] where rest.hasSuffix(tag) {
                        kind = k; rest = String(rest.dropLast(tag.count)).trimmingCharacters(in: .whitespaces)
                    }
                    var id = rest, label: String?
                    if rest.hasPrefix("\""), let r = rest.range(of: "\" as ") {
                        label = String(rest[rest.index(after: rest.startIndex)..<r.lowerBound]); id = String(rest[r.upperBound...]).trimmingCharacters(in: .whitespaces)
                    } else if let r = rest.range(of: " as ") {
                        label = Mermaid.unquote(String(rest[r.upperBound...])); id = String(rest[..<r.lowerBound])
                    }
                    var desc: String?
                    if let c = id.firstIndex(of: ":") { desc = id[id.index(after: c)...].trimmingCharacters(in: .whitespaces); id = id[..<c].trimmingCharacters(in: .whitespaces) }
                    let sid = d.ensure(id, parent: scope, kind: opens ? .composite : kind)
                    let k = d.states.firstIndex { $0.id == sid }!
                    if let label { d.states[k].label = Mermaid.label(label) }
                    if let desc, !desc.isEmpty { d.states[k].descriptions.append(Mermaid.label(desc)) }
                    if opens { stack.append(sid) }
                    continue
                }
                if let arrow = l.range(of: "-->") {
                    var right = String(l[arrow.upperBound...]), label = ""
                    if let c = right.firstIndex(of: ":") { label = Mermaid.label(String(right[right.index(after: c)...])); right = String(right[..<c]) }
                    let a = node(String(l[..<arrow.lowerBound]), left: true), b = node(right, left: false)
                    d.transitions.append(Transition(from: a, to: b, label: label))
                    continue
                }
                if let c = l.firstIndex(of: ":") {
                    let id = d.ensure(String(l[..<c]), parent: scope)
                    let k = d.states.firstIndex { $0.id == id }!
                    d.states[k].descriptions.append(Mermaid.label(String(l[l.index(after: c)...])))
                    continue
                }
                if !l.contains(" ") { _ = d.ensure(l, parent: scope) }
            }
            return d.states.isEmpty ? nil : d
        }

        func size(_ s: State) -> (Double, Double) {
            let horizontal = direction == "LR" || direction == "RL"
            switch s.kind {
            case .start: return (18, 18)
            case .end: return (22, 22)
            case .choice: return (30, 30)
            case .fork, .join: return horizontal ? (8, 70) : (70, 8)
            case .normal, .composite:
                let w = max(60, ([s.label] + s.descriptions).map(Mermaid.width).max()! + 30)
                return (w, 36 + (s.descriptions.isEmpty ? 0 : Double(s.descriptions.count) * 16 + 8))
            }
        }

        func children(_ id: String) -> [State] { states.filter { $0.parent == id } }

        public func svg() -> String {
            let composites = Set(states.filter { $0.kind == .composite }.map(\.id))
            // Links into a composite go to its start (or first state), links out of it leave from its end (or last).
            func entry(_ id: String) -> String {
                guard composites.contains(id) else { return id }
                let kids = children(id)
                return entry(kids.first { $0.kind == .start }?.id ?? kids.first?.id ?? id)
            }
            func exit(_ id: String) -> String {
                guard composites.contains(id) else { return id }
                let kids = children(id)
                return exit(kids.first { $0.kind == .end }?.id ?? kids.last?.id ?? id)
            }
            let leaves = states.filter { $0.kind != .composite || children($0.id).isEmpty }
            let sizes = Dictionary(uniqueKeysWithValues: leaves.map { ($0.id, size($0)) })
            let (laid, _) = Mermaid.layered(ids: leaves.map(\.id), links: transitions.map { (exit($0.from), entry($0.to)) }, sizes: sizes, direction: direction, gapAcross: 36, gapAlong: 60)
            var pos = laid
            // Frames for composites, innermost first.
            func depth(_ s: State) -> Int { var n = 0, p = s.parent; while let q = p { n += 1; p = states.first { $0.id == q }?.parent }; return n }
            for c in states.filter({ $0.kind == .composite && !children($0.id).isEmpty }).sorted(by: { depth($0) > depth($1) }) {
                let boxes = children(c.id).compactMap { pos[$0.id] }
                guard !boxes.isEmpty else { continue }
                let x0 = boxes.map { $0.x - $0.w / 2 }.min()! - 14, x1 = boxes.map { $0.x + $0.w / 2 }.max()! + 14
                let y0 = boxes.map { $0.y - $0.h / 2 }.min()! - 30, y1 = boxes.map { $0.y + $0.h / 2 }.max()! + 14
                let w = max(x1 - x0, Mermaid.width(c.label) + 24)
                pos[c.id] = (x0 + w / 2, (y0 + y1) / 2, w, y1 - y0)
            }
            let all = Array(pos.values)
            let minX = min(0, all.map { $0.x - $0.w / 2 }.min()! - 12), minY = min(0, all.map { $0.y - $0.h / 2 }.min()! - 12)
            let maxX = all.map { $0.x + $0.w / 2 }.max()! + 20, maxY = all.map { $0.y + $0.h / 2 }.max()! + 20
            var s = Mermaid.svgOpen(x0: minX, y0: minY, maxX - minX, maxY - minY), labels = "", reach = (0.0, 0.0)
            for c in states where c.kind == .composite { if let p = pos[c.id], !children(c.id).isEmpty {
                s += Mermaid.rect(p.x - p.w / 2, p.y - p.h / 2, p.w, p.h, cls: "node", rx: 8)
                s += Mermaid.rect(p.x - p.w / 2, p.y - p.h / 2, p.w, 24, cls: "head", rx: 8)
                s += Mermaid.text(c.label, p.x - p.w / 2 + 10, p.y - p.h / 2 + 12, cls: "bold")
            } }
            for t in transitions {
                guard let a = pos[t.from], let b = pos[t.to] else { continue }
                let l = Mermaid.link(a, b, end: "ma", label: t.label, same: t.from == t.to, avoid: Array(laid.values), clear: composites.compactMap { pos[$0] })
                s += l.path; labels += l.label; reach = (max(reach.0, l.reach.0), max(reach.1, l.reach.1))
            }
            for st in states where st.kind != .composite || children(st.id).isEmpty {
                guard let p = pos[st.id] else { continue }
                switch st.kind {
                case .start: s += "<circle class=\"solid\" cx=\"\(f(p.x))\" cy=\"\(f(p.y))\" r=\"8\"/>"
                case .end: s += "<circle class=\"hollow\" cx=\"\(f(p.x))\" cy=\"\(f(p.y))\" r=\"10\"/><circle class=\"solid\" cx=\"\(f(p.x))\" cy=\"\(f(p.y))\" r=\"6\"/>"
                case .choice: s += "<polygon class=\"node\" points=\"\(f(p.x)),\(f(p.y - 15)) \(f(p.x + 15)),\(f(p.y)) \(f(p.x)),\(f(p.y + 15)) \(f(p.x - 15)),\(f(p.y))\"/>"
                case .fork, .join: s += Mermaid.rect(p.x - p.w / 2, p.y - p.h / 2, p.w, p.h, cls: "solid", rx: 2)
                case .normal, .composite:
                    s += Mermaid.rect(p.x - p.w / 2, p.y - p.h / 2, p.w, p.h, rx: 10)
                    if st.descriptions.isEmpty { s += Mermaid.textBlock(st.label, x: p.x, y: p.y) } else {
                        let top = p.y - p.h / 2
                        s += Mermaid.text(st.label, p.x, top + 17, anchor: "middle", cls: "bold")
                        s += "<path class=\"edge\" d=\"M\(f(p.x - p.w / 2)),\(f(top + 34)) H\(f(p.x + p.w / 2))\"/>"
                        for (k, d) in st.descriptions.enumerated() { s += Mermaid.text(d, p.x, top + 50 + Double(k) * 16, anchor: "middle") }
                    }
                }
            }
            return Mermaid.grow(s + labels + "</svg>", toReach: reach)
        }
    }

    // MARK: Entity-relationship diagrams

    public struct ERDiagram: Equatable, Sendable {
        public enum End: String, Sendable { case zeroOrOne, exactlyOne, zeroOrMore, oneOrMore }
        public struct Attribute: Equatable, Sendable { public var type: String, name: String, keys: String }
        public struct Entity: Equatable, Sendable { public var id: String, label: String, attributes: [Attribute] = [] }
        public struct Relation: Equatable, Sendable { public var from: String, to: String, fromEnd: End, toEnd: End, identifying: Bool, label: String }
        public var direction = "TD"
        public var entities: [Entity] = []
        public var relations: [Relation] = []

        mutating func ensure(_ raw: String) -> String {
            var id = Mermaid.unquote(raw), label: String?
            if let b = id.firstIndex(of: "["), id.hasSuffix("]") { label = Mermaid.unquote(String(id[id.index(after: b)..<id.index(before: id.endIndex)])); id = String(id[..<b]) }
            if let k = entities.firstIndex(where: { $0.id == id }) { if let label { entities[k].label = label }; return id }
            entities.append(Entity(id: id, label: label ?? id))
            return id
        }

        static let relation = try! NSRegularExpression(pattern: #"^("[^"]+"|\S+)\s*(\|o|\|\||\}o|\}\|)(--|\.\.)(o\||\|\||o\{|\|\{)\s*("[^"]+"|\S+)\s*:\s*(.*)$"#)

        public static func parse(_ text: String) -> ERDiagram? {
            let (header, lines) = Mermaid.body(text)
            guard !header.isEmpty else { return nil }
            var d = ERDiagram()
            var open: String?
            for (_, l) in lines {
                if let id = open {
                    if l.hasPrefix("}") { open = nil; continue }
                    var t = l, keys = ""
                    if let q = t.firstIndex(of: "\"") { t = String(t[..<q]) }
                    let parts = t.split(separator: " ").map(String.init)
                    guard parts.count >= 2 else { continue }
                    if parts.count > 2 { keys = parts[2...].joined(separator: " ").replacingOccurrences(of: " ", with: "") }
                    let k = d.entities.firstIndex { $0.id == id }!
                    d.entities[k].attributes.append(Attribute(type: Mermaid.generic(parts[0]), name: parts[1], keys: keys.replacingOccurrences(of: ",", with: ", ")))
                    continue
                }
                if let dir = Mermaid.direction(l) { d.direction = dir; continue }
                if l.hasSuffix("{") { open = d.ensure(String(l.dropLast()).trimmingCharacters(in: .whitespaces)); continue }
                let ns = NSRange(l.startIndex..., in: l)
                if let m = relation.firstMatch(in: l, range: ns) {
                    func g(_ i: Int) -> String { Range(m.range(at: i), in: l).map { String(l[$0]) } ?? "" }
                    let left: [String: End] = ["|o": .zeroOrOne, "||": .exactlyOne, "}o": .zeroOrMore, "}|": .oneOrMore]
                    let right: [String: End] = ["o|": .zeroOrOne, "||": .exactlyOne, "o{": .zeroOrMore, "|{": .oneOrMore]
                    let a = d.ensure(g(1)), b = d.ensure(g(5))
                    d.relations.append(Relation(from: a, to: b, fromEnd: left[g(2)]!, toEnd: right[g(4)]!, identifying: g(3) == "--", label: Mermaid.label(Mermaid.unquote(g(6)))))
                    continue
                }
                if !l.contains(" ") || l.hasPrefix("\"") { _ = d.ensure(l) }
            }
            return d.entities.isEmpty ? nil : d
        }

        func columns(_ e: Entity) -> (Double, Double, Double) {
            ((e.attributes.map { Mermaid.width($0.type) }.max() ?? 0) + 16, (e.attributes.map { Mermaid.width($0.name) }.max() ?? 0) + 16,
             (e.attributes.map { Mermaid.width($0.keys) }.max() ?? 0) + (e.attributes.contains { !$0.keys.isEmpty } ? 16 : 0))
        }

        func size(_ e: Entity) -> (Double, Double) {
            let c = columns(e)
            return (max(100, Mermaid.width(e.label) + 30, c.0 + c.1 + c.2), 30 + Double(e.attributes.count) * 22)
        }

        /// Crow's-foot marks at one end of a relation: `p` is where it meets the box, `u` points along the line away from it.
        static func crow(_ p: (Double, Double), _ u: (Double, Double), _ end: End) -> String {
            let n = (-u.1, u.0)
            func pt(_ along: Double, _ across: Double) -> String { "\(f(p.0 + u.0 * along + n.0 * across)),\(f(p.1 + u.1 * along + n.1 * across))" }
            func bar(_ at: Double) -> String { "M\(pt(at, -7)) L\(pt(at, 7))" }
            var d = "", circle = ""
            switch end {
            case .exactlyOne: d = bar(8) + " " + bar(14)
            case .zeroOrOne: d = bar(8); circle = pt(19, 0)
            case .oneOrMore: d = "M\(pt(0, -7)) L\(pt(12, 0)) L\(pt(0, 7)) " + bar(16)
            case .zeroOrMore: d = "M\(pt(0, -7)) L\(pt(12, 0)) L\(pt(0, 7))"; circle = pt(18, 0)
            }
            var s = "<path class=\"edge\" d=\"\(d)\"/>"
            if !circle.isEmpty { let c = circle.split(separator: ","); s += "<circle class=\"hollow\" cx=\"\(c[0])\" cy=\"\(c[1])\" r=\"5\"/>" }
            return s
        }

        public func svg() -> String {
            let sizes = Dictionary(uniqueKeysWithValues: entities.map { ($0.id, size($0)) })
            let (pos, sz) = Mermaid.layered(ids: entities.map(\.id), links: relations.map { ($0.from, $0.to) }, sizes: sizes, direction: direction, gapAcross: 50, gapAlong: 80)
            var s = Mermaid.svgOpen(sz.0, sz.1), labels = "", reach = (0.0, 0.0)
            for r in relations {
                guard let a = pos[r.from], let b = pos[r.to] else { continue }
                let l = Mermaid.link(a, b, cls: r.identifying ? "edge" : "edge dot", label: r.label, same: r.from == r.to, avoid: Array(pos.values))
                s += l.path; labels += l.label; reach = (max(reach.0, l.reach.0), max(reach.1, l.reach.1))
                guard r.from != r.to else { continue }
                labels += ERDiagram.crow(l.from, l.fromDir, r.fromEnd) + ERDiagram.crow(l.to, l.toDir, r.toEnd)
            }
            for e in entities {
                guard let p = pos[e.id] else { continue }
                let x0 = p.x - p.w / 2, y0 = p.y - p.h / 2
                s += Mermaid.rect(x0, y0, p.w, p.h) + Mermaid.rect(x0, y0, p.w, 30, cls: "head")
                s += Mermaid.text(e.label, p.x, y0 + 15, anchor: "middle", cls: "bold")
                let c = columns(e), extra = (p.w - c.0 - c.1 - c.2) / 3
                for (k, at) in e.attributes.enumerated() {
                    let y = y0 + 30 + Double(k) * 22
                    s += "<path class=\"grid\" d=\"M\(f(x0)),\(f(y)) H\(f(x0 + p.w))\"/>"
                    s += Mermaid.text(at.type, x0 + 8, y + 11, cls: "muted") + Mermaid.text(at.name, x0 + c.0 + extra + 8, y + 11)
                    if !at.keys.isEmpty { s += Mermaid.text(at.keys, x0 + c.0 + c.1 + 2 * extra + 8, y + 11, cls: "small bold") }
                }
            }
            return Mermaid.grow(s + labels + "</svg>", toReach: reach)
        }
    }

    // MARK: Requirement diagrams

    public struct RequirementDiagram: Equatable, Sendable {
        public struct Item: Equatable, Sendable { public var id: String, kind: String, fields: [(String, String)]
            public static func == (a: Item, b: Item) -> Bool { a.id == b.id && a.kind == b.kind && a.fields.map { $0.0 + "=" + $0.1 } == b.fields.map { $0.0 + "=" + $0.1 } }
        }
        public struct Relation: Equatable, Sendable { public var from: String, to: String, type: String }
        public var direction = "TD"
        public var items: [Item] = []
        public var relations: [Relation] = []

        static let kinds = ["requirement": "Requirement", "functionalrequirement": "Functional requirement", "interfacerequirement": "Interface requirement",
                            "performancerequirement": "Performance requirement", "physicalrequirement": "Physical requirement",
                            "designconstraint": "Design constraint", "element": "Element"]
        static let forward = try! NSRegularExpression(pattern: #"^(\S+)\s*-\s*(\w+)\s*->\s*(\S+)$"#)
        static let backward = try! NSRegularExpression(pattern: #"^(\S+)\s*<-\s*(\w+)\s*-\s*(\S+)$"#)

        public static func parse(_ text: String) -> RequirementDiagram? {
            let (header, lines) = Mermaid.body(text)
            guard !header.isEmpty else { return nil }
            var d = RequirementDiagram()
            var open: Int?
            for (_, l) in lines {
                if let k = open {
                    if l.hasPrefix("}") { open = nil; continue }
                    guard let c = l.firstIndex(of: ":") else { continue }
                    var key = l[..<c].trimmingCharacters(in: .whitespaces)
                    key = ["id": "Id", "text": "Text", "risk": "Risk", "verifymethod": "Verification", "type": "Type", "docref": "Document"][key.lowercased()] ?? key
                    d.items[k].fields.append((key, Mermaid.unquote(String(l[l.index(after: c)...]))))
                    continue
                }
                if let dir = Mermaid.direction(l) { d.direction = dir; continue }
                let first = l.split(separator: " ").first.map { $0.lowercased() } ?? ""
                if let kind = kinds[first], l.hasSuffix("{") {
                    let name = Mermaid.unquote(String(l.dropFirst(first.count).dropLast()))
                    d.items.append(Item(id: name, kind: kind, fields: []))
                    open = d.items.count - 1
                    continue
                }
                let ns = NSRange(l.startIndex..., in: l)
                for (rx, flip) in [(forward, false), (backward, true)] {
                    guard let m = rx.firstMatch(in: l, range: ns) else { continue }
                    func g(_ i: Int) -> String { Range(m.range(at: i), in: l).map { Mermaid.unquote(String(l[$0])) } ?? "" }
                    d.relations.append(Relation(from: flip ? g(3) : g(1), to: flip ? g(1) : g(3), type: g(2).lowercased()))
                    for id in [g(1), g(3)] where !d.items.contains(where: { $0.id == id }) { d.items.append(Item(id: id, kind: "Element", fields: [])) }
                    break
                }
            }
            return d.items.isEmpty ? nil : d
        }

        func lines(_ i: Item) -> [String] { i.fields.flatMap { Mermaid.wrap("\($0.0): \($0.1)", 230) } }

        public func svg() -> String {
            let sizes = Dictionary(uniqueKeysWithValues: items.map { i in
                (i.id, (max(150, ([i.id, "«\(i.kind)»"] + lines(i)).map(Mermaid.width).max()! + 24), 50 + Double(lines(i).count) * 17 + (i.fields.isEmpty ? 0 : 10)))
            })
            let (pos, sz) = Mermaid.layered(ids: items.map(\.id), links: relations.map { ($0.from, $0.to) }, sizes: sizes, direction: direction, gapAcross: 40, gapAlong: 80)
            var s = Mermaid.svgOpen(sz.0, sz.1, defs: true), labels = "", reach = (0.0, 0.0)
            for r in relations {
                guard let a = pos[r.from], let b = pos[r.to] else { continue }
                let l = Mermaid.link(a, b, cls: "edge dot", end: r.type == "contains" ? nil : "mv", label: "«\(r.type)»", same: r.from == r.to, avoid: Array(pos.values))
                s += l.path; labels += l.label; reach = (max(reach.0, l.reach.0), max(reach.1, l.reach.1))
            }
            for i in items {
                guard let p = pos[i.id] else { continue }
                let x0 = p.x - p.w / 2, y0 = p.y - p.h / 2
                s += Mermaid.rect(x0, y0, p.w, p.h) + Mermaid.rect(x0, y0, p.w, 44, cls: "head")
                s += Mermaid.text("«\(i.kind)»", p.x, y0 + 14, anchor: "middle", cls: "small") + Mermaid.text(i.id, p.x, y0 + 31, anchor: "middle", cls: "bold")
                for (k, line) in lines(i).enumerated() { s += Mermaid.text(line, x0 + 10, y0 + 60 + Double(k) * 17) }
            }
            return Mermaid.grow(s + labels + "</svg>", toReach: reach)
        }
    }

    /// Arguments of a call such as `Rel(a, b, "Uses, often", "HTTPS")`, split at commas outside quotes.
    static func arguments(_ s: String) -> [String] {
        var out: [String] = [], cur = "", quoted = false
        for c in s {
            if c == "\"" { quoted.toggle(); continue }
            if c == ",", !quoted { out.append(cur.trimmingCharacters(in: .whitespaces)); cur = ""; continue }
            cur.append(c)
        }
        out.append(cur.trimmingCharacters(in: .whitespaces))
        return out.filter { !$0.hasPrefix("$") }
    }

    // MARK: C4 diagrams

    public struct C4: Equatable, Sendable {
        public struct Element: Equatable, Sendable {
            public var alias: String, label: String, kind: String, technology: String, description: String, external: Bool, boundary: String?
        }
        public struct Boundary: Equatable, Sendable { public var alias: String, label: String, type: String, parent: String? }
        public struct Rel: Equatable, Sendable { public var from: String, to: String, label: String, technology: String, both: Bool }
        public var title = ""
        public var elements: [Element] = []
        public var boundaries: [Boundary] = []
        public var rels: [Rel] = []

        static let call = try! NSRegularExpression(pattern: #"^(\w+)\s*\((.*)\)\s*(\{)?\s*$"#)

        public static func parse(_ text: String) -> C4? {
            let (header, lines) = Mermaid.body(text)
            guard !header.isEmpty else { return nil }
            var d = C4(), stack: [String] = []
            for (_, l) in lines {
                if let t = Mermaid.after("title", l) { d.title = t; continue }
                if l.hasPrefix("}") { _ = stack.popLast(); continue }
                let ns = NSRange(l.startIndex..., in: l)
                guard let m = call.firstMatch(in: l, range: ns), let fr = Range(m.range(at: 1), in: l), let ar = Range(m.range(at: 2), in: l) else { continue }
                let fn = String(l[fr]), lower = fn.lowercased(), args = Mermaid.arguments(String(l[ar])), opens = m.range(at: 3).location != NSNotFound
                func a(_ k: Int) -> String { k < args.count ? args[k] : "" }
                if lower.hasPrefix("birel") || lower.hasPrefix("rel") {
                    let shift = lower.hasPrefix("relindex") ? 1 : 0
                    let back = lower == "rel_back"
                    d.rels.append(Rel(from: back ? a(1 + shift) : a(shift), to: back ? a(shift) : a(1 + shift), label: a(2 + shift), technology: a(3 + shift), both: lower.hasPrefix("birel")))
                    continue
                }
                if lower.hasPrefix("update") || lower.hasPrefix("add") || lower.hasPrefix("show") { continue }
                if opens || lower.contains("boundary") {
                    let type = lower.contains("enterprise") ? "Enterprise" : lower.contains("system") ? "System" : lower.contains("container") ? "Container"
                        : lower.contains("node") ? (a(2).isEmpty ? "Node" : a(2)) : (a(2).isEmpty ? "" : a(2))
                    d.boundaries.append(Boundary(alias: a(0), label: a(1), type: type, parent: stack.last))
                    if opens { stack.append(a(0)) }
                    continue
                }
                let kind = lower.hasPrefix("person") ? "Person" : lower.hasPrefix("system") ? "System" : lower.hasPrefix("container") ? "Container" : lower.hasPrefix("component") ? "Component" : "System"
                let shape = lower.contains("db") ? "db" : lower.contains("queue") ? "queue" : ""
                let hasTech = kind == "Container" || kind == "Component"
                d.elements.append(Element(alias: a(0), label: a(1), kind: kind + (shape.isEmpty ? "" : "|" + shape), technology: hasTech ? a(2) : "",
                                          description: hasTech ? a(3) : a(2), external: lower.contains("_ext"), boundary: stack.last))
            }
            return d.elements.isEmpty ? nil : d
        }

        static let boxW = 210.0
        func lines(_ e: Element) -> [String] {
            var out = Mermaid.wrap(e.label, C4.boxW - 20)
            if !e.technology.isEmpty { out.append("[\(e.technology)]") }
            return out + (e.description.isEmpty ? [] : Mermaid.wrap(e.description, C4.boxW - 20))
        }
        func height(_ e: Element) -> Double { 40 + Double(lines(e).count) * 16 + (e.kind.hasPrefix("Person") ? 32 : 0) + (e.kind.hasSuffix("|db") ? 14 : 0) }

        public func svg() -> String {
            var pos: [String: Box] = [:], frames: [(Boundary, Box)] = []
            /// Lays out one boundary's contents from (x, y): elements four to a row, inner boundaries a row each.
            func place(_ parent: String?, _ x: Double, _ y: Double) -> (Double, Double) {
                var cy = y, maxW = 0.0
                let els = elements.filter { $0.boundary == parent }
                for row in stride(from: 0, to: els.count, by: 4) {
                    let r = els[row..<min(els.count, row + 4)]
                    let h = r.map(height).max() ?? 0
                    for (k, e) in r.enumerated() { pos[e.alias] = (x + Double(k) * (C4.boxW + 40) + C4.boxW / 2, cy + h / 2, C4.boxW, h) }
                    maxW = max(maxW, Double(r.count) * (C4.boxW + 40) - 40)
                    cy += h + 50
                }
                for b in boundaries where b.parent == parent {
                    let (w, h) = place(b.alias, x + 16, cy + 34)
                    let fw = max(w + 32, Mermaid.width(b.label) + 40), fh = h + 50
                    frames.append((b, (x + fw / 2, cy + fh / 2, fw, fh)))
                    pos[b.alias] = (x + fw / 2, cy + fh / 2, fw, fh)
                    maxW = max(maxW, fw)
                    cy += fh + 30
                }
                return (maxW, max(0, cy - y - 30))
            }
            let top = title.isEmpty ? 20.0 : 50.0
            let (w, h) = place(nil, 20, top)
            let W = max(w + 40, Mermaid.width(title) + 40), H = top + h + 20
            var s = Mermaid.svgOpen(W, H, defs: true), labels = "", reach = (0.0, 0.0)
            if !title.isEmpty { s += Mermaid.text(title, W / 2, 26, anchor: "middle", cls: "title") }
            for (b, p) in frames {
                s += Mermaid.rect(p.x - p.w / 2, p.y - p.h / 2, p.w, p.h, cls: "frame", rx: 6)
                s += Mermaid.text(b.label, p.x - p.w / 2 + 12, p.y - p.h / 2 + 16, cls: "bold")
                if !b.type.isEmpty { s += Mermaid.text("[\(b.type)]", p.x - p.w / 2 + 20 + Mermaid.width(b.label), p.y - p.h / 2 + 16, cls: "small muted") }
            }
            for r in rels {
                guard let a = pos[r.from], let b = pos[r.to] else { continue }
                let l = Mermaid.link(a, b, cls: "edge dot", start: r.both ? "ma" : nil, end: "ma", label: r.label + (r.technology.isEmpty ? "" : "\n[\(r.technology)]"), same: r.from == r.to)
                s += l.path; labels += l.label; reach = (max(reach.0, l.reach.0), max(reach.1, l.reach.1))
            }
            for e in elements {
                guard let p = pos[e.alias] else { continue }
                let x0 = p.x - p.w / 2, y0 = p.y - p.h / 2
                let colour = e.external ? "#8a8a8a" : e.kind.hasPrefix("Person") ? Mermaid.colour(0) : e.kind.hasPrefix("Container") ? Mermaid.colour(3) : e.kind.hasPrefix("Component") ? Mermaid.colour(4) : Mermaid.colour(0)
                let style = " style=\"fill:\(colour);fill-opacity:.28\""
                if e.kind.hasSuffix("|db") {
                    s += Mermaid.rect(x0, y0, p.w, p.h, rx: p.w / 2, extra: style + " ry=\"10\"") + "<path class=\"edge\" d=\"M\(f(x0)),\(f(y0 + 10)) Q\(f(p.x)),\(f(y0 + 22)) \(f(x0 + p.w)),\(f(y0 + 10))\"/>"
                } else {
                    s += Mermaid.rect(x0, y0, p.w, p.h, rx: e.kind.hasSuffix("|queue") ? 18 : 8, extra: style)
                }
                var y = y0 + 16
                if e.kind.hasPrefix("Person") {
                    s += "<circle class=\"node\" cx=\"\(f(p.x))\" cy=\"\(f(y))\" r=\"7\"/><path class=\"node\" d=\"M\(f(p.x - 12)),\(f(y + 18)) Q\(f(p.x)),\(f(y + 2)) \(f(p.x + 12)),\(f(y + 18))z\"/>"
                    y += 32
                }
                if e.kind.hasSuffix("|db") { y += 12 }
                let tag = e.kind.split(separator: "|").first.map(String.init) ?? e.kind
                s += Mermaid.text("[\(e.external ? L("External") + " " + tag.lowercased() : tag)]", p.x, y, anchor: "middle", cls: "small muted")
                y += 20
                for (k, line) in lines(e).enumerated() {
                    s += Mermaid.text(line, p.x, y, anchor: "middle", cls: k < Mermaid.wrap(e.label, C4.boxW - 20).count ? "bold" : (line.hasPrefix("[") ? "small" : ""))
                    y += 16
                }
            }
            return Mermaid.grow(s + labels + "</svg>", toReach: reach)
        }
    }

    // MARK: Architecture diagrams

    public struct Architecture: Equatable, Sendable {
        public struct Item: Equatable, Sendable { public var id: String, icon: String, title: String, group: String?, junction: Bool }
        public struct Group: Equatable, Sendable { public var id: String, icon: String, title: String, parent: String? }
        public struct Edge: Equatable, Sendable { public var from: String, fromSide: Character, to: String, toSide: Character, arrowStart: Bool, arrowEnd: Bool, label: String }
        public var items: [Item] = []
        public var groups: [Group] = []
        public var edges: [Edge] = []

        static let decl = try! NSRegularExpression(pattern: #"^(group|service)\s+([\w\-]+)\s*(?:\(([^)]*)\))?\s*(?:\[([^\]]*)\])?\s*(?:in\s+([\w\-]+))?$"#)
        static let edge = try! NSRegularExpression(pattern: #"^([\w\-]+)(?:\{group\})?\s*:\s*([LRTB])\s*(<)?-(?:\[([^\]]*)\])?-(>)?\s*([LRTB])\s*:\s*([\w\-]+)(?:\{group\})?$"#)

        public static func parse(_ text: String) -> Architecture? {
            let (header, lines) = Mermaid.body(text)
            guard !header.isEmpty else { return nil }
            var d = Architecture()
            for (_, l) in lines {
                let ns = NSRange(l.startIndex..., in: l)
                func g(_ m: NSTextCheckingResult, _ i: Int) -> String? { Range(m.range(at: i), in: l).map { String(l[$0]) } }
                if let m = decl.firstMatch(in: l, range: ns) {
                    let id = g(m, 2)!, icon = g(m, 3) ?? "", title = Mermaid.unquote(g(m, 4) ?? id), parent = g(m, 5)
                    if g(m, 1) == "group" { d.groups.append(Group(id: id, icon: icon, title: title, parent: parent)) }
                    else { d.items.append(Item(id: id, icon: icon, title: title, group: parent, junction: false)) }
                    continue
                }
                if let j = Mermaid.after("junction", l) {
                    let parts = j.components(separatedBy: " in ")
                    d.items.append(Item(id: parts[0].trimmingCharacters(in: .whitespaces), icon: "", title: "", group: parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespaces) : nil, junction: true))
                    continue
                }
                if let m = edge.firstMatch(in: l, range: ns) {
                    d.edges.append(Edge(from: g(m, 1)!, fromSide: Character(g(m, 2)!), to: g(m, 7)!, toSide: Character(g(m, 6)!), arrowStart: g(m, 3) != nil, arrowEnd: g(m, 5) != nil, label: g(m, 4) ?? ""))
                }
            }
            // An edge from a group (`a{group}`) is drawn from its first item.
            for k in d.edges.indices {
                for side in [true, false] {
                    let id = side ? d.edges[k].from : d.edges[k].to
                    if !d.items.contains(where: { $0.id == id }), let first = d.items.first(where: { $0.group == id }) { if side { d.edges[k].from = first.id } else { d.edges[k].to = first.id } }
                }
            }
            return d.items.isEmpty ? nil : d
        }

        /// Grid places that follow the sides each edge names (`a:R -- L:b` puts b right of a).
        func grid() -> [String: (Int, Int)] {
            var at: [String: (Int, Int)] = [:]
            var taken = Set<[Int]>()
            func put(_ id: String, _ p: (Int, Int), step: (Int, Int)) {
                var q = p
                while taken.contains([q.0, q.1]) { q = (q.0 + (step == (0, 0) ? 1 : step.0), q.1 + step.1) }
                at[id] = q; taken.insert([q.0, q.1])
            }
            func dir(_ c: Character) -> (Int, Int) { c == "R" ? (1, 0) : c == "L" ? (-1, 0) : c == "T" ? (0, -1) : (0, 1) }
            for item in items where at[item.id] == nil {
                let row = (at.values.map(\.1).max() ?? -2) + 2
                put(item.id, (0, at.isEmpty ? 0 : row), step: (1, 0))
                var changed = true
                while changed {
                    changed = false
                    for e in edges {
                        if let a = at[e.from], at[e.to] == nil, items.contains(where: { $0.id == e.to }) { let s = dir(e.fromSide); put(e.to, (a.0 + s.0, a.1 + s.1), step: s); changed = true }
                        else if let b = at[e.to], at[e.from] == nil, items.contains(where: { $0.id == e.from }) { let s = dir(e.toSide); put(e.from, (b.0 + s.0, b.1 + s.1), step: s); changed = true }
                    }
                }
            }
            return at
        }

        static func icon(_ name: String, _ cx: Double, _ cy: Double) -> String {
            let x = cx - 22, y = cy - 22
            switch name.lowercased() {
            case "database":
                return "<rect class=\"node\" x=\"\(f(x + 6))\" y=\"\(f(y + 2))\" width=\"32\" height=\"40\" rx=\"16\" ry=\"6\"/><path class=\"edge\" d=\"M\(f(x + 6)),\(f(y + 8)) Q\(f(cx)),\(f(y + 16)) \(f(x + 38)),\(f(y + 8))\"/>"
            case "cloud":
                return "<path class=\"node\" d=\"M\(f(x + 10)),\(f(y + 34)) a9,9 0 0 1 2,-18 a12,12 0 0 1 22,-2 a9,9 0 0 1 4,20 z\"/>"
            case "disk":
                return "<circle class=\"node\" cx=\"\(f(cx))\" cy=\"\(f(cy))\" r=\"19\"/><circle class=\"solid\" cx=\"\(f(cx))\" cy=\"\(f(cy))\" r=\"4\"/>"
            case "internet":
                return "<circle class=\"node\" cx=\"\(f(cx))\" cy=\"\(f(cy))\" r=\"19\"/><ellipse class=\"edge\" cx=\"\(f(cx))\" cy=\"\(f(cy))\" rx=\"8\" ry=\"19\"/><path class=\"edge\" d=\"M\(f(cx - 19)),\(f(cy)) H\(f(cx + 19))\"/>"
            case "server":
                return "<rect class=\"node\" x=\"\(f(x + 4))\" y=\"\(f(y + 4))\" width=\"36\" height=\"36\" rx=\"3\"/><path class=\"edge\" d=\"M\(f(x + 4)),\(f(y + 16)) H\(f(x + 40)) M\(f(x + 4)),\(f(y + 28)) H\(f(x + 40))\"/>"
            default:
                return Mermaid.rect(x + 4, y + 4, 36, 36, rx: 8)
            }
        }

        public func svg() -> String {
            let at = grid()
            let minC = at.values.map(\.0).min() ?? 0, minR = at.values.map(\.1).min() ?? 0
            let cellW = max(150, (items.map { Mermaid.width($0.title) }.max() ?? 0) + 30), cellH = 130.0
            var pos: [String: Box] = [:]
            for item in items { if let g = at[item.id] {
                let cx = 60 + Double(g.0 - minC) * cellW + cellW / 2, cy = 60 + Double(g.1 - minR) * cellH + 40
                pos[item.id] = item.junction ? (cx, cy, 8, 8) : (cx, cy, 48, 48)
            } }
            // Group frames around their items and inner groups, innermost first.
            func depth(_ g: Group) -> Int { var n = 0, p = g.parent; while let q = p { n += 1; p = groups.first { $0.id == q }?.parent }; return n }
            var frames: [String: Box] = [:]
            for g in groups.sorted(by: { depth($0) > depth($1) }) {
                var boxes = items.filter { $0.group == g.id }.compactMap { i in pos[i.id].map { b in (b.x, b.y + 14, max(b.w, Mermaid.width(i.title) + 8), b.h + 30) } }
                boxes += groups.filter { $0.parent == g.id }.compactMap { frames[$0.id] }
                guard !boxes.isEmpty else { continue }
                let x0 = boxes.map { $0.0 - $0.2 / 2 }.min()! - 20, x1 = boxes.map { $0.0 + $0.2 / 2 }.max()! + 20
                let y0 = boxes.map { $0.1 - $0.3 / 2 }.min()! - 34, y1 = boxes.map { $0.1 + $0.3 / 2 }.max()! + 14
                frames[g.id] = ((x0 + x1) / 2, (y0 + y1) / 2, max(x1 - x0, Mermaid.width(g.title) + 50), y1 - y0)
            }
            let all = Array(pos.values) + Array(frames.values)
            let minX = all.map { $0.x - $0.w / 2 }.min()! - 30, minY = all.map { $0.y - $0.h / 2 }.min()! - 20
            let maxX = all.map { $0.x + $0.w / 2 }.max()! + 30, maxY = all.map { $0.y + $0.h / 2 }.max()! + 40
            var s = Mermaid.svgOpen(x0: minX, y0: minY, maxX - minX, maxY - minY), labels = ""
            for g in groups.sorted(by: { depth($0) < depth($1) }) { if let p = frames[g.id] {
                s += Mermaid.rect(p.x - p.w / 2, p.y - p.h / 2, p.w, p.h, cls: "frame", rx: 6)
                s += Mermaid.text(g.title, p.x - p.w / 2 + 12, p.y - p.h / 2 + 16, cls: "bold")
            } }
            func side(_ b: Box, _ c: Character) -> (Double, Double) {
                c == "L" ? (b.x - b.w / 2, b.y) : c == "R" ? (b.x + b.w / 2, b.y) : c == "T" ? (b.x, b.y - b.h / 2) : (b.x, b.y + b.h / 2 + (b.w > 10 ? 26 : 0))
            }
            for e in edges {
                guard let a = pos[e.from], let b = pos[e.to] else { continue }
                let p = side(a, e.fromSide), q = side(b, e.toSide)
                let horizontalStart = e.fromSide == "L" || e.fromSide == "R"
                let corner = horizontalStart ? (q.0, p.1) : (p.0, q.1)
                let bend = (e.fromSide == "L" || e.fromSide == "R") == (e.toSide == "L" || e.toSide == "R") && p.0 != q.0 && p.1 != q.1
                    ? (horizontalStart ? " L\(f((p.0 + q.0) / 2)),\(f(p.1)) L\(f((p.0 + q.0) / 2)),\(f(q.1))" : " L\(f(p.0)),\(f((p.1 + q.1) / 2)) L\(f(q.0)),\(f((p.1 + q.1) / 2))")
                    : (p.0 != q.0 && p.1 != q.1 ? " L\(f(corner.0)),\(f(corner.1))" : "")
                s += "<path class=\"edge\" d=\"M\(f(p.0)),\(f(p.1))\(bend) L\(f(q.0)),\(f(q.1))\"" + (e.arrowEnd ? " marker-end=\"url(#ma)\"" : "") + (e.arrowStart ? " marker-start=\"url(#ma)\"" : "") + "/>"
                if !e.label.isEmpty { labels += Mermaid.labelPatch(e.label, x: (p.0 + q.0) / 2, y: (p.1 + q.1) / 2) }
            }
            for item in items {
                guard let p = pos[item.id] else { continue }
                if item.junction { s += "<circle class=\"solid\" cx=\"\(f(p.x))\" cy=\"\(f(p.y))\" r=\"4\"/>"; continue }
                s += Architecture.icon(item.icon, p.x, p.y)
                s += Mermaid.text(item.title, p.x, p.y + 38, anchor: "middle")
            }
            return s + labels + "</svg>"
        }
    }

    // MARK: Block diagrams

    public struct BlockDiagram: Equatable, Sendable {
        public indirect enum Item: Equatable, Sendable {
            case block(id: String, label: String, shape: Flowchart.Shape, span: Int)
            case space(span: Int)
            case group(id: String, span: Int, columns: Int?, items: [Item])
        }
        public struct Edge: Equatable, Sendable { public var from: String, to: String, label: String, arrow: Bool }
        public var columns: Int?
        public var items: [Item] = []
        public var edges: [Edge] = []

        static let opens: [(String, String, Flowchart.Shape)] = [("(((", ")))", .circle), ("((", "))", .circle), ("([", "])", .stadium), ("[[", "]]", .subroutine), ("[(", ")]", .cylinder),
                                                               ("{{", "}}", .hexagon), ("[/", "/]", .parallelogram), ("[\\", "\\]", .parallelogram), ("[", "]", .rect),
                                                               ("(", ")", .round), ("{", "}", .diamond), (">", "]", .asymmetric), ("<[", "]>", .asymmetric)]
        static let edgeLine = try! NSRegularExpression(pattern: #"^([\w\-]+)\s*(?:--\s*"([^"]*)"\s*)?(-->|---|==>|-\.->)\s*([\w\-]+)$"#)

        public static func parse(_ text: String) -> BlockDiagram? {
            let (header, lines) = Mermaid.body(text)
            guard !header.isEmpty else { return nil }
            var d = BlockDiagram()
            // Stack of open groups: (id, span, columns, items).
            var stack: [(String, Int, Int?, [Item])] = [("", 1, nil, [])]
            for (_, l) in lines {
                if let c = Mermaid.after("columns", l) { stack[stack.count - 1].2 = Int(c); continue }
                let lower = l.lowercased()
                if lower.hasPrefix("classdef ") || lower.hasPrefix("class ") || lower.hasPrefix("style ") { continue }
                let ns = NSRange(l.startIndex..., in: l)
                if let m = edgeLine.firstMatch(in: l, range: ns) {
                    func g(_ i: Int) -> String { Range(m.range(at: i), in: l).map { String(l[$0]) } ?? "" }
                    d.edges.append(Edge(from: g(1), to: g(4), label: g(2), arrow: g(3).hasSuffix(">")))
                    continue
                }
                let c = Array(l)
                var i = 0
                while i < c.count {
                    while i < c.count, c[i] == " " { i += 1 }
                    guard i < c.count else { break }
                    var id = ""
                    while i < c.count, c[i].isLetter || c[i].isNumber || c[i] == "_" || c[i] == "-" || c[i] == ":" { id.append(c[i]); i += 1 }
                    if id.isEmpty { i += 1; continue }
                    var span = 1
                    var parts = id.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
                    if parts.count > 1, let n = Int(parts.last!) { span = n; parts.removeLast() }
                    let name = parts.first ?? id
                    if name == "end" && parts.count == 1 {
                        if stack.count > 1 { let g = stack.removeLast(); stack[stack.count - 1].3.append(.group(id: g.0, span: g.1, columns: g.2, items: g.3)) }
                        continue
                    }
                    if name == "block" { stack.append((parts.count > 1 ? parts[1] : "", span, nil, [])); continue }
                    if name == "space" { stack[stack.count - 1].3.append(.space(span: span)); continue }
                    var label = name, shape = Flowchart.Shape.rect
                    for (o, e, sh) in opens where i + o.count <= c.count && String(c[i..<(i + o.count)]) == o {
                        let rest = String(c[(i + o.count)...])
                        if let r = rest.range(of: e) {
                            label = Mermaid.label(String(rest[..<r.lowerBound])); shape = sh
                            i += o.count + rest.distance(from: rest.startIndex, to: r.upperBound)
                            if o == "<[", i < c.count, c[i] == "(", let close = c[i...].firstIndex(of: ")") { i = close + 1 }
                        }
                        break
                    }
                    if i < c.count, c[i] == ":" { i += 1; var n = ""; while i < c.count, c[i].isNumber { n.append(c[i]); i += 1 }; span = Int(n) ?? span }
                    stack[stack.count - 1].3.append(.block(id: name, label: label, shape: shape, span: span))
                }
            }
            while stack.count > 1 { let g = stack.removeLast(); stack[stack.count - 1].3.append(.group(id: g.0, span: g.1, columns: g.2, items: g.3)) }
            d.columns = stack[0].2
            d.items = stack[0].3
            return d.items.isEmpty ? nil : d
        }

        static let gap = 16.0

        /// Size of an item, and its children's places relative to its top-left corner (written into `pos`).
        static func measure(_ item: Item) -> (Double, Double) {
            switch item {
            case .block(_, let label, let shape, _):
                let lines = label.components(separatedBy: "\n")
                let w = max(60, (lines.map(Mermaid.width).max() ?? 0) + 28), h = Double(lines.count) * 16 + 24
                return shape == .circle ? (max(w, h), max(w, h)) : shape == .diamond ? (w + 30, h + 24) : (w, h)
            case .space: return (40, 40)
            case .group(_, _, let cols, let items):
                let (w, h, _) = grid(items, cols)
                return (w + 2 * gap, h + 2 * gap)
            }
        }

        static func span(_ item: Item) -> Int {
            switch item { case .block(_, _, _, let s), .space(let s), .group(_, let s, _, _): return max(1, s) }
        }

        /// Places items in rows of `columns` (one row when not set); returns the size and each item's frame.
        static func grid(_ items: [Item], _ columns: Int?) -> (Double, Double, [(Item, Box)]) {
            let cols = max(1, columns ?? items.map(span).reduce(0, +))
            let sizes = items.map(measure)
            var colW = 0.0
            for (k, it) in items.enumerated() { let s = Double(min(span(it), cols)); colW = max(colW, (sizes[k].0 - (s - 1) * gap) / s) }
            var rows: [[Int]] = [[]], used = 0
            for (k, it) in items.enumerated() {
                let s = min(span(it), cols)
                if used + s > cols { rows.append([]); used = 0 }
                rows[rows.count - 1].append(k); used += s
            }
            var out: [(Item, Box)] = [], y = 0.0
            for r in rows {
                let h = r.map { sizes[$0].1 }.max() ?? 0
                var col = 0
                for k in r {
                    let s = Double(min(span(items[k]), cols))
                    let x = Double(col) * (colW + gap), w = s * colW + (s - 1) * gap
                    out.append((items[k], (x + w / 2, y + h / 2, w, h)))
                    col += Int(s)
                }
                y += h + gap
            }
            return (Double(cols) * colW + Double(cols - 1) * gap, max(0, y - gap), out)
        }

        public func svg() -> String {
            var pos: [String: (Box, Flowchart.Shape)] = [:], body = ""
            func draw(_ items: [Item], _ cols: Int?, _ ox: Double, _ oy: Double) {
                for (item, b) in BlockDiagram.grid(items, cols).2 {
                    let box: Box = (ox + b.x, oy + b.y, b.w, b.h)
                    switch item {
                    case .space: break
                    case .block(let id, let label, let shape, _):
                        pos[id] = (box, shape)
                        let x0 = box.x - box.w / 2, y0 = box.y - box.h / 2
                        switch shape {
                        case .circle: body += "<circle class=\"node\" cx=\"\(f(box.x))\" cy=\"\(f(box.y))\" r=\"\(f(min(box.w, box.h) / 2))\"/>"
                        case .diamond: body += "<polygon class=\"node\" points=\"\(f(box.x)),\(f(y0)) \(f(x0 + box.w)),\(f(box.y)) \(f(box.x)),\(f(y0 + box.h)) \(f(x0)),\(f(box.y))\"/>"
                        case .hexagon: body += "<polygon class=\"node\" points=\"\(f(x0 + 12)),\(f(y0)) \(f(x0 + box.w - 12)),\(f(y0)) \(f(x0 + box.w)),\(f(box.y)) \(f(x0 + box.w - 12)),\(f(y0 + box.h)) \(f(x0 + 12)),\(f(y0 + box.h)) \(f(x0)),\(f(box.y))\"/>"
                        case .asymmetric: body += "<polygon class=\"node\" points=\"\(f(x0)),\(f(y0)) \(f(x0 + box.w - 14)),\(f(y0)) \(f(x0 + box.w)),\(f(box.y)) \(f(x0 + box.w - 14)),\(f(y0 + box.h)) \(f(x0)),\(f(y0 + box.h))\"/>"
                        case .round, .stadium: body += Mermaid.rect(x0, y0, box.w, box.h, rx: shape == .stadium ? box.h / 2 : 8)
                        case .cylinder: body += Mermaid.rect(x0, y0, box.w, box.h, rx: box.w / 2, extra: " ry=\"7\"")
                        default: body += Mermaid.rect(x0, y0, box.w, box.h)
                        }
                        body += Mermaid.textBlock(label, x: box.x, y: box.y)
                    case .group(let id, _, let c, let inner):
                        pos[id] = (box, .rect)
                        body += Mermaid.rect(box.x - box.w / 2, box.y - box.h / 2, box.w, box.h, cls: "frame", rx: 6)
                        let size = BlockDiagram.grid(inner, c)
                        draw(inner, c, box.x - size.0 / 2, box.y - size.1 / 2)
                    }
                }
            }
            let (w, h, _) = BlockDiagram.grid(items, columns)
            draw(items, columns, 20, 20)
            var s = Mermaid.svgOpen(w + 40, h + 40, defs: true), labels = "", reach = (0.0, 0.0)
            s += body
            for e in edges {
                guard let a = pos[e.from]?.0, let b = pos[e.to]?.0 else { continue }
                let l = Mermaid.link(a, b, end: e.arrow ? "ma" : nil, label: e.label, avoid: Array(pos.values.map(\.0)))
                s += l.path; labels += l.label; reach = (max(reach.0, l.reach.0), max(reach.1, l.reach.1))
            }
            return Mermaid.grow(s + labels + "</svg>", toReach: reach)
        }
    }
}
