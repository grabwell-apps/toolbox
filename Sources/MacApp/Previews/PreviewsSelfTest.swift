import AppKit
import SwiftUI
import ToolboxCore
import WebKit

/// One off-screen web view that loads preview pages and measures or photographs them (self-test and snapshots).
/// It runs no scripts from the page; only the test's own measurements are evaluated.
final class OffscreenWeb: NSObject, WKNavigationDelegate {
    let view: WKWebView
    private let window: NSWindow
    private var done = false
    private(set) var blockedNavigations: [String] = []

    override init() {
        view = WKWebView(frame: CGRect(x: 0, y: 0, width: 800, height: 600), configuration: PreviewWebView.configuration())
        window = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
        super.init()
        window.contentView = view
        view.navigationDelegate = self
    }

    @discardableResult
    func load(_ html: String, width: CGFloat, height: CGFloat, dark: Bool = false) -> Bool {
        window.setContentSize(CGSize(width: width, height: height))
        view.frame = CGRect(x: 0, y: 0, width: width, height: height)
        view.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.appearance = view.appearance
        done = false
        view.loadHTMLString(html, baseURL: nil)
        let end = Date().addingTimeInterval(15)
        while !done && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        return done
    }

    func js(_ script: String) -> Any? {
        var result: Any?
        var finished = false
        view.evaluateJavaScript(script) { r, _ in result = r; finished = true }
        let end = Date().addingTimeInterval(5)
        while !finished && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        return result
    }

    func number(_ script: String) -> Double { (js(script) as? NSNumber)?.doubleValue ?? -1 }

    /// The page is no wider than the view (nothing hidden sideways), unless something inside scrolls by design.
    var fitsWidth: Bool { number("document.documentElement.scrollWidth") <= number("window.innerWidth") + 1 }

    func png(to url: URL) -> Bool {
        var image: NSImage?
        var finished = false
        let cfg = WKSnapshotConfiguration()
        view.takeSnapshot(with: cfg) { i, _ in image = i; finished = true }
        let end = Date().addingTimeInterval(10)
        while !finished && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        guard let img = image, let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
              let data = rep.representation(using: .png, properties: [:]) else { return false }
        return (try? data.write(to: url)) != nil
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { done = true }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { done = true }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { done = true }
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let u = action.request.url?.absoluteString ?? ""
        if u.hasPrefix("about:") { return decisionHandler(.allow) }
        blockedNavigations.append(u)
        decisionHandler(.cancel)
    }
}

