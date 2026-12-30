import AppKit
import SwiftUI
import ToolboxCore

/// Fix round 6 (Sidedesk run 4: BUG 38, the extension-status note, the Disk Space free-space line): the app-side
/// checks. Scratch folders and fake pluginkit text only; nothing is registered or read from the real registry.
extension SelfTest {
    static func fixRound6Checks(_ model: AppModel, _ c: AppController, _ tools: Tools.Registered, _ sc: Scratch) {
        rescanChecks(model, c, tools.search, sc)
        extensionStateChecks(model, c, tools)
        freeSpaceLineChecks()
        System.resetRecorded()
    }

    // BUG 38: `run search rescan <path>` refuses what it can't read again, with exit 1 and a reason.
    static func rescanChecks(_ model: AppModel, _ c: AppController, _ tool: SearchTool, _ sc: Scratch) {
        let wasOn = model.isActive(ToolCatalog.find("search")!)
        if !wasOn { _ = model.setEnabled("search", true) }
        defer { if !wasOn { _ = model.setEnabled("search", false) } }
        guard model.isActive(ToolCatalog.find("search")!) else { return check(false, "search (BUG 38): File Search switches on for the rescan checks") }
        let fm = FileManager.default
        let tree = sc.root.appendingPathComponent("FixRound6/Indexed")
        let work = tree.appendingPathComponent("Work")
        let locked = tree.appendingPathComponent("Locked")
        try? fm.createDirectory(at: work, withIntermediateDirectories: true)
        try? fm.createDirectory(at: locked, withIntermediateDirectories: true)
        fm.createFile(atPath: work.appendingPathComponent("note.txt").path, contents: Data("x".utf8))
        let outside = sc.root.appendingPathComponent("FixRound6/NotIndexed")
        try? fm.createDirectory(at: outside, withIntermediateDirectories: true)
        tool.updateIndex { $0.folders = [FolderSource(path: tree.path)] }
        wait(30) { tool.status.phase == .ready && tool.engine?.sources.contains { $0.path == tree.path } == true }

        func rescan(_ path: String) -> (code: Int, text: String) {
            System.resetRecorded()
            let arg = path.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed.subtracting(CharacterSet(charactersIn: "&=+"))) ?? path
            c.handleURL(URL(string: "\(AppInfo.scheme)://run/search/rescan?arg00=\(arg)&\(RunReply.parameter)=R6")!)
            guard let r = System.recorded.first(where: { $0.hasPrefix("reply ") }) else { return (-1, "") }
            let parts = r.split(separator: " ", maxSplits: 2).map(String.init)
            return (Int(parts[1]) ?? -1, parts.count > 2 ? parts[2] : "")
        }
        let missing = rescan(tree.appendingPathComponent("NoSuchFolderRound6").path)
        check(missing.code == 1 && missing.text.contains("doesn't exist"), "search (BUG 38): a path that doesn't exist is refused (\(missing))")
        let file = rescan(work.appendingPathComponent("note.txt").path)
        check(file.code == 1 && file.text.contains("is a file"), "search (BUG 38): a file is refused (\(file))")
        chmod(locked.path, 0)
        let closed = rescan(locked.path)
        chmod(locked.path, 0o755)
        check(closed.code == 1 && closed.text.contains("can't be opened"), "search (BUG 38): a folder this account can't open is refused (\(closed))")
        let out = rescan(outside.path)
        check(out.code == 1 && out.text.contains("isn't in an indexed place"), "search (BUG 38): a real folder outside the indexed places keeps its error (\(out))")
        let inside = rescan(work.path)
        check(inside.code == 0 && inside.text.contains("Reading"), "search (BUG 38): a real folder inside an indexed place is read again (\(inside))")
        let whole = rescan(tree.path)
        check(whole.code == 0 && whole.text == L("Rescanning."), "search: the indexed place itself is rescanned (\(whole))")
        tool.updateIndex { $0.folders = [] }
    }

    // The extension lines on Settings › General: the running copy's state from the registry, shown when it changes.
    static func extensionStateChecks(_ model: AppModel, _ c: AppController, _ tools: Tools.Registered) {
        let files = tools.filetools, previews = tools.previews
        let reads = System.realPluginkitReads
        let installed = "/Users/Shared/GrabwellToolboxTest/PowerToys for Mac.app"
        let devBuild = "/Users/someone/Projects/GrabwellToolbox/build/app.noindex/PowerToys for Mac.app"
        let id = AppInfo.bundleID
        let suffixes = PreviewFamily.allCases.map { $0.extensionSuffix } + ["thumbnails"]
        func listing(_ app: String, tag: String = " ", finderTag: String = " ") -> String {
            var lines = suffixes.map { "\(tag)    \(id).\($0)(0.1.0)\tUUID\t2026-12-28 07:38:00 +0000\t\(app)/Contents/PlugIns/X\($0).appex" }
            lines.append("\(finderTag)    \(id).finder(0.1.0)\tUUID\t2026-12-28 07:38:00 +0000\t\(app)/Contents/PlugIns/\(AppInfo.executable)Finder.appex")
            lines.append("+    com.example.other(1.0)\tUUID\t2026-01-01 00:00:00 +0000\t/Applications/Other.app/Contents/PlugIns/O.appex")
            return lines.joined(separator: "\n")
        }

        // Installed copy, no choice made: Quick Look is on by default; Finder follows what macOS reports.
        System.stubRunningAppPath = installed
        System.stubPluginkitOutput = listing(installed)
        System.stubFinderDefaultOn = true
        files.refreshExtensionStatus(); previews.refreshStatus()
        check(files.extensionStatus == .on, "extensions: the Finder extension with no choice made is on when macOS says so (\(files.extensionStatus))")
        check(previews.extensionsSummary == L("All on"), "extensions: Quick Look extensions with no choice made count as on (\(previews.extensionsSummary))")
        System.stubFinderDefaultOn = false
        files.refreshExtensionStatus()
        check(files.extensionStatus == .off, "extensions: and off when macOS says it is off by default")
        // Choices made by the user win.
        System.stubPluginkitOutput = listing(installed, tag: "-", finderTag: "+")
        files.refreshExtensionStatus(); previews.refreshStatus()
        check(files.extensionStatus == .on && previews.extensionsSummary == QuickLookExtensionStatus.off.title,
              "extensions: “+” is on and “-” is off (\(files.extensionStatus), \(previews.extensionsSummary))")
        // The registry under the data volume's second name still matches the running copy.
        System.stubPluginkitOutput = listing("/System/Volumes/Data" + installed)
        previews.refreshStatus()
        check(previews.extensionsSummary == L("All on"), "extensions: a registered path under /System/Volumes/Data is the same copy")
        // A development build whose extensions build-app.sh unregistered: not confused by the installed copy's rows.
        System.stubRunningAppPath = devBuild
        files.refreshExtensionStatus(); previews.refreshStatus()
        check(files.extensionStatus == .otherCopy("/System/Volumes/Data" + installed) && previews.status(.markdown) == .otherCopy("/System/Volumes/Data" + installed),
              "extensions: a copy macOS doesn't know reports the copy it does use (\(files.extensionStatus))")
        System.stubPluginkitOutput = ""
        files.refreshExtensionStatus(); previews.refreshStatus()
        check(files.extensionStatus == .notRegistered && previews.extensionsSummary == QuickLookExtensionStatus.notRegistered.title,
              "extensions: nothing registered says so (\(previews.extensionsSummary))")

        // The card redraws when the state arrives (run 4 showed the defaults "Off" and "0 of 5 on").
        System.stubRunningAppPath = installed
        System.stubPluginkitOutput = listing(installed, tag: "-", finderTag: "-")
        files.refreshExtensionStatus(); previews.refreshStatus()
        let card = NSHostingView(rootView: AnyView(PermissionsCard(model: model, controller: c).frame(width: 520).environmentObject(c.nav)))
        card.frame.size = CGSize(width: 520, height: max(200, card.fittingSize.height))
        let window = NSWindow(contentRect: card.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = card
        let before = renderedBytes(card)
        System.stubPluginkitOutput = listing(installed, tag: "+", finderTag: "+")
        files.refreshExtensionStatus(); previews.refreshStatus()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        let after = renderedBytes(card)
        check(!before.isEmpty && before != after, "extensions: the Permissions card redraws with the state read after it appeared")
        check(FinderExtensionLine.text(files).hasPrefix(L("On")) && QuickLookExtensionLine.text(previews).hasPrefix(L("All on")), "extensions: the lines read the tools' current state")
        check(System.realPluginkitReads == reads, "extensions: the self-test never reads the real plug-in registry")

        System.stubPluginkitOutput = nil
        System.stubFinderDefaultOn = false
        System.stubRunningAppPath = "/Applications/PowerToys for Mac.app"
        files.refreshExtensionStatus(); previews.refreshStatus()
    }

    static func renderedBytes(_ v: NSView) -> Data {
        v.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        guard let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return Data() }
        v.cacheDisplay(in: v.bounds, to: rep)
        return rep.tiffRepresentation ?? Data()
    }

    // Run 2's "purgeabl…": the free-space line is split so it never needs cutting.
    static func freeSpaceLineChecks() {
        let v = SpaceVolume(path: "/", name: "Macintosh HD", kinds: [.startup], figures: VolumeFigures(total: 494_000_000_000, free: 15_500_000_000, availableImportant: 18_000_000_000))
        let row = VolumeRow(volume: v, style: .decimal, scan: {})
        let (main, extra) = row.freeSpaceText(v.figures)
        check(main.contains("available of") && extra.hasPrefix("(") && extra.contains("purgeable)"), "disk: the free-space line has its purgeable part apart (\(main) | \(extra))")
        // At the bar's width (220 points) a line too long for one row takes two instead of being cut.
        let oneLine = NSHostingView(rootView: Text(main + " " + extra).font(.caption).fixedSize()).fittingSize
        let host = NSHostingView(rootView: AnyView(row.bar(v.figures).frame(width: 220)))
        let size = host.fittingSize
        check(size.width <= 221 && (oneLine.width <= 220 || size.height >= oneLine.height * 2),
              "disk: the free-space line wraps under a 220-point bar instead of being cut (one line \(oneLine), bar \(size))")
    }
}
