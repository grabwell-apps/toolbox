import Foundation

/// A finished preview: one HTML page (no scripts, nothing loaded from outside) plus the pictures it embeds.
/// Quick Look shows it as a data-based HTML preview; the app shows the same page in its sample window, and the
/// command line writes it to a file. Foundation only; compiled into the extensions too.
public struct PreviewAttachment: Equatable, Sendable {
    public var data: Data
    public var mime: String
    public init(data: Data, mime: String) { self.data = data; self.mime = mime }
}

public struct PreviewPage: Sendable {
    public var html: String
    /// Pictures referenced as `cid:<name>` in the page.
    public var attachments: [String: PreviewAttachment]
    /// Size the preview suggests to Quick Look (points); macOS may ignore it.
    public var size: (width: Double, height: Double)
    /// Sentences shown in the message band (also useful to tests and the "Check a file" window).
    public var notes: [String]
    /// The renderer couldn't produce anything useful: Quick Look should show macOS's own preview instead.
    public var fallBackToSystem: Bool
    /// What was shown, in plain words ("Swift", "Markdown", "CSV table"…).
    public var kind: String
    /// The same preview as rich text, when the rich-text engine was asked for and this kind of file has one.
    public var rtf: String? = nil

    /// The page with its pictures written into it (`data:` addresses), for a web view or a file.
    public func standalone() -> String {
        var out = html
        for (name, a) in attachments {
            out = out.replacingOccurrences(of: "cid:\(name)", with: "data:\(a.mime);base64,\(a.data.base64EncodedString())")
        }
        return out
    }
}

public enum HTML {
    public static func escape(_ s: String) -> String {
        var out = ""
        out.reserveCapacity(s.utf8.count + 16)
        for c in s.unicodeScalars {
            switch c {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            default: out.unicodeScalars.append(c)
            }
        }
        return out
    }

    public enum LinkKind: Equatable, Sendable { case web, mail, anchor, other, blocked }

    /// Web and mail links open at once; in-page anchors jump; scripts never run; anything else asks first.
    public static func linkKind(_ href: String) -> LinkKind {
        let h = href.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if h.hasPrefix("http://") || h.hasPrefix("https://") { return .web }
        if h.hasPrefix("mailto:") { return .mail }
        if h.hasPrefix("#") { return .anchor }
        if h.hasPrefix("javascript:") || h.hasPrefix("vbscript:") || h.hasPrefix("data:text/html") { return .blocked }
        return .other
    }
}

/// Links that need a question before they open (any scheme but web and mail). Without scripts, the question is a
/// box the link jumps to (`:target`), showing the address with Open and Cancel.
public struct LinkBook: Sendable {
    public private(set) var asks: [String] = []
    var base: URL?

    public init(base: URL?) { self.base = base }

    /// The `href` to put in the page for a link found in the document.
    public mutating func href(_ raw: String, allowData: Bool = false) -> String? {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        switch HTML.linkKind(t) {
        case .web, .mail, .anchor: return t
        case .blocked: return nil
        case .other:
            if t.lowercased().hasPrefix("data:") && !allowData { return nil }
            var target = t
            if !t.contains(":"), let base {
                // A relative link: a file next to the document.
                let path = t.split(separator: "#", maxSplits: 1).first.map(String.init) ?? t
                let decoded = path.removingPercentEncoding ?? path
                target = URL(fileURLWithPath: decoded, relativeTo: base).standardizedFileURL.absoluteString
            }
            asks.append(target)
            return "#gl-ask-\(asks.count)"
        }
    }

    public var html: String {
        asks.enumerated().map { i, t in
            "<div class=\"ask\" id=\"gl-ask-\(i + 1)\"><div class=\"askbox\"><p><b>\(HTML.escape(L("Open this link in another app?")))</b></p><p class=\"addr\">\(HTML.escape(t))</p><p><a class=\"btn\" href=\"#gl-none\">\(HTML.escape(L("Cancel")))</a> <a class=\"btn primary\" href=\"\(HTML.escape(t))\">\(HTML.escape(L("Open")))</a></p></div></div>"
        }.joined()
    }
}

/// Builds the page around a preview's content: colours for light and dark (redrawn by WebKit when the appearance
/// changes), the message band, the footer, the debug table, the link questions.
public struct PageBuilder {
    public var settings: PreviewSettings
    public var title: String
    public var notes: [String] = []
    public var footer: [String] = []
    public var debug: [(String, String)] = []
    public var appName = Bundle.main.infoDictionary?["ToolboxAppName"] as? String ?? Bundle.main.infoDictionary?["CFBundleDisplayName"] as? String ?? "PowerToys for Mac"
    public var extraCSS = ""

    public init(settings: PreviewSettings, title: String) { self.settings = settings; self.title = title }

    public func build(body: String, bodyClass: String, links: LinkBook?, formatCSS: String = "") -> String {
        var h = "<!DOCTYPE html><html><head><meta charset=\"utf-8\">"
        h += "<meta http-equiv=\"Content-Security-Policy\" content=\"default-src 'none'; img-src cid: data:; style-src 'unsafe-inline'; font-src data:\">"
        h += "<meta name=\"color-scheme\" content=\"\(settings.appearance == .system ? "light dark" : settings.appearance.rawValue)\">"
        h += "<title>\(HTML.escape(title))</title><style>"
        h += PageStyle.base(settings.appearance)
        h += extraCSS
        if !settings.customCSS.isEmpty { h += "\n/* user */\n" + PageStyle.cleanCSS(settings.customCSS) }
        if !formatCSS.isEmpty { h += "\n/* format */\n" + PageStyle.cleanCSS(formatCSS) }
        h += "</style></head><body class=\"\(bodyClass)\">"
        if !notes.isEmpty {
            h += "<div class=\"band\" role=\"status\">" + notes.map { "<p>\(HTML.escape($0))</p>" }.joined() + "</div>"
        }
        h += body
        if settings.footer && !footer.isEmpty {
            h += "<footer>" + footer.map(HTML.escape).joined(separator: " · ") + "<br><span class=\"about\">" + HTML.escape(Lf(L("Preview by %@"), appName)) + "</span></footer>"
        }
        if settings.debug && !debug.isEmpty {
            h += "<details class=\"debug\"><summary>\(HTML.escape(L("Debug information")))</summary><table>"
            h += debug.map { "<tr><th>\(HTML.escape($0.0))</th><td>\(HTML.escape($0.1))</td></tr>" }.joined()
            h += "</table></details>"
        }
        if let links { h += links.html }
        h += "</body></html>"
        return h
    }
}