/// Previews' self-test: the files the extensions read, extension state (stubbed), the sample window, the theme
/// editor, the command line, and real web-view layout of the rendered pages. Nothing registers or resets Quick Look.
extension SelfTest {
    static func previewsChecks(_ model: AppModel, _ c: AppController, _ tool: PreviewsTool, _ sc: Scratch) {
        let fm = FileManager.default
        let root = sc.root.appendingPathComponent("Previews")
        try? fm.createDirectory(at: root, withIntermediateDirectories: true)
        System.resetRecorded()
        System.stubQuickLookStatus = [:]

        // Switching on and off: the extensions' settings file follows.
        check(ToolCatalog.tool("previews")?.isBuilt == true, "Previews is built")
        _ = model.setEnabled("previews", false)
        check(PreviewSettings.read(try? Data(contentsOf: tool.settingsFileURL)).settings.enabled == false, "switched off, the extensions' settings say off")
        check(model.setEnabled("previews", true) == nil && tool.active, "Previews switches on")
        let file = PreviewSettings.read(try? Data(contentsOf: tool.settingsFileURL))
        check(file.settings.enabled && !file.damaged, "switching on writes the extensions' settings file")
        check(tool.settingsFileURL.path.hasSuffix("Support/Previews/settings.json"), "the settings file is where the extensions read it")
        tool.update { $0.fontSize = 17; $0.previewsOff = ["csv"] }
        let after = PreviewSettings.read(try? Data(contentsOf: tool.settingsFileURL)).settings
        check(after.fontSize == 17 && !after.isPreviewOn("csv"), "a changed setting reaches the extensions' file at once")
        check(model.toolSettings("previews", default: PreviewSettings()).fontSize == 17, "settings are saved with the app's settings")
        tool.update { $0.previewsOff = [] }

        // Extension state from pluginkit (stubbed).
        tool.refreshStatus()
        check(tool.status(.markdown) == .off && tool.thumbnailStatus == .off, "each extension's state is read")
        tool.switchOn(System.previewExtensionID(.markdown))
        check(System.didRecord("quick look extension on \(AppInfo.bundleID).preview.markdown") && tool.status(.markdown) == .on, "Switch On asks macOS to use that extension")
        check(tool.extensionsSummary == Lf(L("%d of %d on"), 1, 5), "General shows how many extensions are on: \(tool.extensionsSummary)")
        System.stubOtherQuickLook = "+    com.example.markdown-ql(1.2)\tABC\t2025-01-01\t/Applications/Mark.app/Contents/PlugIns/MarkdownQL.appex\n-    com.example.zipper(1.0)\tDEF\t2025-01-01\t/Applications/Zip.app/Contents/PlugIns/Z.appex\n+    com.apple.qlpdf(1)\tX\t2025\t/System/x\n+    \(AppInfo.bundleID).preview.code(1)\tY\t2025\t/Applications/x"
        tool.refreshStatus()
        check(tool.others.count == 2 && tool.others[0].competes && !tool.others[1].competes && !tool.others[1].enabled,
              "other previewers are listed (not Apple's or ours) and competing ones flagged")
        System.stubOtherQuickLook = ""

        // Thumbnails cache and Finder.
        System.stubAnswers["previews.relaunch-finder"] = 1
        tool.resetThumbnails(relaunchFinder: true)
        check(System.didRecord("reset thumbnail cache") && !System.didRecord("relaunch finder"), "reset thumbnails asks before relaunching Finder; Cancel keeps it")
        System.stubAnswers["previews.relaunch-finder"] = 0
        tool.resetThumbnails(relaunchFinder: true)
        check(System.didRecord("relaunch finder"), "Relaunch Finder relaunches it after asking")
        System.stubAnswers = [:]

        check(tool.menuItems().map(\.title).contains(L("Preview Sample…")), "the menu has the preview sample window")
        check(tool.commands.map(\.id).contains("previews.sample"), "the sample window has a shortcut command")
        check(SettingsIndex.entries(model: model).contains { $0.id == "previews.markdown" }, "Previews settings are searchable")

        // The sample window.
        let lab = tool.lab
        lab.pickSample("swift")
        check(lab.kind == "Swift" && lab.html.contains("class=\"k\""), "the Swift sample is coloured: \(lab.kind)")
        lab.text += "\nlet extra = 1"
        lab.textChanged()
        check(lab.edited && lab.html.contains("extra"), "edits refresh the preview")
        System.stubAnswers["previews.replace-sample"] = 1
        lab.pickSample("json")
        check(lab.sampleID == "swift" && System.didRecord("ask previews.replace-sample"), "switching samples asks before dropping edits")
        System.stubAnswers["previews.replace-sample"] = 0
        lab.pickSample("json")
        check(lab.sampleID == "json" && lab.kind.contains("JSON"), "the JSON sample shows: \(lab.kind)")
        lab.pickSample("stl")
        check(!lab.editable && lab.html.contains("data:image/png;base64"), "the 3D sample draws a picture of the model")
        lab.appearance = .dark
        check(lab.html.contains("color-scheme\" content=\"dark"), "the window's dark switch draws the dark style")
        lab.appearance = .system
        let doc = root.appendingPathComponent("Notes.md")
        try? Data("# One\n\nFirst text.".utf8).write(to: doc)
        lab.open(doc)
        check(lab.file == doc && lab.html.contains("<h1") && lab.editable, "a file opens in the sample window")
        try? Data("# Two\n".utf8).write(to: doc)
        lab.fileChangedOnDisk()
        check(lab.text.hasPrefix("# Two"), "an unedited file reloads when it changes on disk")
        lab.text += "\nmine"
        lab.textChanged()
        try? Data("# Three\n".utf8).write(to: doc)
        System.stubAnswers["previews.reload-changed"] = 1
        lab.fileChangedOnDisk()
        check(lab.text.hasSuffix("mine") && System.didRecord("ask previews.reload-changed"), "an edited file asks before reloading; Keep My Edits keeps them")
        check((try? String(contentsOf: doc, encoding: .utf8)) == "# Three\n", "the sample window never writes the opened file")
        System.stubSaveURL = doc
        lab.exportSource()
        check(lab.message.contains(L("Choose another name")) && (try? String(contentsOf: doc, encoding: .utf8)) == "# Three\n", "Export Source refuses to replace the file shown")
        System.stubSaveURL = root.appendingPathComponent("Notes export.html")
        lab.exportHTML()
        check((try? String(contentsOf: root.appendingPathComponent("Notes export.html"), encoding: .utf8))?.contains("<h1") == true, "Export Preview as HTML writes the page")
        System.stubSaveURL = nil
        System.stubAnswers = [:]
        System.resetRecorded()
        lab.follow(URL(string: "https://example.com/a")!)
        check(System.didRecord("open https://example.com/a"), "web links in the sample open in the browser")
        lab.follow(URL(fileURLWithPath: root.appendingPathComponent("Missing.md").path))
        check(lab.message.contains("Missing.md"), "a link to a missing file says so")
        lab.check(root.appendingPathComponent("Notes.md"))
        check(lab.verdict.contains("Markdown"), "Check This File names the previewer: \(lab.verdict)")
        lab.pickSample("markdown")

        // Which previewer handles this file?
        let ts = root.appendingPathComponent("app.ts")
        try? Data("let a: number = 1".utf8).write(to: ts)
        check(PreviewsTool.checkText(ts, settings: tool.settings).contains(L("no other app can take them over")), "a .ts file is reported as kept by macOS")

        // Colour schemes.
        let te = ThemeEditorModel(tool: tool, select: "paper")
        let copy = te.duplicate()
        check(copy != nil && tool.settings.userThemes.count == 1 && te.selected == copy?.id, "a built-in scheme can be duplicated")
        te.edit { $0.background = "#101010"; $0.styles[TokenKind.keyword.rawValue] = TokenStyle("#FF0000", bold: true) }
        check(tool.settings.userThemes.first?.background == "#101010", "your scheme's colours can be changed")
        tool.update { $0.themeLight = copy?.id ?? "" }
        System.stubAnswers["previews.delete-theme"] = 0
        te.delete()
        check(tool.settings.userThemes.isEmpty && tool.settings.themeLight == "paper" && System.didRecord("ask previews.delete-theme"),
              "deleting a scheme asks, then its settings fall back to Paper")
        te.undoDelete()
        check(tool.settings.userThemes.count == 1 && tool.settings.themeLight == copy?.id, "Undo brings the scheme and its uses back")
        let bad = root.appendingPathComponent("bad.json")
        try? Data("{\"hello\": 1}".utf8).write(to: bad)
        System.stubChosenFiles = [bad]
        te.importTheme()
        check(te.message.contains(L("isn't a colour scheme file").replacingOccurrences(of: "%@", with: "")) || te.message.contains("isn't a colour scheme"), "importing a file that isn't a scheme says so")
        let good = root.appendingPathComponent("good.json")
        try? tool.settings.userThemes[0].exported().write(to: good)
        System.stubChosenFiles = [good]
        System.stubAnswers["previews.import-theme"] = 0
        te.importTheme()
        check(tool.settings.userThemes.count == 2 && tool.settings.userThemes[1].name.hasSuffix(L("(imported)").replacingOccurrences(of: "%@ ", with: "")),
              "importing a scheme with a name you have asks; Keep Both keeps both")
        System.stubSaveURL = root.appendingPathComponent("exported.json")
        te.export()
        check(CodeTheme.imported((try? Data(contentsOf: root.appendingPathComponent("exported.json"))) ?? Data()) != nil, "a scheme exports to a file that imports again")
        System.stubSaveURL = nil
        System.stubChosenFiles = []
        System.stubAnswers = [:]
        tool.resetSettings()
        check(tool.settings == PreviewSettings() && PreviewSettings.read(try? Data(contentsOf: tool.settingsFileURL)).settings.fontSize == 13, "Restore defaults resets the preview settings and their file")

        // Command line (its own process: no app, nothing saved).
        let cli = scratch("cli")
        defer { cli.cleanUp() }
        func run(_ a: [String]) -> CLIRunner.Outcome {
            guard let inv = try? CLIParser.parse(a + ["--domain", cli.suite]) else { return .init(output: "parse error", code: 2) }
            return CLIRunner.run(inv)
        }
        let md = root.appendingPathComponent("Readme.md")
        try? Data("# Hello\n\n| a | b |\n|---|---|\n| 1 | 2 |\n".utf8).write(to: md)
        let out = run(["run", "previews", "render", md.path, "--out", root.appendingPathComponent("Out").path + "/readme.html"])
        let written = try? String(contentsOf: root.appendingPathComponent("Out/readme.html"), encoding: .utf8)
        check(out.code == 0 && written?.contains("<table") == true, "render writes a Markdown file as a web page: \(out.output)")
        let toStdout = run(["run", "previews", "render", md.path, "--appearance", "dark"])
        check(toStdout.code == 0 && toStdout.output.contains("color-scheme\" content=\"dark"), "render prints to standard output with options for that run")
        check(run(["run", "previews", "render", md.path, "--out", md.path]).code == 1 && (try? String(contentsOf: md, encoding: .utf8))?.hasPrefix("# Hello") == true,
              "render never replaces the file it reads")
        check(run(["run", "previews", "render", md.path, "--wrap", "sideways"]).output.contains("--wrap"), "a bad option is explained")
        let rtfOut = run(["run", "previews", "render", md.path, "--out", root.appendingPathComponent("Out").path + "/readme.rtf"])
        let rtfText = try? String(contentsOf: root.appendingPathComponent("Out/readme.rtf"), encoding: .utf8)
        check(rtfOut.code == 0 && rtfText?.hasPrefix("{\\rtf1") == true && rtfText?.contains("Hello") == true, "render writes rich text when the output ends in .rtf")
        let csvFile = root.appendingPathComponent("t.csv")
        try? Data("a,b\n1,2\n".utf8).write(to: csvFile)
        check(run(["run", "previews", "render", csvFile.path, "--format", "rtf"]).code == 1, "render says when a format has no rich text form")
        let mmd = root.appendingPathComponent("flow.mmd")
        try? Data("graph LR\nA[Start]-->B[End]".utf8).write(to: mmd)
        let drawn = run(["run", "previews", "render", mmd.path])
        check(drawn.code == 0 && drawn.output.contains("<svg") && drawn.output.contains(">Start<") && !drawn.output.contains("<script"), "Mermaid flowcharts are drawn without scripts")
        let bin = root.appendingPathComponent("blob.bin")
        try? Data([0, 1, 2, 3, 0, 0, 255, 254, 0, 7] + Array(repeating: 0, count: 64)).write(to: bin)
        check(run(["run", "previews", "render", bin.path]).code == 2, "a binary file is left to macOS with a reason (exit 2)")
        check(run(["run", "previews", "check", ts.path]).output.contains("public.mpeg-2-transport-stream") || run(["run", "previews", "check", ts.path]).output.contains(".ts"),
              "check explains which previewer shows a file")
        check(run(["run", "previews", "formats"]).output.contains("Markdown"), "formats lists the formats")
        check(run(["run", "previews", "formats", "--json"]).output.contains("\"languages\""), "formats --json lists languages too")
        check(run(["run", "previews", "reset-thumbnails"]).code == 0 && System.didRecord("reset thumbnail cache"), "reset-thumbnails only records in the self-test")

        // Real layout in a web view: nothing hidden sideways at the Finder preview pane's width.
        let web = OffscreenWeb()
        var s = PreviewSettings()
        s.appearance = .light
        func page(_ name: String, _ data: Data, _ f: (inout PreviewSettings) -> Void = { _ in }) -> String {
            var t = s; f(&t)
            return PreviewsTool.render(url: root.appendingPathComponent(name), data: data, settings: t).standalone()
        }
        let mdPage = page("Sample.md", Data(PreviewSamples.sample("markdown").text.utf8))
        check(web.load(mdPage, width: 320, height: 480), "a Markdown preview loads in a web view")
        check(web.fitsWidth, "the Markdown preview fits a narrow preview pane (code blocks and tables scroll inside)")
        check(web.number("document.body.scrollHeight") > 300, "the Markdown preview has its content laid out")
        check(web.number("document.querySelectorAll('math').length") >= 1, "math is drawn as MathML")
        check(web.load(mdPage, width: 1100, height: 720) && web.number("document.querySelector('nav.toc') ? document.querySelector('nav.toc').getBoundingClientRect().width : 0") > 50,
              "the table of contents shows beside the text in a wide window")
        let codePage = page("Sample.swift", Data((PreviewSamples.sample("swift").text + "\n// " + String(repeating: "long ", count: 80)).utf8))
        check(web.load(codePage, width: 320, height: 480) && web.fitsWidth, "soft-wrapped code fits the narrow pane")
        let noWrap = page("Sample.swift", Data((PreviewSamples.sample("swift").text + "\n// " + String(repeating: "long ", count: 80)).utf8)) { $0.wrap = .none }
        check(web.load(noWrap, width: 320, height: 480) && !web.fitsWidth, "with wrapping off, long lines scroll sideways instead")
        check(web.load(page("sample.csv", Data(PreviewSamples.sample("csv").text.utf8)), width: 320, height: 480) && web.fitsWidth, "a CSV table scrolls inside its own box")
        check(web.load(page("sample.json", Data(PreviewSamples.sample("json").text.utf8)), width: 320, height: 480) && web.fitsWidth, "the JSON tree fits the narrow pane")
        check(web.load(page("part.gcode", Data(PreviewSamples.sample("gcode").text.utf8)), width: 320, height: 480) && web.fitsWidth, "a G-code file without a picture says so and fits the pane")
        let svgPage = page("big.svg", Data("<svg xmlns='http://www.w3.org/2000/svg' width='2000' height='1000'><rect width='2000' height='1000' fill='red'/></svg>".utf8))
        check(web.load(svgPage, width: 320, height: 480) && web.fitsWidth, "a big SVG shrinks to fit")
        let smallSVG = page("small.svg", Data(PreviewSamples.sample("svg").text.utf8))
        check(web.load(smallSVG, width: 1100, height: 720) && abs(web.number("document.querySelector('img').getBoundingClientRect().width") - 240) < 1, "a small SVG keeps its own size (never grows)")
        let hostile = page("x.md", Data("<img src=x onerror=\"document.title='ran'\"><script>document.title='ran'</script>\n\n![remote](https://example.com/a.png)\n\n[web](https://example.com) [file](other.md)".utf8)) {
            $0.markdown.rawHTML = true; $0.markdown.tagFilter = false
        }
        check(web.load(hostile, width: 800, height: 600) && (web.js("document.title") as? String) != "ran", "scripts from the file never run, even with raw HTML allowed")
        check(web.blockedNavigations.isEmpty && web.number("document.querySelectorAll('img[src^=\"http\"]').length") == 0, "nothing is loaded from the web")
        check(web.number("document.querySelectorAll('a[href^=\"#gl-ask-\"]').length") == 1, "a link to another file asks first (web links open directly)")
        let flow = page("flow.mmd", Data("flowchart TD\nA[Open the file] --> B{Is it text?}\nB -->|yes| C[Colour it]\nB -->|no| D([Leave it])".utf8))
        check(web.load(flow, width: 320, height: 480) && web.fitsWidth && web.number("document.querySelector('.mermaid svg').getBoundingClientRect().width") > 100,
              "a Mermaid flowchart is drawn and shrinks to the narrow pane")
        check(web.number("document.querySelectorAll('.mermaid .node').length") == 4, "every node of the flowchart is drawn")
        // Every other kind is drawn as a picture too, shrinks to the narrow pane and runs nothing.
        for m in PreviewSamples.mermaid where m.kind != .flowchart {
            let html = page("\(m.name).mmd", Data(m.text.utf8))
            check(!html.contains("<script") && web.load(html, width: 320, height: 480) && web.fitsWidth
                  && web.number("document.querySelectorAll('.mermaid svg').length") == 1
                  && web.number("document.querySelector('.mermaid svg').getBoundingClientRect().width") > 100
                  && web.number("document.querySelector('.mermaid svg').childElementCount") > 3,
                  "a Mermaid \(m.kind.rawValue) diagram is drawn and fits the narrow pane")
        }
        let unknown = page("odd.mmd", Data("sparkleDiagram\n  a b c".utf8))
        check(web.load(unknown, width: 320, height: 480) && web.number("document.querySelectorAll('.mermaid svg').length") == 0 && unknown.contains("source is shown"),
              "an unknown kind of diagram shows its source with a note")
        check(web.load(page("Notes.md", Data(("# Plan\n\n```mermaid\n" + PreviewSamples.mermaid(.gantt) + "\n```\n\n```mermaid\n" + PreviewSamples.mermaid(.pie) + "\n```\n").utf8)), width: 960, height: 720)
              && web.number("document.querySelectorAll('.mermaid svg').length") == 2, "Gantt and pie blocks in Markdown are drawn")
    }
}
