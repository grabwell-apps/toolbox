import AppKit
import SwiftUI
import ToolboxCore

/// Previews' settings page, windows and rendered previews drawn off-screen. Rendered previews are photographed in a
/// web view at the Finder preview pane's size (320×480) and at a laptop Quick Look window (960×720), light and dark.
extension Snapshot {
    static func previewsSnapshots(_ tool: PreviewsTool, model: AppModel, c: AppController, root: URL, dir: URL,
                                  save: (AnyView, String, CGFloat, CGFloat?) -> Void, settings: (String, String, CGFloat, CGFloat) -> Void) {
        if !tool.active { _ = model.setEnabled("previews", true) }
        c.nav.query = ""
        System.stubQuickLookStatus = [System.previewExtensionID(.markdown): .on, System.previewExtensionID(.code): .on, System.thumbnailExtensionID: .notRegistered]
        System.stubOtherQuickLook = "+    com.example.markdown-ql(1.2)\tABC\t2025-01-01\t/Applications/Mark.app/Contents/PlugIns/MarkdownQL.appex"
        tool.refreshStatus()
        tool.update { $0.nameRules = [NameRule(pattern: "*.conf", language: "ini")]; var o = FormatOverride(); o.themeDark = "contrast-dark"; $0.overrides = ["json": o] }

        settings("previews", "settings-previews-laptop", 1100, 720)
        settings("previews", "settings-previews-min", 480, 480)
        save(AnyView(ToolPage(model: model, controller: c, tool: ToolCatalog.tool("previews")!, wide: false).padding(24)), "page-previews-narrow-full", 480, nil)
        save(AnyView(ToolPage(model: model, controller: c, tool: ToolCatalog.tool("previews")!, wide: true).padding(24)), "page-previews-wide-full", 900, nil)

        // The sample window's controls (its web view draws in another process, so it shows empty here; the
        // rendered pages are photographed below).
        let lab = PreviewLabView(lab: tool.lab, tool: tool)
        save(AnyView(lab), "preview-lab-laptop", 1100, 720)
        save(AnyView(lab), "preview-lab-min", 640, 460)
        let te = ThemeEditorModel(tool: tool, select: "paper")
        te.duplicate()
        save(AnyView(ThemeEditorView(model: te)), "theme-editor", 820, 600)
        save(AnyView(ThemeEditorView(model: te)), "theme-editor-min", 560, 420)

        // Rendered previews.
        let web = OffscreenWeb()
        var s = tool.settings
        s.enabled = true
        let only = ProcessInfo.processInfo.environment["TOOLBOX_SNAPSHOT_ONLY"].map { $0.split(separator: ",").map(String.init) }
        func shoot(_ name: String, _ file: String, _ data: Data, sizes: [(String, CGFloat, CGFloat, Bool)], _ f: (inout PreviewSettings) -> Void = { _ in }) {
            if let only, !only.contains(where: { "render-\(name)".hasPrefix($0) }) { return }
            var t = s; f(&t)
            let html = PreviewsTool.render(url: root.appendingPathComponent(file), data: data, settings: t).standalone()
            for (suffix, w, h, dark) in sizes where web.load(html, width: w, height: h, dark: dark) {
                _ = web.png(to: dir.appendingPathComponent("render-\(name)-\(suffix).png"))
            }
        }
        let both: [(String, CGFloat, CGFloat, Bool)] = [("pane", 320, 480, false), ("laptop", 960, 720, false)]
        let all: [(String, CGFloat, CGFloat, Bool)] = both + [("laptop-dark", 960, 720, true)]
        shoot("markdown", "Sample.md", Data(PreviewSamples.sample("markdown").text.utf8), sizes: all)
        shoot("code", "Sample.swift", Data(PreviewSamples.sample("swift").text.utf8), sizes: all)
        shoot("python", "sample.py", Data(PreviewSamples.sample("python").text.utf8), sizes: both)
        shoot("json", "sample.json", Data(PreviewSamples.sample("json").text.utf8), sizes: all)
        shoot("csv", "sample.csv", Data(PreviewSamples.sample("csv").text.utf8), sizes: both)
        shoot("svg", "sample.svg", Data(PreviewSamples.sample("svg").text.utf8), sizes: both)
        shoot("svg-blocked", "blocked.svg", Data("<svg xmlns='http://www.w3.org/2000/svg' xmlns:xlink='http://www.w3.org/1999/xlink' width='200' height='120'><script>alert(1)</script><image xlink:href='https://example.com/a.png' width='50' height='50'/><circle cx='100' cy='60' r='40' fill='teal'/></svg>".utf8), sizes: both)
        shoot("stl", "cube.stl", PreviewSamples.cubeSTL, sizes: all)
        shoot("gcode-none", "part.gcode", Data(PreviewSamples.sample("gcode").text.utf8), sizes: both)
        shoot("error-svg", "broken.svg", Data("<svg xmlns='http://www.w3.org/2000/svg'><rect></svg>".utf8), sizes: both)
        shoot("latin1", "old.txt", Data([0x43, 0x61, 0x66, 0xE9, 0x20, 0x6E, 0x6F, 0x74, 0x65, 0x73, 0x0A]), sizes: both)
        shoot("markdown-source", "Sample.md", Data(PreviewSamples.sample("markdown").text.utf8), sizes: both) { $0.markdown.showSource = true }
        shoot("markdown-tilde", "Tilde.md", Data("H~2~O and ~gone~\n".utf8), sizes: both) { $0.markdown.subSuperscript = true; $0.markdown.strikethrough = .single }
        shoot("code-limit", "big.log", Data(String(repeating: "2026-12-25 12:00:00 INFO something happened here\n", count: 400).utf8), sizes: both) { $0.sizeLimitKB = 1 }
        let flow = "flowchart TD\n  A[Open the file] --> B{Is it text?}\n  B -->|yes| C[Colour the code]\n  B -->|no| D([Leave it to macOS])\n  C -.-> E[(Remember settings)]\n"
        shoot("mermaid-flow", "flow.mmd", Data(flow.utf8), sizes: all)
        let seq = "sequenceDiagram\n  actor U as User\n  participant F as Finder\n  participant P as Preview\n  U->>F: Press Space\n  F->>P: Draw this file\n  loop Each change\n    P-->>F: Page\n  end\n  Note over F,P: No scripts run\n"
        shoot("mermaid-sequence", "seq.mermaid", Data(seq.utf8), sizes: both)
        shoot("mermaid-markdown", "Diagram.md", Data(("# Steps\n\n```mermaid\n" + flow + "```\n").utf8), sizes: both)
        // Every other kind of Mermaid diagram, at the preview pane and a laptop window (a few in dark too).
        for m in PreviewSamples.mermaid where m.kind != .flowchart && m.kind != .sequence {
            shoot("mermaid-\(m.name)", "\(m.name).mmd", Data(m.text.utf8), sizes: [.gantt, .er, .mindmap, .pie].contains(m.kind) ? all : both)
        }
        System.stubQuickLookStatus = [:]
        System.stubOtherQuickLook = ""
    }
}
