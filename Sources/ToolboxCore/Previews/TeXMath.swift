import Foundation

/// Math in Markdown (`$…$`, `$$…$$`, math blocks) turned into MathML, which WebKit draws itself: no script and no
/// library from the web. Covers the everyday part of LaTeX (fractions, roots, scripts, Greek, operators, accents,
/// matrices, cases); an unknown command shows as its name rather than vanishing. Foundation only.
public enum TeXMath {
    public static func mathML(_ tex: String, display: Bool) -> String {
        var p = Parser(Array(tex.unicodeScalars))
        var body = ""
        // A stray & or \\ at the top level ends a row early: skip it and go on.
        while p.i < p.s.count {
            body += p.parseRow(until: nil)
            if p.i < p.s.count { if p.s[p.i] == "\\" { _ = p.command() } else { p.i += 1 } }
        }
        return "<math xmlns=\"http://www.w3.org/1998/Math/MathML\" display=\"\(display ? "block" : "inline")\"><mrow>\(body)</mrow></math>"
    }

    static let symbols: [String: (String, Bool)] = {
        var m: [String: (String, Bool)] = [:]
        let greek = "alpha α beta β gamma γ delta δ epsilon ϵ varepsilon ε zeta ζ eta η theta θ vartheta ϑ iota ι kappa κ lambda λ mu μ nu ν xi ξ pi π varpi ϖ rho ρ varrho ϱ sigma σ varsigma ς tau τ upsilon υ phi ϕ varphi φ chi χ psi ψ omega ω Gamma Γ Delta Δ Theta Θ Lambda Λ Xi Ξ Pi Π Sigma Σ Upsilon Υ Phi Φ Psi Ψ Omega Ω ell ℓ hbar ℏ aleph ℵ nabla ∇ partial ∂ infty ∞ emptyset ∅ varnothing ∅ Re ℜ Im ℑ wp ℘"
        let g = greek.split(separator: " ").map(String.init)
        for k in stride(from: 0, to: g.count - 1, by: 2) { m[g[k]] = (g[k + 1], false) }
        let ops = "pm ± mp ∓ times × div ÷ cdot ⋅ ast ∗ star ⋆ circ ∘ bullet ∙ oplus ⊕ otimes ⊗ cap ∩ cup ∪ wedge ∧ land ∧ vee ∨ lor ∨ neg ¬ lnot ¬ setminus ∖ leq ≤ le ≤ geq ≥ ge ≥ neq ≠ ne ≠ approx ≈ equiv ≡ sim ∼ simeq ≃ cong ≅ propto ∝ ll ≪ gg ≫ subset ⊂ supset ⊃ subseteq ⊆ supseteq ⊇ in ∈ notin ∉ ni ∋ forall ∀ exists ∃ nexists ∄ to → rightarrow → leftarrow ← gets ← Rightarrow ⇒ Leftarrow ⇐ leftrightarrow ↔ Leftrightarrow ⇔ iff ⟺ implies ⟹ mapsto ↦ uparrow ↑ downarrow ↓ perp ⊥ parallel ∥ mid ∣ angle ∠ triangle △ cdots ⋯ ldots … dots … vdots ⋮ ddots ⋱ prime ′ langle ⟨ rangle ⟩ lfloor ⌊ rfloor ⌋ lceil ⌈ rceil ⌉ vert | Vert ‖ backslash ∖ colon : lbrace { rbrace } degree ° therefore ∴ because ∵"
        let o = ops.split(separator: " ").map(String.init)
        for k in stride(from: 0, to: o.count - 1, by: 2) { m[o[k]] = (o[k + 1], true) }
        return m
    }()
    static let bigOps: [String: String] = ["sum": "∑", "prod": "∏", "coprod": "∐", "int": "∫", "iint": "∬", "iiint": "∭", "oint": "∮", "bigcup": "⋃", "bigcap": "⋂", "bigoplus": "⨁", "bigotimes": "⨂", "bigvee": "⋁", "bigwedge": "⋀"]
    static let functions: Set<String> = ["sin", "cos", "tan", "cot", "sec", "csc", "arcsin", "arccos", "arctan", "sinh", "cosh", "tanh", "log", "ln", "lg", "exp", "max", "min", "sup", "inf", "lim", "liminf", "limsup", "det", "dim", "ker", "gcd", "deg", "arg", "hom", "Pr", "mod", "bmod"]
    static let accents: [String: String] = ["hat": "^", "widehat": "^", "bar": "¯", "overline": "‾", "vec": "→", "dot": "˙", "ddot": "¨", "tilde": "~", "widetilde": "~", "acute": "´", "grave": "`", "breve": "˘", "check": "ˇ", "overrightarrow": "→"]

