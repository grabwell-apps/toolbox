import AppKit
import ToolboxCore

/// Disk Space from the command line: `scan`, `import`, `dupes`, `junk` and `leftovers` run in the command-line
/// process itself (read-only: nothing is removed from the command line). `open`, `uninstall` and `status` go to the
/// running app. In the self-test the scanners are refused every place outside the scratch folder.
enum DiskLocalCLI {
    static func out(_ s: String, _ code: Int32 = 0) -> CLIRunner.Outcome { CLIRunner.Outcome(output: s, code: code) }

    static func run(_ action: String, _ args: [String], domain: String?) -> CLIRunner.Outcome? {
        let settings = SettingsStore(defaults: CLIRunner.defaults(for: domain)).load("settings.tool.disk", default: DiskSettings())
        switch action {
        case "scan":
            let r: DiskCLI.ScanRequest
            do { r = try DiskCLI.parseScan(args) } catch { return out(error.localizedDescription, 1) }
            let folder = (r.folder as NSString).expandingTildeInPath
            let s = SpaceScanner()
            s.allowRoot = { System.allowedScanRoot($0) }
            s.busyCheck = settings.pauseWhenBusy && !System.selfTest ? { SystemLoad.isBusy() } : { false }
            let tree: SpaceTree
            do { tree = try s.scan([folder], volume: System.selfTest ? nil : System.volumeFigures(folder)) } catch { return out(error.localizedDescription, 1) }
            var shown = tree
            if let fid = r.filter {
                guard let f = settings.space.filters.filter(fid) else { return out(Lf(L("There is no filter “%@”."), fid), 1) }
                shown = tree.filtered(f.keeper(tree), hideEmptyFolders: f.hideEmptyFolders)
            }
            var lines = [DiskCLI.summary(shown, style: settings.space.sizeStyle)]
            if let csv = r.csv {
                var o = settings.space.export
                o.tab = r.tab; o.maxDepth = r.depth
                o.includeFiles = !r.foldersOnly; o.includeFolders = !r.filesOnly
                let path = r.stamp ? DiskCLI.stamped((csv as NSString).expandingTildeInPath) : (csv as NSString).expandingTildeInPath
                do { try System.write(Data(SpaceExport.text(shown, root: 0, options: o, volume: tree.volume).utf8), to: URL(fileURLWithPath: path)); lines.append(Lf(L("Written to %@."), path)) }
                catch { return out(error.localizedDescription, 1) }
            }
            if let png = r.png {
                var m = settings.space.map
                m.greyscale = r.grey; m.showFreeSpace = r.freeSpace
                let path = r.stamp ? DiskCLI.stamped((png as NSString).expandingTildeInPath) : (png as NSString).expandingTildeInPath
                guard let d = MapRenderer.image(shown, root: 0, width: r.width, height: r.height, options: m, freeSpace: r.freeSpace ? (tree.volume?.free ?? 0) : 0,
                                                tiff: path.lowercased().hasSuffix(".tif") || path.lowercased().hasSuffix(".tiff")) else { return out(L("The picture couldn't be made."), 1) }
                do { try System.write(d, to: URL(fileURLWithPath: path)); lines.append(Lf(L("Written to %@."), path)) } catch { return out(error.localizedDescription, 1) }
            }
            return out(lines.joined(separator: "\n"))
        case "import":
            guard let p = args.first(where: { !$0.hasPrefix("-") }) else { return out(L("Give the CSV export or saved scan to read."), 1) }
            let u = URL(fileURLWithPath: (p as NSString).expandingTildeInPath)
            do {
                let d = try Data(contentsOf: u)
                let t = u.pathExtension.lowercased() == SpaceArchive.fileExtension ? try SpaceArchive.decode(d) : try SpaceArchive.importCSV(String(decoding: d, as: UTF8.self))
                return out(DiskCLI.summary(t, style: settings.space.sizeStyle))
            } catch { return out(error.localizedDescription, 1) }
        case "dupes":
            var folders: [String] = []
            var opts = settings.duplicates.options
            var csv: String?
            var i = 0
            while i < args.count {
                switch args[i] {
                case "--names": opts.mode = .standard; opts.scanType = .filename
                case "--min-size":
                    i += 1
                    guard i < args.count, let b = SpaceRule.bytes(args[i]) else { return out(L("--min-size needs a size such as 10kb."), 1) }
                    opts.ignoreSmallerOn = true; opts.ignoreSmallerKB = Int(b / 1024)
                case "--csv": i += 1; guard i < args.count else { return out(L("--csv needs a file."), 1) }; csv = args[i]
                default:
                    if args[i].hasPrefix("--") { return out(Lf(L("Unknown option %@."), args[i]), 1) }
                    folders.append((args[i] as NSString).expandingTildeInPath)
                }
                i += 1
            }
            guard !folders.isEmpty else { return out(L("Give at least one folder."), 1) }
            var list = DupFolderList()
            for f in folders { if let problem = list.add(f, exists: FileManager.default.fileExists(atPath: f)) { return out(problem, 1) } }
            let c = DupCollector()
            c.allowRoot = { System.allowedScanRoot($0) }
            if System.selfTest { c.busyCheck = { false } }
            let got = c.collect(list, exclusions: settings.duplicates.exclusionsOn ? settings.duplicates.exclusions : ExclusionList(rules: []), options: opts)
            if got.files.isEmpty && !folders.allSatisfy({ System.allowedScanRoot($0) }) { return out(L("That folder can't be searched here."), 1) }
            var files = got.files
            let raw = DupMatcher(options: opts).match(&files)
            let res = DupResults.make(files: files, raw: raw, scanType: opts.scanType, mode: opts.mode, ignore: DupIgnoreList())
            let text = res.csv(columns: settings.duplicates.columns(for: res.mode))
            if let csv {
                do { try System.write(Data(text.utf8), to: URL(fileURLWithPath: (csv as NSString).expandingTildeInPath)) } catch { return out(error.localizedDescription, 1) }
                return out(res.statusLine)
            }
            return out(res.groups.isEmpty ? L("No duplicates found.") : res.statusLine + "\n" + text)
        case "junk":
            let home = System.selfTest ? (System.scratchRoot?.appendingPathComponent("CLI Home").path ?? "/nonexistent") : NSHomeDirectory()
            let s = JunkScanner(roots: CleanerRoots(home: home, system: System.selfTest ? home : "", tmp: System.selfTest ? home + "/tmp" : NSTemporaryDirectory()))
            s.allowPath = { System.allowedScanRoot($0) }
            s.ignore = settings.cleaner.ignore
            let r = s.scan(settings.cleaner.categories)
            let lines = r.map { res in String(format: "%@: %@ (%d)", JunkCategory.category(res.category).name, SizeText.format(res.bytes, style: settings.space.sizeStyle), res.items.count) }
            return out(lines.joined(separator: "\n") + "\n" + L("Nothing was removed. Use the Cleaner window to review and clean."))
        case "leftovers":
            guard let p = args.first(where: { !$0.hasPrefix("-") }) else { return out(L("Give the app to look up."), 1) }
            switch RemovableItem.read((p as NSString).expandingTildeInPath) {
            case .failure(let e): return out(e.message, 1)
            case .success(let item):
                let home = System.selfTest ? (System.scratchRoot?.appendingPathComponent("CLI Home").path ?? "/nonexistent") : NSHomeDirectory()
                var f = LeftoverFinder(roots: CleanerRoots(home: home, system: System.selfTest ? home : ""))
                f.allowPath = { System.allowedScanRoot(($0 as NSString).deletingLastPathComponent) || System.allowedScanRoot($0) }
                let found = f.find(item)
                return out(found.map { "\(SizeText.format($0.size, style: settings.space.sizeStyle))\t\($0.group.title)\t\($0.path)" }.joined(separator: "\n"))
            }
        default:
            return nil
        }
    }
}

