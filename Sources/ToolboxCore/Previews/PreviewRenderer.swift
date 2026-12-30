import Foundation

/// What to preview and how. The Quick Look extension, the app's sample window and the command line all fill one in.
public struct PreviewRequest {
    public var url: URL
    /// The file's bytes when already read (tests, the sample window); otherwise the renderer reads the file.
    public var data: Data?
    public var settings: PreviewSettings
    public var settingsDamaged = false
    public var bundleID = "app.grabwell.toolbox"
    public var appName = Bundle.main.infoDictionary?["ToolboxAppName"] as? String ?? Bundle.main.infoDictionary?["CFBundleDisplayName"] as? String ?? "PowerToys for Mac"
    /// Treat the file as this format or language id (command line `--as`).
    public var forceFormat: String?
    /// Reads files next to the document (pictures in Markdown). Tests pass their own.
    public var readFile: (URL) -> Data? = { try? Data(contentsOf: $0, options: .mappedIfSafe) }

    /// Other apps' containers (any home folder): the extensions read nothing there beyond the file they are given.
    public static func isInAppPrivateFolder(_ path: String) -> Bool {
        ["/Library/Containers/", "/Library/Group Containers/", "/Library/Daemon Containers/"].contains { path.contains($0) }
    }
    /// Pictures as `data:` addresses (web view, file) instead of `cid:` attachments (Quick Look).
    public var inlinePictures = false

    public init(url: URL, data: Data? = nil, settings: PreviewSettings) {
        self.url = url; self.data = data; self.settings = settings
    }
}

/// Turns a file into a preview page. Every failure becomes a plain sentence (details go to the caller's log through
/// `PreviewPage.notes`), and anything we can't show is handed back to macOS (`fallBackToSystem`) rather than drawn
/// blank. Foundation only; compiled into the extensions too.
public enum PreviewRenderer {
    final class Pictures { var items: [String: PreviewAttachment] = [:]; var n = 0 }

    public static func render(_ r: PreviewRequest) -> PreviewPage {
        let started = Date()
        let s = r.settings
        let name = r.url.lastPathComponent
        guard s.enabled else { return system(Lf(L("Previews are switched off in %@."), r.appName)) }
        let format = r.forceFormat.flatMap { PreviewFormats.format($0) } ?? PreviewFormats.format(forFileName: name)
        let forcedLanguage = r.forceFormat.flatMap { PreviewFormats.format($0) == nil ? SyntaxLanguages.lookup($0) : nil }
        guard s.isPreviewOn(format.id) else { return system(Lf(L("Previews of %@ are switched off."), format.title)) }

        var builder = PageBuilder(settings: s, title: name)
        builder.appName = r.appName
        if r.settingsDamaged { builder.notes.append(L("The preview settings couldn't be read, so the defaults are used. Open {app} › Previews to fix them.")) }

        // A TextBundle is a folder: show its text.
        var fileURL = r.url
        if format.id == "textbundle" {
            let md = r.url.appendingPathComponent("text.md")
            fileURL = FileManager.default.fileExists(atPath: md.path) ? md : r.url.appendingPathComponent("text.markdown")
        }

        // Read the file (text formats only up to the size limit).
        let binaryFormat = ["stl", "obj", "bgcode", "qoi", "gcode"].contains(format.id)
        let limit = s.sizeLimitKB > 0 && !binaryFormat ? s.sizeLimitKB * 1024 : Int.max
        var data: Data
        var fullSize: Int
        if let d = r.data {
            data = d; fullSize = d.count
        } else {
            let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path)
            fullSize = (attrs?[.size] as? NSNumber)?.intValue ?? 0
            guard FileManager.default.isReadableFile(atPath: fileURL.path) else {
                return message(builder, L("This file can't be read."), L("macOS didn't give the preview permission to read it, or it was moved."), kind: format.title)
            }
            do {
                if limit < Int.max && fullSize > limit {
                    let h = try FileHandle(forReadingFrom: fileURL)
                    defer { try? h.close() }
                    data = try h.read(upToCount: limit + 1) ?? Data()
                } else {
                    data = try Data(contentsOf: fileURL, options: .mappedIfSafe)
                }
            } catch {
                return message(builder, L("This file can't be read."), error.localizedDescription, kind: format.title)
            }
        }
        builder.footer.append(name)
        builder.footer.append(ByteCountFormatter.string(fromByteCount: Int64(fullSize), countStyle: .file))
        builder.debug = [("File", name), ("Format", format.id), ("Bytes", String(fullSize))]

