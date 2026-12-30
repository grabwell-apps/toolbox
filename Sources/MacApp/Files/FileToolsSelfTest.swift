import AppKit
import ImageIO
import SwiftUI
import ToolboxCore
import UniformTypeIdentifiers

/// File Tools' self-test: every file it touches lives in the scratch folder; the Trash, Finder, panels, the Dock,
/// sleep and quitting are only recorded.
extension SelfTest {
    /// A small solid-colour PNG (w × h) in the scratch folder.
    static func writePNG(_ url: URL, _ w: Int, _ h: Int) {
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        let d = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(d, ctx.makeImage()!, nil)
        CGImageDestinationFinalize(d)
    }

    static func pixelSize(_ url: URL) -> (Int, Int)? {
        guard let s = CGImageSourceCreateWithURL(url as CFURL, nil),
              let p = CGImageSourceCopyPropertiesAtIndex(s, 0, nil) as? [CFString: Any],
              let w = p[kCGImagePropertyPixelWidth] as? Int, let h = p[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return (w, h)
    }

    static func fileToolsChecks(_ model: AppModel, _ c: AppController, _ tool: FileToolsTool, _ sc: Scratch) {
        let fm = FileManager.default
        let root = sc.root.appendingPathComponent("FileTools")
        try? fm.createDirectory(at: root, withIntermediateDirectories: true)
        System.resetRecorded()
        System.stubFinderStatus = .off

        // Switching on.
        check(ToolCatalog.tool("filetools")?.isBuilt == true, "File Tools is built")
        _ = model.setEnabled("filetools", false)
        check(model.setEnabled("filetools", true) == nil && tool.active, "File Tools switches on")
        let specURL = tool.finderFolder.appendingPathComponent("menu.json")
        let spec = FinderMenuSpec.read(try? Data(contentsOf: specURL))
        check(spec?.enabled == true && spec?.commands.count == 10, "switching on writes the Finder menu for the extension")
        check(spec?.presets.contains { $0.id == "small" } == true && spec?.presets.contains { $0.folder == [L("Scale 75 %")] } == true,
              "the Finder menu lists the picture presets with their folders")
        check(!Templates.isEmpty(tool.templatesFolder) && (spec?.templates.count ?? 0) >= 4, "example templates are installed and listed")
        check(tool.extensionStatus == .off, "the extension's status is read (off)")
        check(System.enableFinderExtension() && System.didRecord("finder extension on"), "Switch On asks macOS to enable the extension")
        tool.refreshExtensionStatus()
        check(tool.extensionStatus == .on, "the status updates once it is on")
        check(tool.commands.map(\.id).contains("filetools.rename"), "batch rename has a shortcut command")
        check(SettingsIndex.entries(model: model).contains { $0.id == "filetools.presets" }, "File Tools settings are searchable")

        // Batch rename: rules with a counter, clash handling, undo, history.
        let rdir = root.appendingPathComponent("Rename")
        try? fm.createDirectory(at: rdir, withIntermediateDirectories: true)
        for n in ["Holiday a.txt", "Holiday b.txt", "Other.txt", "Holiday 1.txt"] { fm.createFile(atPath: rdir.appendingPathComponent(n).path, contents: Data("x".utf8)) }
        let rm = tool.renameModel
        rm.clear()
        rm.add([rdir])
        check(rm.rows.count == 5 && rm.rows[0].info.isFolder, "a folder adds its contents below it")
        var o = RenameOptions()
        o.search = "Holiday"; o.replace = "Trip ${start=1}"; o.includeFolders = false
        rm.options = o
        let names = rm.preview.outcomes.compactMap { $0.willRename ? $0.newName : nil }
        check(names.sorted() == ["Trip 1 1.txt", "Trip 2 a.txt", "Trip 3 b.txt"], "the preview numbers matching items in list order: \(names.sorted())")
        check(tool.settings.rename.lastOptions.search == "Holiday", "options are saved as they change")
        check(rm.apply(), "Apply renames")
        check(fm.fileExists(atPath: rdir.appendingPathComponent("Trip 2 a.txt").path) && !fm.fileExists(atPath: rdir.appendingPathComponent("Holiday a.txt").path),
              "files carry their new names on disk")
        check(rm.rows.contains { $0.info.name == "Trip 3 b.txt" }, "the list shows the new names without re-reading the disk")
        check(tool.history.lastUndoable?.entries.count == 3 && fm.fileExists(atPath: tool.logURL.path), "the batch is kept for Undo and written to the log")
        check(tool.settings.rename.recentSearch.first == "Holiday", "the search text joins the recent list")
        tool.undoLastRename()
        check(fm.fileExists(atPath: rdir.appendingPathComponent("Holiday a.txt").path) && tool.status.contains("3"), "Undo Last Rename puts them back")
        check(tool.history.lastUndoable == nil, "an undone batch can't be undone twice")
        // Clashes: renaming onto an existing name gets " 2" (or is skipped).
        rm.clear(); rm.add([rdir.appendingPathComponent("Holiday a.txt"), rdir.appendingPathComponent("Holiday b.txt")])
        o = RenameOptions(); o.search = "Holiday ."; o.useRegex = true; o.replace = "Other"
        rm.options = o
        let clash = rm.preview.outcomes.map(\.newName)
        check(clash.contains("Other 2.txt") && clash.contains("Other 3.txt"), "a taken name gets a number: \(clash)")
        o.clash = .skip; rm.options = o
        check(rm.preview.outcomes.allSatisfy { !$0.willRename }, "or the clashing items are left alone")
        // A broken regular expression shows its error (announced to VoiceOver) and Apply stays off.
        o = RenameOptions(); o.useRegex = true; o.search = "(unclosed"; rm.options = o
        check(rm.shownSearchError != nil && !rm.preview.canApply && System.didRecord("announce"), "a broken regular expression is explained, Apply off")
        o.search = ""; rm.options = o
        check(rm.shownSearchError == nil, "the error clears at once when fixed")
        // Edit as text: the line count must match.
        o = RenameOptions(); o.mode = .text; rm.options = o
        rm.editedText = "One.txt"
        check(rm.preview.textError != nil, "Edit as Text needs one line per item")
        rm.editedText = "One.txt\nTwo.txt"
        check(rm.preview.canApply, "with one line each it can be applied")
        // Presets.
        rm.savePreset(named: "Lines")
        check(tool.settings.rename.presets.contains { $0.name == "Lines" && $0.options.mode == .text }, "rename presets save the options")
        System.stubSaveURL = root.appendingPathComponent("presets.json")
        rm.exportPresets()
        check(fm.fileExists(atPath: root.appendingPathComponent("presets.json").path), "rename presets export to a file")
        // Failures: an item that vanished is reported, with the batch still recorded for the rest.
        rm.clear(); rm.add([rdir.appendingPathComponent("Holiday a.txt"), rdir.appendingPathComponent("Holiday b.txt")])
        o = RenameOptions(); o.search = "Holiday"; o.replace = "Gone"; rm.options = o
        try? fm.removeItem(at: rdir.appendingPathComponent("Holiday a.txt"))
        System.stubAnswers["rename-failure"] = 0
        rm.apply()
        check(rm.failures.count == 1 && rm.failures[0].contains("Holiday a.txt") && fm.fileExists(atPath: rdir.appendingPathComponent("Gone b.txt").path),
              "an item that can't be renamed is listed with why; the others are renamed")
        rm.clear()

        // Pictures: convert, resize, replace originals into the Trash, skip what can't be read.
        let idir = root.appendingPathComponent("Pictures")
        try? fm.createDirectory(at: idir, withIntermediateDirectories: true)
        writePNG(idir.appendingPathComponent("wide.png"), 400, 200)
        writePNG(idir.appendingPathComponent("tall.png"), 100, 300)
        fm.createFile(atPath: idir.appendingPathComponent("broken.png").path, contents: Data("not a picture".utf8))
        let r = tool.images
        r.items = []; r.skipped = []
        r.add([idir.appendingPathComponent("wide.png"), idir.appendingPathComponent("tall.png"), idir.appendingPathComponent("broken.png")])
        check(r.items.count == 2 && r.skipped.count == 1, "a file macOS can't read is listed with why, not added")
        var p = ImagePreset(id: "t1", name: "Test", fit: .fit, width: 200, height: 200, format: .jpeg)
        r.presetID = "small"
        r.makePreview()
        check(r.preview?.after != nil && r.preview?.text.contains("→") == true, "Preview tries the preset on the first picture: \(r.preview?.text ?? "")")
        check(((try? fm.contentsOfDirectory(atPath: idir.path)) ?? []).count == 3, "the preview leaves nothing behind")
        check(r.start(preset: p), "the job starts")
        let outs = r.outputs
        check(outs.count == 2 && outs.allSatisfy { $0.pathExtension == "jpg" }, "pictures convert to JPEG next to the originals: \(outs.map(\.lastPathComponent))")
        check(outs.first.flatMap(pixelSize).map { $0 == (200, 100) } == true, "resizing fits inside the box keeping the shape")
        check(outs.first?.lastPathComponent == "wide (Test).jpg", "results are named with the pattern %1 (%2)")
        check(r.status.contains("2") && System.didRecord("dock progress off"), "the Dock shows progress and the end says what happened")
        // Smaller than the box with shrink only: copied unchanged, said so.
        tool.updateImages { $0.shrinkOnly = true }
        r.items = []; r.add([idir.appendingPathComponent("tall.png")])
        p = ImagePreset(id: "t2", name: "Big", fit: .fit, width: 1000, height: 1000)
        r.start(preset: p)
        check(r.items.first?.state == .copied && r.status.contains(L("copied unchanged").components(separatedBy: " ").first ?? "copied"),
              "a picture already small enough is copied unchanged, and the end says so")
        tool.updateImages { $0.shrinkOnly = false; $0.replaceOriginals = true }
        System.resetRecorded()
        r.items = []; r.add([idir.appendingPathComponent("tall.png")])
        r.start(preset: ImagePreset(id: "t3", name: "Half", resize: false, scale: 50))
        check(System.didRecord("trash tall.png") || System.didRecord("trash "), "replacing originals sends the original to the Trash")
        check(fm.fileExists(atPath: idir.appendingPathComponent("tall.png").path) && pixelSize(idir.appendingPathComponent("tall.png")).map { $0 == (50, 150) } == true,
              "the result takes the original's name")
        tool.updateImages { $0.replaceOriginals = false }
        // Settings for the end of the job.
        tool.updateImages { $0.copyResults = true; $0.bounceDock = true; $0.sleepWhenDone = true; $0.quitWhenDone = true; $0.quitDelay = 0 }
        System.resetRecorded()
        r.items = []; r.add([idir.appendingPathComponent("wide.png")])
        r.start(preset: ImagePreset(id: "t4", name: "PNG", resize: false, format: .png))
        check(System.didRecord("copy files 1") && System.didRecord("bounce dock") && System.didRecord("sleep mac") && System.didRecord("quit"),
              "when done: results copied, Dock bounces, sleep and quit as set")
        tool.updateImages { $0.copyResults = false; $0.bounceDock = false; $0.sleepWhenDone = false; $0.quitDelay = 3 }
        r.items = []; r.add([idir.appendingPathComponent("wide.png")])
        r.start(preset: ImagePreset(id: "t4b", name: "PNG2", resize: false, format: .png))
        check(r.quitCountdown == 3, "with a delay, a countdown shows before quitting")
        c.openSettings("filetools")
        check(r.quitCountdown == nil, "opening Settings cancels the countdown")
        tool.updateImages { $0.quitWhenDone = false }
        // A failure keeps the results page with Retry; nothing quits.
        r.items = []; r.add([idir.appendingPathComponent("wide.png")])
        try? fm.removeItem(at: idir.appendingPathComponent("wide.png"))
        r.start(preset: ImagePreset(id: "t5", name: "Gone", width: 10, height: 10))
        check(r.page == .results && r.failed.count == 1, "a failed picture shows on the results page")
        writePNG(idir.appendingPathComponent("wide.png"), 400, 200)
        r.retry()
        check(r.failed.isEmpty, "Retry runs the failed pictures again: \(r.status) \(r.items.map(\.message))")
        // Several pictures into one PDF.
        tool.updateImages { $0.stitchPDF = true; $0.pdfName = "Album" }
        r.items = []; r.add([idir.appendingPathComponent("wide.png"), idir.appendingPathComponent("tall.png")])
        r.start(preset: ImagePreset(id: "t6", name: "PDF", resize: false, format: .pdf))
        let pdf = idir.appendingPathComponent("Album.pdf")
        check(fm.fileExists(atPath: pdf.path) && CGPDFDocument(pdf as CFURL)?.numberOfPages == 2, "pictures go into one PDF, one page each")
        tool.updateImages { $0.stitchPDF = false; $0.pdfName = "" }
        // A preset from Finder runs without the window.
        let bg = tool.convert([idir.appendingPathComponent("wide.png")], presetID: "small")
        check(bg?.headless == true && bg?.items.first?.state.finished == true && System.didRecord("notify "), "a Finder preset converts in the background and notifies")
        check(tool.convert([], presetID: "nope") == nil, "a deleted preset is reported")

        // Drop zones and watched folders.
        tool.updateImages { $0.tiles = [DropTile(name: "Web", presets: ["small"])] }
        tool.openDropZones()
        check(System.didRecord("window dropzones"), "the drop zones window opens")
        model.settings.enabled["filetools/automation"] = true
        tool.partsChanged()
        let wdir = root.appendingPathComponent("Watched")
        try? fm.createDirectory(at: wdir, withIntermediateDirectories: true)
        tool.updateImages { $0.watches = [WatchFolder(path: wdir.path, preset: "small")] }
        check(tool.watchCount == 1, "a watched folder is watched")
        writePNG(wdir.appendingPathComponent("new.png"), 2000, 1000)
        tool.watcher(tool.settings.images.watches[0].id)?.check()
        let conv = wdir.appendingPathComponent(L("Converted"))
        check(((try? fm.contentsOfDirectory(atPath: conv.path)) ?? []).count == 1, "a picture arriving is converted into its Converted folder")
        tool.updateImages { $0.watches = [] }
        check(tool.watchCount == 0, "removing it stops the watch")

        // Checksums.
        let cdir = root.appendingPathComponent("Sums")
        try? fm.createDirectory(at: cdir, withIntermediateDirectories: true)
        let abc = cdir.appendingPathComponent("abc.txt")
        try? Data("abc".utf8).write(to: abc)
        let sha = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        let cm = ChecksumModel(tool: tool)
        cm.open([abc])
        check(cm.finished && cm.files.first?.hashes[.sha256].map { Hex.string($0) } == sha, "the checksum window hashes a file (SHA-256 of “abc”)")
        cm.check = sha.uppercased()
        check(cm.checkResult?.verdict == .match && cm.selection == ["0-sha256"], "a pasted hash is found and its row selected")
        cm.check = "0123456789abcdef0123456789abcdef"
        check(cm.checkResult?.verdict == .mismatch, "a hash that matches nothing says so")
        cm.copyHashes(["0-sha256"])
        check(System.pasteboard.string(forType: .string)?.lowercased() == sha && cm.status == L("Copied"), "copying a hash says Copied")
        cm.chooseFormat("sha256")
        cm.export(nextToFiles: true)
        let side = cdir.appendingPathComponent("abc.txt.sha256")
        check((try? String(contentsOf: side, encoding: .utf8))?.lowercased().contains(sha) == true, "export writes a checksum file next to the file")
        let cm2 = ChecksumModel(tool: tool)
        cm2.open([side])
        check(cm2.checksumFile != nil && cm2.summary.match == 1, "opening the checksum file checks the files it lists")
        System.stubAnswers["virustotal-consent"] = 1
        System.resetRecorded()
        cm.lookUp()
        check(!System.didRecord("open https://www.virustotal.com") && !tool.settings.checksums.lookupConsent, "the VirusTotal lookup asks first; Cancel sends nothing")
        System.stubAnswers["virustotal-consent"] = 0
        cm.lookUp()
        check(System.didRecord("open https://www.virustotal.com/gui/file/\(sha)"), "after consent it opens the report page in the browser")

        // The Finder menu follows the templates folder.
        try? Data().write(to: tool.templatesFolder.appendingPathComponent("Plan.txt"))
        tool.templatesWatch?.check()
        check(FinderMenuSpec.read(try? Data(contentsOf: specURL))?.templates.contains { $0.title == "Plan" } == true, "a template added to the folder appears in the Finder menu")

        // New file from a template.
        let tdir = root.appendingPathComponent("New")
        try? fm.createDirectory(at: tdir, withIntermediateDirectories: true)
        let list = tool.templates()
        if let txt = list.first(where: { !$0.isFolder }) {
            let made = tool.create(txt, in: tdir, name: nil)
            let again = tool.create(txt, in: tdir, name: nil)
            check(made != nil && again != nil && made != again, "New File Here copies the template, numbering a second copy")
            check(System.didRecord("reveal"), "the new item is shown in Finder")
        } else { check(false, "the example templates include a file") }
        tool.updateTemplates { $0.askName = true }
        tool.newFile(template: 0, in: tdir)
        check(c.windows.isVisible("newfile"), "with Ask for the name on, the name is asked first")
        c.windows.forget("newfile")

        // Finder hand-off: the extension writes a list and sends a link.
        let h = FinderHandoff(action: "copypath:quoted", target: "", paths: [abc.path])
        let hname = UUID().uuidString
        System.writeOwn(h.encoded(), to: tool.handoffFolder.appendingPathComponent(hname + ".txt"))
        model.settings.allowURLActions = false
        c.handleURL(URL(string: "\(AppInfo.scheme)://run/filetools/finder?list=\(hname)")!)
        check(System.pasteboard.string(forType: .string) == "'\(abc.path)'", "a Finder choice arrives through the hand-off link, even with links refused")
        check(!fm.fileExists(atPath: tool.handoffFolder.appendingPathComponent(hname + ".txt").path), "the hand-off list is removed once read")
        model.settings.allowURLActions = true
        System.writeOwn(FinderHandoff(action: "rename", target: "", paths: [abc.path]).encoded(), to: tool.handoffFolder.appendingPathComponent("x.txt"))
        check((try? tool.run("finder", arguments: ["list=../x"])) == nil, "a hand-off name with a path in it is refused")

        // Links with callbacks.
        System.resetRecorded()
        let link = "\(AppInfo.scheme)://run/filetools/convert?preset=Small&files=\(idir.appendingPathComponent("wide.png").path)&x-success=shortcuts://done"
        c.handleURL(URL(string: link.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)!)!)
        check(System.didRecord("open shortcuts://done?output="), "a convert link calls back x-success with the results")

        // Command line (runs in its own process; no app, nothing saved).
        let cli = scratch("cli")
        defer { cli.cleanUp() }
        func run(_ a: [String]) -> CLIRunner.Outcome {
            guard let inv = try? CLIParser.parse(a + ["--domain", cli.suite]) else { return .init(output: "parse error", code: 2) }
            return CLIRunner.run(inv)
        }
        writePNG(idir.appendingPathComponent("cli.png"), 300, 300)
        let out = run(["run", "filetools", "resize", idir.appendingPathComponent("cli.png").path, "--width", "30", "--format", "png", "--to", root.appendingPathComponent("CLI").path])
        check(out.code == 0 && out.output.contains("Progress: 100%") && out.output.contains("The file succeeded."), "resize runs from the command line: \(out.output)")
        check(pixelSize(root.appendingPathComponent("CLI/cli (Custom).png")).map { $0 == (30, 30) } == true, "the command-line result has the size asked for")
        let bad = run(["run", "filetools", "resize", idir.appendingPathComponent("*.nothing").path, "--width", "30"])
        check(bad.code == 1 && bad.output.contains("No files match"), "a wildcard matching nothing is an error")
        check(run(["run", "filetools", "resize", "x.png", "--preset", "Nope"]).output.contains("No files were changed"), "an unknown preset changes nothing")
        let sum = run(["run", "filetools", "checksum", abc.path])
        check(sum.code == 0 && sum.output.hasPrefix(sha), "checksum prints SHA-256 like shasum")
        check(SettingsStore(defaults: cli.defaults).load("settings.tool.filetools", default: FileToolsSettings()) == FileToolsSettings(), "the command line saves nothing")

        // Off: the Finder menu empties.
        check(model.setEnabled("filetools", false) == nil, "File Tools switches off")
        check(FinderMenuSpec.read(try? Data(contentsOf: specURL))?.enabled == false, "switching off empties the Finder menu")
        _ = model.setEnabled("filetools", true)
        try? fm.removeItem(at: root)
    }
}