    struct Parser {
        var s: [Unicode.Scalar]
        var i = 0
        init(_ s: [Unicode.Scalar]) { self.s = s }

        func esc(_ t: String) -> String { HTML.escape(t) }

        mutating func skipSpace() { while i < s.count && (s[i] == " " || s[i] == "\n" || s[i] == "\t") { i += 1 } }

        mutating func command() -> String {
            var j = i + 1
            if j < s.count, !(s[j].properties.isAlphabetic) { i = j + 1; return String(s[j]) }
            while j < s.count && s[j].properties.isAlphabetic && s[j].value < 128 { j += 1 }
            let name = String(String.UnicodeScalarView(s[(i + 1)..<j]))
            i = j
            return name
        }

        /// A braced group's raw text (for \text and environment names).
        mutating func rawGroup() -> String {
            skipSpace()
            guard i < s.count, s[i] == "{" else {
                guard i < s.count else { return "" }
                defer { i += 1 }
                return String(s[i])
            }
            var depth = 0, j = i
            while j < s.count {
                if s[j] == "{" { depth += 1 } else if s[j] == "}" { depth -= 1; if depth == 0 { break } }
                j += 1
            }
            let t = String(String.UnicodeScalarView(s[(i + 1)..<min(j, s.count)]))
            i = min(j + 1, s.count)
            return t
        }

        /// One argument: a group or a single atom.
        mutating func argument() -> String {
            skipSpace()
            guard i < s.count else { return "<mrow></mrow>" }
            if s[i] == "{" { i += 1; let r = parseRow(until: "}"); return "<mrow>\(r)</mrow>" }
            return atom() ?? "<mrow></mrow>"
        }

        mutating func parseRow(until close: Unicode.Scalar?) -> String {
            var out = ""
            while i < s.count {
                skipSpace()
                guard i < s.count else { break }
                if let close, s[i] == close { i += 1; return out }
                if s[i] == "}" { i += 1; continue }
                // \right ends a \left group; \end ends an environment; & and \\ end a cell.
                if s[i] == "\\" && i + 1 < s.count {
                    let save = i
                    let name = command()
                    i = save
                    if name == "right" || name == "end" || name == "\\" { return out }
                }
                if s[i] == "&" { return out }
                guard let base = atom() else { continue }
                out += scripts(base)
            }
            return out
        }

        mutating func scripts(_ base: String, big: Bool = false) -> String {
            var sub: String?, sup: String?
            while true {
                skipSpace()
                guard i < s.count else { break }
                if s[i] == "_" && sub == nil { i += 1; sub = argument(); continue }
                if s[i] == "^" && sup == nil { i += 1; sup = argument(); continue }
                if s[i] == "'" { i += 1; sup = (sup ?? "") + "<mo>′</mo>"; continue }
                break
            }
            let tagSub = big ? "munder" : "msub", tagSup = big ? "mover" : "msup", tagBoth = big ? "munderover" : "msubsup"
            switch (sub, sup) {
            case let (b?, p?): return "<\(tagBoth)>\(base)\(b)\(p)</\(tagBoth)>"
            case let (b?, nil): return "<\(tagSub)>\(base)\(b)</\(tagSub)>"
            case let (nil, p?): return "<\(tagSup)>\(base)\(p)</\(tagSup)>"
            default: return base
            }
        }