        var page: PreviewPage
        switch format.family {
        case .images: page = format.id == "svg" ? svg(data, builder, r) : qoi(data, builder, r)
        case .print3d:
            switch format.id {
            case "gcode": page = gcode(data, builder, r, binary: false)
            case "bgcode": page = gcode(data, builder, r, binary: true)
            default: page = mesh(data, builder, r, ext: format.id)
            }
        case .markdown, .code:
            page = text(data, fullSize: fullSize, limit: limit, format: format, forcedLanguage: forcedLanguage, builder, r, fileURL: fileURL)
        }
        if s.debug && !page.fallBackToSystem {
            let ms = Int(Date().timeIntervalSince(started) * 1000)
            page.html = page.html.replacingOccurrences(of: "<tr><th>File</th>", with: "<tr><th>Render time</th><td>\(ms) ms</td></tr><tr><th>File</th>")
        }
        if !s.preferredSize.automatic { page.size = (Double(max(200, s.preferredSize.width)), Double(max(150, s.preferredSize.height))) }
        return page
    }

    // MARK: Pages

    static func system(_ reason: String) -> PreviewPage {
        PreviewPage(html: "", attachments: [:], size: (0, 0), notes: [reason], fallBackToSystem: true, kind: "")
    }

    static func message(_ b: PageBuilder, _ big: String, _ detail: String, kind: String) -> PreviewPage {
        let body = "<div class=\"message\"><p class=\"big\">\(HTML.escape(big))</p>" + (detail.isEmpty ? "" : "<p>\(HTML.escape(detail))</p>") + "</div>"
        return PreviewPage(html: b.build(body: body, bodyClass: "msg", links: nil), attachments: [:], size: (560, 240), notes: b.notes + [big], fallBackToSystem: false, kind: kind)
    }

    static func attach(_ pics: Pictures, _ data: Data, mime: String, ext: String, inline: Bool) -> String {
        pics.n += 1
        let name = "picture\(pics.n).\(ext)"
        if inline { return "data:\(mime);base64,\(data.base64EncodedString())" }
        pics.items[name] = PreviewAttachment(data: data, mime: mime)
        return "cid:\(name)"
    }

    static let pictureCSS = """
    .center{display:flex;flex-direction:column;align-items:center;justify-content:center;min-height:100vh;box-sizing:border-box;padding:16px}
    .center img{max-width:100%;max-height:calc(100vh - 56px);object-fit:contain;height:auto}
    .caption{color:var(--muted);font-size:12px;margin:10px 0 0;text-align:center}
    .facts{color:var(--muted);font:12px ui-monospace,Menlo,monospace;margin:10px 0 0;text-align:left;white-space:pre-wrap;overflow-wrap:anywhere}
    """

    static func picturePage(_ b: PageBuilder, src: String, width: Double?, caption: [String], kind: String, pics: Pictures, size: (Double, Double)) -> PreviewPage {
        var b = b
        b.extraCSS = pictureCSS + PageStyle.imageBackground(b.settings)
        let w = width.map { "width:\(Int($0))px;" } ?? "width:100%;"
        var body = "<div class=\"picture center\"><img src=\"\(HTML.escape(src))\" style=\"\(w)\" alt=\"\">"
        if !caption.isEmpty { body += "<p class=\"caption\">" + caption.map(HTML.escape).joined(separator: " · ") + "</p>" }
        body += "</div>"
        return PreviewPage(html: b.build(body: body, bodyClass: "image", links: nil), attachments: pics.items, size: size, notes: b.notes, fallBackToSystem: false, kind: kind)
    }

    static func svg(_ data: Data, _ b: PageBuilder, _ r: PreviewRequest) -> PreviewPage {
        guard case .text(let t) = TextDecoding.decode(data, repair: true) else {
            return message(b, L("This file doesn't contain an SVG drawing."), "", kind: "SVG")
        }
        let info = SVGInfo.inspect(t.text)
        if let e = info.error { return message(b, e, "", kind: "SVG") }
        var b = b
        if let n = info.notice { b.notes.append(n) }
        let pics = Pictures()
        let src = attach(pics, Data(info.safe.utf8), mime: "image/svg+xml", ext: "svg", inline: r.inlinePictures)
        let size = info.displaySize
        let caption = size.map { [Lf(L("%d × %d pixels"), Int($0.0.rounded()), Int($0.1.rounded()))] } ?? []
        let w = size.map { max(240, min(1400, $0.0 + 32)) } ?? 800
        let h = size.map { max(180, min(1000, $0.1 + 72)) } ?? 600
        return picturePage(b, src: src, width: size?.0, caption: caption, kind: "SVG", pics: pics, size: (w, h))
    }

    static func qoi(_ data: Data, _ b: PageBuilder, _ r: PreviewRequest) -> PreviewPage {
        do {
            let img = try QOI.decode(data)
            guard let png = img.pngData() else { throw QOI.Failure.damaged }
            let pics = Pictures()
            let src = attach(pics, png, mime: "image/png", ext: "png", inline: r.inlinePictures)
            return picturePage(b, src: src, width: Double(img.width), caption: [Lf(L("%d × %d pixels"), img.width, img.height)], kind: "QOI",
                               pics: pics, size: (max(240, min(1400, Double(img.width) + 32)), max(180, min(1000, Double(img.height) + 72))))
        } catch QOI.Failure.tooBig {
            return message(b, L("This QOI picture is too big to preview."), "", kind: "QOI")
        } catch {
            return message(b, L("This QOI picture can't be shown: the file is damaged or isn't a QOI picture."), "", kind: "QOI")
        }
    }

    static func gcode(_ data: Data, _ b: PageBuilder, _ r: PreviewRequest, binary: Bool) -> PreviewPage {
        let kind = binary ? "Binary G-code" : "G-code"
        let pics: [EmbeddedPicture]
        if binary {
            let res = GCode.binaryPictures(data)
            guard res.valid else { return message(b, L("This isn't a binary G-code file."), "", kind: kind) }
            pics = res.pictures
        } else {
            pics = GCode.pictures(data)
        }
        let facts = binary ? [] : GCode.facts(data)
        guard let best = GCode.best(pics) else {
            var body = "<div class=\"message\"><p class=\"big\">\(HTML.escape(L("This file has no preview picture from the slicer.")))</p><p>\(HTML.escape(L("Only files with an embedded preview picture can be shown. Turn on thumbnails in your slicer's printer settings to get one.")))</p>"
            if !facts.isEmpty { body += "<pre class=\"facts\">" + facts.map(HTML.escape).joined(separator: "\n") + "</pre>" }
            body += "</div>"
            var bb = b
            bb.extraCSS = pictureCSS
            return PreviewPage(html: bb.build(body: body, bodyClass: "msg", links: nil), attachments: [:], size: (560, 280), notes: b.notes, fallBackToSystem: false, kind: kind)
        }
        var picData = best.data, mime = best.format == .jpeg ? "image/jpeg" : "image/png", ext = best.format == .jpeg ? "jpg" : "png"
        var w = best.width, h = best.height
        if best.format == .qoi {
            guard let img = try? QOI.decode(best.data), let png = img.pngData() else { return message(b, L("The preview picture in this file is damaged."), "", kind: kind) }
            picData = png; mime = "image/png"; ext = "png"; w = img.width; h = img.height
        }
        let p = Pictures()
        let src = attach(p, picData, mime: mime, ext: ext, inline: r.inlinePictures)
        var page = picturePage(b, src: src, width: w > 0 ? Double(w) : nil, caption: [Lf(L("Slicer preview, %d × %d"), w, h)], kind: kind, pics: p,
                               size: (max(320, min(1200, Double(w) + 64)), max(240, min(1000, Double(h) + 120 + Double(facts.count) * 16))))
        if !facts.isEmpty {
            page.html = page.html.replacingOccurrences(of: "</div></body>", with: "<pre class=\"facts\">" + facts.map(HTML.escape).joined(separator: "\n") + "</pre></div></body>")
        }
        return page
    }

    static func mesh(_ data: Data, _ b: PageBuilder, _ r: PreviewRequest, ext: String) -> PreviewPage {
        let kind = ext.uppercased()
        do {
            let m = try MeshFile.read(data, fileExtension: ext)
            let c = PreviewColor.parse(r.settings.modelColor) ?? (1, 0.79, 0.14)
            let img = MeshRenderer.render(m, width: 1200, height: 900, color: c)
            guard let png = img.pngData() else { throw MeshFile.Failure.damaged }
            let (lo, hi) = m.bounds
            func f(_ v: Float) -> String { String(format: v >= 100 ? "%.0f" : "%.1f", v) }
            let dims = m.zUp ? "\(f(hi.0 - lo.0)) × \(f(hi.1 - lo.1)) × \(f(hi.2 - lo.2))" : "\(f(hi.0 - lo.0)) × \(f(hi.2 - lo.2)) × \(f(hi.1 - lo.1))"
            let p = Pictures()
            let src = attach(p, png, mime: "image/png", ext: "png", inline: r.inlinePictures)
            return picturePage(b, src: src, width: 600, caption: [Lf(L("%@ triangles"), NumberFormatter.localizedString(from: NSNumber(value: m.triangleCount), number: .decimal)), Lf(L("size %@ (model units)"), dims)],
                               kind: kind, pics: p, size: (720, 600))
        } catch MeshFile.Failure.empty {
            return message(b, L("This model is empty."), "", kind: kind)
        } catch MeshFile.Failure.tooBig {
            return message(b, L("This model is too big to preview."), "", kind: kind)
        } catch {
            return message(b, ext == "stl" ? L("This STL file is damaged: its size doesn't match the number of triangles it says it has.") : L("This model file is damaged and can't be shown."), "", kind: kind)
        }
    }

    // MARK: Text

    static func text(_ raw: Data, fullSize: Int, limit: Int, format: PreviewFormat, forcedLanguage: SyntaxLanguage?, _ b0: PageBuilder, _ r: PreviewRequest, fileURL: URL) -> PreviewPage {
        var b = b0
        let s = r.settings
        var data = raw
        var cut = false
        if limit < Int.max && data.count > limit {
            data = data.prefix(limit)
            // Don't end inside a line.
            if let nl = data.lastIndex(of: 10), nl > data.startIndex + limit / 2 { data = data.prefix(upTo: nl) }
            cut = true
        }
        if data.isEmpty && fullSize == 0 {
            return message(b, L("This file is empty."), "", kind: format.title)
        }
        // Binary property lists become XML first.
        var decoded: TextDecoding.Decoded
        if format.id == "plist" || data.starts(with: Array("bplist".utf8)), let xml = BinaryText.plistAsXML(data) {
            decoded = TextDecoding.Decoded(text: xml, encoding: L("binary property list, shown as XML"), note: nil)
        } else {
            switch TextDecoding.decode(data, repair: s.repairUTF8) {
            case .text(let d): decoded = d
            case .binary:
                if let mime = PictureSniffer.mime(data), mime != "image/svg+xml" { return system(L("A picture: macOS shows it.")) }
                if data.starts(with: Array("%PDF".utf8)) || data.count > 12 && String(decoding: data[4..<8], as: UTF8.self) == "ftyp" { return system(L("A document macOS shows itself.")) }
                guard s.binaries == .hexDump else { return system(L("This file isn't text: it is left to macOS.")) }
                let dump = BinaryText.hexDump(data)
                var bb = b
                if data.count > 64 * 1024 { bb.notes.append(L("Only the first 64 KB are shown.")) }
                return code(dump, language: nil, formatID: format.id, bb, r, kind: L("Binary data (hex dump)"))
            }
        }
        if cut {
            b.notes.append(Lf(L("This file is %@: the first %@ are shown. Change the limit in Settings › Previews › Text and code."),
                                  ByteCountFormatter.string(fromByteCount: Int64(fullSize), countStyle: .file),
                                  ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file)))
        }
        if let n = decoded.note { b.notes.append(n) }
        var text = decoded.text
        var endings = "LF"
        if s.convertLineEndings { (text, endings) = TextDecoding.normalizeLineEndings(text) }
        b.footer.append(decoded.encoding)
        b.footer.append(endings)
        b.debug.append(("Encoding", decoded.encoding))
        b.debug.append(("Line endings", endings))
        let name = r.url.lastPathComponent

        switch format.id {
        case "markdown", "rmarkdown", "quarto", "mdx", "mdc", "apib", "textbundle":
            return markdown(text, format: format, b, r, folder: fileURL.deletingLastPathComponent())
        case "mermaid":
            if !r.settings.markdown.showSource, let svg = Mermaid.svg(text) {
                b.extraCSS = PageStyle.theme(light: r.settings.theme(r.settings.themeLight, dark: false), dark: r.settings.theme(r.settings.themeDark, dark: true), appearance: r.settings.appearance)
                    + Mermaid.css + "details.src{margin:16px}details.src pre{white-space:pre-wrap;font:12px ui-monospace,Menlo,monospace}"
                b.footer.append(format.title)
                let body = "<div class=\"mermaid\">\(svg)</div><details class=\"src\"><summary>\(HTML.escape(L("Diagram source")))</summary><pre>\(HTML.escape(text))</pre></details>"
                return PreviewPage(html: b.build(body: body, bodyClass: "diagram", links: nil, formatCSS: r.settings.override(format.id).css), attachments: [:],
                                   size: (900, 700), notes: b.notes, fallBackToSystem: false, kind: format.title)
            }
            b.notes.append(Mermaid.sourceNote(text))
            return code(text, language: SyntaxLanguages.language("markdown"), formatID: format.id, b, r, kind: format.title)
        case "csv", "tsv":
            if forcedLanguage == nil { return table(text, ext: format.id == "tsv" ? "tsv" : (name as NSString).pathExtension.lowercased(), b, r) }
        case "json":
            if forcedLanguage == nil { return json(text, b, r) }
        case "xml":
            if s.prettyPrint && forcedLanguage == nil {
                if let p = BinaryText.prettyXML(text) { text = p } else { b.notes.append(L("This XML couldn't be formatted, so it is shown as it is in the file.")) }
            }
        default: break
        }
        let firstLine = text.prefix(200).split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init)
        let override = s.override(format.id)
        var language: SyntaxLanguage?
        if let forcedLanguage { language = forcedLanguage }
        else if let ruled = s.ruleLanguage(for: name) { language = SyntaxLanguages.language(ruled) }
        else if !override.language.isEmpty { language = SyntaxLanguages.language(override.language) }
        else { language = SyntaxLanguages.detect(fileName: name, firstLine: firstLine) }
        if format.id == "plist" && language == nil { language = SyntaxLanguages.language(text.hasPrefix("<?xml") ? "xml" : "c") }
        if let l = language, !s.isPreviewOn(l.id) { return system(Lf(L("Previews of %@ are switched off."), l.name)) }
        return code(text, language: language, formatID: language?.id ?? format.id, b, r, kind: language?.name ?? L("Plain text"))
    }

    static func codeCSS(_ s: PreviewSettings, _ o: FormatOverride, digits: Int) -> String {
        let font = s.font.isEmpty ? "ui-monospace,SFMono-Regular,Menlo,monospace" : "\"\(s.font.replacingOccurrences(of: "\"", with: ""))\",ui-monospace,Menlo,monospace"
        let size = o.fontSize ?? s.fontSize
        let tab = s.tabWidth > 0 ? s.tabWidth : 8
        let gutter = digits + 1
        return """
        .codeview{font-family:\(font);font-size:\(size)px;line-height:1.45;padding:8px 0 16px;tab-size:\(tab);min-height:100vh;box-sizing:border-box;--gutter:\(gutter)ch;--pad:14px}
        .codeview .l{white-space:pre;padding:0 14px 0 var(--pad);min-height:1.45em}
        .codeview.ln .l{padding-left:calc(var(--gutter) + 22px);position:relative}
        .codeview.ln .l::before{content:attr(data-n);position:absolute;left:0;width:var(--gutter);text-align:right;color:var(--ln);user-select:none;-webkit-user-select:none}
        .codeview.wrap .l{white-space:pre-wrap;overflow-wrap:anywhere}
        .codeview.hardwrap .l{max-width:calc(\(s.wrapColumn)ch + var(--gutter) + 22px)}
        .codeview.wrap.indent .l{text-indent:-3ch;padding-left:calc(var(--pad) + 3ch)}
        .codeview.wrap.indent.ln .l{padding-left:calc(var(--gutter) + 22px + 3ch)}
        .codeview.wrap.indent.ln .l::before{text-indent:0}
        .codeview .ig{background-image:linear-gradient(to right,color-mix(in srgb,var(--ln) 45%,transparent) 1px,transparent 1px);background-size:\(tab)ch 100%}
        """
    }

    static func code(_ text: String, language: SyntaxLanguage?, formatID: String, _ b0: PageBuilder, _ r: PreviewRequest, kind: String) -> PreviewPage {
        var b = b0
        let s = r.settings
        let o = s.override(formatID)
        var lines = SyntaxHighlighter.htmlLines(text, language: language, guides: s.indentGuides)
        if lines.count > 1 && text.hasSuffix("\n") { lines.removeLast() }
        let digits = String(lines.count).count
        var wrap = o.wrap ?? s.wrap
        if wrap == .none && s.wrapMinified && lines.count <= 3 && text.count > 2000 { wrap = .soft }
        let numbers = o.lineNumbers ?? s.lineNumbers
        var cls = "hl codeview"
        if numbers != .hidden { cls += " ln" }
        if wrap != .none { cls += " wrap" }
        if wrap == .hard { cls += " hardwrap" }
        if s.indentWrapped { cls += " indent" }
        var body = "<div class=\"\(cls)\">"
        body.reserveCapacity(text.utf8.count * 2)
        for (k, line) in lines.enumerated() {
            let n = numbers == .zeroFilled ? String(repeating: "0", count: digits - String(k + 1).count) + String(k + 1) : String(k + 1)
            body += "<div class=\"l\" data-n=\"\(n)\">\(line)</div>"
        }
        body += "</div>"
        let light = s.theme(o.themeLight.isEmpty ? s.themeLight : o.themeLight, dark: false)
        let dark = s.theme(o.themeDark.isEmpty ? s.themeDark : o.themeDark, dark: true)
        b.extraCSS = PageStyle.theme(light: light, dark: dark, appearance: s.appearance) + codeCSS(s, o, digits: digits) + "body{background:var(--codebg)}"
        b.extraCSS += s.appearance == .system ? "@media (prefers-color-scheme: light){body{--codebg:\(light.background)}}@media (prefers-color-scheme: dark){body{--codebg:\(dark.background)}}"
            : "body{--codebg:\((s.appearance == .dark ? dark : light).background)}"
        b.footer.append(Lf(L("%d lines"), lines.count))
        b.footer.append(kind)
        b.debug.append(("Language", language?.id ?? "plain"))
        let longest = min(160, text.split(separator: "\n").prefix(400).map(\.count).max() ?? 80)
        let width = wrap == .none ? Double(max(60, longest)) * 0.62 * (o.fontSize ?? s.fontSize) + 80 : 860
        var page = PreviewPage(html: b.build(body: body, bodyClass: "code", links: nil, formatCSS: o.css), attachments: [:],
                               size: (min(1200, max(520, width)), min(1000, max(240, Double(lines.count) * 19 + 60))), notes: b.notes, fallBackToSystem: false, kind: kind)
        if s.engine == .richText {
            // Rich text has one background: the light scheme, or the dark one when the appearance is set to dark.
            let theme = s.appearance == .dark ? dark : light
            page.rtf = RichText.code(text, language: language, theme: theme, font: s.font, size: o.fontSize ?? s.fontSize, lineNumbers: numbers != .hidden)
        }
        return page
    }

    static func table(_ text: String, ext: String, _ b0: PageBuilder, _ r: PreviewRequest) -> PreviewPage {
        var b = b0
        let s = r.settings
        let d = CSVTable.delimiter(for: text, fileExtension: ext)
        let limit = max(1, s.csvRowLimit)
        let parsed = CSVTable.parse(text, delimiter: d, limit: limit + (s.csvHeaderRow ? 1 : 0))
        if parsed.total == 0 { return message(b, L("This table is empty."), "", kind: L("Table")) }
        let dataRows = parsed.total - (s.csvHeaderRow ? 1 : 0)
        if parsed.rows.count < parsed.total {
            b.notes.append(Lf(L("Showing the first %d of %d rows. Change the row limit in Settings › Previews."), parsed.rows.count - (s.csvHeaderRow ? 1 : 0), dataRows))
        }
        let delimName = d == "\t" ? L("tab") : d == ";" ? L("semicolon") : d == "|" ? L("vertical bar") : L("comma")
        b.footer.append(Lf(L("%d rows, separated by %@"), dataRows, delimName))
        b.extraCSS = CSVTable.css
        let cols = parsed.rows.map(\.count).max() ?? 1
        return PreviewPage(html: b.build(body: CSVTable.html(parsed.rows, header: s.csvHeaderRow), bodyClass: "table", links: nil, formatCSS: s.override(ext == "tsv" ? "tsv" : "csv").css),
                           attachments: [:], size: (min(1200, max(480, Double(cols) * 130 + 60)), min(900, max(240, Double(parsed.rows.count) * 26 + 60))),
                           notes: b.notes, fallBackToSystem: false, kind: L("Table"))
    }

    static func json(_ text: String, _ b0: PageBuilder, _ r: PreviewRequest) -> PreviewPage {
        var b = b0
        let s = r.settings
        let lang = SyntaxLanguages.language("json")
        do {
            let v = try OrderedJSON.parse(text)
            if s.jsonAsTree {
                let tree = OrderedJSON.tree(v)
                if tree.shown < tree.total { b.notes.append(Lf(L("Showing the first %d of %d values."), tree.shown, tree.total)) }
                let light = s.theme(s.themeLight, dark: false), dark = s.theme(s.themeDark, dark: true)
                b.extraCSS = PageStyle.theme(light: light, dark: dark, appearance: s.appearance) + OrderedJSON.css
                return PreviewPage(html: b.build(body: tree.html, bodyClass: "json", links: nil, formatCSS: s.override("json").css), attachments: [:],
                                   size: (760, 820), notes: b.notes, fallBackToSystem: false, kind: "JSON")
            }
            let shown = s.prettyPrint ? OrderedJSON.pretty(v) : text
            return code(shown, language: lang, formatID: "json", b, r, kind: "JSON")
        } catch let f as OrderedJSON.Failure {
            b.notes.append(Lf(L("This isn't valid JSON (line %d, column %d: %@), so it is shown as text, unformatted."), f.line, f.column, f.message))
            return code(text, language: lang, formatID: "json", b, r, kind: "JSON")
        } catch {
            return code(text, language: lang, formatID: "json", b, r, kind: "JSON")
        }
    }

    static func markdown(_ text: String, format: PreviewFormat, _ b0: PageBuilder, _ r: PreviewRequest, folder: URL) -> PreviewPage {
        var b = b0
        let s = r.settings
        let o = s.markdown
        if o.showSource {
            var p = code(text, language: SyntaxLanguages.language("markdown"), formatID: format.id, b, r, kind: L("Markdown source"))
            p.size = (1000, 1000)
            return p
        }
        let pics = Pictures()
        let root = folder.resolvingSymlinksInPath().standardizedFileURL.path
        let read = r.readFile
        let inline = r.inlinePictures
        let resolver: (String) -> PictureOutcome = { raw in
            let src = raw.trimmingCharacters(in: .whitespaces)
            let lower = src.lowercased()
            if lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("//") { return .remote }
            if lower.hasPrefix("data:image/") { return .embed(src) }
            if lower.hasPrefix("data:") { return .notPicture }
            guard o.localImages else { return .off }
            var path: String
            if lower.hasPrefix("file://") { path = URL(string: src)?.path ?? "" }
            else if src.contains(":") { return .notPicture }
            else {
                let clean = src.split(separator: "?", maxSplits: 1).first.map(String.init) ?? src
                let noFrag = clean.split(separator: "#", maxSplits: 1).first.map(String.init) ?? clean
                path = (noFrag.removingPercentEncoding ?? noFrag)
                path = path.hasPrefix("/") ? path : URL(fileURLWithPath: path, relativeTo: folder).standardizedFileURL.path
            }
            let target = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL
            guard target.path.hasPrefix(root.hasSuffix("/") ? root : root + "/") else { return .outside }
            // Never read beside a document kept in another app's private folder: Quick Look hands the extension
            // the document only, and reading more there is what macOS reports as "Data Access Blocked".
            if PreviewRequest.isInAppPrivateFolder(target.path) { return .privateFolder }
            guard let d = read(target), d.count <= 25 * 1024 * 1024 else { return .missing }
            guard let mime = PictureSniffer.mime(d) else { return .notPicture }
            let ext = mime.split(separator: "/").last.map(String.init)?.replacingOccurrences(of: "svg+xml", with: "svg") ?? "img"
            if mime == "image/svg+xml", let t = String(data: d, encoding: .utf8) {
                // Drawings get the same treatment as SVG previews: nothing outside, no scripts.
                return .embed(attach(pics, Data(SVGInfo.inspect(t).safe.utf8), mime: mime, ext: ext, inline: inline))
            }
            return .embed(attach(pics, d, mime: mime, ext: ext, inline: inline))
        }
        let showFM = o.frontMatter == .all || (o.frontMatter == .rmdQuarto && (format.id == "rmarkdown" || format.id == "quarto"))
        var md = MarkdownRenderer(options: o, settings: s, showFrontMatter: showFM, base: folder, picture: resolver)
        let body = md.render(text)
        b.notes += md.notes
        var css = ""
        if o.cssMode == .extend || o.customCSS.isEmpty { css += MarkdownRenderer.css(o) }
        if md.usesMermaid { css += Mermaid.css }
        let light = s.theme(s.themeLight, dark: false), dark = s.theme(s.themeDark, dark: true)
        css += PageStyle.theme(light: light, dark: dark, appearance: s.appearance)
        if !o.customCSS.isEmpty { css += "\n" + PageStyle.cleanCSS(o.customCSS) }
        b.extraCSS = css
        b.footer.append(Lf(L("%d words"), text.split(whereSeparator: { $0 == " " || $0 == "\n" }).count))
        b.footer.append(format.title)
        let width = Double((o.contentWidth > 0 ? o.contentWidth : 860) + 100) + (md.headings.count >= 3 && o.tableOfContents ? 240 : 0)
        var page = PreviewPage(html: b.build(body: body, bodyClass: "markdown", links: md.links, formatCSS: s.override(format.id).css), attachments: pics.items,
                               size: (width, 1000), notes: b.notes, fallBackToSystem: false, kind: format.title)
        if s.engine == .richText { page.rtf = RichText.fromHTML(body, baseSize: o.baseFontSize) }
        return page
    }
}
