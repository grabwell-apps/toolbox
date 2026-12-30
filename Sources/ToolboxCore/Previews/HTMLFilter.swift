import Foundation

/// Raw HTML found in Markdown. With raw HTML off every tag is dropped (text stays); with it on, tags stay but
/// dangerous ones go (with the tag filter, as GitHub does, plus anything that loads or submits), event attributes
/// always go, and every address passes through `rewrite` (pictures from the document's folder, links that ask).
/// Foundation only.
public enum HTMLFilter {
    /// Removed with everything inside them.
    static let withContent: Set<String> = ["script", "style", "title", "textarea", "xmp", "iframe", "noembed", "noframes", "plaintext", "noscript", "template"]
    /// Removed (their content stays).
    static let dangerous: Set<String> = ["object", "embed", "applet", "form", "input", "button", "select", "option", "link", "meta", "base", "frame", "frameset", "portal", "svg:script"]
    static let addressAttributes: Set<String> = ["href", "src", "xlink:href", "action", "formaction", "poster", "background", "srcset", "data", "cite", "longdesc"]

    /// `rewrite(tag, attribute, value)` returns the new value or nil to drop the attribute.
    public static func process(_ html: String, allowRaw: Bool, tagFilter: Bool,
                               rewrite: (String, String, String) -> String?) -> String {
        let s = Array(html.unicodeScalars)
        var out = String.UnicodeScalarView()
        var i = 0
        func isAlpha(_ c: Unicode.Scalar) -> Bool { (c >= "a" && c <= "z") || (c >= "A" && c <= "Z") }
        func isNameChar(_ c: Unicode.Scalar) -> Bool { isAlpha(c) || (c >= "0" && c <= "9") || c == "-" || c == ":" || c == "_" || c == "." }
        func append(_ t: String) { out.append(contentsOf: t.unicodeScalars) }
        func skipPast(_ close: String) {
            let m = Array(close.unicodeScalars)
            while i < s.count {
                if s[i] == m[0], i + m.count <= s.count, String(String.UnicodeScalarView(s[i..<(i + m.count)])).lowercased() == close { i += m.count; return }
                i += 1
            }
        }
        while i < s.count {
            let c = s[i]
            guard c == "<" else {
                if c == ">" { append("&gt;") } else { out.append(c) }
                i += 1
                continue
            }
            if i + 3 < s.count && s[i + 1] == "!" && s[i + 2] == "-" && s[i + 3] == "-" { i += 4; skipPast("-->"); continue }
            var j = i + 1
            let closing = j < s.count && s[j] == "/"
            if closing { j += 1 }
            guard j < s.count, isAlpha(s[j]) else { append("&lt;"); i += 1; continue }
            let ns = j
            while j < s.count && isNameChar(s[j]) { j += 1 }
            let name = String(String.UnicodeScalarView(s[ns..<j])).lowercased()
            // Attributes.
            var attrs: [(String, String?)] = []
            var selfClosing = false
            var ok = false
            while j < s.count {
                while j < s.count && (s[j] == " " || s[j] == "\n" || s[j] == "\t" || s[j] == "\r") { j += 1 }
                guard j < s.count else { break }
                if s[j] == ">" { ok = true; j += 1; break }
                if s[j] == "/" && j + 1 < s.count && s[j + 1] == ">" { ok = true; selfClosing = true; j += 2; break }
                let an = j
                while j < s.count && s[j] != "=" && s[j] != ">" && s[j] != " " && s[j] != "/" && s[j] != "\n" && s[j] != "\t" { j += 1 }
                let aname = String(String.UnicodeScalarView(s[an..<j])).lowercased()
                if j == an { j += 1; continue }
                var value: String?
                if j < s.count && s[j] == "=" {
                    j += 1
                    if j < s.count && (s[j] == "\"" || s[j] == "'") {
                        let q = s[j]; j += 1
                        let vs = j
                        while j < s.count && s[j] != q { j += 1 }
                        value = String(String.UnicodeScalarView(s[vs..<min(j, s.count)]))
                        j += 1
                    } else {
                        let vs = j
                        while j < s.count && s[j] != " " && s[j] != ">" && s[j] != "\n" { j += 1 }
                        value = String(String.UnicodeScalarView(s[vs..<j]))
                    }
                }
                attrs.append((aname, value))
            }
            guard ok else { append("&lt;"); i += 1; continue }
            i = j
            if withContent.contains(name) && (tagFilter || !allowRaw) {
                if !closing && !selfClosing { skipPast("</\(name)"); skipPast(">") }
                continue
            }
            if !allowRaw { continue }
            if tagFilter && dangerous.contains(name) { continue }
            if closing { append("</\(name)>"); continue }
            var tag = "<\(name)"
            for (a, v) in attrs {
                if a.hasPrefix("on") { continue }
                guard var value = v.map(decodeEntities) else { tag += " \(a)"; continue }
                if addressAttributes.contains(a) {
                    guard let r = rewrite(name, a, value) else { continue }
                    value = r
                } else if a == "style" {
                    let l = value.lowercased()
                    if l.contains("url(") || l.contains("expression(") || l.contains("@import") { continue }
                }
                tag += " \(a)=\"\(HTML.escape(value))\""
            }
            tag += selfClosing ? " />" : ">"
            append(tag)
        }
        return String(out)
    }

    /// Plain text of some HTML (tags dropped, the common entities decoded).
    public static func text(_ html: String) -> String {
        decodeEntities(process(html, allowRaw: false, tagFilter: true, rewrite: { _, _, v in v }))
    }

    static func decodeEntities(_ s: String) -> String {
        guard s.contains("&") else { return s }
        var t = s
        for (e, r) in [("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'"), ("&nbsp;", "\u{00A0}"), ("&amp;", "&")] {
            t = t.replacingOccurrences(of: e, with: r)
        }
        return t
    }
}