        mutating func atom() -> String? {
            let c = s[i]
            if c == "{" { i += 1; return "<mrow>\(parseRow(until: "}"))</mrow>" }
            if c.value < 128 && c.properties.numericType != nil || (c == "." && i + 1 < s.count && s[i + 1].properties.numericType != nil) {
                var j = i
                while j < s.count && (s[j].properties.numericType != nil && s[j].value < 128 || s[j] == ".") { j += 1 }
                let n = String(String.UnicodeScalarView(s[i..<j]))
                i = j
                return "<mn>\(esc(n))</mn>"
            }
            if c.properties.isAlphabetic { i += 1; return "<mi>\(esc(String(c)))</mi>" }
            if c == "\\" { return commandAtom() }
            i += 1
            if c == "~" { return "<mspace width=\"0.33em\"></mspace>" }
            let t = c == "-" ? "−" : c == "*" ? "∗" : String(c)
            return "<mo>\(esc(t))</mo>"
        }

        mutating func commandAtom() -> String? {
            let name = command()
            switch name {
            case "frac", "dfrac", "tfrac", "cfrac":
                let a = argument(), b = argument()
                return "<mfrac>\(a)\(b)</mfrac>"
            case "binom", "dbinom":
                let a = argument(), b = argument()
                return "<mrow><mo>(</mo><mfrac linethickness=\"0\">\(a)\(b)</mfrac><mo>)</mo></mrow>"
            case "sqrt":
                skipSpace()
                if i < s.count && s[i] == "[" {
                    i += 1
                    let n = parseRow(until: "]")
                    let x = argument()
                    return "<mroot>\(x)<mrow>\(n)</mrow></mroot>"
                }
                return "<msqrt>\(argument())</msqrt>"
            case "text", "textrm", "textit", "textbf", "mbox", "mathrm", "operatorname", "textsf", "texttt":
                let t = rawGroup()
                return name == "operatorname" || name == "mathrm" ? "<mi mathvariant=\"normal\">\(esc(t))</mi>" : "<mtext>\(esc(t))</mtext>"
            case "mathbf", "boldsymbol", "bm":
                return styled(rawGroup(), offsetUpper: 0x1D400, offsetLower: 0x1D41A)
            case "mathbb":
                let t = rawGroup()
                let special: [Character: String] = ["C": "ℂ", "H": "ℍ", "N": "ℕ", "P": "ℙ", "Q": "ℚ", "R": "ℝ", "Z": "ℤ"]
                var out = ""
                for ch in t {
                    if let sp = special[ch] { out += sp } else if let v = ch.unicodeScalars.first?.value, v >= 65 && v <= 90, let u = Unicode.Scalar(0x1D538 + v - 65) { out.unicodeScalars.append(u) } else { out.append(ch) }
                }
                return "<mi>\(esc(out))</mi>"
            case "mathit", "mathcal", "mathscr", "mathsf", "mathtt", "mathfrak":
                let t = rawGroup()
                var q = Parser(Array(t.unicodeScalars))
                return "<mrow>\(q.parseRow(until: nil))</mrow>"
            case "left", "right", "big", "Big", "bigg", "Bigg", "bigl", "bigr", "Bigl", "Bigr":
                skipSpace()
                guard i < s.count else { return nil }
                var d: String
                if s[i] == "\\" { let n = command(); d = TeXMath.symbols[n]?.0 ?? (n == "{" ? "{" : n == "}" ? "}" : n == "|" ? "‖" : n) } else { d = String(s[i]); i += 1 }
                if d == "." { d = "" }
                if name == "left" {
                    let inner = parseRow(until: nil)
                    // Consume \right and its delimiter.
                    var closeD = ""
                    if i < s.count && s[i] == "\\" {
                        let save = i
                        if command() == "right" {
                            skipSpace()
                            if i < s.count {
                                if s[i] == "\\" { let n = command(); closeD = TeXMath.symbols[n]?.0 ?? (n == "}" ? "}" : n) } else { closeD = String(s[i]); i += 1 }
                            }
                        } else { i = save }
                    }
                    if closeD == "." { closeD = "" }
                    return scripts("<mrow><mo stretchy=\"true\">\(esc(d))</mo>\(inner)<mo stretchy=\"true\">\(esc(closeD))</mo></mrow>")
                }
                return "<mo stretchy=\"true\">\(esc(d))</mo>"
            case "begin":
                return environment(rawGroup())
            case ",", ":", ">": return "<mspace width=\"0.17em\"></mspace>"
            case ";": return "<mspace width=\"0.28em\"></mspace>"
            case " ": return "<mspace width=\"0.33em\"></mspace>"
            case "quad": return "<mspace width=\"1em\"></mspace>"
            case "qquad": return "<mspace width=\"2em\"></mspace>"
            case "!": return ""
            case "{": return "<mo>{</mo>"
            case "}": return "<mo>}</mo>"
            case "|": return "<mo>‖</mo>"
            case "%", "$", "#", "&", "_": return "<mo>\(esc(name))</mo>"
            case "overline", "underline":
                let a = argument()
                return name == "overline" ? "<mover accent=\"true\">\(a)<mo>‾</mo></mover>" : "<munder>\(a)<mo>_</mo></munder>"
            default: break
            }
            if let acc = TeXMath.accents[name] { return "<mover accent=\"true\">\(argument())<mo>\(esc(acc))</mo></mover>" }
            if let big = TeXMath.bigOps[name] { return scripts("<mo largeop=\"true\">\(big)</mo>", big: !name.contains("int")) }
            if TeXMath.functions.contains(name) {
                let base = "<mi mathvariant=\"normal\">\(esc(name))</mi>"
                return ["lim", "max", "min", "sup", "inf", "liminf", "limsup"].contains(name) ? scripts(base, big: true) : scripts(base)
            }
            if let (ch, isOp) = TeXMath.symbols[name] { return isOp ? "<mo>\(esc(ch))</mo>" : "<mi>\(esc(ch))</mi>" }
            return "<mtext mathcolor=\"#c62828\">\\\(esc(name))</mtext>"
        }