/// `--scan-as-root <places…> --out <file> --owner <uid>`: the scanner relaunched with administrator rights by the
/// app (after macOS's password prompt). It writes the scan as a saved-scan file and exits; the app opens it.
enum RootScan {
    static func run(_ args: [String]) -> Int32 {
        var places: [String] = []
        var outPath: String?
        var owner: uid_t?
        var i = 0
        while i < args.count {
            switch args[i] {
            case "--out": i += 1; if i < args.count { outPath = args[i] }
            case "--owner": i += 1; if i < args.count { owner = uid_t(args[i]) }
            default: places.append(args[i])
            }
            i += 1
        }
        guard let outPath, !places.isEmpty else { return 2 }
        let s = SpaceScanner()
        let cancelFile = outPath + ".cancel"
        s.onProgress = { _ in if FileManager.default.fileExists(atPath: cancelFile) { s.cancel() } }
        guard let tree = try? s.scan(places, volume: places.count == 1 ? System.volumeFigures(places[0]) : nil) else { return 1 }
        tree.comment = "admin"
        let part = outPath + ".part"
        guard FileManager.default.createFile(atPath: part, contents: SpaceArchive.encode(tree), attributes: [.posixPermissions: 0o600]) else { return 1 }
        if let owner { chown(part, owner, gid_t(20)) }
        return rename(part, outPath) == 0 ? 0 : 1
    }
}