public enum PageStyle {
    /// Variables for both appearances; a forced appearance keeps only its own set.
    public static func base(_ a: PreviewAppearance) -> String {
        let light = "--bg:#ffffff;--fg:#1f2328;--muted:#59636e;--border:#d1d9e0;--soft:#f6f8fa;--link:#0969da;--band:#fff8c5;--bandfg:#3b2f00;--bandline:#d4a72c;--mark:#fff2a8;--shadow:rgba(0,0,0,.25);"
        let dark = "--bg:#16181d;--fg:#e6edf3;--muted:#9198a1;--border:#3d444d;--soft:#21262d;--link:#58a6ff;--band:#3a3214;--bandfg:#f5e7b0;--bandline:#9e7c1e;--mark:#5c4b00;--shadow:rgba(0,0,0,.6);"
        var css: String
        switch a {
        case .system: css = ":root{color-scheme:light dark;\(light)}@media (prefers-color-scheme: dark){:root{\(dark)}}"
        case .light: css = ":root{color-scheme:light;\(light)}"
        case .dark: css = ":root{color-scheme:dark;\(dark)}"
        }
        css += """
        html,body{margin:0;padding:0;background:var(--bg);color:var(--fg);font:14px -apple-system,BlinkMacSystemFont,"Helvetica Neue",sans-serif}
        a{color:var(--link)}
        .band{background:var(--band);color:var(--bandfg);border-bottom:1px solid var(--bandline);padding:6px 14px;font-size:13px}
        .band p{margin:2px 0}
        .message{padding:28px 24px;max-width:640px}
        .message .big{font-size:17px;font-weight:600;margin:0 0 8px}
        .message p{margin:6px 0;color:var(--muted)}
        footer{color:var(--muted);font-size:12px;padding:10px 14px;border-top:1px solid var(--border)}
        footer .about{opacity:.8}
        details.debug{font-size:12px;margin:8px 14px;color:var(--muted)}
        details.debug th{text-align:left;padding-right:12px;font-weight:600}
        .ask{display:none}
        .ask:target{display:flex;position:fixed;inset:0;background:rgba(0,0,0,.35);align-items:center;justify-content:center;z-index:10}
        .askbox{background:var(--bg);color:var(--fg);border-radius:10px;padding:16px 20px;max-width:440px;box-shadow:0 8px 30px var(--shadow)}
        .askbox .addr{font:12px ui-monospace,Menlo,monospace;word-break:break-all;background:var(--soft);padding:6px 8px;border-radius:6px}
        .btn{display:inline-block;padding:4px 14px;border-radius:6px;border:1px solid var(--border);text-decoration:none;color:var(--fg);margin-right:6px}
        .btn.primary{background:var(--link);color:#fff;border-color:var(--link)}
        """
        return css
    }

    /// A user's style sheet may not load anything from outside or end the style element.
    public static func cleanCSS(_ css: String) -> String {
        var c = css.replacingOccurrences(of: "</style", with: "", options: .caseInsensitive)
        c = c.replacingOccurrences(of: "@import", with: "/*@import*/", options: .caseInsensitive)
        return c
    }

    /// Colours of a code scheme for `.hl` blocks, light and dark (or one when the appearance is forced).
    public static func theme(light: CodeTheme, dark: CodeTheme, appearance: PreviewAppearance) -> String {
        func rules(_ t: CodeTheme) -> String {
            var r = ".hl{background:\(t.background);color:\(t.foreground);--ln:\(t.lineNumber)}"
            for k in TokenKind.allCases {
                guard let st = t.style(k) else { continue }
                r += ".hl .\(k.css){color:\(st.color)"
                if st.bold { r += ";font-weight:600" }
                if st.italic { r += ";font-style:italic" }
                if st.underline { r += ";text-decoration:underline" }
                r += "}"
            }
            return r
        }
        switch appearance {
        case .light: return rules(light)
        case .dark: return rules(dark)
        case .system: return "@media (prefers-color-scheme: light){\(rules(light))}@media (prefers-color-scheme: dark){\(rules(dark))}"
        }
    }

    /// Background behind transparent pictures.
    public static func imageBackground(_ s: PreviewSettings) -> String {
        switch s.background {
        case .system: return ".picture{background:var(--bg)}"
        case .solid: return ".picture{background:\(PreviewColor.parse(s.backgroundColor) != nil ? s.backgroundColor : "#FFFFFF")}"
        case .checker:
            let (a, b): (String, String) = s.checkerShade == .light ? ("#ffffff", "#e6e6e6") : s.checkerShade == .medium ? ("#bdbdbd", "#9e9e9e") : ("#3a3a3a", "#2a2a2a")
            return ".picture{background-color:\(a);background-image:conic-gradient(\(b) 25%,transparent 25% 50%,\(b) 50% 75%,transparent 75%);background-size:20px 20px}"
        }
    }
}