        func styled(_ t: String, offsetUpper: UInt32, offsetLower: UInt32) -> String {
            var out = ""
            for u in t.unicodeScalars {
                if u.value >= 65 && u.value <= 90, let v = Unicode.Scalar(offsetUpper + u.value - 65) { out.unicodeScalars.append(v) }
                else if u.value >= 97 && u.value <= 122, let v = Unicode.Scalar(offsetLower + u.value - 97) { out.unicodeScalars.append(v) }
                else { out.unicodeScalars.append(u) }
            }
            return "<mi>\(esc(out))</mi>"
        }

        mutating func environment(_ name: String) -> String {
            var rows: [[String]] = [[]]
            while i < s.count {
                let cell = parseRow(until: nil)
                rows[rows.count - 1].append(cell)
                guard i < s.count else { break }
                if s[i] == "&" { i += 1; continue }
                if s[i] == "\\" {
                    let n = command()
                    if n == "\\" { rows.append([]); continue }
                    if n == "end" { _ = rawGroup(); break }
                }
            }
            if rows.last?.allSatisfy({ $0.isEmpty }) == true && rows.count > 1 { rows.removeLast() }
            let table = "<mtable>" + rows.map { "<mtr>" + $0.map { "<mtd>\($0)</mtd>" }.joined() + "</mtr>" }.joined() + "</mtable>"
            switch name {
            case "pmatrix": return "<mrow><mo>(</mo>\(table)<mo>)</mo></mrow>"
            case "bmatrix": return "<mrow><mo>[</mo>\(table)<mo>]</mo></mrow>"
            case "Bmatrix": return "<mrow><mo>{</mo>\(table)<mo>}</mo></mrow>"
            case "vmatrix": return "<mrow><mo>|</mo>\(table)<mo>|</mo></mrow>"
            case "Vmatrix": return "<mrow><mo>‖</mo>\(table)<mo>‖</mo></mrow>"
            case "cases": return "<mrow><mo>{</mo>\(table)</mrow>"
            default: return table
            }
        }
    }
}
