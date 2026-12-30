import Foundation

/// Mermaid charts drawn by our own code: Gantt, pie, user journey, timeline, quadrant, XY, radar, Sankey, treemap and
/// packet diagrams. Foundation only; compiled into the extensions.
extension Mermaid {
    static func num(_ v: Double) -> String {
        v == v.rounded() && abs(v) < 1e15 ? String(Int(v)) : String(format: "%.2f", v).replacingOccurrences(of: #"\.?0+$"#, with: "", options: .regularExpression)
    }

    /// Round steps for an axis from `lo` to `hi` with about `count` ticks.
    static func ticks(_ lo: Double, _ hi: Double, count: Int = 5) -> [Double] {
        guard hi > lo else { return [lo] }
        let raw = (hi - lo) / Double(count), mag = pow(10, floor(log10(raw)))
        let step = [1.0, 2, 2.5, 5, 10].map { $0 * mag }.first { $0 >= raw } ?? raw
        var out: [Double] = [], v = (lo / step).rounded(.up) * step
        while v <= hi + step * 1e-9 { out.append(v); v += step }
        return out
    }

    // MARK: Gantt charts

    public struct Gantt: Equatable, Sendable {
        public struct Task: Equatable, Sendable {
            public var name: String, section: String, id: String, start: Date, end: Date
            public var done = false, active = false, critical = false, milestone = false
        }
        public var title = ""
        public var axisFormat = ""
        public var tasks: [Task] = []

        /// Mermaid's date tokens (YYYY-MM-DD HH:mm) as a date formatter.
        static func formatter(_ mermaidFormat: String) -> DateFormatter {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = TimeZone(identifier: "UTC")
            f.dateFormat = mermaidFormat.replacingOccurrences(of: "YYYY", with: "yyyy").replacingOccurrences(of: "YY", with: "yy")
                .replacingOccurrences(of: "DD", with: "dd").replacingOccurrences(of: "Do", with: "d").replacingOccurrences(of: "A", with: "a")
            return f
        }

        /// d3-style axis format (`%Y-%m-%d`) as a date formatter pattern.
        static func axisPattern(_ s: String) -> String {
            var out = "", chars = Array(s), k = 0
            let map: [Character: String] = ["Y": "yyyy", "y": "yy", "m": "MM", "d": "dd", "e": "d", "b": "MMM", "B": "MMMM", "a": "EEE", "A": "EEEE",
                                            "H": "HH", "I": "hh", "M": "mm", "S": "ss", "p": "a", "j": "DDD", "U": "ww", "W": "ww", "%": "%"]
            while k < chars.count {
                if chars[k] == "%", k + 1 < chars.count { out += map[chars[k + 1]] ?? ""; k += 2; continue }
                out += chars[k].isLetter ? "'\(chars[k])'" : String(chars[k]); k += 1
            }
            return out
        }

        static func duration(_ s: String) -> TimeInterval? {
            let t = s.trimmingCharacters(in: .whitespaces)
            guard let r = t.range(of: #"^(\d+(?:\.\d+)?)\s*(ms|s|m|h|d|w|M|y)$"#, options: .regularExpression), r.lowerBound == t.startIndex else { return nil }
            let unit = t.drop { $0.isNumber || $0 == "." || $0 == " " }
            let n = Double(t.prefix { $0.isNumber || $0 == "." }) ?? 0
            let secs: [Substring: Double] = ["ms": 0.001, "s": 1, "m": 60, "h": 3600, "d": 86400, "w": 604800, "M": 2_592_000, "y": 31_536_000]
            return n * (secs[unit] ?? 86400)
        }

        public static func parse(_ text: String) -> Gantt? {
            let (header, lines) = Mermaid.body(text)
            guard !header.isEmpty else { return nil }
            var g = Gantt(), section = "", dates = formatter("YYYY-MM-DD")
            var byID: [String: Task] = [:]
            for (_, l) in lines {
                if let t = Mermaid.after("title", l) { g.title = t; continue }
                if let t = Mermaid.after("dateformat", l) { dates = formatter(t); continue }
                if let t = Mermaid.after("axisformat", l) { g.axisFormat = t; continue }
                if let t = Mermaid.after("section", l) { section = t; continue }
                let lower = l.lowercased()
                if ["excludes", "includes", "todaymarker", "tickinterval", "weekday", "inclusiveenddates", "topaxis", "displaymode", "click"].contains(where: { lower.hasPrefix($0) }) { continue }
                guard let colon = l.firstIndex(of: ":") else { continue }
                let name = l[..<colon].trimmingCharacters(in: .whitespaces)
                var parts = l[l.index(after: colon)...].split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                var task = Task(name: name, section: section, id: "", start: Date(timeIntervalSince1970: 0), end: Date(timeIntervalSince1970: 0))
                while let p = parts.first, ["done", "active", "crit", "milestone"].contains(p) {
                    switch p { case "done": task.done = true; case "active": task.active = true; case "crit": task.critical = true; default: task.milestone = true }
                    parts.removeFirst()
                }
                if parts.count >= 3 { task.id = parts.removeFirst() }
                let previousEnd = g.tasks.last?.end
                func startOf(_ s: String) -> Date? {
                    if s.lowercased().hasPrefix("after ") {
                        return s.dropFirst(6).split(separator: " ").compactMap { byID[String($0)]?.end }.max()
                    }
                    return dates.date(from: s) ?? formatter("YYYY-MM-DD").date(from: s)
                }
                func endOf(_ s: String, from start: Date) -> Date? {
                    if let d = duration(s) { return start.addingTimeInterval(d) }
                    if s.lowercased().hasPrefix("until ") { return s.dropFirst(6).split(separator: " ").compactMap { byID[String($0)]?.start }.min() }
                    return dates.date(from: s) ?? formatter("YYYY-MM-DD").date(from: s)
                }
                if parts.count == 2 {
                    guard let st = startOf(parts[0]) ?? previousEnd, let en = endOf(parts[1], from: st) else { continue }
                    task.start = st; task.end = en
                } else if parts.count == 1 {
                    guard let st = previousEnd ?? (g.tasks.isEmpty ? nil : g.tasks.last!.end), let en = endOf(parts[0], from: st) else { continue }
                    task.start = st; task.end = en
                } else { continue }
                if task.end < task.start { task.end = task.start }
                g.tasks.append(task)
                if !task.id.isEmpty { byID[task.id] = task }
            }
            return g.tasks.isEmpty ? nil : g
        }

        public func svg() -> String {
            let lo = tasks.map(\.start).min()!, hi0 = tasks.map(\.end).max()!
            let hi = hi0 > lo ? hi0 : lo.addingTimeInterval(86400)
            let span = hi.timeIntervalSince(lo)
            let sections = tasks.reduce(into: [String]()) { if !$0.contains($1.section) { $0.append($1.section) } }
            let left = min(220, max(60, (sections.map(Mermaid.width).max() ?? 0) + 24)), plot = 640.0, rowH = 26.0
            let top = title.isEmpty ? 34.0 : 64.0
            let W = left + plot + 30, H = top + Double(tasks.count) * rowH + 20
            func x(_ d: Date) -> Double { left + d.timeIntervalSince(lo) / span * plot }
            var s = Mermaid.svgOpen(W, H)
            if !title.isEmpty { s += Mermaid.text(title, W / 2, 24, anchor: "middle", cls: "title") }
            // Axis: a tick each day, week, month… chosen so about eight fit.
            let steps: [TimeInterval] = [3600, 6 * 3600, 86400, 2 * 86400, 7 * 86400, 14 * 86400, 30 * 86400, 91 * 86400, 182 * 86400, 365 * 86400, 730 * 86400, 1825 * 86400]
            let step = steps.first { span / $0 <= 8 } ?? span / 8
            let axis = DateFormatter()
            axis.locale = Locale(identifier: "en_US_POSIX"); axis.timeZone = TimeZone(identifier: "UTC")
            axis.dateFormat = axisFormat.isEmpty ? (step < 86400 ? "HH:mm" : "yyyy-MM-dd") : Gantt.axisPattern(axisFormat)
            var t = lo
            while t <= hi {
                let xx = x(t)
                s += "<path class=\"grid\" d=\"M\(f(xx)),\(f(top - 6)) V\(f(H - 14))\"/>" + Mermaid.text(axis.string(from: t), xx, top - 16, anchor: "middle", cls: "small")
                t = t.addingTimeInterval(step)
            }
            var y = top
            for (k, sec) in sections.enumerated() {
                let rows = tasks.filter { $0.section == sec }
                let h = Double(rows.count) * rowH
                s += Mermaid.rect(10, y, W - 20, h, cls: "", extra: " style=\"fill:\(Mermaid.colour(k));fill-opacity:.08\"")
                s += Mermaid.text(sec, 16, y + h / 2, cls: "bold")
                for task in rows {
                    let x0 = x(task.start), x1 = x(task.end), cy = y + rowH / 2
                    let colour = task.critical ? "#e15759" : task.done ? "#8a8a8a" : Mermaid.colour(0)
                    let opacity = task.active ? ".75" : task.done ? ".35" : ".5"
                    if task.milestone {
                        s += "<polygon class=\"node\" style=\"fill:\(colour);fill-opacity:\(opacity)\" points=\"\(f(x0)),\(f(cy - 9)) \(f(x0 + 9)),\(f(cy)) \(f(x0)),\(f(cy + 9)) \(f(x0 - 9)),\(f(cy))\"/>"
                        s += x0 + 14 + Mermaid.width(task.name) < W ? Mermaid.text(task.name, x0 + 14, cy) : Mermaid.text(task.name, x0 - 14, cy, anchor: "end")
                    } else {
                        s += Mermaid.rect(x0, cy - 9, max(2, x1 - x0), 18, cls: "node", rx: 3, extra: " style=\"fill:\(colour);fill-opacity:\(opacity)\(task.critical ? ";stroke:#e15759" : "")\"")
                        let fits = Mermaid.width(task.name) + 10 < x1 - x0
                        if fits { s += Mermaid.text(task.name, (x0 + x1) / 2, cy, anchor: "middle") }
                        else if x1 + Mermaid.width(task.name) + 8 < W { s += Mermaid.text(task.name, x1 + 6, cy) }
                        else { s += Mermaid.text(task.name, x0 - 6, cy, anchor: "end") }
                    }
                    y += rowH
                }
            }
            return s + "</svg>"
        }
    }

    // MARK: Pie charts

    public struct Pie: Equatable, Sendable {
        public var title = ""
        public var showData = false
        public var slices: [(label: String, value: Double)] = []
        public static func == (a: Pie, b: Pie) -> Bool { a.title == b.title && a.slices.map(\.label) == b.slices.map(\.label) && a.slices.map(\.value) == b.slices.map(\.value) }

        public static func parse(_ text: String) -> Pie? {
            let (header, lines) = Mermaid.body(text)
            guard !header.isEmpty else { return nil }
            var p = Pie()
            let head = header.split(separator: " ").dropFirst().map(String.init)
            p.showData = head.contains("showData")
            if let k = head.firstIndex(of: "title") { p.title = head[(k + 1)...].joined(separator: " ") }
            for (_, l) in lines {
                if let t = Mermaid.after("title", l) { p.title = t; continue }
                if l == "showData" { p.showData = true; continue }
                guard let c = l.lastIndex(of: ":"), let v = Double(l[l.index(after: c)...].trimmingCharacters(in: .whitespaces)), v >= 0 else { continue }
                p.slices.append((Mermaid.label(Mermaid.unquote(String(l[..<c]))), v))
            }
            return p.slices.isEmpty ? nil : p
        }

        public func svg() -> String {
            let total = max(slices.map(\.value).reduce(0, +), 1e-9)
            let r = 120.0, cx = 150.0, top = title.isEmpty ? 20.0 : 52.0, cy = top + r + 10
            let legendW = (slices.map { Mermaid.width($0.label + (showData ? " [\(Mermaid.num($0.value))]" : "") + "  100%") }.max() ?? 0) + 40
            let W = cx + r + 30 + legendW, H = max(cy + r + 20, top + Double(slices.count) * 22 + 20)
            var s = Mermaid.svgOpen(W, H)
            if !title.isEmpty { s += Mermaid.text(title, W / 2, 26, anchor: "middle", cls: "title") }
            var angle = -Double.pi / 2
            for (k, sl) in slices.enumerated() {
                let a = sl.value / total * 2 * .pi
                let style = " style=\"fill:\(Mermaid.colour(k));fill-opacity:.8;stroke:var(--bg,Canvas);stroke-width:1.5\""
                if a >= 2 * .pi - 1e-6 { s += "<circle cx=\"\(f(cx))\" cy=\"\(f(cy))\" r=\"\(f(r))\"\(style)/>" }
                else if a > 0 {
                    let x1 = cx + r * cos(angle), y1 = cy + r * sin(angle), x2 = cx + r * cos(angle + a), y2 = cy + r * sin(angle + a)
                    s += "<path d=\"M\(f(cx)),\(f(cy)) L\(f(x1)),\(f(y1)) A\(f(r)),\(f(r)) 0 \(a > .pi ? 1 : 0) 1 \(f(x2)),\(f(y2)) Z\"\(style)/>"
                    if a > 0.25 {
                        let m = angle + a / 2
                        s += Mermaid.text("\(Int((sl.value / total * 100).rounded()))%", cx + r * 0.65 * cos(m), cy + r * 0.65 * sin(m), anchor: "middle", cls: "small bold")
                    }
                }
                angle += a
                let ly = top + 10 + Double(k) * 22
                s += Mermaid.rect(cx + r + 30, ly - 7, 14, 14, cls: "", rx: 2, extra: " style=\"fill:\(Mermaid.colour(k));fill-opacity:.8\"")
                s += Mermaid.text(sl.label + (showData ? " [\(Mermaid.num(sl.value))]" : ""), cx + r + 52, ly)
            }
            return s + "</svg>"
        }
    }

    // MARK: User journeys

    public struct Journey: Equatable, Sendable {
        public struct Task: Equatable, Sendable { public var name: String, score: Int, actors: [String], section: String }
        public var title = ""
        public var tasks: [Task] = []

        public static func parse(_ text: String) -> Journey? {
            let (header, lines) = Mermaid.body(text)
            guard !header.isEmpty else { return nil }
            var j = Journey(), section = ""
            for (_, l) in lines {
                if let t = Mermaid.after("title", l) { j.title = t; continue }
                if let t = Mermaid.after("section", l) { section = t; continue }
                let parts = l.split(separator: ":", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
                guard parts.count >= 2, let score = Int(parts[1]) else { continue }
                let actors = parts.count > 2 ? parts[2].split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } : []
                j.tasks.append(Task(name: parts[0], score: min(5, max(1, score)), actors: actors, section: section))
            }
            return j.tasks.isEmpty ? nil : j
        }

        public func svg() -> String {
            let actors = tasks.flatMap(\.actors).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
            let colW = 130.0, top = (title.isEmpty ? 16.0 : 48.0) + (actors.isEmpty ? 0 : 26)
            let W = max(Double(tasks.count) * colW + 40, Mermaid.width(title) + 40), H = top + 250
            var s = Mermaid.svgOpen(W, H, defs: true)
            if !title.isEmpty { s += Mermaid.text(title, 20, 24, cls: "title") }
            var lx = 20.0
            for (k, a) in actors.enumerated() {
                s += "<circle cx=\"\(f(lx + 6))\" cy=\"\(f(top - 18))\" r=\"6\" style=\"fill:\(Mermaid.colour(k + 1))\"/>" + Mermaid.text(a, lx + 16, top - 18)
                lx += Mermaid.width(a) + 36
            }
            // Section bands, task boxes, then the score faces on a 1–5 scale.
            var k = 0
            var sectionIndex = -1, lastSection: String?
            while k < tasks.count {
                let sec = tasks[k].section
                if sec != lastSection { sectionIndex += 1; lastSection = sec }
                var n = k
                while n < tasks.count, tasks[n].section == sec { n += 1 }
                let x0 = 20 + Double(k) * colW
                s += Mermaid.rect(x0 + 3, top, Double(n - k) * colW - 6, 26, cls: "node", rx: 4, extra: " style=\"fill:\(Mermaid.colour(sectionIndex));fill-opacity:.35\"")
                s += Mermaid.text(sec, x0 + Double(n - k) * colW / 2, top + 13, anchor: "middle", cls: "bold")
                k = n
            }
            s += "<path class=\"edge\" d=\"M20,\(f(top + 232)) H\(f(W - 14))\" marker-end=\"url(#ma)\"/>"
            for (i, t) in tasks.enumerated() {
                let cx = 20 + Double(i) * colW + colW / 2
                let lines = Mermaid.wrap(t.name, colW - 24)
                s += Mermaid.rect(cx - colW / 2 + 6, top + 34, colW - 12, Double(lines.count) * 16 + 22, rx: 4)
                for (k, l) in lines.enumerated() { s += Mermaid.text(l, cx, top + 47 + Double(k) * 16, anchor: "middle") }
                for (k, a) in t.actors.enumerated() {
                    let ai = actors.firstIndex(of: a) ?? 0
                    s += "<circle cx=\"\(f(cx - colW / 2 + 14 + Double(k) * 10))\" cy=\"\(f(top + 34 + Double(lines.count) * 16 + 14))\" r=\"4\" style=\"fill:\(Mermaid.colour(ai + 1))\"/>"
                }
                let fy = top + 220 - Double(t.score - 1) * 22
                s += "<path class=\"life\" d=\"M\(f(cx)),\(f(top + 34 + Double(lines.count) * 16 + 22)) V\(f(fy - 14))\"/>"
                let mood = t.score >= 4 ? "#59a14f" : t.score == 3 ? "#edc948" : "#e15759"
                s += "<circle cx=\"\(f(cx))\" cy=\"\(f(fy))\" r=\"13\" style=\"fill:\(mood);fill-opacity:.55;stroke:currentColor\"/>"
                s += "<circle class=\"solid\" cx=\"\(f(cx - 4))\" cy=\"\(f(fy - 3))\" r=\"1.6\"/><circle class=\"solid\" cx=\"\(f(cx + 4))\" cy=\"\(f(fy - 3))\" r=\"1.6\"/>"
                let curve = t.score >= 4 ? 10.0 : t.score == 3 ? 5.0 : 0.0
                s += "<path class=\"edge\" d=\"M\(f(cx - 5)),\(f(fy + 4 + (curve == 0 ? 3 : 0))) Q\(f(cx)),\(f(fy + curve - (curve == 0 ? 2 : 0))) \(f(cx + 5)),\(f(fy + 4 + (curve == 0 ? 3 : 0)))\"/>"
            }
            return s + "</svg>"
        }
    }

    // MARK: Timelines

    public struct Timeline: Equatable, Sendable {
        public struct Period: Equatable, Sendable { public var name: String, events: [String], section: String }
        public var title = ""
        public var periods: [Period] = []

        public static func parse(_ text: String) -> Timeline? {
            let (header, lines) = Mermaid.body(text)
            guard !header.isEmpty else { return nil }
            var t = Timeline(), section = ""
            for (_, l) in lines {
                if let v = Mermaid.after("title", l) { t.title = v; continue }
                if let v = Mermaid.after("section", l) { section = v; continue }
                let parts = l.split(separator: ":", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
                if l.hasPrefix(":"), !t.periods.isEmpty { t.periods[t.periods.count - 1].events += parts.dropFirst().filter { !$0.isEmpty }; continue }
                t.periods.append(Period(name: parts[0], events: parts.dropFirst().filter { !$0.isEmpty }, section: section))
            }
            return t.periods.isEmpty ? nil : t
        }

        public func svg() -> String {
            let colW = 150.0, hasSections = periods.contains { !$0.section.isEmpty }
            let top = (title.isEmpty ? 16.0 : 50.0) + (hasSections ? 34 : 0)
            let events = periods.map { $0.events.map { Mermaid.wrap($0, colW - 30) } }
            var tallest = 0.0
            for ev in events {
                var h = 0.0
                for e in ev { h += Double(e.count) * 16 + 26 }
                tallest = max(tallest, h)
            }
            let W = max(Double(periods.count) * colW + 40, Mermaid.width(title) + 40), H = top + 110 + tallest
            var s = Mermaid.svgOpen(W, H, defs: true)
            if !title.isEmpty { s += Mermaid.text(title, W / 2, 26, anchor: "middle", cls: "title") }
            let sections = periods.reduce(into: [String]()) { if !$0.contains($1.section) { $0.append($1.section) } }
            if hasSections {
                var k = 0
                while k < periods.count {
                    var n = k
                    while n < periods.count, periods[n].section == periods[k].section { n += 1 }
                    let si = sections.firstIndex(of: periods[k].section) ?? 0
                    s += Mermaid.rect(20 + Double(k) * colW + 4, top - 32, Double(n - k) * colW - 8, 24, cls: "node", rx: 4, extra: " style=\"fill:\(Mermaid.colour(si));fill-opacity:.35\"")
                    s += Mermaid.text(periods[k].section, 20 + Double(k) * colW + Double(n - k) * colW / 2, top - 20, anchor: "middle", cls: "bold")
                    k = n
                }
            }
            s += "<path class=\"edge thick\" d=\"M20,\(f(top + 62)) H\(f(W - 12))\" marker-end=\"url(#ma)\"/>"
            for (i, p) in periods.enumerated() {
                let cx = 20 + Double(i) * colW + colW / 2
                let colour = Mermaid.colour(hasSections ? (sections.firstIndex(of: p.section) ?? 0) : i)
                let lines = Mermaid.wrap(p.name, colW - 24)
                s += Mermaid.rect(cx - colW / 2 + 8, top, colW - 16, max(40, Double(lines.count) * 16 + 16), cls: "node", rx: 6, extra: " style=\"fill:\(colour);fill-opacity:.45\"")
                for (k, l) in lines.enumerated() { s += Mermaid.text(l, cx, top + 20 - Double(lines.count - 1) * 8 + Double(k) * 16, anchor: "middle", cls: "bold") }
                var y = top + 84
                for ev in events[i] {
                    let h = Double(ev.count) * 16 + 16
                    s += "<path class=\"life\" d=\"M\(f(cx)),\(f(y - 10)) V\(f(y))\"/>"
                    s += Mermaid.rect(cx - colW / 2 + 14, y, colW - 28, h, cls: "node", rx: 4, extra: " style=\"fill:\(colour);fill-opacity:.15\"")
                    for (k, l) in ev.enumerated() { s += Mermaid.text(l, cx, y + 16 + Double(k) * 16, anchor: "middle") }
                    y += h + 10
                }
            }
            return s + "</svg>"
        }
    }

    // MARK: Quadrant charts

    public struct Quadrant: Equatable, Sendable {
        public var title = "", xLow = "", xHigh = "", yLow = "", yHigh = ""
        public var quadrants = ["", "", "", ""]
        public var points: [(label: String, x: Double, y: Double)] = []
        public static func == (a: Quadrant, b: Quadrant) -> Bool { a.title == b.title && a.quadrants == b.quadrants && a.points.map(\.label) == b.points.map(\.label) }

        public static func parse(_ text: String) -> Quadrant? {
            let (header, lines) = Mermaid.body(text)
            guard !header.isEmpty else { return nil }
            var q = Quadrant()
            let point = try! NSRegularExpression(pattern: #"^(.+?)\s*:\s*\[\s*([0-9.]+)\s*,\s*([0-9.]+)\s*\]"#)
            for (_, l) in lines {
                if let t = Mermaid.after("title", l) { q.title = t; continue }
                for (axis, isX) in [("x-axis", true), ("y-axis", false)] {
                    guard let t = Mermaid.after(axis, l) else { continue }
                    let parts = t.components(separatedBy: "-->").map { Mermaid.unquote($0) }
                    if isX { q.xLow = parts[0]; q.xHigh = parts.count > 1 ? parts[1] : "" } else { q.yLow = parts[0]; q.yHigh = parts.count > 1 ? parts[1] : "" }
                }
                for k in 1...4 { if let t = Mermaid.after("quadrant-\(k)", l) { q.quadrants[k - 1] = Mermaid.unquote(t) } }
                let ns = NSRange(l.startIndex..., in: l)
                if let m = point.firstMatch(in: l, range: ns), let a = Range(m.range(at: 1), in: l), let x = Range(m.range(at: 2), in: l), let y = Range(m.range(at: 3), in: l) {
                    var name = String(l[a])
                    if let c = name.range(of: ":::") { name = String(name[..<c.lowerBound]) }
                    q.points.append((Mermaid.unquote(name), min(1, max(0, Double(l[x]) ?? 0)), min(1, max(0, Double(l[y]) ?? 0))))
                }
            }
            return q.points.isEmpty && q.quadrants.allSatisfy(\.isEmpty) ? nil : q
        }

        public func svg() -> String {
            let side = 420.0, x0 = 50.0, y0 = title.isEmpty ? 20.0 : 52.0
            let W = x0 + side + 30, H = y0 + side + 50
            var s = Mermaid.svgOpen(W, H)
            if !title.isEmpty { s += Mermaid.text(title, W / 2, 26, anchor: "middle", cls: "title") }
            // Quadrant 1 is top right, 2 top left, 3 bottom left, 4 bottom right.
            let places = [(x0 + side / 2, y0), (x0, y0), (x0, y0 + side / 2), (x0 + side / 2, y0 + side / 2)]
            for (k, p) in places.enumerated() {
                s += Mermaid.rect(p.0, p.1, side / 2, side / 2, cls: "node", extra: " style=\"fill:\(Mermaid.colour(k));fill-opacity:.14;stroke-opacity:.4\"")
                s += Mermaid.text(quadrants[k], p.0 + side / 4, p.1 + 18, anchor: "middle", cls: "bold")
            }
            s += Mermaid.text(xLow, x0 + side / 4, y0 + side + 20, anchor: "middle") + Mermaid.text(xHigh, x0 + side * 3 / 4, y0 + side + 20, anchor: "middle")
            s += "<text transform=\"translate(\(f(x0 - 18)),\(f(y0 + side * 3 / 4))) rotate(-90)\" text-anchor=\"middle\" dominant-baseline=\"middle\">\(Mermaid.esc(yLow))</text>"
            s += "<text transform=\"translate(\(f(x0 - 18)),\(f(y0 + side / 4))) rotate(-90)\" text-anchor=\"middle\" dominant-baseline=\"middle\">\(Mermaid.esc(yHigh))</text>"
            for p in points {
                let px = x0 + p.x * side, py = y0 + (1 - p.y) * side
                s += "<circle cx=\"\(f(px))\" cy=\"\(f(py))\" r=\"5\" style=\"fill:\(Mermaid.colour(0));stroke:currentColor\"/>"
                s += Mermaid.text(p.label, px, py + 14, anchor: "middle", cls: "small")
            }
            return s + "</svg>"
        }
    }

    // MARK: XY charts

    public struct XYChart: Equatable, Sendable {
        public struct Series: Equatable, Sendable { public var bar: Bool, name: String, values: [Double] }
        public var title = "", xTitle = "", yTitle = ""
        public var categories: [String] = []
        public var xRange: (Double, Double)?
        public var yRange: (Double, Double)?
        public var horizontal = false
        public var series: [Series] = []
        public static func == (a: XYChart, b: XYChart) -> Bool { a.title == b.title && a.categories == b.categories && a.series == b.series }

        static func list(_ s: String) -> [String] {
            guard let o = s.firstIndex(of: "["), let c = s.lastIndex(of: "]"), o < c else { return [] }
            return Mermaid.arguments(String(s[s.index(after: o)..<c])).filter { !$0.isEmpty }
        }
        /// `"Title" 1 --> 10` or `"Title" [a, b]` → title, range, categories.
        static func axis(_ s: String) -> (String, (Double, Double)?, [String]) {
            var rest = s.trimmingCharacters(in: .whitespaces), title = ""
            if rest.hasPrefix("\""), let e = rest.dropFirst().firstIndex(of: "\"") { title = String(rest[rest.index(after: rest.startIndex)..<e]); rest = String(rest[rest.index(after: e)...]) }
            else if !rest.hasPrefix("["), let sp = rest.firstIndex(of: " "), !rest[..<sp].contains("-->"), Double(rest[..<sp]) == nil { title = String(rest[..<sp]); rest = String(rest[sp...]) }
            else if !rest.hasPrefix("["), !rest.contains("-->"), Double(rest) == nil { title = rest; rest = "" }
            if rest.contains("[") { return (title, nil, list(rest)) }
            let nums = rest.components(separatedBy: "-->").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
            return (title, nums.count == 2 ? (nums[0], nums[1]) : nil, [])
        }

        public static func parse(_ text: String) -> XYChart? {
            let (header, lines) = Mermaid.body(text)
            guard !header.isEmpty else { return nil }
            var c = XYChart()
            c.horizontal = header.lowercased().contains("horizontal")
            for (_, l) in lines {
                if let t = Mermaid.after("title", l) { c.title = Mermaid.unquote(t); continue }
                if let t = Mermaid.after("x-axis", l) { let a = axis(t); c.xTitle = a.0; c.xRange = a.1; c.categories = a.2; continue }
                if let t = Mermaid.after("y-axis", l) { let a = axis(t); c.yTitle = a.0; c.yRange = a.1; continue }
                for kind in ["bar", "line"] {
                    guard let t = Mermaid.after(kind, l) else { continue }
                    var name = ""
                    if t.hasPrefix("\""), let e = t.dropFirst().firstIndex(of: "\"") { name = String(t[t.index(after: t.startIndex)..<e]) }
                    c.series.append(Series(bar: kind == "bar", name: name, values: list(t).compactMap { Double($0) }))
                }
            }
            guard let n = c.series.map(\.values.count).max(), n > 0 else { return nil }
            if c.categories.isEmpty {
                let (a, b) = c.xRange ?? (1, Double(n))
                c.categories = (0..<n).map { Mermaid.num(n == 1 ? a : a + (b - a) * Double($0) / Double(n - 1)) }
            }
            return c
        }

        public func svg() -> String {
            let n = max(categories.count, series.map(\.values.count).max() ?? 0)
            let all = series.flatMap(\.values)
            var lo = yRange?.0 ?? min(0, all.min() ?? 0), hi = yRange?.1 ?? (all.max() ?? 1)
            if hi <= lo { hi = lo + 1 }
            let ticks = Mermaid.ticks(lo, hi)
            if yRange == nil { hi = max(hi, ticks.last ?? hi); lo = min(lo, ticks.first ?? lo) }
            let labelW = (ticks.map { Mermaid.width(Mermaid.num($0)) }.max() ?? 20) + 12
            let left = (yTitle.isEmpty ? 16.0 : 36.0) + labelW, top = title.isEmpty ? 20.0 : 52.0
            let catW = max(36, min(90, (categories.map(Mermaid.width).max() ?? 20) + 14))
            let plotW = max(300, catW * Double(n)), plotH = 280.0
            let W = left + plotW + 24, H = top + plotH + (xTitle.isEmpty ? 34 : 56)
            func y(_ v: Double) -> Double { top + plotH - (v - lo) / (hi - lo) * plotH }
            let slot = plotW / Double(max(1, n))
            var s = Mermaid.svgOpen(W, H)
            if !title.isEmpty { s += Mermaid.text(title, W / 2, 26, anchor: "middle", cls: "title") }
            for t in ticks where t >= lo && t <= hi {
                s += "<path class=\"grid\" d=\"M\(f(left)),\(f(y(t))) H\(f(left + plotW))\"/>" + Mermaid.text(Mermaid.num(t), left - 6, y(t), anchor: "end", cls: "small")
            }
            s += "<path class=\"axis\" d=\"M\(f(left)),\(f(top)) V\(f(top + plotH)) H\(f(left + plotW))\"/>"
            for (k, c) in categories.prefix(n).enumerated() { s += Mermaid.text(c, left + slot * (Double(k) + 0.5), top + plotH + 14, anchor: "middle", cls: "small") }
            if !xTitle.isEmpty { s += Mermaid.text(xTitle, left + plotW / 2, top + plotH + 38, anchor: "middle") }
            if !yTitle.isEmpty { s += "<text transform=\"translate(16,\(f(top + plotH / 2))) rotate(-90)\" text-anchor=\"middle\" dominant-baseline=\"middle\">\(Mermaid.esc(yTitle))</text>" }
            let bars = series.enumerated().filter { $0.element.bar }
            let barW = slot * 0.7 / Double(max(1, bars.count))
            for (bi, (si, sr)) in bars.enumerated() {
                for (k, v) in sr.values.prefix(n).enumerated() {
                    let x = left + slot * Double(k) + slot * 0.15 + barW * Double(bi), base = y(max(lo, min(hi, 0 < lo ? lo : 0)))
                    let top = y(min(hi, max(lo, v)))
                    s += Mermaid.rect(x, min(top, base), barW - 2, abs(base - top), cls: "", extra: " style=\"fill:\(Mermaid.colour(si));fill-opacity:.75\"")
                }
            }
            for (si, sr) in series.enumerated() where !sr.bar {
                let pts = sr.values.prefix(n).enumerated().map { "\(f(left + slot * (Double($0.offset) + 0.5))),\(f(y(min(hi, max(lo, $0.element)))))" }
                s += "<polyline points=\"\(pts.joined(separator: " "))\" style=\"fill:none;stroke:\(Mermaid.colour(si));stroke-width:2.5\"/>"
                for p in pts { let c = p.split(separator: ","); s += "<circle cx=\"\(c[0])\" cy=\"\(c[1])\" r=\"3\" style=\"fill:\(Mermaid.colour(si))\"/>" }
            }
            return s + "</svg>"
        }
    }

    // MARK: Radar charts

    public struct Radar: Equatable, Sendable {
        public struct Curve: Equatable, Sendable { public var name: String, values: [Double] }
        public var title = ""
        public var axes: [(id: String, label: String)] = []
        public var curves: [Curve] = []
        public var maximum: Double?
        public var minimum = 0.0
        public var circles = true
        public var tickCount = 5
        public static func == (a: Radar, b: Radar) -> Bool { a.title == b.title && a.axes.map(\.label) == b.axes.map(\.label) && a.curves == b.curves }

        static func named(_ s: String) -> (String, String) {
            let t = s.trimmingCharacters(in: .whitespaces)
            if let o = t.firstIndex(of: "["), t.hasSuffix("]") { return (String(t[..<o]), Mermaid.unquote(String(t[t.index(after: o)..<t.index(before: t.endIndex)]))) }
            return (t, t)
        }

        public static func parse(_ text: String) -> Radar? {
            let (header, lines) = Mermaid.body(text)
            guard !header.isEmpty else { return nil }
            var r = Radar()
            for (_, l) in lines {
                if let t = Mermaid.after("title", l) { r.title = Mermaid.unquote(t); continue }
                if let t = Mermaid.after("axis", l) { r.axes += Mermaid.arguments(t).filter { !$0.isEmpty }.map(named); continue }
                if let t = Mermaid.after("max", l) { r.maximum = Double(t); continue }
                if let t = Mermaid.after("min", l) { r.minimum = Double(t) ?? 0; continue }
                if let t = Mermaid.after("ticks", l) { r.tickCount = max(1, min(10, Int(t) ?? 5)); continue }
                if let t = Mermaid.after("graticule", l) { r.circles = t != "polygon"; continue }
                if let t = Mermaid.after("curve", l), let o = t.firstIndex(of: "{"), let c = t.lastIndex(of: "}") {
                    let name = named(String(t[..<o])).1
                    let items = Mermaid.arguments(String(t[t.index(after: o)..<c]))
                    var values = [Double](repeating: 0, count: r.axes.count)
                    if items.contains(where: { $0.contains(":") }) {
                        for it in items { let kv = it.split(separator: ":").map { $0.trimmingCharacters(in: .whitespaces) }
                            if kv.count == 2, let k = r.axes.firstIndex(where: { $0.id == kv[0] }), let v = Double(kv[1]) { values[k] = v } }
                    } else { values = items.compactMap { Double($0) } }
                    r.curves.append(Curve(name: name, values: values))
                }
            }
            return r.axes.count < 3 ? nil : r
        }

        public func svg() -> String {
            let maxV = maximum ?? max(1, curves.flatMap(\.values).max() ?? 1), R = 150.0
            let labelW = axes.map { Mermaid.width($0.label) }.max() ?? 40
            let cx = 30 + labelW + R, top = title.isEmpty ? 20.0 : 52.0, cy = top + 20 + R
            let legendW = curves.isEmpty ? 0 : (curves.map { Mermaid.width($0.name) }.max() ?? 0) + 40
            let W = cx + R + labelW + 30 + legendW, H = cy + R + 40
            let n = Double(axes.count)
            func point(_ k: Int, _ v: Double) -> (Double, Double) {
                let a = -Double.pi / 2 + 2 * .pi * Double(k) / n, rr = R * max(0, min(1, (v - minimum) / max(1e-9, maxV - minimum)))
                return (cx + rr * cos(a), cy + rr * sin(a))
            }
            var s = Mermaid.svgOpen(W, H)
            if !title.isEmpty { s += Mermaid.text(title, W / 2, 26, anchor: "middle", cls: "title") }
            for t in 1...tickCount {
                let v = minimum + (maxV - minimum) * Double(t) / Double(tickCount)
                if circles { s += "<circle class=\"grid\" cx=\"\(f(cx))\" cy=\"\(f(cy))\" r=\"\(f(R * Double(t) / Double(tickCount)))\"/>" }
                else { s += "<polygon class=\"grid\" points=\"\(axes.indices.map { let p = point($0, v); return "\(f(p.0)),\(f(p.1))" }.joined(separator: " "))\"/>" }
            }
            for (k, ax) in axes.enumerated() {
                let p = point(k, maxV)
                s += "<path class=\"grid\" d=\"M\(f(cx)),\(f(cy)) L\(f(p.0)),\(f(p.1))\"/>"
                let lp = (cx + (p.0 - cx) * 1.1, cy + (p.1 - cy) * 1.1)
                s += Mermaid.text(ax.label, lp.0, lp.1, anchor: abs(lp.0 - cx) < 8 ? "middle" : lp.0 > cx ? "start" : "end")
            }
            for (ci, c) in curves.enumerated() {
                let pts = axes.indices.map { k -> String in let p = point(k, k < c.values.count ? c.values[k] : minimum); return "\(f(p.0)),\(f(p.1))" }
                s += "<polygon points=\"\(pts.joined(separator: " "))\" style=\"fill:\(Mermaid.colour(ci));fill-opacity:.25;stroke:\(Mermaid.colour(ci));stroke-width:2\"/>"
                let ly = top + 20 + Double(ci) * 22
                s += Mermaid.rect(cx + R + labelW + 30, ly - 7, 14, 14, cls: "", rx: 2, extra: " style=\"fill:\(Mermaid.colour(ci))\"") + Mermaid.text(c.name, cx + R + labelW + 50, ly)
            }
            return s + "</svg>"
        }
    }

    // MARK: Sankey diagrams

    public struct Sankey: Equatable, Sendable {
        public struct Flow: Equatable, Sendable { public var source: String, target: String, value: Double }
        public var flows: [Flow] = []

        static func csv(_ line: String) -> [String] {
            var out: [String] = [], cur = "", quoted = false, chars = Array(line), k = 0
            while k < chars.count {
                let c = chars[k]
                if c == "\"" { if quoted, k + 1 < chars.count, chars[k + 1] == "\"" { cur.append("\""); k += 1 } else { quoted.toggle() } }
                else if c == ",", !quoted { out.append(cur.trimmingCharacters(in: .whitespaces)); cur = "" }
                else { cur.append(c) }
                k += 1
            }
            out.append(cur.trimmingCharacters(in: .whitespaces))
            return out
        }

        public static func parse(_ text: String) -> Sankey? {
            let (header, lines) = Mermaid.body(text)
            guard !header.isEmpty else { return nil }
            var s = Sankey()
            for (_, l) in lines {
                let c = csv(l)
                guard c.count == 3, let v = Double(c[2]), v > 0 else { continue }
                s.flows.append(Flow(source: c[0], target: c[1], value: v))
            }
            return s.flows.isEmpty ? nil : s
        }

        public func svg() -> String {
            var names: [String] = []
            for fl in flows { for n in [fl.source, fl.target] where !names.contains(n) { names.append(n) } }
            // Columns by longest path from the sources (a loop back is left in its column).
            var col = Dictionary(uniqueKeysWithValues: names.map { ($0, 0) })
            for _ in 0..<names.count { for fl in flows where col[fl.target]! < col[fl.source]! + 1 && col[fl.source]! < names.count { col[fl.target] = col[fl.source]! + 1 } }
            let cols = (col.values.max() ?? 0) + 1
            func total(_ n: String) -> Double { max(flows.filter { $0.source == n }.map(\.value).reduce(0, +), flows.filter { $0.target == n }.map(\.value).reduce(0, +)) }
            let columns = (0..<cols).map { c in names.filter { col[$0] == c } }
            let plotH = 360.0, gap = 14.0
            var scale = Double.infinity
            for c in columns {
                let room: Double = plotH - gap * Double(max(0, c.count - 1))
                let sum: Double = c.map(total).reduce(0, +)
                scale = min(scale, room / max(1e-9, sum))
            }
            if !scale.isFinite { scale = 1 }
            let labelW = (names.map(Mermaid.width).max() ?? 40) + 10
            let colGap = max(160, labelW + 60), nodeW = 14.0
            var box: [String: Box] = [:]
            for (c, list) in columns.enumerated() {
                var y = 20.0
                for n in list { let h = max(2, total(n) * scale); box[n] = (20 + Double(c) * colGap + nodeW / 2, y + h / 2, nodeW, h); y += h + gap }
            }
            let W = 40 + Double(cols - 1) * colGap + nodeW + labelW, H = plotH + 40
            var s = Mermaid.svgOpen(W, H), outOff: [String: Double] = [:], inOff: [String: Double] = [:]
            for fl in flows {
                guard let a = box[fl.source], let b = box[fl.target] else { continue }
                let w = fl.value * scale
                let y1 = a.y - a.h / 2 + (outOff[fl.source] ?? 0) + w / 2, y2 = b.y - b.h / 2 + (inOff[fl.target] ?? 0) + w / 2
                outOff[fl.source, default: 0] += w; inOff[fl.target, default: 0] += w
                let x1 = a.x + nodeW / 2, x2 = b.x - nodeW / 2, mx = (x1 + x2) / 2
                s += "<path d=\"M\(f(x1)),\(f(y1)) C\(f(mx)),\(f(y1)) \(f(mx)),\(f(y2)) \(f(x2)),\(f(y2))\" style=\"fill:none;stroke:\(Mermaid.colour(names.firstIndex(of: fl.source)!));stroke-opacity:.35;stroke-width:\(f(max(1, w)))\"/>"
            }
            for (k, n) in names.enumerated() {
                guard let b = box[n] else { continue }
                s += Mermaid.rect(b.x - nodeW / 2, b.y - b.h / 2, nodeW, b.h, cls: "", extra: " style=\"fill:\(Mermaid.colour(k))\"")
                let last = col[n] == cols - 1
                s += Mermaid.text("\(n) \(Mermaid.num(total(n)))", last ? b.x - nodeW / 2 - 6 : b.x + nodeW / 2 + 6, b.y, anchor: last ? "end" : "start", cls: "small")
            }
            return s + "</svg>"
        }
    }

    // MARK: Treemaps

    public struct Treemap: Equatable, Sendable {
        public final class Node: Equatable, @unchecked Sendable {
            public var name: String, value: Double?, children: [Node] = []
            init(_ name: String, _ value: Double?) { self.name = name; self.value = value }
            public static func == (a: Node, b: Node) -> Bool { a.name == b.name && a.value == b.value && a.children == b.children }
            var total: Double { value ?? children.map(\.total).reduce(0, +) }
        }
        public var roots: [Node] = []

        public static func parse(_ text: String) -> Treemap? {
            let (header, lines) = Mermaid.body(text)
            guard !header.isEmpty else { return nil }
            var t = Treemap(), stack: [(Int, Node)] = []
            for (indent, l) in lines {
                if l.lowercased().hasPrefix("classdef ") { continue }
                var line = l
                if let c = line.range(of: ":::") { line = String(line[..<c.lowerBound]) }
                var name = line, value: Double?
                if let c = line.lastIndex(of: ":"), let v = Double(line[line.index(after: c)...].trimmingCharacters(in: .whitespaces)) { value = v; name = String(line[..<c]) }
                let node = Node(Mermaid.unquote(name), value)
                while let last = stack.last, last.0 >= indent { stack.removeLast() }
                if let parent = stack.last { parent.1.children.append(node) } else { t.roots.append(node) }
                stack.append((indent, node))
            }
            return t.roots.isEmpty || t.roots.allSatisfy({ $0.total <= 0 }) ? nil : t
        }

        /// Splits a rectangle between weighted items, along its longer side, keeping pieces near square.
        static func split(_ items: [(Node, Double)], _ r: (x: Double, y: Double, w: Double, h: Double)) -> [(Node, (x: Double, y: Double, w: Double, h: Double))] {
            guard !items.isEmpty else { return [] }
            if items.count == 1 { return [(items[0].0, r)] }
            let total = items.map(\.1).reduce(0, +)
            var acc = 0.0, k = 0
            while k < items.count - 1, acc + items[k].1 <= total / 2 { acc += items[k].1; k += 1 }
            if k == 0 { acc = items[0].1; k = 1 }
            let share = total > 0 ? acc / total : 0.5
            let a = Array(items[..<k]), b = Array(items[k...])
            if r.w >= r.h {
                return split(a, (r.x, r.y, r.w * share, r.h)) + split(b, (r.x + r.w * share, r.y, r.w * (1 - share), r.h))
            }
            return split(a, (r.x, r.y, r.w, r.h * share)) + split(b, (r.x, r.y + r.h * share, r.w, r.h * (1 - share)))
        }

        public func svg() -> String {
            let W = 680.0, H = 440.0
            var s = Mermaid.svgOpen(W, H)
            func draw(_ nodes: [Node], _ r: (x: Double, y: Double, w: Double, h: Double), colour: Int?) {
                let items = nodes.map { ($0, $0.total) }.filter { $0.1 > 0 }.sorted { $0.1 > $1.1 }
                for (k, (n, rect)) in Treemap.split(items, r).enumerated() {
                    let c = colour ?? nodes.firstIndex { $0 === n }.map { $0 } ?? k
                    if n.children.isEmpty {
                        s += Mermaid.rect(rect.x + 1, rect.y + 1, rect.w - 2, rect.h - 2, cls: "", rx: 3, extra: " style=\"fill:\(Mermaid.colour(c));fill-opacity:.55\"")
                        if rect.w > Mermaid.width(n.name) + 8 && rect.h > 34 {
                            s += Mermaid.text(n.name, rect.x + rect.w / 2, rect.y + rect.h / 2 - 8, anchor: "middle", cls: "bold")
                            s += Mermaid.text(Mermaid.num(n.total), rect.x + rect.w / 2, rect.y + rect.h / 2 + 9, anchor: "middle", cls: "small")
                        } else if rect.w > 24 && rect.h > 16 {
                            s += Mermaid.text(Mermaid.wrap(n.name, rect.w - 6).first ?? "", rect.x + rect.w / 2, rect.y + rect.h / 2, anchor: "middle", cls: "small")
                        }
                    } else {
                        s += Mermaid.rect(rect.x + 1, rect.y + 1, rect.w - 2, rect.h - 2, cls: "node", rx: 4, extra: " style=\"fill:\(Mermaid.colour(c));fill-opacity:.12\"")
                        if rect.h > 26 { s += Mermaid.text(n.name, rect.x + 8, rect.y + 12, cls: "small bold") }
                        // A single top box gives each of its parts its own colour.
                        draw(n.children, (rect.x + 4, rect.y + (rect.h > 26 ? 22 : 4), rect.w - 8, rect.h - (rect.h > 26 ? 26 : 8)), colour: colour == nil && nodes.count == 1 ? nil : c)
                    }
                }
            }
            draw(roots, (10, 10, W - 20, H - 20), colour: nil)
            return s + "</svg>"
        }
    }

    // MARK: Packet diagrams

    public struct Packet: Equatable, Sendable {
        public struct Field: Equatable, Sendable { public var start: Int, end: Int, label: String }
        public var title = ""
        public var fields: [Field] = []

        public static func parse(_ text: String) -> Packet? {
            let (header, lines) = Mermaid.body(text)
            guard !header.isEmpty else { return nil }
            var p = Packet(), next = 0
            for (_, l) in lines {
                if let t = Mermaid.after("title", l) { p.title = Mermaid.unquote(t); continue }
                guard let c = l.firstIndex(of: ":") else { continue }
                let range = l[..<c].trimmingCharacters(in: .whitespaces), label = Mermaid.unquote(String(l[l.index(after: c)...]))
                var a = 0, b = 0
                if range.hasPrefix("+"), let n = Int(range.dropFirst()), n > 0 { a = next; b = next + n - 1 }
                else if let dash = range.firstIndex(of: "-"), let x = Int(range[..<dash]), let y = Int(range[range.index(after: dash)...]) { a = x; b = y }
                else if let x = Int(range) { a = x; b = x }
                else { continue }
                guard b >= a, b - a < 4096 else { continue }
                p.fields.append(Field(start: a, end: b, label: label)); next = b + 1
            }
            return p.fields.isEmpty ? nil : p
        }

        public func svg() -> String {
            let bits = 32, bitW = 22.0, rowH = 44.0, top = title.isEmpty ? 24.0 : 56.0
            let rows = (fields.map(\.end).max()! / bits) + 1
            let W = Double(bits) * bitW + 40, H = top + Double(rows) * (rowH + 16) + 10
            var s = Mermaid.svgOpen(W, H)
            if !title.isEmpty { s += Mermaid.text(title, W / 2, 26, anchor: "middle", cls: "title") }
            for (k, fl) in fields.enumerated() {
                var a = fl.start
                while a <= fl.end {
                    let row = a / bits, b = min(fl.end, row * bits + bits - 1)
                    let x = 20 + Double(a % bits) * bitW, y = top + Double(row) * (rowH + 16), w = Double(b - a + 1) * bitW
                    s += Mermaid.rect(x, y, w, rowH, cls: "node", extra: " style=\"fill:\(Mermaid.colour(k));fill-opacity:.22\"")
                    let shown = Mermaid.wrap(fl.label, w - 6)
                    if Mermaid.width(shown.first ?? "") <= w - 4 { s += Mermaid.textBlock(shown.prefix(2).joined(separator: "\n"), x: x + w / 2, y: y + rowH / 2) }
                    s += Mermaid.text(String(a), x + 2, y - 6, cls: "small muted")
                    if b > a { s += Mermaid.text(String(b), x + w - 2, y - 6, anchor: "end", cls: "small muted") }
                    a = b + 1
                }
            }
            return s + "</svg>"
        }
    }
}
